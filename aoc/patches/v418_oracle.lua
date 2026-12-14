--[[
   V-418 self-connect oracle v2 (gate v418_oracle, default OFF;
   G-571's read-only decisive probe in G-581's corrected form).

   G-581 falsified v1: entity-arg self-connect showed both polarities
   with ZERO native null errors, so it is no gate; the decisive calls
   are the POINT forms with an explicit nav-grid id:

     point_conn   are_connected(source, source, 0)
     point_strict are_strictly_connected(source, source, 0)
     ctrl_entity  are_connected(entity, source)   -- control only

   v2 contract deltas, all from G-581:
     - every resample probes the FROZEN creation source (v1's GRID
       resample substituted the new location and lost the question);
     - wake handles are OWNED per generation and torn down at entity
       end and at FINAL (v1 leaked the topology callbacks);
     - every failed op increments err and stamps the row (v1 folded
       failures into silent NA);
     - rows are SHA/schema-bound and CREATE logging is capped (v1
       wrote 2721 rows); polarity is aggregated in counters so the
       FINAL row carries the full population either way.

   Still read-only: no extra pathfinder is ever created and the
   original _get_item_path_finder runs verbatim.
]]

local V418 = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v418'))
local _installed = false

local _c = { creations = 0, sampled = 0, resamples = 0, err = 0,
             pc_true = 0, pc_false = 0, ps_true = 0, ps_false = 0,
             ctrl_true = 0, ctrl_false = 0, op_na = 0 }
V418.counters = _c

local SAMPLE_CAP = 5     -- generations that get owned resample wakeups
local ROW_CAP = 40       -- verbatim CREATE/TOPO/GRID rows in the log
local _rows = 0
local _gens = {}         -- gen -> { handles = {..}, torn = bool }

local function _sha()
   local s = radiant.util.get_config('v418_sha', 'nosha')
   return tostring(s)
end

-- One probe op: returns 'true'/'false'/'NA'; failures count into err.
local function _op(fn)
   local ok, r = pcall(fn)
   if not ok then
      _c.err = _c.err + 1
      _c.op_na = _c.op_na + 1
      return 'NA'
   end
   return tostring(r)
end

local function _tally(counter_prefix, v)
   if v == 'true' then
      _c[counter_prefix .. '_true'] = _c[counter_prefix .. '_true'] + 1
   elseif v == 'false' then
      _c[counter_prefix .. '_false'] = _c[counter_prefix .. '_false'] + 1
   end
end

-- All probes use the FROZEN creation source (G-581).
local function _probe(entity, src0)
   local topo = _radiant.sim.topology
   local pc = _op(function() return topo.are_connected(src0, src0, 0) end)
   local ps = _op(function() return topo.are_strictly_connected(src0, src0, 0) end)
   local ce = _op(function() return topo.are_connected(entity, src0) end)
   _tally('pc', pc); _tally('ps', ps); _tally('ctrl', ce)
   return string.format('point_conn=%s point_strict=%s ctrl_entity=%s', pc, ps, ce)
end

local function _row(fmt, ...)
   if _rows >= ROW_CAP then return end
   _rows = _rows + 1
   log:always(fmt, ...)
end

local function _teardown_gen(g)
   local rec = _gens[g]
   if not rec or rec.torn then return end
   rec.torn = true
   for _, h in ipairs(rec.handles) do
      pcall(function() h:destroy() end)
   end
   rec.handles = {}
end

