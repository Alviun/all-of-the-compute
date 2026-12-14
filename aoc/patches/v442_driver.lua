--[[
   V-442 real-lifecycle driver v2 (gate v442_driver, default OFF;
   DISPOSABLE WORLDS ONLY). G-605's phased form: R31's synchronous
   create+destroy never observed the ACTIVE state, checked the wrong
   Town key (handle id) and never audited the backmap while live.

   Phases, separated by realtime steps so tasks/workers settle:
     P0  create N real ladders (stonehearth.build:request_ladder_to)
         and one real mining zone (stonehearth.mining:dig_region);
         collect the CORRECT Town keys -- the ladder's key is
         handle:get_builder():get_ladder():get_id(), the zone's is
         the zone entity id.
     P1  (+6 s) ACTIVE audit: every driver key must be present in
         _build_task_request_backmap; ladder entries must carry the
         sentinel bit in the forward map under their mode; the fix's
         sentinel_skips must have grown.
     P2  teardown (handle destroy / entity destroy).
     P3  (+6 s) ZERO audit: no driver key remains in the backmap, no
         forward bit remains for any driver key, no sentinel stuck/
         alarm entry, then the RESULT row.

   N via v442_driver_n (default 10; the N=1/10/100 series passes 1,
   10, 100). Building2 fabricator sentinel and save/load/Town-recreate
   stay separate contract legs.
]]

local V442D = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v442driver'))
local _installed = false

local Point3 = _radiant.csg.Point3
local Region3 = _radiant.csg.Region3
local Cube3 = _radiant.csg.Cube3

local function _sha()
   return tostring(radiant.util.get_config('v442_sha', 'nosha'))
end

local _pass, _fail = 0, 0
local function _arm(name, fn)
   local ok, err = pcall(fn)
   if ok then
      _pass = _pass + 1
      log:always('V442DRIVER ARM PASS %s', name)
   else
      _fail = _fail + 1
      log:always('V442DRIVER ARM FAIL %s err=%s', name, tostring(err))
   end
end

local S = { handles = {}, ladder_ids = {}, zone = nil, zone_id = nil,
            skips0 = 0, F = nil, town = nil, sentinel = nil, n = 10 }

local function _forward_has(town, id)
   for mode, materials in pairs(town._build_task_requests) do
      for material, ids in pairs(materials) do
         if ids[id] then
            return true, mode, material
         end
      end
   end
   return false
end

