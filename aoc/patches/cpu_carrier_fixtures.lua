--[[
   Targeted real carriers for V-433 and V-434 (G-553). Both fixtures
   run at benchmark completion in a disposable world, drive REAL
   bodies through their REAL listener chains, and read their numbers
   as deltas through the corresponding census (which must be armed in
   the same boot -- the fixture asserts it).

   v433_fixture  spawns a real ACE heavy turret (its json attaches
                 stonehearth:observers:repairable_item), then drives
                 real health deltas: one edge flip into damaged, 200
                 same-state deltas (the suppressible class), one flip
                 back to full. The reconsiders are real AI calls.
   v434_fixture  takes a real citizen, lowers HP below the safety
                 threshold with the real health API, fires the real
                 'stonehearth:combat:battery' event once to set the
                 daily latch (a real one-time score penalty), then N
                 post-latch batteries -- exactly the removable HP
                 lookups the post names. HP is restored afterwards;
                 the daily latch stays until midnight by design and
                 is reported, not hidden.

   Both fixtures mutate a disposable world (spawned turret, citizen
   HP swings, one score penalty). Never run them against a world
   anyone intends to keep.
]]

local CarrierFixtures = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('cpucarrier'))
local _installed = false

local TURRET_URI = 'stonehearth_ace:gizmos:small_turret:heavy'
local SAME_STATE_N = 100
local BATTERY_N = 100

local function _census()
   local Census = require 'patches.cpu_treasure_census'
   assert(Census.counters, 'censusmodulen exponerar inga raknare')
   return Census.counters
end

local function _run_v433()
   local c = _census().c433
   local R = radiant.mods.require('stonehearth.ai.observers.repairable_item_observer')
   assert(rawget(R, '_sperf_v433c') ~= nil, 'v433_fixture kraver v433_census=true i samma boot')

   -- A real world anchor: place the turret beside the first citizen.
   local pop = stonehearth.population:get_population('player_1')
   assert(pop, 'player_1 population saknas')
   local anchor_loc = nil
   for _, cit in pop:get_citizens():each() do
      anchor_loc = radiant.entities.get_world_grid_location(cit)
      if anchor_loc then break end
   end
   assert(anchor_loc, 'ingen placerad citizen att ankra vid')

   local before = { activations = c.activations, calls = c.calls,
                    same_state = c.same_state, edge_flips = c.edge_flips,
                    wall_s = c.wall_s }

   local ent = radiant.entities.create_entity(TURRET_URI, { owner = 'player_1' })
   assert(ent and ent:is_valid(), 'turret kunde inte skapas')
   local ok, err = pcall(function()
      radiant.terrain.place_entity(ent, anchor_loc)
      assert(c.activations > before.activations,
         'observern aktiverades aldrig pa turreten')

      -- REAL async delivery (two failed forms documented): the
      -- component triggers its health event with trigger_async
      -- (:292), so a synchronous same-frame driver saw zero
      -- deliveries; a synthetic synchronous trigger on OUR entity
      -- wrapper also delivered nothing (R7, calls_delta=0 with
      -- activation +1). So the driver mutates real state and lets the
      -- REAL queue deliver: harvest and teardown ride a realtime
      -- timer two seconds later, before the runner closes the game.
      radiant.entities.modify_health(ent, -20)
      for _ = 1, SAME_STATE_N do
         radiant.entities.modify_health(ent, -1)
         radiant.entities.modify_health(ent, 1)
      end
      radiant.entities.modify_health(ent, 20)
   end)
   if not ok then
      pcall(function() radiant.entities.destroy_entity(ent) end)
      assert(ok, 'v433-driver fallerade: ' .. tostring(err))
   end

   radiant.set_realtime_timer('aoc v433 fixture harvest', 2000, function()
      pcall(function() radiant.entities.destroy_entity(ent) end)
      log:always('V433FIXTURE FINAL activations_delta=%d calls_delta=%d same_state_delta=%d edge_flips_delta=%d wall_delta_us=%d driven=%d',
         c.activations - before.activations, c.calls - before.calls,
         c.same_state - before.same_state, c.edge_flips - before.edge_flips,
         math.floor((c.wall_s - before.wall_s) * 1000000 + 0.5),
         2 * SAME_STATE_N + 2)
   end)
