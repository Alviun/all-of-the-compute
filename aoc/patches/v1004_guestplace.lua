--[[
   V-1004 Town-upgrade guests are placed only where they can walk to the celebration (gate v1004_fix, default on; kill
   switch mods.aoc.v1004_fix=false; ACE path only).

   TownUpgradeEncounter:stage_2_congregate (town_upgrade_encounter.lua:203-245; ACE leaves it stock) spawns each guest
   at radiant.terrain.find_placement_point(celebration_location, 15, 50) and places it whether or not the search found
   anything. ACE's search (ace_terrain.lua:27-129) only tries points at the facility's own height and, without an entity
   or reachability argument, asks only for a standable point: around a banner or shrine on a raised terrace the crowns of
   nearby trees at that height pass, and the guests appear on the treetops (Northern Alliance shrine upgrade, Alviun's
   screenshot 2026-11-07; research/npc_treetop_spawn_20261107.json).

   Fix: while the stock stage_2_congregate spawns its guests, its own search (exactly (origin, 15, 50)) becomes ACE's
   search loop with two more conditions: ACE's 1x3x1 standable proxy fits, and the point is strictly connected
   (topology.are_strictly_connected) to a standable point beside the facility, which ACE's plain search finds within 3
   blocks. (The first build asked topology.are_connected(facility, point) through ACE's own argument; it accepted the
   disconnected crown in c194.) Nothing found in the band, the loop runs 1-15 blocks out; still nothing, the guest
   takes a connected but occupied spot either pass noted, else the facility's own location (place_entity moves it to
   the standable point there, as stock does with its own fallback). Every other call and the stage body itself are
   stock; reachable terraces, stairs and platforms stay legal. MPGate first; MP runs the stock stage.
]]

local MPGate = require 'lib.mp_gate'
local Point3 = _radiant.csg.Point3
local rng = _radiant.math.get_default_rng()

local V1004 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1004'))
local _installed = false
local _c = { stages = 0, searches = 0, band = 0, closer = 0, occupied = 0, facility = 0, no_start = 0, delegated_mp = 0,
             faults = 0, delivered = 0 }
V1004.counters = _c
V1004._cell_active = false
V1004.MIN, V1004.MAX = 15, 50   -- the stock guest search (town_upgrade_encounter.lua:215)
V1004.NEAR = 15                  -- the second search, 1..NEAR blocks out

local STAGE_SRC = 'services/server/game_master/controllers/encounters/town_upgrade_encounter'
local FIND_SRC = 'monkey_patches/ace_terrain'

