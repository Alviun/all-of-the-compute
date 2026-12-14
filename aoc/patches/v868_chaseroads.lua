--[[
   V-868 (gate v868_fix, default on; kill switch mods.aoc.v868_fix=false; SP only via lib.mp_gate; Alviun 2026-10-29:
   "fågelvägen inte alltid är snabbast, t.ex fienden gick förbi allt till min flagga och gick på vägar, medans mina gick
   fågelvägen emot dem, dem blev snabbare").
   Stock ChaseEntity takes a straight direct path whenever one exists (start_thinking :70, the recalculations :157-187
   through _get_direct_path_to_entity :189-200 and _get_direct_path_to_location :202-213) and uses A* only when no
   straight line is walkable. The native A* follows roads and movement modifiers (roads_autotests.follow_road); the
   straight line does not, so over a long distance the chaser crosses open ground while its target walks the road.
   Fix: when the chaser chases a hostile target (stonehearth.player:are_entities_hostile) from a start (or its position)
   more than LONG blocks from the target or the point, the two direct-path methods return no path. start_thinking then
   takes stock's own A* branch (:78), and a far recalculation finds nothing, so the chaser keeps its A* path; at its end
   the stock arrival re-plans (:350-366). A recalculation is stock again once the target is more than STALE blocks from
   the end of the path being walked (a fleeing target that turned): the chaser then re-aims straight as before. Within
   LONG blocks, and every chase of a non-hostile target (pets and herded animals following, citizens following),
   everything is stock: the first village boot showed chase_entity under all of them.
   V-925 (kill switch mods.aoc.v925_fix=false; Alviun 2026-10-31: soldiers attacking "gick en omega omväg"): A* weighs
   movement_modifier_shape's nav_preference_modifier as well as its speed, and ACE gives doors (speed 0, preference
   -0.8), the large portcullis (-0.5/-1), crops (-0.4..-0.6/-0.6) and counters strong negative preferences, so a long
   chase went far round a gate or a field the straight line crossed at full speed. Beyond LONG blocks the straight path
   is now computed as stock does and kept unless a point along it is slower ground (speed scale below 1,
   radiant.terrain.get_movement_speed_modifier, the scale follow_path.lua:211-217 walks with); only then does the chase
   take A*, which goes round mud, brambles and fields as V-868 measured.
]]

local MPGate = require 'lib.mp_gate'
local Point3 = _radiant.csg.Point3

local V868 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v868'))
local _installed = false
local _c = { far_entity = 0, far_location = 0, far_straight = 0, stale = 0, near = 0, mp = 0, faults = 0, delivered = 0 }
V868.counters = _c
V868.LONG = 16   -- blocks (horizontal) beyond which a chase walks the A* path instead of the straight line
V868.STALE = 8   -- blocks between the target and the end of the walked path beyond which a recalculation is stock
V868.SAMPLES = 128   -- V-925: at most this many speed reads per straight path (longer paths are sampled evenly)
V868._v925_on = true

local PINS = {
   _get_direct_path_to_entity = { 189, 200 },
   _get_direct_path_to_location = { 202, 213 },
}

V868._deps = {
   location = function(e) return radiant.entities.get_world_grid_location(e) end,
   hostile = function(a, b) return stonehearth.player:are_entities_hostile(a, b) end,
   speed = function(p) return radiant.terrain.get_movement_speed_modifier(p) end,
}

-- V-925: true when a point along the straight path is slower ground (speed scale below 1), or the path shape is unknown
local function _crosses_slow_ground(path)
   local ok, pts = pcall(function() return path:get_points() end)
   if not ok or type(pts) ~= 'table' or #pts == 0 then return true end
   local total = 0
   for i = 2, #pts do
      local a, b = pts[i - 1], pts[i]
      total = total + math.sqrt((b.x - a.x) ^ 2 + (b.z - a.z) ^ 2)
   end
   local step = math.max(1, total / V868.SAMPLES)
   local speed = V868._deps.speed
   if speed(pts[1]) < 1 then return true end
   for i = 2, #pts do
      local a, b = pts[i - 1], pts[i]
      local n = math.max(1, math.ceil(math.sqrt((b.x - a.x) ^ 2 + (b.z - a.z) ^ 2) / step))
      for k = 1, n do
         local f = k / n
         if speed(Point3(a.x + (b.x - a.x) * f, a.y + (b.y - a.y) * f, a.z + (b.z - a.z) * f)) < 1 then return true end
      end
   end
   return false
end
V868._crosses_slow_ground = _crosses_slow_ground

-- V-925: the stock straight path when it exists and crosses no slower ground, else nil (the chase takes A*)
local function _straight_if_clear(orig, self, entity, to, start_location_override, ...)
   if not V868._v925_on then return nil end
   local p = orig(self, entity, to, start_location_override, ...)
   if p == nil then return nil end
   local ok, slow = pcall(_crosses_slow_ground, p)
   if ok and not slow then
      _c.far_straight = _c.far_straight + 1
      return p
   end
   return nil
