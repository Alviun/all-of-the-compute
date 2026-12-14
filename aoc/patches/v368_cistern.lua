--[[
   V-368 (gate v368_fix, default ON since CR-119: real-cistern fix/control cells tools/cells/v368host.ps1, roof built
   during unchanged rain; kill switch mods.aoc.v368_fix=false; SP only, MP keeps stock via lib.mp_gate; cell gate
   v368_cell): a rainfall-based cistern's shelter
   state is only re-evaluated at weather start, startup/placement or
   toggle (water_sponge_component.lua:82-86,170-184,269-280) -- build
   or remove a roof over it during unchanged rain and the old
   output-rate sticks until the next weather.

   Contracted fix form: ONE central AOC-owned water-tight-delta trace;
   for every registered rainfall_based sponge whose bounded column
   intersects the delta, re-run the component's own _update_weather()
   exactly once per sponge/delta. _update_weather creates no terrain
   delta, so the form is non-recursive. Errors in one sponge's
   callback are isolated after classification; unknown shapes skip.
   Registry is weak-keyed with validity guards -- no destroy hook
   needed (M9-safe).
]]

local V368 = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v368'))
local _installed = false
local MPGate = require 'lib.mp_gate'
local _c = { registered = 0, deltas = 0, checks = 0, rays = 0,
             skipped_invalid = 0, isolated_errs = 0, err = 0, mp = 0, delivered = 0 }
V368.counters = _c

-- Weak set of live rainfall-based sponge components.
local _sponges = setmetatable({}, { __mode = 'k' })

-- Column-vs-delta test (exposed for the cell): does the delta's bounds
-- touch the vertical column above the sponge's shelter probe point?
function V368._column_hit(delta_bounds, loc, height_offset)
   local y0 = loc.y + (height_offset or 0)
   return delta_bounds.min.x <= loc.x and loc.x < delta_bounds.max.x
      and delta_bounds.min.z <= loc.z and loc.z < delta_bounds.max.z
      and delta_bounds.max.y > y0
end

-- One delta dispatch (exposed for the cell).
function V368._on_delta(delta_region)
   _c.deltas = _c.deltas + 1
   local okB, bounds = pcall(function() return delta_region:get_bounds() end)
   if not okB then
      _c.err = _c.err + 1
      return
   end
   for comp in pairs(_sponges) do
      _c.checks = _c.checks + 1
      local ok, err = pcall(function()
         local e = comp._entity
         if not (e and e.is_valid and e:is_valid()) or not comp._rainfall_based then
            _c.skipped_invalid = _c.skipped_invalid + 1
            return
         end
         local loc = radiant.entities.get_world_grid_location(e)
         if not loc then
            _c.skipped_invalid = _c.skipped_invalid + 1
            return
         end
         local off = comp._json and comp._json.height_offset or 0
         if V368._column_hit(bounds, loc, off) then
            _c.rays = _c.rays + 1
            local before = comp:get_output_rate()
            comp:_update_weather()
            if _c.delivered == 0 and comp:get_output_rate() ~= before then
               _c.delivered = 1
               log:always('V368 DELIVERED #1 a cistern\'s rain rate followed a roof built or removed above it during unchanged weather')
            end
         end
      end)
      if not ok then
         -- Isolated: one sponge's failure never stops the sweep.
         _c.isolated_errs = _c.isolated_errs + 1
         if _c.isolated_errs <= 3 then
            log:always('V368 isolerat callbackfel: %s', tostring(err))
         end
      end
   end
end

