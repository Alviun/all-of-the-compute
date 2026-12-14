--[[
   V-269 (gate v269_fix, default ON, false = kill switch; cell v269_cell): ACE's
   NameOverlayRenderer:initialize creates a datastore trace, an
   optional Region3 trace and two global event listeners for EVERY
   human and critter even though NameOverlayService starts with
   _names_enabled=false (name_overlay_renderer.lua:19-59;
   name_overlay_service.lua:32). All per-entity traces are dead weight
   until the player first toggles names on.

   Contracted MONOTONE-LAZY form (board-reviewed): while the service is
   off at renderer init, create ONLY the two global toggle/cycle
   listeners plus the minimal fields; the stock traces (datastore +
   region/default-region) are created EXACTLY ONCE on the first
   toggle/cycle event -- or immediately at init when names are already
   on -- and current state is pushed before the first visible frame.
   After the first attach the stock traces stay for the renderer's
   lifetime (no risky detach/rehydrate per toggle); stock destroy owns
   final teardown (its nil-guards make a never-attached instance safe).
   Unknown initialize/destroy shape or missing service goes full stock.
]]

local V269 = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v269'))
local _installed = false
local _c = { lazy_inits = 0, stock_inits = 0, attaches = 0, updates_while_lazy = 0, err = 0 }
V269.counters = _c

local function _install()
   local NOR = radiant.mods.require('stonehearth_ace.renderers.name_overlay.name_overlay_renderer')
   assert(type(NOR) == 'table', 'NameOverlayRenderer saknas')
   assert(rawget(NOR, '_sperf_v269') == nil, 'already wrapped')
   local orig_init = NOR.initialize
   -- Unclasslib renames the user destroy to __user_destroy and puts a
   -- wrapper at .destroy -- guard the USER body (the CLAUDE.md land
   -- mine that made the first boot skip with "destroy body drifted").
   local orig_destroy = rawget(NOR, '__user_destroy') or NOR.destroy
   assert(type(orig_init) == 'function' and type(orig_destroy) == 'function', 'kroppar saknas')

   -- Shape guards via source location (string.dump is unreliable).
   local d = debug.getinfo(orig_init, 'S')
   assert(d and d.short_src and d.short_src:find('name_overlay_renderer', 1, true),
      'initialize-kroppen driftad: ' .. tostring(d and d.short_src))
   local d2 = debug.getinfo(orig_destroy, 'S')
   assert(d2 and d2.short_src and d2.short_src:find('name_overlay_renderer', 1, true),
      'destroy-kroppen driftad: ' .. tostring(d2 and d2.short_src))
   assert(stonehearth_ace and stonehearth_ace.name_overlay
      and type(stonehearth_ace.name_overlay.get_enabled_names) == 'function',
      'name_overlay-servicen saknas')

   local TraceCategories = _radiant.dm.TraceCategories
   local Point3 = _radiant.csg.Point3
   local Cube3 = _radiant.csg.Cube3
   local Region3 = _radiant.csg.Region3

   NOR._sperf_v269 = true

   NOR.initialize = function(self, render_entity, datastore)
      -- Names already on at init: run the exact stock body (parity).
      local enabled = nil
      pcall(function() enabled = stonehearth_ace.name_overlay:get_enabled_names() end)
      if enabled then
         _c.stock_inits = _c.stock_inits + 1
         return orig_init(self, render_entity, datastore)
      end

      _c.lazy_inits = _c.lazy_inits + 1
      -- Minimal fields exactly as stock sets them (:20-28).
      self._entity = render_entity:get_entity()
      self._render_entity = render_entity
      self._entity_node = render_entity:get_node()
      if datastore.__saved_variables then
         datastore = datastore.__saved_variables
      end
      self._datastore = datastore
      self._sperf_v269_lazy = true

      -- First-enable attach: stock's two traces EXACTLY once, then the
      -- normal update runs against fresh pushed state (:30-46).
      local function attach()
         if not self._sperf_v269_lazy then return end
         self._sperf_v269_lazy = false
         _c.attaches = _c.attaches + 1
         -- One bounded receipt per VM at the first real delivery (names were
         -- toggled on and the deferred stock traces attached exactly then).
         if _c.attaches == 1 then
            log:always('V269 DELIVERED #1 lazy name-overlay traces attached on first toggle (lazy_inits=%d)', _c.lazy_inits)
         end
         self._datastore_trace = self._datastore:trace('updating name_overlay')
            :on_changed(function()
                  self:_update_name_overlay()
               end)
         local rcs = self._entity:get_component('region_collision_shape')
         if rcs then
            self._region_trace = rcs:trace_region('name_overlay renderer', TraceCategories.ASYNC_TRACE)
               :on_changed(function ()
                     self:_update_name_overlay()
                  end)
               :push_object_state()
         else
            self._region = Region3()
            self._region:add_cube(Cube3(Point3(-0.5, 0, -0.5), Point3(0.5, 3, 0.5)))
         end
      end
      self._sperf_v269_attach = attach

      -- The two global listeners are stock behavior and stay; on the
      -- FIRST event the traces attach, then the handler body is
      -- byte-for-byte the stock reaction (update).
      self._name_toggle_trace = radiant.events.listen(stonehearth_ace.name_overlay,
         'stonehearth_ace:name_overlay:names_toggled', function()
            attach()
            self:_update_name_overlay()
         end)
      self._name_type_index_trace = radiant.events.listen(stonehearth_ace.name_overlay,
         'stonehearth_ace:name_overlay:name_type_index_changed', function()
            attach()
            self:_update_name_overlay()
         end)
   end