local function _pin(fn, name, src, lo, hi)
   assert(type(fn) == 'function', name .. ' missing')
   local d = debug.getinfo(fn, 'S')
   assert(tostring(d.source):gsub('\\', '/'):find(src, 1, true) and d.linedefined == lo and d.lastlinedefined == hi,
      name .. ' is not the expected body: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   return fn
end

local function _pin_find(fn)
   return _pin(fn, 'find_placement_point', FIND_SRC, 27, 129)
end

-- ACE's search loop (ace_terrain.lua:28-115: a random start in the square, x then z, only points of the donut) at the
-- origin's height with its standable test for a hearthling-sized body (the 1x3x1 proxy), but a point counts only when
-- it is strictly connected to `start` (topology.are_strictly_connected, the test ACE's choose_location_outside_town.lua
-- :174 uses for visitors): ACE's own reachability argument, topology.are_connected(facility, point), accepted a
-- disconnected crown in c194. Returns the first free point and true, else the first occupied one it passed (or nil).
function V1004.scan(origin, min_r, max_r, start, proxy)
   local x, z = rng:get_int(-max_r, max_r), rng:get_int(-max_r, max_r)
   local fallback
   for _ = 1, (2 * max_r + 1) * (2 * max_r + 1) do
      if z <= -min_r or z >= min_r or x <= -min_r or x >= min_r then
         local pt = origin + Point3(x, 0, z)
         if _physics:is_standable(pt, 0) and _physics:is_standable(proxy, pt)
               and _radiant.sim.topology.are_strictly_connected(start, pt, 0) then
            if not _physics:is_occupied(pt, 0) then
               return pt, true
            end
            fallback = fallback or pt
         end
      end
      x = x + 1
      if x > max_r then
         x, z = -max_r, z + 1
      end
      if z > max_r then
         z = -max_r
      end
   end
   return fallback, false
end

-- The guest's spot. `find` is ACE's search; it gives the start: a standable point beside the facility (free, else the
-- occupied one it noted; ACE hands back the very origin object when it has neither, ace_terrain.lua:117-120).
function V1004.search(find, origin)
   _c.searches = _c.searches + 1
   local o = Point3(math.floor(origin.x + 0.5), math.floor(origin.y + 0.5), math.floor(origin.z + 0.5))
   local start = find(o, 1, 3)
   if start == nil or rawequal(start, o) then
      _c.no_start = _c.no_start + 1
   else
      local proxy = radiant.terrain.get_standable_proxy()
      local pt, found = V1004.scan(o, V1004.MIN, V1004.MAX, start, proxy)
      if found then
         _c.band = _c.band + 1
         return pt, true
      end
      local spare = pt
      pt, found = V1004.scan(o, 1, V1004.NEAR, start, proxy)
      if found then
         _c.closer = _c.closer + 1
         return pt, true
      end
      spare = spare or pt
      if spare then
         _c.occupied = _c.occupied + 1
         return spare, false
      end
   end
   _c.facility = _c.facility + 1
   return origin, false
end
function V1004._wrap(TUE, terrain)
   assert(type(TUE) == 'table' and type(terrain) == 'table', 'classes missing')
   assert(rawget(TUE, '_aoc_v1004') == nil, 'already patched')
   local old = _pin(TUE.stage_2_congregate, 'stage_2_congregate', STAGE_SRC, 203, 245)
   _pin_find(terrain.find_placement_point)
   TUE._aoc_v1004 = true
   TUE._aoc_v1004_old = old
   TUE.stage_2_congregate = function(self, ...)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return old(self, ...)
      end
      -- the stock body spawns guests only once per encounter (:208): a resumed stage after load runs as shipped
      local sv = self._sv
      local anchor = sv and sv.old_facility
      if not (sv and sv._info and sv._info.npcs and not next(sv.npcs or {}) and anchor and anchor:is_valid()) then
         return old(self, ...)
      end
      local find = terrain.find_placement_point
      if not pcall(_pin_find, find) then
         _c.faults = _c.faults + 1
         log:always('V1004 the terrain search was replaced since install; guests placed by the stock search')
         return old(self, ...)
      end
      _c.stages = _c.stages + 1
      local s0 = _c.band + _c.closer + _c.occupied + _c.facility
      local scoped
      scoped = function(origin, min_r, max_r, ...)
         if select('#', ...) == 0 and min_r == V1004.MIN and max_r == V1004.MAX then
            local ok, pt, found = pcall(V1004.search, find, origin)
            if ok then return pt, found end
            _c.faults = _c.faults + 1
            log:always('V1004 fault in the guest search (stock search used): %s', tostring(pt))
         end
         return find(origin, min_r, max_r, ...)
      end
      terrain.find_placement_point = scoped
      local ok, err = pcall(old, self, ...)
      if terrain.find_placement_point == scoped then terrain.find_placement_point = find end
      if not ok then error(err, 0) end
      local n = _c.band + _c.closer + _c.occupied + _c.facility - s0
      if n > 0 and not V1004._cell_active and _c.delivered == 0 then
         _c.delivered = 1
         log:always('V1004 DELIVERED #1 %d town-upgrade guests placed where they can walk to the celebration (band %d, closer %d, occupied %d, facility %d)',
            n, _c.band, _c.closer, _c.occupied, _c.facility)
      end
   end
end

function V1004.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1004_fix', true) == false then
      log:always('PATCH v1004_fix SKIPPED (kill switch mods.aoc.v1004_fix=false)')
      return
   end
   local ok, err = pcall(function()
      V1004._wrap(radiant.mods.require('stonehearth.services.server.game_master.controllers.encounters.town_upgrade_encounter'),
         radiant.terrain)
   end)
   if ok then pcall(function() require('lib.perf_counters').register('v1004', _c) end) end
   log:always('PATCH v1004_fix %s', ok and 'INSTALLED (town-upgrade guests are placed where they can walk to the celebration; MP runs the stock stage)'
      or ('SKIPPED err=' .. tostring(err)))
end

return V1004
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 54c0987e