end

local function _hostile(entity, target)
   return entity and target and target:is_valid() and V868._deps.hostile(entity, target) == true
end

local function _far(a, b)
   if not (a and b) then return false end
   local dx, dz = a.x - b.x, a.z - b.z
   return dx * dx + dz * dz > V868.LONG * V868.LONG
end
V868._far = _far

-- a recalculation while walking a path that no longer ends near the target
local function _stale(self, target_location)
   local path = rawget(self, '_path')
   if not (path and target_location) then return false end
   local f = path:get_finish_point()
   if not f then return false end
   local dx, dz = f.x - target_location.x, f.z - target_location.z
   return dx * dx + dz * dz > V868.STALE * V868.STALE
end

local function _receipt()
   if _c.delivered == 0 then
      _c.delivered = 1
      pcall(function() log:always('V868 DELIVERED #1 a long chase took the A* path (roads count) instead of the straight line') end)
   end
end

function V868._wrap_entity(orig)
   return function(self, entity, target, start_location_override, ...)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return orig(self, entity, target, start_location_override, ...)
      end
      local ok, why = pcall(function()
         if not _hostile(entity, target) then return nil end
         local tl = V868._deps.location(target)
         if not _far(start_location_override or V868._deps.location(entity), tl) then return nil end
         if start_location_override == nil and _stale(self, tl) then return 'stale' end
         return 'far'
      end)
      if not ok then _c.faults = _c.faults + 1 end
      if ok and why == 'far' then
         local p = _straight_if_clear(orig, self, entity, target, start_location_override, ...)
         if p ~= nil then return p end
         _c.far_entity = _c.far_entity + 1
         _receipt()
         return nil
      end
      if ok and why == 'stale' then _c.stale = _c.stale + 1 else _c.near = _c.near + 1 end
      return orig(self, entity, target, start_location_override, ...)
   end
end

function V868._wrap_location(orig)
   return function(self, entity, location, start_location_override, ...)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return orig(self, entity, location, start_location_override, ...)
      end
      local ok, why = pcall(function()
         -- the recalculation toward a remembered target position: the chase's own target decides hostility
         local target = rawget(self, '_target')
         if not _hostile(entity, target) then return nil end
         if not _far(start_location_override or V868._deps.location(entity), location) then return nil end
         if start_location_override == nil and _stale(self, V868._deps.location(target)) then return 'stale' end
         return 'far'
      end)
      if not ok then _c.faults = _c.faults + 1 end
      if ok and why == 'far' then
         local p = _straight_if_clear(orig, self, entity, location, start_location_override, ...)
         if p ~= nil then return p end
         _c.far_location = _c.far_location + 1
         return nil
      end
      if ok and why == 'stale' then _c.stale = _c.stale + 1 end
      return orig(self, entity, location, start_location_override, ...)
   end
end

local function _install()
   local C = radiant.mods.require('stonehearth.ai.actions.chase_entity_action')
   assert(type(C) == 'table', 'ChaseEntity missing')
   assert(rawget(C, '_aoc_v868') == nil, 'already patched')
   local got = {}
   for name, span in pairs(PINS) do
      local f = rawget(C, name)
      assert(type(f) == 'function', name .. ' missing')
      local d = debug.getinfo(f, 'S')
      assert(tostring(d.source):gsub('\\', '/'):find('ai/actions/chase_entity_action', 1, true) and d.linedefined == span[1] and d.lastlinedefined == span[2],
         name .. ' is not the stock body: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined))
      got[name] = f
   end
   assert(type(rawget(C, '_get_astar_path')) == 'function', '_get_astar_path missing')
   rawset(C, '_aoc_v868', true)
   rawset(C, '_get_direct_path_to_entity', V868._wrap_entity(got._get_direct_path_to_entity))
   rawset(C, '_get_direct_path_to_location', V868._wrap_location(got._get_direct_path_to_location))
end

function V868.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v868_fix', true) == false then
      log:always('PATCH v868_fix SKIPPED (kill switch mods.aoc.v868_fix=false)')
      return
   end
   local ok, err = pcall(_install)
   if not ok then
      log:always('PATCH v868_fix SKIPPED (fault: %s)', tostring(err))
      return
   end
   pcall(function() require('lib.perf_counters').register('v868', _c) end)
   log:always('PATCH v868_fix INSTALLED (chases of hostile targets farther than %d blocks walk the A* path, roads count; MP keeps stock)', V868.LONG)
   V868._v925_on = radiant.util.get_config('v925_fix', true) ~= false
   if V868._v925_on then
      log:always('PATCH v925_fix INSTALLED (a long chase keeps the straight line unless it crosses slower ground)')
   else
      log:always('PATCH v925_fix SKIPPED (kill switch mods.aoc.v925_fix=false)')
   end
end

return V868
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 2b3beb1a
