
local Point3 = _radiant.csg.Point3
local Cube3 = _radiant.csg.Cube3
local Region3 = _radiant.csg.Region3

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v064fix'))

local V064Fixture = {}

local _installed = false

function V064Fixture.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   local enabled = radiant.util.get_config('v064_fixture', false)
   if enabled ~= true then
      log:always('PATCH v064_fixture SKIPPED (gate off)')
      return
   end
   if not rawget(_G, 'stonehearth_ace') then
      log:always('PATCH v064_fixture SKIPPED (ACE not present)')
      return
   end
   log:always('PATCH v064_fixture INSTALLED (armed; polling for a wilderness signal)')

   local S = { ferr = 0 }
   local steps = {}
   local si = 0

   local function _step(name, fn)
      table.insert(steps, function()
         local ok, err = pcall(fn)
         if not ok then
            S.ferr = S.ferr + 1
            log:always('V064FIXTURE STEPFEL %s: %s', name, tostring(err))
         end
      end)
   end

   local function _counters()
      local V064 = require 'patches.v064_root'
      assert(type(V064.counters) == 'table', 'v064_root exporterar inga raknare')
      return V064.counters
   end

   local function _find_ground_signal()
      for _, entity in pairs(_radiant.sim.get_all_entities()) do
         if entity and entity:is_valid() then
            local sig = entity:get_component('stonehearth_ace:wilderness_signal')
            if sig then
               return entity, sig
            end
         end
      end
      return nil, nil
   end

   local function _listener_count(sig)
      local n = 0
      for _ in pairs(sig._wild_listeners or {}) do
         n = n + 1
      end
      return n
   end

   local function _run(gA_entity, sigA)
      local c = _counters()
      local bounds = sigA._sv.signal_region:get_bounds()
      local insideA = radiant.terrain.get_point_on_terrain(
         Point3(math.floor((bounds.min.x + bounds.max.x) / 2), 0,
                math.floor((bounds.min.z + bounds.max.z) / 2)))
      local bMin = Point3(16, 0, 36)
      local insideB = radiant.terrain.get_point_on_terrain(Point3(20, 0, 40))
      local outside = radiant.terrain.get_point_on_terrain(Point3(0, 0, -20))
      local rabbit, wcomp, rabbit2, bEntity, sigB
      local aggA0 = 0

      local function _snap(tag)
         pcall(function()
            local valid = rabbit and rabbit:is_valid()
            local vA = valid and sigA:get_entity_wilderness_value(rabbit)
            local vB = valid and sigB and sigB:get_entity_wilderness_value(rabbit)
            local pos = valid and radiant.entities.get_world_grid_location(rabbit)
            log:always('V064FIXTURE SNAP %s valid=%s pos=%s vA=%s vB=%s aggA=%.2f aggB=%.2f',
               tag, tostring(valid), tostring(pos), tostring(vA), tostring(vB),
               sigA._sv.wilderness_value or 0,
               (sigB and sigB._sv.wilderness_value) or -1)
         end)
      end

      -- ------------------------------------------------------------- setup
      _step('s1_signal_b', function()
         -- Follow the engine's temporary-entity guidance in entities.lua:30.
         bEntity = radiant.entities.create_entity('stonehearth:object:transient', { debug_text = 'aoc v064 fixture signal B' })
         radiant.terrain.place_entity(bEntity, insideB)
      end)
      _step('s1b_region_b', function()
         sigB = bEntity:add_component('stonehearth_ace:wilderness_signal')
         assert(sigB, 'kunde inte skapa signal B')
         -- Use a tall cube because place_entity stacks temporary entities.
         -- Expand the vertical range to cover the observed placement height.
         -- Cover the ground plane despite stacked placement height.
         sigB:set_region(Region3(Cube3(Point3(-4, -20, -4), Point3(5, 20, 5))))
         assert(sigB._sv.signal_region, 'signal B fick ingen region (location-race)')
         local b = sigB._sv.signal_region:get_bounds()
         log:always('V064FIXTURE SNAP s1b_region_b bounds=(%d,%d,%d)-(%d,%d,%d)',
            b.min.x, b.min.y, b.min.z, b.max.x, b.max.y, b.max.z)
      end)
      local function _make_carrier(pos)
         local e = radiant.entities.create_entity('stonehearth:object:transient', { debug_text = 'aoc v064 carrier' })
         local w = e:add_component('stonehearth_ace:wilderness')
         assert(w, 'kunde inte skapa wildernesskomponenten')
         w:set_wilderness_value(5)
         radiant.terrain.place_entity(e, pos)
         return e, w
      end

      _step('s2_spawn_outside', function()
         aggA0 = sigA._sv.wilderness_value or 0
         S.z54_0 = c.z54_point_gated
         rabbit, wcomp = _make_carrier(outside)
      end)
      _step('s3_outside_zero', function()
         _snap('s3_outside')
         S.c1a = sigA:get_entity_wilderness_value(rabbit)
         S.c1b = sigB:get_entity_wilderness_value(rabbit)
         S.z54_d = c.z54_point_gated - S.z54_0
      end)
      -- Signal A leg.
      _step('a1_enter_A', function()
         radiant.entities.move_to(rabbit, insideA)
         wcomp:_perform_location_check()
      end)
      _step('a2_read_A', function()
         _snap('a2_in_A')
         S.inA = sigA:get_entity_wilderness_value(rabbit) or -1
      end)
      _step('b1_move_A_to_B', function()
         radiant.entities.move_to(rabbit, insideB)
         wcomp:_perform_location_check()
         sigB:add_entity(rabbit)
      end)
      _step('b2_read_AB', function()
         _snap('b2_in_B')
         S.abARemoved = (sigA:get_entity_wilderness_value(rabbit) == nil)
         S.inB = sigB:get_entity_wilderness_value(rabbit) or -1
      end)
      -- Event leg.
      _step('e1_events', function()
         S.ev0 = c.z53_events
         S.mm0 = c.z53_scaling_mismatch
         wcomp:set_wilderness_value(0)
         wcomp:set_wilderness_value(5)
      end)
      _step('e2_event_digest', function()
         S.ev_d = c.z53_events - S.ev0
         S.mm_d = c.z53_scaling_mismatch - S.mm0
      end)
      -- Exit leg.
      _step('u1_leave_all', function()
         radiant.entities.move_to(rabbit, outside)
         wcomp:_perform_location_check()
         sigB:remove_entity(rabbit)   -- Public leave API; compare with leg b1.
      end)
      _step('u2_read_removed', function()
         _snap('u2_outside')
         S.outBRemoved = (sigB:get_entity_wilderness_value(rabbit) == nil)
      end)
      -- --------------------------------------------- root-remove/re-add
      _step('r1_destroy', function()
         radiant.entities.destroy_entity(rabbit)
         rabbit = nil
      end)
      _step('r2_respawn_outside', function()
         rabbit2 = select(1, _make_carrier(outside))
      end)
      _step('r2b_move_in_selfheal', function()
         radiant.entities.move_to(rabbit2, insideA)
         local w2 = rabbit2:get_component('stonehearth_ace:wilderness')
         if w2 then
            w2:_perform_location_check()   -- z52 repair: the zero entry becomes 5.
         end
      end)
      _step('r3_read_respawn', function()
         pcall(function()
            local pos2 = rabbit2 and rabbit2:is_valid() and radiant.entities.get_world_grid_location(rabbit2)
            local w2 = rabbit2 and rabbit2:get_component('stonehearth_ace:wilderness')
            log:always('V064FIXTURE SNAP r3_respawn valid=%s pos2=%s compval=%s vA2=%s',
               tostring(rabbit2 and rabbit2:is_valid()), tostring(pos2),
               tostring(w2 and w2:get_wilderness_value()),
               tostring(sigA:get_entity_wilderness_value(rabbit2)))
         end)
         S.respawnA = sigA:get_entity_wilderness_value(rabbit2)
      end)
      -- Reset signal B's region.
      _step('c1_region_swap_B', function()
         S.listenersB = _listener_count(sigB)
         S.z50s0 = c.z50_resets_swept
         S.z50l0 = c.z50_stale_listeners
         sigB:set_region(Region3(Cube3(Point3(200, 0, 200), Point3(209, 3, 209))))
      end)
      _step('c2_sweep_digest', function()
         S.z50_swept_d = c.z50_resets_swept - S.z50s0
         S.z50_stale_d = c.z50_stale_listeners - S.z50l0
      end)
      -- --------------------------------------------------------- cleanup
      _step('d1_teardown', function()
         if rabbit2 and rabbit2:is_valid() then
            radiant.entities.destroy_entity(rabbit2)
         end
         if bEntity and bEntity:is_valid() then
            radiant.entities.destroy_entity(bEntity)
         end
      end)
      _step('d2_agg_check', function()
         local aggA = sigA._sv.wilderness_value or 0
         S.aggARestored = math.abs(aggA - aggA0) < 15
      end)
      _step('d3_result', function()
         log:always('V064FIXTURE RESULT c1a=%s c1b=%s z54_d=%d inA=%.2f abARemoved=%s inB=%.2f ev_d=%d mm_d=%d outBRemoved=%s respawnA=%.2f listenersB=%d z50_swept_d=%d z50_stale_d=%d aggARestored=%s verr=%d ferr=%d',
            tostring(S.c1a), tostring(S.c1b), S.z54_d or -1,
            S.inA or -1, tostring(S.abARemoved), S.inB or -1,
            S.ev_d or -1, S.mm_d or -1, tostring(S.outBRemoved),
            S.respawnA or -1, S.listenersB or -1,
            S.z50_swept_d or -1, S.z50_stale_d or -1,
            tostring(S.aggARestored), c.v064_err, S.ferr)
      end)

      local interval = nil
      interval = radiant.set_realtime_interval('v064fx steps', 2000, function()
         si = si + 1
         local step = steps[si]
         if step then
            step()
         else
            interval:destroy()
            interval = nil
         end
      end)
   end

   local tries = 0
   local poll = nil
   poll = radiant.set_realtime_interval('v064fx poll', 5000, function()
      tries = tries + 1
      local entity, sig = _find_ground_signal()
      if entity then
         poll:destroy()
         poll = nil
         radiant.set_realtime_timer('v064fx margin', 15000, function()
            local ok = pcall(function() _run(entity, sig) end)
            if not ok then
               log:always('V064FIXTURE RESULT INCONCLUSIVE (fixturstart kastade)')
            end
         end)
      elseif tries > 24 then
         poll:destroy()
         poll = nil
         log:always('V064FIXTURE RESULT INCONCLUSIVE (ingen signal inom 120 s)')
      end
   end)
end

return V064Fixture
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file f402131c
