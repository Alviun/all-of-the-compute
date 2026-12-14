
local V211 = {}

local _installed = false
local _armed = false
local _receipt = false
V211._cell_active = false
local _c = {
   ipf_removed = 0, ipf_kept_nonnil = 0,
   bfs_skipped = 0, bfs_stock_nonnil = 0,
   stopp = 0,
}
V211.counters = _c

local KNOWN_MODS = {
   stonehearth = true, stonehearth_ace = true, rayyas_children = true,
   northern_alliance = true, radiant = true, debugtools = true,
   microworld = true, aoc = true, metaclass_override = true,
   aoc_renderer_pack = true,
   autotest_framework = true, stonehearth_autotest = true,
   stonehearth_tests = true,
   -- Building-template-only mods with no code files, per census C-218:
   Skuldos_T2 = true, cider_simple_house = true, cider_simple_house_2 = true,
   lakeshire_blueprints = true, flaaffy_templates = true,
   templates_newOrder_ACE = true, cyber_builds = true,
   -- Vetted 2026-08-21 (workshop directory scan): building_templates
   -- folders with empty manifests -- no Lua, no code surfaces at all.
   Shipwreck = true, skulace = true,
   -- Vetted 2026-08-21 (full zip scan, 47 Lua files): zero references
   -- to RESERVATION_LEASE_NAME, ipf/bfs search classes, pathfinder
   -- start/stop, wilderness signal/util or the material tracker --
   -- none of the surfaces the v211/v064/d1 consumers guard.
   archipelago_biome = true,
   -- Vetted 2026-10-26 (workshop folders 1598298432, 1674727999, 1880199237, 1881168884, 1906418692, 3793005459):
   -- is_building_template_mod with empty overrides/mixintos/aliases/components/controllers and only .json/.png
   -- files, no Lua or JS.
   Skuldos_T1 = true, Skuldos_Walls = true, ACE_TMD_1 = true, ACE_TMD_2 = true, ACE_TMD_3 = true,
   Scywell_Template = true,
   -- Vetted 2026-10-26 (extra_map_options.smod 73B20B89..., all 14 Lua files): world generation mixins plus a free-fall
   -- physics_service._move_entity; its astar.lua is a map-generation grid search, not the game's pathfinder. Zero
   -- references to leases, ipf/bfs searches, pathfinder paths, wilderness or materials.
   extra_map_options = true,
}

