--[[
   V451CELL (gate v451_cell, default OFF) -- the G-655 p3 same-handle
   keep-alive cell for V-451: does a RETAINED ItemSearch handle wake at
   all after a genuine exhaustion, with NO new timer and NO new
   subscription? Stock FabricateChunk destroys the handle on exhaust
   and re-polls after 2500 ms; the proposed keep-alive form only works
   if the native finder still delivers post-exhaust wakes.

   Legs (owned search on a live citizen, synthetic filter):
     1. exhaust     -- search for a URI with zero world instances; the
                       exhausted_cb must fire (positive control).
     2. new_entity  -- create a matching player-owned entity near the
                       citizen; require a found_cb wake on the SAME
                       handle (new-chunk producer class).
     3. lease       -- take the AI lease on the entity BEFORE a second
                       search finds it (lease-fail arms the stock
                       lease listener, item_search.lua:130-141), then
                       release; require the lease-release wake.
     4. re_exhaust  -- destroy the found entity again; if the native
                       finder re-exhausts, ItemSearch:154
                       (`assert(not self._has_exhausted)`) fires -- the
                       cell records whether re-exhaust arrives, errors,
                       or stays silent. Any missed wake class => the
                       keep-alive form is STOP/BOM per G-655.

   Topology/reachability is a separate world-mutation fixture and is
   NOT claimed by this cell.
]]

local V451CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v451cell'))
local _installed = false

-- R154 lesson: the wall-lantern root entity never entered the native
-- finder's candidate set (leg0 pre-control FAILED with an instance
-- present). Use a ground resource item -- the exact class item finders
-- track for pickup -- placed on real terrain.
local URI = 'stonehearth:resources:wood:oak_log'

local _c = { exhausted = 0, found = 0, lease_found = 0 }

local function _find_citizen()
   local pop = stonehearth.population:get_population('player_1')
   local cit = nil
   for _, c in pop:get_citizens():each() do
      cit = c
      break
   end
   return cit
end