local function _install()
   assert(rawget(_G, 'stonehearth_ace'), 'ACE not present')
   local WSC = radiant.mods.require('stonehearth_ace.components.water_tools.water_sponge_component')
   assert(type(WSC) == 'table', 'WaterSpongeComponent saknas')
   assert(rawget(WSC, '_sperf_v368') == nil, 'already patched')
   local old = WSC._startup
   assert(type(old) == 'function', '_startup saknas')
   local d = debug.getinfo(old, 'S')
   assert(d.short_src:find('water_sponge_component', 1, true)
      and d.linedefined == 170 and d.lastlinedefined == 184,
      '_startup driftad: ' .. tostring(d.short_src) .. ':'
         .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   assert(type(WSC._update_weather) == 'function', '_update_weather saknas')
   local dw = debug.getinfo(WSC._update_weather, 'S')
   assert(dw.short_src:find('water_sponge_component', 1, true)
      and dw.linedefined == 250 and dw.lastlinedefined == 267,
      '_update_weather driftad: ' .. tostring(dw.linedefined))
   WSC._sperf_v368 = true

   -- Registry hook: _startup runs at world placement/startup, exactly
   -- when the sponge becomes shelter-relevant.
   WSC._startup = function(self, ...)
      pcall(function()
         if self._rainfall_based and not _sponges[self] then
            _sponges[self] = true
            _c.registered = _c.registered + 1
         end
      end)
      return old(self, ...)
   end

   -- The single central delta trace.
   local okT, errT = pcall(function()
      local terrain_component = radiant.terrain.get_terrain_component()
      V368._trace = terrain_component:trace_water_tight_region_delta('aoc v368 cistern shelter')
         :on_changed(function(delta_region)
            -- MP keeps stock: no shelter re-check outside the weather/startup/toggle moments
            if MPGate.latched() then _c.mp = _c.mp + 1; return end
            local ok = pcall(V368._on_delta, delta_region)
            if not ok then _c.err = _c.err + 1 end
         end)
   end)
   if not okT then
      error('central deltatrace kunde inte installeras: ' .. tostring(errT))
   end
end

local function _run_cell()
   local fails = {}
   local function check(cond, name)
      if not cond then fails[#fails + 1] = name end
   end
   local ok, err = pcall(function()
      local Point3 = _radiant.csg.Point3
      local Cube3 = _radiant.csg.Cube3
      local Region3 = _radiant.csg.Region3

      local function mk_sponge(x, z, offset, on_update)
         return {
            _rainfall_based = true,
            _json = { height_offset = offset },
            _entity = {
               is_valid = function() return true end,
               _loc = Point3(x, 10, z),
            },
            _update_weather = on_update,
         }
      end
      -- Location resolution goes through radiant.entities; stub via
      -- the saved original around the arms.
      local saved_gwl = radiant.entities.get_world_grid_location
      radiant.entities.get_world_grid_location = function(e)
         return e and e._loc or nil
      end

      local hits1, hits2 = 0, 0
      local s1 = mk_sponge(5, 5, 2, function() hits1 = hits1 + 1 end)
      local s2 = mk_sponge(50, 50, 0, function() hits2 = hits2 + 1 end)
      _sponges[s1] = true
      _sponges[s2] = true

      -- Arm 1: roof delta above s1 -> exactly s1 re-evaluates.
      local d1 = Region3(Cube3(Point3(0, 20, 0), Point3(10, 21, 10)))
      V368._on_delta(d1)
      check(hits1 == 1 and hits2 == 0, 'arm1: kolumntraff ger exakt en re-eval')

      -- Arm 2: delta BELOW the probe point -> no ray.
      local d2 = Region3(Cube3(Point3(0, 0, 0), Point3(10, 11, 10)))
      V368._on_delta(d2)
      check(hits1 == 1, 'arm2: delta under probepunkten ignoreras (y-gransen)')

      -- Arm 3: throwing sponge is isolated; the sibling still runs.
      local s3 = mk_sponge(50, 50, 0, function() error('trasig cistern') end)
      _sponges[s3] = true
      local e0 = _c.isolated_errs
      local d3 = Region3(Cube3(Point3(45, 20, 45), Point3(55, 21, 55)))
      V368._on_delta(d3)
      check(_c.isolated_errs == e0 + 1 and hits2 == 1,
         'arm3: kastande cistern isoleras, syskonet korde')
      _sponges[s3] = nil

      -- Arm 4: invalid entity skips cleanly.
      local s4 = mk_sponge(5, 5, 0, function() error('borde ej nas') end)
      s4._entity.is_valid = function() return false end
      _sponges[s4] = true
      local sk0 = _c.skipped_invalid
      V368._on_delta(d1)
      check(_c.skipped_invalid > sk0, 'arm4: ogiltig entity skippas')
      _sponges[s4] = nil

      _sponges[s1] = nil
      _sponges[s2] = nil
      radiant.entities.get_world_grid_location = saved_gwl
   end)
   if not ok then
      log:always('V368CELL FAIL err=%s', tostring(err))
      return
   end
   log:always('V368CELL %s arms=4 (kolumntraff + y-grans + felisolering + validitet)%s',
      #fails == 0 and 'PASS' or 'FAIL',
      #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
end

function V368.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   local want_fix = radiant.util.get_config('v368_fix', true) ~= false
   local want_cell = radiant.util.get_config('v368_cell', false) == true
   if not want_fix then
      log:always('PATCH v368_fix SKIPPED (kill switch mods.aoc.v368_fix=false)')
   end
   if not want_fix and not want_cell then
      return
   end
   if want_fix then
      local ok, err = pcall(_install)
      log:always('PATCH v368_fix %s%s',
         ok and 'INSTALLED (central watertight-delta -> cistern shelter re-eval)' or 'SKIPPED',
         ok and '' or (' err=' .. tostring(err)))
      if ok then
         -- the minute summary is a diagnostic: telemetry and benchmark sessions only
         if require('lib.telemetry_gate').enabled() then
            radiant.set_realtime_interval('sperf v368 census', 60000, function()
               log:always('V368CENSUS SUMMARY registered=%d deltas=%d checks=%d rays=%d skipped=%d isolated=%d err=%d',
                  _c.registered, _c.deltas, _c.checks, _c.rays,
                  _c.skipped_invalid, _c.isolated_errs, _c.err)
            end)
         end
         pcall(function()
            require('lib.perf_counters').register('v368', _c)
         end)
      end
   end
   if want_cell then
      radiant.set_realtime_timer('sperf v368 cell', 42000, function()
         local ok, err = pcall(_run_cell)
         if not ok then
            log:always('V368CELL FAIL err=%s', tostring(err))
         end
      end)
   end
end

return V368
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 23968882