local function _install()
   local PFC = radiant.mods.require('stonehearth.components.pathfinder.pathfinder_component')
   assert(type(PFC) == 'table', 'PathFinderComponent saknas')
   assert(rawget(PFC, '_sperf_v418') == nil, 'already probed')
   local d = debug.getinfo(PFC._get_item_path_finder, 'S')
   assert(tostring(d.short_src):find('pathfinder_component', 1, true)
      and d.linedefined == 226 and d.lastlinedefined == 244,
      '_get_item_path_finder drifted: ' .. tostring(d.linedefined))
   assert(type(PFC._get_item_path_finder_key) == 'function', 'nyckelfunktion saknas')
   PFC._sperf_v418 = true

   local gen = 0
   local old = PFC._get_item_path_finder
   PFC._get_item_path_finder = function(self, location)
      local creating = false
      local ok = pcall(function()
         local pfkey = self:_get_item_path_finder_key(location)
         creating = self._item_path_finders[pfkey] == nil
      end)
      if not ok then _c.err = _c.err + 1 end
      if creating then
         gen = gen + 1
         _c.creations = _c.creations + 1
         local mygen = gen
         local ent = self._entity
         local src0 = location   -- FROZEN source for every resample
         local okc = pcall(function()
            _row('V418ORACLE CREATE sha=%s schema=2 gen=%d entity=%s source=%s %s',
               _sha(), mygen, tostring(ent), tostring(src0), _probe(ent, src0))
         end)
         if not okc then _c.err = _c.err + 1 end
         if _c.sampled < SAMPLE_CAP then
            _c.sampled = _c.sampled + 1
            local rec = { handles = {}, torn = false }
            _gens[mygen] = rec
            -- Owned wake 1: stock's own wait-until-processed API.
            local ok1 = pcall(function()
               local h = _radiant.sim.topology.on_topology_processed(0, function()
                  local okr = pcall(function()
                     _c.resamples = _c.resamples + 1
                     _row('V418ORACLE TOPO sha=%s schema=2 gen=%d %s',
                        _sha(), mygen, _probe(ent, src0))
                  end)
                  if not okr then _c.err = _c.err + 1 end
               end)
               if h ~= nil then rec.handles[#rec.handles + 1] = h end
            end)
            if not ok1 then _c.err = _c.err + 1 end
            -- Owned wake 2: the entity's grid trace; the probe still
            -- targets the frozen source, the new location is context.
            local ok2 = pcall(function()
               local trace = radiant.entities.trace_grid_location(ent,
                  'aoc v418 oracle')
                  :on_changed(function()
                     local okr = pcall(function()
                        _c.resamples = _c.resamples + 1
                        local loc2 = radiant.entities.get_world_grid_location(ent)
                        _row('V418ORACLE GRID sha=%s schema=2 gen=%d newloc=%s %s',
                           _sha(), mygen, tostring(loc2), _probe(ent, src0))
                     end)
                     if not okr then _c.err = _c.err + 1 end
                  end)
               rec.handles[#rec.handles + 1] = trace
            end)
            if not ok2 then _c.err = _c.err + 1 end
            -- Entity end tears this generation's handles down.
            local ok3 = pcall(function()
               radiant.events.listen_once(ent, 'radiant:entity:pre_destroy', function()
                  _teardown_gen(mygen)
               end)
            end)
            if not ok3 then _c.err = _c.err + 1 end
         end
      end
      return old(self, location)
   end

   log:always('PATCH v418_oracle INSTALLED (v2: point form with navgrid id 0, frozen source, owned wake handles, row cap)')
   radiant.events.listen_once(radiant, 'aoc:benchmark:complete', function()
      for g in pairs(_gens) do
         _teardown_gen(g)
      end
      log:always('V418ORACLE FINAL sha=%s schema=2 creations=%d sampled=%d resamples=%d rows=%d pc_true=%d pc_false=%d ps_true=%d ps_false=%d ctrl_true=%d ctrl_false=%d op_na=%d err=%d',
         _sha(), _c.creations, _c.sampled, _c.resamples, _rows,
         _c.pc_true, _c.pc_false, _c.ps_true, _c.ps_false,
         _c.ctrl_true, _c.ctrl_false, _c.op_na, _c.err)
   end)
end

function V418.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v418_oracle', false) ~= true then
      return
   end
   local ok, err = pcall(_install)
   if not ok then
      log:always('PATCH v418_oracle SKIPPED err=' .. tostring(err))
   end
end

return V418
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file ea6c1399