local function _run()
   local cit = _find_citizen()
   assert(cit and cit:is_valid(), 'ingen medborgare')
   -- R156 lesson: the bench world contains natural oak logs, so a
   -- URI-only filter never sees an empty universe. Match ONLY entities
   -- this cell spawned (id-marked via upvalue; the closure runs intact
   -- through the spatial-cache path).
   local marked = {}
   local filter_fn = function(item)
      return item and item:is_valid() and item:get_uri() == URI
         and marked[item:get_id()] == true
   end

   local handle
   local phase = 'exhaust'
   local spawned = nil
   local checks = 0
   local lease_taken = false

   local function spawn_near()
      local e = radiant.entities.create_entity(URI, { owner = 'player_1' })
      marked[e:get_id()] = true
      local loc = radiant.entities.get_world_grid_location(cit)
      local p = radiant.terrain.get_point_on_terrain(
         _radiant.csg.Point3(loc.x + 2, loc.y, loc.z + 2))
      radiant.terrain.place_entity(e, p)
      return e
   end

   -- Two-search form (R155 lesson: exhausted is a one-shot per-start
   -- signal; found->destroy never re-exhausts). Search A proves the
   -- plumbing with an instance present (leg0). Search B starts with
   -- ZERO instances, must exhaust (leg1), then a spawned instance asks
   -- the retained handle the keep-alive question (leg2).
   local function make_search(tag)
      -- R163 lesson (third keep-alive semantic finding): an ACCEPTED
      -- found marks the cb _already_found (item_search.lua:214) and it
      -- never receives another delivery -- one accept consumes the
      -- handle. Search A accepts (proves the accept path); search B
      -- REJECTS (return false) so the retained cb stays live across
      -- multiple post-exhaust wakes.
      local accept = (tag == 'A')
      return cit:add_component('stonehearth:item_finder'):find_reachable_entity_type(
         radiant.entities.get_world_grid_location(cit),
         filter_fn,
         function(item)
            _c.found = _c.found + 1
            log:always('V451CELL found_cb search=%s phase=%s item=%s total=%d accept=%s',
               tag, phase, tostring(item), _c.found, tostring(accept))
            return accept
         end,
         {
            description = 'v451cell ' .. tag,
            owner_player_id = 'player_1',
            exhausted_cb = function()
               _c.exhausted = _c.exhausted + 1
               log:always('V451CELL exhausted_cb #%d search=%s phase=%s', _c.exhausted, tag, phase)
            end,
         })
   end

   spawned = spawn_near()
   phase = 'precontrol'
   handle = make_search('A')
   log:always('V451CELL ARMED (leg0: sokning A, instans finns)')

   local iv
   iv = stonehearth.calendar:set_interval('v451cell poll', '10m', function()
      checks = checks + 1
      local done = false
      if phase == 'precontrol' then
         if _c.found >= 1 then
            log:always('V451CELL leg0_precontrol PASS (found fore exhaust)')
            handle.destroy()
            handle = nil
            radiant.entities.destroy_entity(spawned)
            spawned = nil
            phase = 'exhaust'
            checks = 0
            -- Search B starts against an empty world. Same filter
            -- closure/key, but A's destroy emptied and removed its
            -- ItemSearch, so B creates a fresh native finder.
            handle = make_search('B')
         elseif checks >= 20 then
            log:always('V451CELL leg0_precontrol FAIL (found kom aldrig -- cellen ar trasig, inga negativa claims)')
            done = true
         end
      elseif phase == 'exhaust' then
         if _c.exhausted >= 1 then
            log:always('V451CELL leg1_exhaust PASS (sokning B exhaustade tom varld)')
            _c.base_found = _c.found
            spawned = spawn_near()
            phase = 'new_entity'
            checks = 0
         elseif checks >= 20 then
            log:always('V451CELL leg1_exhaust FAIL (sokning B exhaustade aldrig)')
            done = true
         end
      elseif phase == 'new_entity' then
         if _c.found > (_c.base_found or 0) then
            log:always('V451CELL leg2_new_entity PASS (post-exhaust wake pa samma handle)')
            phase = 're_exhaust'
            checks = 0
            radiant.entities.destroy_entity(spawned)
            spawned = nil
         elseif checks >= 40 then
            log:always('V451CELL leg2_new_entity FAIL -- ingen post-exhaust wake => keep-alive STOP/BOM-signal')
            done = true
         end
      elseif phase == 're_exhaust' then
         -- Either a second exhausted_cb arrives (native re-exhausts;
         -- stock's :154-assert survived because OUR cbs run through the
         -- shared ItemSearch), or nothing arrives. Both are answers.
         if _c.exhausted >= 2 then
            log:always('V451CELL leg4_re_exhaust OBSERVED (andra exhausted_cb kom)')
         elseif checks < 20 then
            return
         else
            log:always('V451CELL leg4_re_exhaust SILENT (ingen andra exhaust inom fonstret)')
         end
         -- Leg 3 (G-655 p3 wake class c): spawn E3 with a FOREIGN AI
         -- lease held, so the stock lease-fail path arms the
         -- lease_listener (item_search.lua:130-141); then release and
         -- require the lease-release wake on the same retained handle.
         -- R164 lesson: verify the lease actually HOLDS against the
         -- searching citizen, or the found delivery sails through and
         -- the later PASS mis-attributes a plain new-entity wake.
         local okL, errL = pcall(function()
            local e3 = radiant.entities.create_entity(URI, { owner = 'player_1' })
            marked[e3:get_id()] = true
            local holder = radiant.entities.create_entity('stonehearth:decoration:wooden_wall_lantern', { owner = 'player_1' })
            local lease = stonehearth.ai:acquire_ai_lease(e3, holder)
            local blocks = stonehearth.ai:can_acquire_ai_lease(e3, cit)
            log:always('V451CELL leg3 lease-status acquire=%s cit_can_acquire=%s',
               tostring(lease), tostring(blocks))
            assert(lease, 'acquire_ai_lease gav nil')
            assert(blocks == false, 'leasen blockerar inte medborgaren -- benet vore ogiltigt')
            local loc = radiant.entities.get_world_grid_location(cit)
            radiant.terrain.place_entity(e3,
               radiant.terrain.get_point_on_terrain(_radiant.csg.Point3(loc.x + 3, loc.y, loc.z + 3)))
            spawned = e3
            _c.lease_holder = holder
         end)
         if okL then
            _c.base_found = _c.found
            phase = 'lease_armed'
            checks = 0
            log:always('V451CELL leg3 armerad (E3 med verifierat frammande lease placerad)')
         else
            log:always('V451CELL leg3 FAIL arm err=%s', tostring(errL))
            done = true
         end
      elseif phase == 'lease_armed' then
         -- Give the search a few windows to FIND E3 and hit the
         -- lease-fail path (any found_cb here means the lease did NOT
         -- block -- abort the leg as invalid), then release.
         if _c.found > (_c.base_found or 0) then
            log:always('V451CELL leg3 OGILTIGT (found kom TROTS lease -- blockerade inte)')
            done = true
         elseif checks >= 6 then
            _c.base_found = _c.found
            pcall(function()
               stonehearth.ai:release_ai_lease(spawned, _c.lease_holder)
            end)
            phase = 'lease_wake'
            checks = 0
            log:always('V451CELL leg3 lease slappt (vantar wake; baseline=%d)', _c.base_found)
         end
      elseif phase == 'lease_wake' then
         if _c.found > (_c.base_found or 0) then
            _c.lease_found = _c.found - _c.base_found
            log:always('V451CELL leg3_lease PASS (lease-release vackte handtaget)')
            -- Leg 5 (stop/destroy): destroy the handle, remove E3,
            -- spawn E6 -- a destroyed handle must stay silent.
            pcall(function()
               if spawned then radiant.entities.destroy_entity(spawned) end
               spawned = nil
            end)
            handle.destroy()
            handle = nil
            spawned = spawn_near()
            _c.base_found = _c.found
            phase = 'destroyed_silent'
            checks = 0
            log:always('V451CELL leg5 armerad (handle destroyat, E6 spawnad)')
         elseif checks >= 40 then
            log:always('V451CELL leg3_lease FAIL (ingen wake efter lease-release)')
            done = true
         end
      elseif phase == 'destroyed_silent' then
         if _c.found > (_c.base_found or 0) then
            log:always('V451CELL leg5_destroy FAIL (leverans till destroyat handle!)')
            done = true
         elseif checks >= 8 then
            log:always('V451CELL leg5_destroy PASS (destroyat handle tyst)')
            pcall(function()
               if spawned then radiant.entities.destroy_entity(spawned) end
               spawned = nil
            end)
            -- Leg 6 (topology): wall ring around E5, search C must
            -- EXHAUST (positive control that it ran and found nothing
            -- reachable), then a doorway must deliver the reappraise
            -- wake on the retained handle.
            local okT, errT = pcall(function()
               local loc = radiant.entities.get_world_grid_location(cit)
               local cx, cz = loc.x + 6, loc.z + 6
               local ground = radiant.terrain.get_point_on_terrain(
                  _radiant.csg.Point3(cx, loc.y, cz))
               -- add_point requires a block tag; clone the tag of the
               -- solid block right under the ground point.
               local tag = radiant.terrain.get_block_tag_at(
                  _radiant.csg.Point3(ground.x, ground.y - 1, ground.z))
               assert(tag ~= nil, 'ingen terrangtagg under ringpunkten')
               -- R170 lesson: a single base height leaves step-up gaps
               -- on sloped ground. Build each wall column from ITS OWN
               -- terrain height, three blocks tall.
               _c.ring = {}
               for dx = -2, 2 do
                  for dz = -2, 2 do
                     if math.abs(dx) == 2 or math.abs(dz) == 2 then
                        local col = radiant.terrain.get_point_on_terrain(
                           _radiant.csg.Point3(cx + dx, ground.y, cz + dz))
                        local is_door = (dx == -2 and dz == 0)
                        if is_door then _c.door = {} end
                        for dy = 0, 2 do
                           local p = _radiant.csg.Point3(col.x, col.y + dy, col.z)
                           radiant.terrain.add_point(p, tag)
                           _c.ring[#_c.ring + 1] = p
                           if is_door then _c.door[#_c.door + 1] = p end
                        end
                     end
                  end
               end
               local e5 = radiant.entities.create_entity(URI, { owner = 'player_1' })
               marked[e5:get_id()] = true
               radiant.terrain.place_entity(e5, ground)
               spawned = e5
            end)
            if okT then
               -- R171 lesson: topology coloring is ASYNCHRONOUS (the
               -- same rasp the REACHFLIP finding named) -- a search
               -- started immediately after the wall sees the OLD
               -- topology. Let the colorer settle before search C.
               pcall(function()
                  log:always('V451CELL leg6 ring klar; E5 pos=%s',
                     tostring(radiant.entities.get_world_grid_location(spawned)))
               end)
               phase = 'ring_settle'
               checks = 0
            else
               log:always('V451CELL leg6 FAIL arm err=%s', tostring(errT))
               done = true
            end
         end
      elseif phase == 'ring_settle' then
         if checks >= 4 then
            _c.base_exhausted = _c.exhausted
            _c.base_found = _c.found
            handle = make_search('C')
            phase = 'ring_exhaust'
            checks = 0
            log:always('V451CELL leg6 armerad (topologi satt; sokning C startad)')
         end
      elseif phase == 'ring_exhaust' then
         if _c.found > (_c.base_found or 0) then
            log:always('V451CELL leg6 OGILTIGT (E5 levererades TROTS ring -- muren blockerar inte)')
            done = true
         elseif _c.exhausted > (_c.base_exhausted or 0) then
            log:always('V451CELL leg6 positiv kontroll PASS (C exhaustade mot inringad E5)')
            -- G-658 p3: explicit no-mutation window BEFORE the door
            -- opens -- no found callback may arrive while nothing
            -- changes.
            _c.base_found = _c.found
            phase = 'ring_hold'
            checks = 0
            log:always('V451CELL leg6 no-mutation-fonster startat')
         elseif checks >= 20 then
            log:always('V451CELL leg6 FAIL (C varken exhaustade eller levererade)')
            done = true
         end
      elseif phase == 'ring_hold' then
         if _c.found > (_c.base_found or 0) then
            log:always('V451CELL leg6b_nomutation FAIL (found under stilla fonster)')
            done = true
         elseif checks >= 8 then
            log:always('V451CELL leg6b_nomutation PASS (8 tysta checks utan mutation)')
            pcall(function()
               for _, p in ipairs(_c.door or {}) do
                  radiant.terrain.subtract_point(p)
               end
            end)
            _c.base_found = _c.found
            phase = 'ring_open'
            checks = 0
            log:always('V451CELL leg6 dorroppning gjord (vantar reappraise-wake)')
         end
      elseif phase == 'ring_open' then
         if _c.found > (_c.base_found or 0) then
            log:always('V451CELL leg6_topology PASS (muroppning vackte handtaget)')
            done = true
         elseif checks >= 40 then
            log:always('V451CELL leg6_topology FAIL (ingen wake efter oppning)')
            done = true
         end
      end
      if done then
         log:always('V451CELL FINAL exhausted=%d found=%d lease_found=%d',
            _c.exhausted, _c.found, _c.lease_found)
         pcall(function()
            if spawned then radiant.entities.destroy_entity(spawned) end
            if _c.lease_holder then radiant.entities.destroy_entity(_c.lease_holder) end
            if handle then handle.destroy() end
            -- Remove any remaining ring terrain (idempotent cleanup).
            if _c.ring then
               for _, p in ipairs(_c.ring) do
                  pcall(function() radiant.terrain.subtract_point(p) end)
               end
            end
         end)
         iv:destroy()
      end
   end)
   -- Silence unused-warning surfaces we intentionally keep for leg 3
   -- (lease) which lands in the follow-up form once legs 1-2/4 answer
   -- the existential wake question.
   local _ = lease_taken
end

function V451CELL.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v451_cell', false) ~= true then
      return
   end
   radiant.events.listen_once(radiant, 'aoc:benchmark:world_ready', function()
      local ok, err = pcall(_run)
      if not ok then
         log:always('V451CELL FAIL korfel=%s', tostring(err))
      end
   end)
   log:always('PATCH v451_cell ARMED (waiting for world_ready)')
end

return V451CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file c8167572