end

local function _run_v434()
   local c = _census().c434
   local S = radiant.mods.require('stonehearth.ai.observers.safety_observer')
   assert(rawget(S, '_sperf_v434c') ~= nil, 'v434_fixture kraver v434_census=true i samma boot')

   local pop = stonehearth.population:get_population('player_1')
   assert(pop, 'player_1 population saknas')
   local citizen = nil
   for _, cit in pop:get_citizens():each() do
      if cit and cit:is_valid() then citizen = cit; break end
   end
   assert(citizen, 'ingen citizen')

   local threshold = stonehearth.constants.health.SAFETY_PENALTY_HEALTH_PERCENTAGE
   local hp0 = radiant.entities.get_health(citizen)
   local pct0 = radiant.entities.get_health_percentage(citizen)
   assert(type(hp0) == 'number' and type(pct0) == 'number' and pct0 > 0,
      'halsovarden olasbara')
   -- No get_max_health API exists; derive it from value/percentage.
   local max_hp = hp0 / pct0

   -- Real HP below the real threshold (target: half the threshold).
   local target = math.max(1, math.floor(max_hp * threshold * 0.5))
   local before = { calls = c.calls, post_latch = c.post_latch,
                    latch_sets = c.latch_sets, wall_s = c.wall_s }
   local ok, err = pcall(function()
      radiant.entities.modify_health(citizen, target - hp0)
      assert(radiant.entities.get_health_percentage(citizen) < threshold,
         'HP nadde aldrig under troskeln')

      -- One real threshold battery sets the daily latch...
      radiant.events.trigger(citizen, 'stonehearth:combat:battery')
      -- ...and every one after it is exactly the removable class.
      for _ = 1, BATTERY_N do
         radiant.events.trigger(citizen, 'stonehearth:combat:battery')
      end
   end)
   -- Restore HP regardless of how far the driver got. set_health has
   -- no guts precondition (modify_health asserts guts full on heals).
   pcall(function()
      radiant.entities.set_health(citizen, hp0)
   end)
   assert(ok, 'v434-driver fallerade: ' .. tostring(err))

   log:always('V434FIXTURE FINAL calls_delta=%d post_latch_delta=%d latch_sets_delta=%d wall_delta_us=%d driven=%d latch_kvar_till_midnatt=1',
      c.calls - before.calls, c.post_latch - before.post_latch,
      c.latch_sets - before.latch_sets,
      math.floor((c.wall_s - before.wall_s) * 1000000 + 0.5),
      BATTERY_N + 1)
end

function CarrierFixtures.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   local want433 = radiant.util.get_config('v433_fixture', false) == true
   local want434 = radiant.util.get_config('v434_fixture', false) == true
   if not want433 and not want434 then
      return
   end
   log:always('CPUCARRIER ARMED v433=%s v434=%s (riktade carriers vid benchmark completion)',
      tostring(want433), tostring(want434))
   -- v087 window baseline: the oracle only reads SUMMARY/FINAL-tagged
   -- family rows, and requires every FINAL key present before start.
   if want433 then
      log:always('V433FIXTURE SUMMARY activations_delta=0 calls_delta=0 same_state_delta=0 edge_flips_delta=0 wall_delta_us=0 driven=0')
   end
   if want434 then
      log:always('V434FIXTURE SUMMARY calls_delta=0 post_latch_delta=0 latch_sets_delta=0 wall_delta_us=0 driven=0 latch_kvar_till_midnatt=0')
   end
   radiant.events.listen_once(radiant, 'aoc:benchmark:complete', function()
      if want433 then
         local ok, err = pcall(_run_v433)
         if not ok then log:always('V433FIXTURE FAIL korfel=' .. tostring(err)) end
      end
      if want434 then
         local ok, err = pcall(_run_v434)
         if not ok then log:always('V434FIXTURE FAIL korfel=' .. tostring(err)) end
      end
   end)
end

return CarrierFixtures
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 5b2fa80e
