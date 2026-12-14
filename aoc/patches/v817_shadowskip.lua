--[[
   V-817 (core, CR-45; client-local; kill switch mods.aoc.v817_fix=false): Build2's StructureRenderer rebuilds its
   shadow node on every on_changed (structure_renderer.lua:99-102), also on the RPG/x-ray vision switch (listener
   :35-42), although _update_shadow_node (:76-93) reads only the region_collision_shape region, the entity's world
   grid location and fixed material/transform values, never the vision mode. On Ottoman after V-806 that rebuild was
   53-97 ms of the 244-403 ms vision-switch frames.

   Fix: the wrapped _update_shadow_node keeps the existing node only when it is provably the node the original built
   from the same inputs: _shadow_node is exactly the node recorded after the last successful original call,
   RenderRootNode is the same object, the world grid location is the same, and the live RCS region equals an owned
   snapshot taken right after that call (native Region3:equals; stock structure RCS carries no colour tags,
   structure.lua:33-40, and the shadow pass draws geometry only). A missing record, any difference, any error in the
   check, or call arguments run the original once and re-record; the record is dropped before the original runs, so
   a failed rebuild never certifies. The colour node, the RPG clipping and building_vision:renderer_changed are not
   touched, and a pending async RCS change is read live, so it is never missed.
]]

local V817 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v817'))
local _installed = false
local _c = { builds = 0, skips = 0, miss_none = 0, miss_node = 0, miss_root = 0, miss_origin = 0, miss_rcs = 0,
   check_err = 0, record_err = 0, args = 0, check_us = 0, checks_timed = 0, delivered = 0 }
V817.counters = _c
-- renderer -> { node, root, x, y, z, rcs }; weak keys so a released renderer frees its snapshot
local _rec = setmetatable({}, { __mode = 'k' })
V817._rec = _rec
V817._clock = nil   -- lib.host_clock while the census gate is on (check timing), else nil

local function _inputs(self)
   local origin = radiant.entities.get_world_grid_location(self._entity) or _radiant.csg.Point3.zero
   local shape = self._entity:get('region_collision_shape'):get_region():get()
   return origin, shape
end

-- true when the current shadow node was built by the original from exactly the current inputs
local function _same(self)
   local r = _rec[self]
   if not r then _c.miss_none = _c.miss_none + 1; return false end
   local node = self._shadow_node
   if node == nil or not rawequal(node, r.node) then _c.miss_node = _c.miss_node + 1; return false end
   if not rawequal(RenderRootNode, r.root) then _c.miss_root = _c.miss_root + 1; return false end
   local origin, shape = _inputs(self)
   if origin.x ~= r.x or origin.y ~= r.y or origin.z ~= r.z then _c.miss_origin = _c.miss_origin + 1; return false end
   if not shape:equals(r.rcs) then _c.miss_rcs = _c.miss_rcs + 1; return false end
   return true
end

local function _record(self)
   local origin, shape = _inputs(self)
   _rec[self] = { node = self._shadow_node, root = RenderRootNode, x = origin.x, y = origin.y, z = origin.z,
      rcs = shape:duplicate() }
end

function V817._make_wrapper(old)
   return function(self, ...)
      if select('#', ...) > 0 then
         -- stock takes no arguments; an unknown call shape goes to the original untouched
         _c.args = _c.args + 1
         _rec[self] = nil
         local r = old(self, ...)
         return r
      end
      local hc = V817._clock
      local t0 = hc and hc.now_us()
      local ok, same = pcall(_same, self)
      if hc then
         local us = hc.elapsed_us(t0)
         if us then _c.check_us = _c.check_us + us; _c.checks_timed = _c.checks_timed + 1 end
      end
      if ok and same then
         _c.skips = _c.skips + 1
         if _c.delivered == 0 then
            _c.delivered = 1
            log:always('V817 DELIVERED #1 shadow node kept: same node, root, position and collision region as its last build')
         end
         return
      end
      if not ok then _c.check_err = _c.check_err + 1 end
      _rec[self] = nil
      local r = old(self)   -- errors propagate exactly as stock
      _c.builds = _c.builds + 1
      if not pcall(_record, self) then
         _rec[self] = nil
         _c.record_err = _c.record_err + 1
      end
      return r
   end
end

local function _install()
   local SR = radiant.mods.require('stonehearth.renderers.structure.structure_renderer')
   assert(type(SR) == 'table', 'StructureRenderer missing')
   assert(rawget(SR, '_sperf_v817') == nil, 'already wrapped')
   local old = SR._update_shadow_node
   assert(type(old) == 'function', '_update_shadow_node missing')
   local d = debug.getinfo(old, 'S')
   assert(d.short_src:find('structure_renderer', 1, true) and d.linedefined == 76 and d.lastlinedefined == 93,
      '_update_shadow_node moved: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   local oc = debug.getinfo(SR.on_changed, 'S')
   assert(oc.short_src:find('structure_renderer', 1, true) and oc.linedefined == 99 and oc.lastlinedefined == 102,
      'on_changed moved: ' .. tostring(oc.linedefined) .. '-' .. tostring(oc.lastlinedefined))
   SR._sperf_v817 = true
   SR._update_shadow_node = V817._make_wrapper(old)
end

local function _census()
   local HC = require 'lib.host_clock'
   HC.certify()
   if HC.available() then V817._clock = HC end
   radiant.set_realtime_interval('aoc v817 census', 60000, function()
      log:always('V817CENSUS SUMMARY builds=%d skips=%d miss_none=%d miss_node=%d miss_root=%d miss_origin=%d miss_rcs=%d check_err=%d record_err=%d args=%d check_us=%d checks_timed=%d',
         _c.builds, _c.skips, _c.miss_none, _c.miss_node, _c.miss_root, _c.miss_origin, _c.miss_rcs, _c.check_err,
         _c.record_err, _c.args, math.floor(_c.check_us + 0.5), _c.checks_timed)
   end)
end

function V817.install(ctx)
   if _installed or ctx ~= 'client' then
      return
   end
   _installed = true
   if radiant.util.get_config('v817_fix', true) ~= true then
      log:always('PATCH v817_fix SKIPPED (kill switch v817_fix=false)')
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v817_fix %s%s', ok and 'INSTALLED (a structure keeps its shadow node when node, root, position and collision region are unchanged)' or 'SKIPPED',
      ok and '' or (' err=' .. tostring(err)))
   if ok then
      pcall(function() require('lib.perf_counters').register('v817', _c) end)
      if radiant.util.get_config('v817_census', false) == true then _census() end
   end
end

return V817
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 8e7874ad
