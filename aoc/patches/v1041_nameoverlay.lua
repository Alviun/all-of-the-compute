--[[
   V-1041 (gate v1041_fix, default on, false = kill switch; client-local, no save state; Codex G-1290..G-1293 CLIENT-1,
   CR-346 exact form). ACE's NameOverlayRenderer:_update_name_overlay (name_overlay_renderer.lua 99-150) destroys and
   recreates the name text node on every delivery of the overlay's datastore, also when only the icon changed (a job
   change; the icon is not drawn, 133-149 are commented out).

   Fix: a wrapper with a render key. After a call of the original that created a node, the key holds
   { node, name, region height, entity node }. The next call returns without touching the node only when that node is
   still the renderer's _text_node, no overlay node exists, the entity node is the same, names are enabled for the
   data's category and the name and the region height are unchanged; those reads run under pcall. Every other case
   clears the key and runs the original, so its order of destroy, reads and errors is stock's. Composes with V-269
   (which replaces initialize and calls this method through the class). Known boundary (CR-346, measured): when the
   engine's add_text_node fails during a re-creation stock makes needlessly, stock loses the name and the fix keeps it.

   Cell (gate v1041_cell, default off): traffic is booked as cell traffic, and two seconds after each names_toggled or
   name_type_index_changed event of ACE's service one V1041CELL row reports the counters.
]]

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1041'))

local V = {}
local _installed = false
local _c = { calls = 0, kept = 0, rebuilt = 0, cell_kept = 0, delivered = 0 }
V.counters = _c
V._cell_active = false
V.on = false

local FILE, FIRST, LAST = 'name_overlay_renderer.lua', 99, 150
local KEY = '_aoc_v1041'

local function _pin(fn)
   local info = type(fn) == 'function' and debug.getinfo(fn, 'S') or nil
   if not info then return false, 'not a function' end
   local src = tostring(info.short_src or ''):lower():gsub('\\', '/')
   if not src:find(FILE, 1, true) or info.linedefined ~= FIRST or info.lastlinedefined ~= LAST then
      return false, src .. ':' .. tostring(info.linedefined) .. '-' .. tostring(info.lastlinedefined)
   end
   return true
end

-- stock's inputs for the node (name_overlay_renderer.lua 108-124), compared with the key
local function _same(self, key)
   local name_types = stonehearth_ace.name_overlay:get_enabled_names()
   if not name_types then return false end
   local data = self._datastore:get_data()
   if not data or not data.category or not name_types[data.category] then return false end
   if data.name ~= key.name then return false end
   local region = self._region or self._entity:get_component('region_collision_shape'):get_region():get():duplicate()
   return region:get_bounds():get_size().y == key.y
end

local function _inputs(self)
   local data = self._datastore:get_data()
   local region = self._region or self._entity:get_component('region_collision_shape'):get_region():get():duplicate()
   return data.name, region:get_bounds():get_size().y
end

local function _kept()
   if V._cell_active then
      _c.cell_kept = _c.cell_kept + 1
      return
   end
   _c.kept = _c.kept + 1
   if _c.delivered == 0 then
      _c.delivered = 1
      pcall(function() log:always('V1041 DELIVERED #1 a name tag whose name and height had not changed was kept instead of rebuilt') end)
   end
end

local function _wrap(orig)
   return function(self, ...)
      _c.calls = _c.calls + 1
      local key = rawget(self, KEY)
      if key ~= nil then
         if rawget(self, '_text_node') == key.node and rawget(self, '_overlay_node') == nil
               and rawget(self, '_entity_node') == key.entity_node then
            local ok, same = pcall(_same, self, key)
            if ok and same then
               _kept()
               return
            end
         end
         rawset(self, KEY, nil)
      end
      local before = rawget(self, '_text_node')
      orig(self, ...)
      _c.rebuilt = _c.rebuilt + 1
      local node = rawget(self, '_text_node')
      if node ~= nil and node ~= before then
         local ok, name, y = pcall(_inputs, self)
         if ok then
            rawset(self, KEY, { node = node, name = name, y = y, entity_node = rawget(self, '_entity_node') })
         end
      end
   end
end
V._wrap = _wrap

local function _cell()
   V._cell_active = true
   local n = 0
   local function report(what)
      n = n + 1
      local k = n
      radiant.set_realtime_timer('aoc v1041 cell', 2000, function()
         local on = false
         pcall(function() on = stonehearth_ace.name_overlay:get_enabled_names() and true or false end)
         log:always('V1041CELL event=%s n=%d names=%s calls=%d rebuilt=%d cell_kept=%d kept=%d', what, k,
            on and 'on' or 'off', _c.calls, _c.rebuilt, _c.cell_kept, _c.kept)
      end)
   end
   V._cell_listeners = {
      radiant.events.listen(stonehearth_ace.name_overlay, 'stonehearth_ace:name_overlay:names_toggled', function() report('toggled') end),
      radiant.events.listen(stonehearth_ace.name_overlay, 'stonehearth_ace:name_overlay:name_type_index_changed', function() report('cycled') end),
   }
   log:always('V1041CELL armed calls=%d', _c.calls)
end

function V.install(ctx)
   if _installed or ctx ~= 'client' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v1041_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v1041_fix', true) == false then
      log:always('PATCH v1041_fix SKIPPED (kill switch mods.aoc.v1041_fix=false)')
      return
   end
   local ok, err = pcall(function()
      local NOR = radiant.mods.require('stonehearth_ace.renderers.name_overlay.name_overlay_renderer')
      assert(type(NOR) == 'table', 'NameOverlayRenderer missing')
      assert(rawget(NOR, '_aoc_v1041_wrapped') == nil, 'already wrapped')
      local f = rawget(NOR, '_update_name_overlay')
      local okp, got = _pin(f)
      assert(okp, '_update_name_overlay is not ACE\'s ' .. FIRST .. '-' .. LAST .. ' (read ' .. tostring(got) .. ')')
      assert(stonehearth_ace and stonehearth_ace.name_overlay and type(stonehearth_ace.name_overlay.get_enabled_names) == 'function',
         'name_overlay service missing')
      V.orig = f
      NOR._update_name_overlay = _wrap(f)
      NOR._aoc_v1041_wrapped = true
   end)
   if not ok then
      log:always('PATCH v1041_fix SKIPPED err=%s -- stock behavior kept', tostring(err))
      return
   end
   V.on = true
   log:always('PATCH v1041_fix INSTALLED (a name tag is rebuilt only when its name, height or visibility changes; default on, kill switch mods.aoc.v1041_fix=false)')
   if radiant.util.get_config('v1041_cell', false) == true then
      local okc, errc = pcall(_cell)
      if not okc then log:always('V1041CELL FAIL arm err=%s', tostring(errc)) end
   end
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 0430d6be
