--[[
   V451ACTCELL v2 (gate v451_actcell, default OFF; requires v451_fix --
   G-666 p4 hardened deterministic fixture). R198's ambient form could
   not bind the wake chain: the road was free (plan:stop 0.36 s after
   build) and the wake check read a cumulative global counter. v2:

   1. A BlocksData building (not a free road) -- STOP loudly if its
      exact cost set is empty.
   2. Baseline counter snapshots before build and at every phase
      transition; every claim is a DELTA.
   3. plan:stop BEFORE funding invalidates the leg.
   4. The wake claim binds to a post-exhaust accept whose chunk's
      owning building IS the fixture building (per-building delta in
      FIX.counters.wake_buildings; leg2 verdict latched into FINAL,
      G-667 p3).
   5. Exact costed resources are spawned only after a bound exhaustion,
      and only a wake delta AFTER that spawn counts.
   6. plan:stop is accepted as the completion receipt only after the
      bound wake.
   7. Mode 'fault' (config v451_act_mode, G-664 p7 M2): after the bound
      wake the building is destroyed via the real command path and the
      leg passes only if the fixture's wake counter freezes.
]]

local V451ACT = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v451act'))
local _installed = false

-- G-664 p7 M3: coarse phase surface read by aoc:get_v451_act_phase so
-- the client save leg can save exactly while starvation holds.
V451ACT.phase = 'inactive'