end

-- Cell (gate v269_cell): in a benchmark world the service starts OFF,
-- so every human/critter renderer must take the lazy path with ZERO
-- attaches; a REAL service toggle (the actual public API) must attach
-- traces on live renderers exactly once and render/clear names
-- through the stock update; a second toggle must NOT detach (monotone).
local function _run_cell()
   local fails = {}
   local function check(cond, name) if not cond then fails[#fails + 1] = name end end
   local ok, err = pcall(function()
      check(_c.lazy_inits > 0, 'arm1: minst en lazy init i benchvarlden')
      check(_c.attaches == 0, 'arm2: noll attaches fore forsta toggle')
      check(_c.stock_inits == 0, 'arm2b: ingen stock-init medan av')
      local a0 = _c.attaches
      stonehearth_ace.name_overlay:toggle_names()   -- REAL public API: on
      check(_c.attaches > a0, 'arm3: forsta toggle attachar traces')
      local a1 = _c.attaches
      stonehearth_ace.name_overlay:toggle_names()   -- off again
      stonehearth_ace.name_overlay:toggle_names()   -- on again
      check(_c.attaches == a1, 'arm4: monotont -- inga nya attaches efter forsta')
      stonehearth_ace.name_overlay:toggle_names()   -- leave OFF (baseline state)
   end)
   if not ok then
      _c.err = _c.err + 1
      fails[#fails + 1] = 'pcall: ' .. tostring(err)
   end
   log:always('V269CELL %s lazy=%d stock=%d attaches=%d err=%d%s',
      #fails == 0 and 'PASS' or 'FAIL',
      _c.lazy_inits, _c.stock_inits, _c.attaches, _c.err,
      #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
end

function V269.install(ctx)
   if _installed or ctx ~= 'client' then return end
   _installed = true
   local enabled = radiant.util.get_config('patches_enabled', true)
   if enabled == false then
      log:always('PATCH v269_nameoverlay_lazy SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v269_fix', true) ~= true then
      log:always('PATCH v269_nameoverlay_lazy SKIPPED (kill switch mods.aoc.v269_fix=false)')
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v269_nameoverlay_lazy %s%s',
      ok and 'INSTALLED (monotone-lazy traces; global listeners intact)' or 'SKIPPED',
      ok and '' or (' err=' .. tostring(err) .. ' -- stock behavior kept'))
   if not ok then return end
   if radiant.util.get_config('v269_cell', false) == true then
      radiant.set_realtime_timer('sperf v269 cell', 60000, _run_cell)
   end
end

return V269
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file edb50fa2