-- V-1263 (mods.aoc.v1263_fix, default on): V-211, V-064 and V-191 no longer ask for every loaded mod to be on
-- KNOWN_MODS. The players' installs carry 525 different mods (voluntary diagnostics, 2026-11-21), so the list switched
-- the three fixes off on 66 of 67 installs, while each of them already proves its own surface: V-211 pins the five
-- search bodies and reads the lease attribute at every call (a mod that sets it gets the stock listeners back);
-- V-064 rejects exactly the entities ACE's pinned get_value_from_entity gives the value 0 for any mod's entity;
-- V-191 pins the two path accessors and answers every read through the getter with the stock array. `false` puts the
-- list back for all three (the earlier behaviour). Since 2026-12-01 D1 too (its own pins: create_key_for_entity,
-- is_material and the catalog's is_material/get_material_object; off on 111 of 115 installs before); V-210 keeps the
-- list (Swamp Goblins writes job_info._sv.recipe_list directly), V-098 its own admission.
function V211.census_required()
   return radiant.util.get_config('v1263_fix', true) == false
end

function V211._census_ok(mods, extra)
   local allow = {}
   for k in pairs(KNOWN_MODS) do allow[k] = true end
   if type(extra) == 'string' then
      for name in extra:gmatch('[^,%s]+') do
         allow[name] = true
      end
   end
   local unknown = {}
   for _, name in ipairs(mods) do
      if not allow[name] then
         unknown[#unknown + 1] = name
      end
   end
   return #unknown == 0, table.concat(unknown, ',')
end

local function _attr_nil()
   return stonehearth.ai.RESERVATION_LEASE_NAME == nil
end

local function _owned(fn, stock_file, stock_line)
   local d = debug.getinfo(fn, 'S')
   if d.short_src:find(stock_file, 1, true) and d.linedefined == stock_line then
      return true
   end
   return d.short_src:find('aoc/patches/', 1, true) ~= nil
end

local function _install(log)
   if V211.census_required() then
      local mods = radiant.resources.get_mod_list()
      local extra = radiant.util.get_config('v211_extra_mods', '')
      local ok_census, unknown = V211._census_ok(mods, extra)
      assert(ok_census, 'okänd mod i stacken: ' .. tostring(unknown))
   end

   assert(_attr_nil(), 'RESERVATION_LEASE_NAME är nonnil -- stock behålls')
   assert(type(stonehearth.constants.ai.RESERVATION_LEASE_NAME) == 'string',
      'constants.ai.RESERVATION_LEASE_NAME saknas')

   local IpfSearch = radiant.mods.require('stonehearth.components.pathfinder.ipf_search')
   local BfsSearch = radiant.mods.require('stonehearth.components.pathfinder.bfs_search')
   assert(type(IpfSearch) == 'table' and type(BfsSearch) == 'table', 'sökklasser saknas')
   assert(rawget(IpfSearch, '_sperf_v211') == nil, 'already patched')
   assert(rawget(BfsSearch, '_sperf_v211') == nil, 'already patched')

   assert(_owned(IpfSearch._start_pathfinder, 'ipf_search', 109),
      '_start_pathfinder okänd ägare: ' .. tostring(debug.getinfo(IpfSearch._start_pathfinder, 'S').short_src))
   assert(_owned(IpfSearch._stop_pathfinder, 'ipf_search', 162),
      '_stop_pathfinder okänd ägare: ' .. tostring(debug.getinfo(IpfSearch._stop_pathfinder, 'S').short_src))

   local bfs_guards = {
      { BfsSearch._add_ai_lease_listener, 246, 261, '_add_ai_lease_listener' },
      { BfsSearch._remove_leased_solution, 265, 272, '_remove_leased_solution' },
      { BfsSearch._stop_pathfinder, 171, 182, '_stop_pathfinder' },
   }
   for _, g in ipairs(bfs_guards) do
      local d = debug.getinfo(g[1], 'S')
      assert(d.short_src:find('bfs_search', 1, true)
         and d.linedefined == g[2] and d.lastlinedefined == g[3],
         g[4] .. ' moved/wrapped: ' .. tostring(d.short_src)
         .. '@' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   end

   IpfSearch._sperf_v211 = true
   BfsSearch._sperf_v211 = true
   _armed = true

   local old_ipf_start = IpfSearch._start_pathfinder
   V211._dep_ipf_start = old_ipf_start
   IpfSearch._start_pathfinder = function(self)
      V211._dep_ipf_start(self)
      if self._lease_listener then
         if _armed and _attr_nil() then
            self._lease_listener:destroy()
            self._lease_listener = nil
            _c.ipf_removed = _c.ipf_removed + 1
            -- V-1267: one bounded receipt at the first real removal (the cell's own searches do not spend it)
            if not _receipt and not V211._cell_active then
               _receipt = true
               log:always('V211 DELIVERED #1 a path search\'s lease listener that can never fire was removed')
            end
         else
            _c.ipf_kept_nonnil = _c.ipf_kept_nonnil + 1
         end
      end
   end

   local old_bfs_add = BfsSearch._add_ai_lease_listener
   V211._dep_bfs_add = old_bfs_add
   BfsSearch._add_ai_lease_listener = function(self, solution)
      if _armed and _attr_nil() then
         _c.bfs_skipped = _c.bfs_skipped + 1
         return
      end
      _c.bfs_stock_nonnil = _c.bfs_stock_nonnil + 1
      return V211._dep_bfs_add(self, solution)
   end

   local interval = nil
   interval = radiant.set_realtime_interval('v211 sentinel', 60000, function()
      if not _armed then
         if interval then
            interval:destroy()
            interval = nil
         end
         return
      end
      if not _attr_nil() then
         _armed = false
         _c.stopp = _c.stopp + 1
         log:always('V211 STOP dynamic RESERVATION_LEASE_NAME assignment detected -- fix disarmed; handles already removed: ipf=%d bfs=%d',
            _c.ipf_removed, _c.bfs_skipped)
      end
   end)
end

function V211._set_armed(v)
   _armed = v and true or false
end
function V211._is_armed()
   return _armed
end

-- ==== Telemetry ==========================================================
local function _start_telemetry(log)
   local done = false
   local interval = nil
   interval = radiant.set_realtime_interval('v211 telemetry', 60000, function()
      if done then
         return
      end
      local sp = rawget(_G, 'aoc')
      local finished = sp and sp.benchmark_done == true
      log:always('V211COUNTERS %s ipf_removed=%d ipf_kept=%d bfs_skipped=%d bfs_stock=%d stopp=%d armed=%s',
         finished and 'FINAL' or 'SUMMARY',
         _c.ipf_removed, _c.ipf_kept_nonnil, _c.bfs_skipped, _c.bfs_stock_nonnil,
         _c.stopp, tostring(_armed))
      if finished then
         done = true
         if interval then
            interval:destroy()
            interval = nil
         end
      end
   end)
end

-- ==== Cell ================================================================
local function _run_cell(k)
   local IpfSearch = radiant.mods.require('stonehearth.components.pathfinder.ipf_search')
   local BfsSearch = radiant.mods.require('stonehearth.components.pathfinder.bfs_search')
   assert(rawget(IpfSearch, '_sperf_v211') == true, 'v211_fix ej installerad')
   local ai = stonehearth.ai

   k.attr_nil = (ai.RESERVATION_LEASE_NAME == nil) and 1 or 0

   local saved_start = V211._dep_ipf_start
   local ok2, err2 = pcall(function()
      local destroyed = 0
      V211._dep_ipf_start = function(self)
         self._lease_listener = { destroy = function() destroyed = destroyed + 1 end }
      end
      local f = setmetatable({}, { __index = IpfSearch })
      f:_start_pathfinder()
      k.ipf_removed_nil = (destroyed == 1 and f._lease_listener == nil) and 1 or 0

      rawset(ai, 'RESERVATION_LEASE_NAME', 'sperf_v211_sentinel')
      local ok3in = pcall(function()
         local f3 = setmetatable({}, { __index = IpfSearch })
         f3:_start_pathfinder()
         k.ipf_kept_nonnil = (f3._lease_listener ~= nil) and 1 or 0
      end)
      rawset(ai, 'RESERVATION_LEASE_NAME', nil)
      if not ok3in then error('leg3 föll') end

      local f4 = setmetatable({ _search = nil }, { __index = IpfSearch })
      local ok4 = pcall(function() f4:_stop_pathfinder() end)
      k.stop_nil_tolerant = ok4 and 1 or 0
   end)
   V211._dep_ipf_start = saved_start
   if not ok2 then error(err2) end

   local fb = setmetatable({
      _lease_listeners = {},
      _log = require('lib.quiet_log').wrap(radiant.log.create_logger('v211cell')),
   }, { __index = BfsSearch })
   local dst = { get_id = function() return -21101 end }
   fb:_add_ai_lease_listener({ dst = dst })
   k.bfs_noop = (next(fb._lease_listeners) == nil) and 1 or 0

   rawset(ai, 'RESERVATION_LEASE_NAME', 'sperf_v211_sentinel')
   local ok6, err6 = pcall(function()
      local fb6 = setmetatable({
         _lease_listeners = {},
         _leased_solutions = {},
         _log = require('lib.quiet_log').wrap(radiant.log.create_logger('v211cell')),
      }, { __index = BfsSearch })
      fb6:_add_ai_lease_listener({ dst = dst })
      local created = fb6._lease_listeners[-21101] ~= nil
      fb6:_remove_leased_solution(-21101)
      k.bfs_stock_nonnil = (created and fb6._lease_listeners[-21101] == nil) and 1 or 0
   end)
   rawset(ai, 'RESERVATION_LEASE_NAME', nil)
   if not ok6 then error(err6) end

   local okc1 = V211._census_ok({ 'stonehearth', 'aoc' }, '')
   local okc2 = V211._census_ok({ 'stonehearth', 'evil_mod' }, '')
   local okc3 = V211._census_ok({ 'stonehearth', 'evil_mod' }, 'evil_mod, annan')
   k.census = (okc1 and not okc2 and okc3) and 1 or 0

   local saved8 = V211._dep_ipf_start
   local ok8, err8 = pcall(function()
      rawset(ai, 'RESERVATION_LEASE_NAME', 'sperf_v211_sentinel')
      if V211._is_armed() and ai.RESERVATION_LEASE_NAME ~= nil then
         V211._set_armed(false)
      end
      V211._dep_ipf_start = function(self)
         self._lease_listener = { destroy = function() end }
      end
      local f8 = setmetatable({}, { __index = IpfSearch })
      f8:_start_pathfinder()
      k.stopp_disarms = (not V211._is_armed() and f8._lease_listener ~= nil) and 1 or 0
   end)
   V211._dep_ipf_start = saved8
   rawset(ai, 'RESERVATION_LEASE_NAME', nil)
   V211._set_armed(true)
   if not ok8 then error(err8) end
end

function V211.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v211'))
   local census = V211.census_required()
   log:always('PATCH v1263_fix %s', census
      and 'SKIPPED (kill switch mods.aoc.v1263_fix=false: V-211, V-064 and V-191 install only when every loaded mod is on AOC\'s reviewed list)'
      or 'INSTALLED (V-211, V-064 and V-191 no longer ask for every loaded mod to be on a reviewed list; each proves its own surface)')
   if radiant.util.get_config('v211_fix', true) ~= true then
      log:always('PATCH v211_fix SKIPPED (kill switch)')
      return
   end
   -- With the V-1263 switch off the modstack guard is fail-closed BY DESIGN (V-211 contract): an
   -- unknown mod must deactivate the patch cleanly, as a PLANNED skip,
   -- not as an error (field 2026-08-22: player content mods tripped the
   -- assert form and read as unplanned).
   if census then
      local okC, unknown = V211._census_ok(radiant.resources.get_mod_list(),
         radiant.util.get_config('v211_extra_mods', ''))
      if not okC then
         log:always('PATCH v211_fix SKIPPED (modstack-guard, fail-closed by design: %s)', tostring(unknown))
         return
      end
   end
   local ok, err = pcall(_install, log)
   log:always('PATCH v211_fix %s%s',
      ok and (census and 'INSTALLED (dead lease-recovery listeners removed; modstack censused)'
         or 'INSTALLED (dead lease-recovery listeners removed; the lease attribute is read at every call)') or 'SKIPPED',
      ok and '' or (' err=' .. tostring(err)))
   if not ok then
      return
   end
   -- read by cells through the telemetry counter stream (published only in telemetry sessions)
   pcall(function() require('lib.perf_counters').register('v211', _c) end)

   if radiant.util.get_config('v211_telemetry', false) == true then
      _start_telemetry(log)
   end

   if radiant.util.get_config('v211_cell', false) == true then
      local nonce = tostring(radiant.util.get_config('v211_nonce', 'none'))
      radiant.set_realtime_timer('v211 cell start', 25000, function()
         local k = { attr_nil = -1, ipf_removed_nil = -1, ipf_kept_nonnil = -1,
                     stop_nil_tolerant = -1, bfs_noop = -1, bfs_stock_nonnil = -1,
                     census = -1, stopp_disarms = -1, err = 0 }
         V211._cell_active = true
         local okc, errc = pcall(_run_cell, k)
         V211._cell_active = false
         if not okc then
            k.err = k.err + 1
            log:always('V211CELL korfel: %s', tostring(errc))
         end
         log:always('V211CELL RESULT nonce=%s schema=1 attr_nil=%d ipf_removed_nil=%d ipf_kept_nonnil=%d stop_nil_tolerant=%d bfs_noop=%d bfs_stock_nonnil=%d census=%d stopp_disarms=%d err=%d',
            nonce, k.attr_nil, k.ipf_removed_nil, k.ipf_kept_nonnil,
            k.stop_nil_tolerant, k.bfs_noop, k.bfs_stock_nonnil,
            k.census, k.stopp_disarms, k.err)
      end)
   end
end

return V211
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 6dd65f76