function V451ACT.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v451_actcell', false) ~= true then
      return
   end
   radiant.events.listen_once(radiant, 'aoc:benchmark:world_ready', function()
      -- Hoisted so the outer error path can close the capture window
      -- (G-668 p4: finalize on ALL exits, including pcall failure).
      local FIX = nil
      local ok, err = pcall(function()
         local BlocksData = require 'stonehearth.lib.building.blocks_data'
         local mutation_utils = require 'stonehearth.lib.building.mutation_utils'
         local Point3 = _radiant.csg.Point3
         FIX = require 'patches.v451_fix'
         assert(type(FIX.counters) == 'table', 'v451_fix-raknare saknas (gate av?)')
         local c = FIX.counters

         local pop = stonehearth.population:get_population('player_1')
         local cit = nil
         for _, p in pop:get_citizens():each() do cit = p break end
         assert(cit and cit:is_valid(), 'ingen medborgare')
         local loc = radiant.entities.get_world_grid_location(cit)
         local g = radiant.terrain.get_point_on_terrain(
            Point3(loc.x + 8, loc.y, loc.z + 8))

         -- Resolved before creation: mode 'resume' (G-670 p6) reuses
         -- leg A's saved building instead of creating a competitor.
         local mode = radiant.util.get_config('v451_act_mode', 'complete')
         local building_id, building, data
         if mode == 'resume' then
            local rid = tonumber(radiant.util.get_config('v451_act_resume_id', 0)) or 0
            building_id = rid
            building = (rid > 0) and radiant.entities.get_entity(rid) or nil
            if not (building and building:is_valid()
               and building:get('stonehearth:build2:building')) then
               log:always('V451ACT STOPP (resume-id %s ar ingen giltig byggnad)', tostring(rid))
               return
            end
            log:always('V451ACT resume-lage: ateranvander byggnad %d fran leg A', rid)
         else
         building_id = stonehearth.building:_create_new_building('player_1')
         assert(radiant.entities.get_entity(building_id), 'byggnadsentitet saknas')
         stonehearth.building:_begin_command(building_id)
         local bid = stonehearth.building:get_next_bid()
         -- A 3x3x2 block stack: real material cost, unlike a road.
         data = BlocksData.Make(building_id, bid,
            Point3(g.x, g.y, g.z), Point3(g.x + 1, g.y + 1, g.z + 1),
            '#A59465', Point3(0, 1, 0))
         -- data.blocks is a REGION (autotest _add_layer form): fill a
         -- compact 3x3x2 stack bottom-up (each point adjacent) with
         -- the wooden block tag the autotest uses.
         for y = 0, 1 do
            for x = 0, 2 do
               for z = 0, 2 do
                  data.blocks:add_point(Point3(g.x + x, g.y + y, g.z + z), 6657189)
               end
            end
         end
         mutation_utils.create(data)
         stonehearth.building:_commit_data(building_id)
         stonehearth.building:_end_command(building_id)
         building = radiant.entities.get_entity(building_id)
         end   -- creation branch (resume reuses leg A's building)
         local costs_a, item_costs = building:get('stonehearth:build2:building'):get_costs()
         -- Diagnostics: region area + both cost returns, so an empty
         -- set is explainable (blocks never landed vs costs computed
         -- later vs wrong return slot).
         pcall(function()
            local area = (data and data.blocks and data.blocks.get_area)
               and data.blocks:get_area() or -1
            local ca, cb = 0, 0
            for _ in pairs(costs_a or {}) do ca = ca + 1 end
            for _ in pairs(item_costs or {}) do cb = cb + 1 end
            log:always('V451ACT diag region_area=%s costs_a=%d item_costs=%d',
               tostring(area), ca, cb)
            for k, v in pairs(costs_a or {}) do
               log:always('V451ACT diag costs_a[%s]=%s', tostring(k), tostring(v))
            end
         end)

         -- G-666 p4: an empty cost set cannot carry the starvation leg.
         local cost_n = 0
         for _ in pairs(item_costs or {}) do cost_n = cost_n + 1 end
         if cost_n == 0 then
            -- Fall back to the FIRST return slot if it carries the map.
            for _ in pairs(costs_a or {}) do cost_n = cost_n + 1 end
            if cost_n > 0 then item_costs = costs_a end
         end
         if cost_n == 0 then
            log:always('V451ACT STOPP (kostnadsmangden ar tom -- fixturen kan inte bara svaltbenet)')
            FIX.end_wake_capture()   -- idempotent; window not yet open
            return
         end

         -- G-668 p4: open the bounded per-building capture window just
         -- before the snapshots; the finalizer below closes it on every
         -- exit. Outside this window the fix never creates the map.
         FIX.begin_wake_capture()

         -- Baseline snapshots BEFORE build.
         local base = { starts = c.starts, keep = c.exhaust_keepalive,
                        wakes = c.post_exhaust_wakes }
         local plan_stopped_at = nil
         radiant.events.listen_once(building, 'stonehearth:build2:plan:stop', function()
            plan_stopped_at = radiant.get_realtime()
            log:always('V451ACT plan:stop @%.1f', plan_stopped_at)
         end)

         if mode ~= 'resume' then
            stonehearth.building:build(building_id)
            log:always('V451ACT byggorder lagd (blocks 3x3x2, %d kostnadsurier; baseline starts=%d keep=%d wakes=%d)',
               cost_n, base.starts, base.keep, base.wakes)
         else
            log:always('V451ACT resume-baseline (%d kostnadsurier; starts=%d keep=%d wakes=%d)',
               cost_n, base.starts, base.keep, base.wakes)
         end

         local phase = 'exhaust'
         V451ACT.phase = 'exhaust'
         local checks = 0
         local funded_snapshot = nil
         -- Modes (G-664 p7): 'complete' = R203 completion leg; 'fault'
         -- destroys after the bound wake and requires frozen counters;
         -- 'save' holds starvation for the external save leg; 'resume'
         -- (G-670 p6) reuses leg A's building in the loaded world.
         local fault_snapshot = nil
         -- G-667 p3: FINAL must report the LATCHED leg2 verdict (the
         -- per-building delta), not a last-id compare that ambient
         -- activity overwrites.
         local leg2_bound = false
         local iv
         local function _poll_body()
            checks = checks + 1
            local done = false
            if phase == 'exhaust' then
               if plan_stopped_at ~= nil then
                  log:always('V451ACT OGILTIGT (plan:stop fore fundering -- bygget var gratis/fort)')
                  done = true
               elseif (c.exhaust_keepalive - base.keep) > 0 then
                  log:always('V451ACT leg1 PASS delta: starts=+%d keepalive=+%d -- funderar exakt kostnad',
                     c.starts - base.starts, c.exhaust_keepalive - base.keep)
                  if mode == 'save' then
                     -- G-664 p7 M3 leg A: hold the starvation so the
                     -- external save leg captures the world while the
                     -- retained finder is waiting. No funding here.
                     V451ACT.phase = 'starved_hold'
                     phase = 'starved_hold'
                     checks = 0
                     -- G-670 p6: the id is the resume key for leg B.
                     log:always('V451ACT save-lage: svalt aktiv, vantar pa save (byggnad_id=%d)', building_id)
                     return
                  end
                  -- Cost keys are MATERIAL names ('thatch resource'),
                  -- not entity URIs (R200 diag). Resolve each through
                  -- resource_constants' default_resource field.
                  local function _resolve_material(mat)
                     for _, path in ipairs({
                        '/stonehearth_ace/data/resource_constants.json',
                        '/stonehearth/data/resource_constants.json' }) do
                        local okJ, json = pcall(radiant.resources.load_json, path)
                        local entry = okJ and json and json.resources
                           and json.resources[mat]
                        if entry and entry.default_resource then
                           return entry.default_resource
                        end
                     end
                     return nil
                  end
                  local n = 0
                  for mat, amount in pairs(item_costs) do
                     local uri = _resolve_material(mat)
                     if uri == nil then
                        log:always('V451ACT material OKANT: %s (ingen default_resource)', tostring(mat))
                     else
                        local want = (type(amount) == 'number' and amount or 4) + 2
                        for i = 1, want do
                           local okS = pcall(function()
                              local e = radiant.entities.create_entity(uri, { owner = 'player_1' })
                              local p = radiant.terrain.get_point_on_terrain(
                                 Point3(loc.x + 2 + (i % 4), loc.y, loc.z + 2 + math.floor(i / 4)))
                              radiant.terrain.place_entity(e, p)
                           end)
                           if okS then n = n + 1 end
                        end
                     end
                  end
                  funded_snapshot = { wakes = c.post_exhaust_wakes,
                     fixture_wakes = (c.wake_buildings or {})[building_id] or 0 }
                  log:always('V451ACT material spawnat (%d items); wake-baseline=%d', n, funded_snapshot.wakes)
                  if n == 0 then
                     log:always('V451ACT OGILTIGT (0 items spawnade trots %d kostnadsurier)', cost_n)
                     done = true
                  else
                     phase = 'wake'
                     checks = 0
                  end
               elseif checks >= 40 then
                  log:always('V451ACT leg1 FAIL (ingen bunden exhaustion; starts delta=+%d)',
                     c.starts - base.starts)
                  done = true
               end
            elseif phase == 'wake' then
               local dw = c.post_exhaust_wakes - funded_snapshot.wakes
               local fixture_wakes = (c.wake_buildings or {})[building_id] or 0
               local fw_delta = fixture_wakes - (funded_snapshot.fixture_wakes or 0)
               if fw_delta > 0 then
                  leg2_bound = true
                  log:always('V451ACT leg2 PASS (fixture-wakes=+%d av totalt +%d)',
                     fw_delta, dw)
                  if mode == 'resume' then
                     -- G-670 p6: report the whole per-building delta
                     -- map for consumption transparency.
                     pcall(function()
                        for b, n in pairs(c.wake_buildings or {}) do
                           log:always('V451ACT wakemap byggnad=%d wakes=%d', b, n)
                        end
                     end)
                  end
                  if mode == 'fault' then
                     -- G-664 p7 M2: destroy through the real command
                     -- path (blow_up_building drives the destruction
                     -- job; bare destroy_building skips it). ACE does
                     -- not override it (checked 2026-08-31).
                     local okB, errB = pcall(function()
                        stonehearth.building:blow_up_building(building_id, 'player_1')
                     end)
                     log:always('V451ACT fault: byggnad riven ok=%s%s',
                        tostring(okB), okB and '' or (' err=' .. tostring(errB)))
                     phase = okB and 'fault' or nil
                     done = not okB
                  else
                     phase = 'complete'
                  end
                  checks = 0
               elseif checks >= 40 then
                  log:always('V451ACT leg2 FAIL (0 fixture-wakes; ambient=+%d)', dw)
                  done = true
               end
            elseif phase == 'starved_hold' then
               -- M3: the world is being saved externally; this
               -- generation deliberately does nothing more.
               if checks >= 60 then
                  -- Neutral exit row: the save is client-side, so this
                  -- cell cannot know whether it happened; the V451SAVE
                  -- row is the save receipt, not this one.
                  log:always('V451ACT save-lage slut (fonstret ute; se V451SAVE-raden for savekvittot)')
                  done = true
               end
            elseif phase == 'fault' then
               local fixture_wakes = (c.wake_buildings or {})[building_id] or 0
               if fault_snapshot == nil then
                  -- First window after destruction: let in-flight
                  -- accepts settle, then freeze the reference.
                  fault_snapshot = { fixture_wakes = fixture_wakes }
               elseif fixture_wakes ~= fault_snapshot.fixture_wakes then
                  log:always('V451ACT faultleg FAIL (wake efter rivning: +%d)',
                     fixture_wakes - fault_snapshot.fixture_wakes)
                  done = true
               elseif checks >= 13 then
                  log:always('V451ACT faultleg PASS (0 fixture-wakes over %d fonster efter rivning)',
                     checks - 1)
                  done = true
               end
            elseif phase == 'complete' then
               if plan_stopped_at ~= nil then
                  log:always('V451ACT leg3 PASS (plan:stop EFTER bunden wake -- bygget slutfort via keep-alive)')
                  done = true
               elseif checks >= 60 then
                  log:always('V451ACT leg3 TIMEOUT (bunden wake men bygget ej klart i fonstret)')
                  done = true
               end
            end
            if done then
               log:always('V451ACT FINAL delta_starts=%d delta_keep=%d delta_wakes=%d bunden=%s',
                  c.starts - base.starts, c.exhaust_keepalive - base.keep,
                  c.post_exhaust_wakes - base.wakes, tostring(leg2_bound))
               -- G-668 p4: single finalizer for every done path (PASS,
               -- OGILTIGT, FAIL, TIMEOUT) -- closing the window also
               -- nils the map, so no later wake can recreate it.
               V451ACT.phase = 'done'
               FIX.end_wake_capture()
               iv:destroy()
            end
         end
         iv = stonehearth.calendar:set_interval('v451act poll', '10m', function()
            -- G-669 p2: a throw inside the poll body must still close
            -- the capture window and the interval, then resurface --
            -- cleanup is guaranteed and the error is never swallowed.
            local okP, errP = pcall(_poll_body)
            if not okP then
               pcall(FIX.end_wake_capture)
               pcall(function() iv:destroy() end)
               error(errP, 0)
            end
         end)
         log:always('V451ACT ARMED v2')
      end)
      if not ok then
         if FIX ~= nil and type(FIX.end_wake_capture) == 'function' then
            pcall(FIX.end_wake_capture)
         end
         log:always('V451ACT FAIL korfel=%s', tostring(err))
      end
   end)
end

return V451ACT
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file dbdc0110