local function _phase0()
   S.n = tonumber(radiant.util.get_config('v442_driver_n', 10)) or 10
   S.town = stonehearth.town:get_town('player_1')
   assert(S.town, 'player_1-town saknas')
   S.sentinel = stonehearth.constants.construction.NO_MATERIAL
   pcall(function()
      S.F = require 'patches.v442_nomaterial'
      S.skips0 = S.F.counters.sentinel_skips
   end)
   local banner = S.town:get_banner()
   assert(banner and banner:is_valid(), 'banner saknas')
   local origin = radiant.entities.get_world_grid_location(banner)
   assert(origin, 'bannerposition saknas')

   _arm('P0_ladders_up', function()
      for i = 1, S.n do
         local base = radiant.terrain.get_point_on_terrain(
            Point3(origin.x + 3 + (i % 10), origin.y, origin.z + 3 + math.floor(i / 10)))
         local to = Point3(base.x, base.y + 3, base.z)
         local h = stonehearth.build:request_ladder_to('player_1', to, Point3(0, 0, 1), {})
         assert(h, 'ladder-handle saknas #' .. i)
         S.handles[#S.handles + 1] = h
         -- G-605: the Town key is the LADDER entity id via
         -- builder -> ladder, never the handle/controller id.
         local ladder = h:get_builder():get_ladder()
         assert(ladder and ladder:is_valid(), 'ladder-entity saknas #' .. i)
         S.ladder_ids[#S.ladder_ids + 1] = ladder:get_id()
      end
   end)
   _arm('P0_zone_up', function()
      local base = radiant.terrain.get_point_on_terrain(
         Point3(origin.x - 8, origin.y, origin.z - 8))
      local region = Region3(Cube3(
         Point3(base.x, base.y - 4, base.z),
         Point3(base.x + 4, base.y - 1, base.z + 4)))
      S.zone = stonehearth.mining:dig_region('player_1', region)
      assert(S.zone and S.zone:is_valid(), 'mining zone saknas')
      S.zone_id = S.zone:get_id()
   end)
end

local function _phase1()
   local town = S.town
   _arm('P1_backmap_active', function()
      local missing = 0
      for _, id in ipairs(S.ladder_ids) do
         if town._build_task_request_backmap[id] == nil then
            missing = missing + 1
         end
      end
      assert(missing == 0, missing .. ' stegar saknas i backmapen i aktivt lage')
      assert(town._build_task_request_backmap[S.zone_id] ~= nil,
         'zonen saknas i backmapen i aktivt lage')
   end)
   _arm('P1_forward_sentinel_active', function()
      local id1 = S.ladder_ids[1]
      local found, mode, material = _forward_has(town, id1)
      assert(found, 'ingen forwardbit for stege 1 i aktivt lage')
      assert(material == S.sentinel,
         'stegens forwardmaterial ar inte sentinelen (mode=' .. tostring(mode)
         .. ' material=' .. tostring(material) .. ')')
   end)
   _arm('P1_sentinel_carrier', function()
      if S.F ~= nil and radiant.util.get_config('v442_fix', false) == true then
         assert(S.F.counters.sentinel_skips > S.skips0,
            'ingen sentinel nadde vakten i aktivt lage')
      end
   end)
end

local function _phase2()
   _arm('P2_teardown', function()
      for _, h in ipairs(S.handles) do
         h:destroy()
      end
      S.handles = {}
      if S.zone and S.zone:is_valid() then
         radiant.entities.destroy_entity(S.zone)
      end
      S.zone = nil
   end)
end

local function _phase3()
   local town = S.town
   -- R33 semantics lesson: a ladder that got PHYSICALLY BUILT before
   -- our handle-destroy legitimately stays registered in
   -- teardown_ladder mode until a hearthling tears it down. P3
   -- therefore CLASSIFIES leftovers (teardown mode = legitimate,
   -- anything else = failure); P4 below requires the final zero
   -- after the demolition window.
   _arm('P3_backmap_classified', function()
      for _, id in ipairs(S.ladder_ids) do
         local e = town._build_task_request_backmap[id]
         if e ~= nil then
            assert(e.mode == 'teardown_ladder',
               'stege ' .. id .. ' kvar i OVANTAT lage ' .. tostring(e.mode))
            S.teardown_pending = (S.teardown_pending or 0) + 1
         end
      end
      assert(town._build_task_request_backmap[S.zone_id] == nil,
         'zonen kvar i backmapen efter teardown')
   end)
   _arm('P3_forward_consistent', function()
      for _, id in ipairs(S.ladder_ids) do
         local present = _forward_has(town, id)
         local inback = town._build_task_request_backmap[id] ~= nil
         assert(present == inback,
            'forward/backmap-osamstammighet for stege ' .. id)
      end
      assert(not _forward_has(town, S.zone_id),
         'forwardbit kvar for zonen efter teardown')
   end)
   _arm('P3_no_sentinel_residue', function()
      for _, data in pairs(town._buildings_with_stuck_materials) do
         assert(not (data.materials and data.materials[S.sentinel]),
            'sentinel-stuckpost efter lifecycle')
      end
      assert(town._inventory_material_alarms[S.sentinel] == nil,
         'sentinelalarm efter lifecycle')
   end)
   log:always('V442DRIVER P3 klart: teardown_pending=%d', S.teardown_pending or 0)
end

local function _phase4()
   local town = S.town
   _arm('P4_final_zero', function()
      local left = {}
      for _, id in ipairs(S.ladder_ids) do
         if town._build_task_request_backmap[id] ~= nil
               or _forward_has(town, id) then
            left[#left + 1] = id
         end
      end
      assert(#left == 0,
         #left .. ' stegar kvar efter rivningsfonstret (' .. table.concat(left, ',') .. ')')
   end)
   log:always('V442DRIVER RESULT sha=%s schema=3 n=%d pass=%d fail=%d skips_delta=%d teardown_pending=%d',
      _sha(), S.n, _pass, _fail,
      (S.F ~= nil and (S.F.counters.sentinel_skips - S.skips0)) or -1,
      S.teardown_pending or 0)
end

function V442D.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v442_driver', false) ~= true then
      return
   end
   -- Carrier: a 150 s realtime timer (v191_cell's proven positive
   -- control -- it survives the world boundary), NOT
   -- benchmark-complete: the bench auto-quits seconds after
   -- completion and R33 proved the +13 s phase tail loses that race.
   radiant.set_realtime_timer('aoc v442 driver start', 150000, function()
      local function step(name, fn, delay_ms, next_step)
         radiant.set_realtime_timer('aoc v442 driver ' .. name, delay_ms, function()
            local ok, err = pcall(fn)
            if not ok then
               _fail = _fail + 1
               log:always('V442DRIVER FASFEL %s err=%s', name, tostring(err))
               log:always('V442DRIVER RESULT sha=%s schema=2 pass=%d fail=%d (avbruten)',
                  _sha(), _pass, _fail)
               return
            end
            if next_step then next_step() end
         end)
      end
      step('p0', _phase0, 500, function()
         step('p1', _phase1, 6000, function()
            step('p2', _phase2, 500, function()
               step('p3', _phase3, 6000, function()
                  step('p4', _phase4, 45000, nil)
               end)
            end)
         end)
      end)
   end)
end

return V442D
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 3b106bf4
