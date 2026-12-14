-- Village throughput counters used to normalize benchmark cost.
-- Event-backed counters track crafts, harvests, and completed buildings;
-- region snapshots track mined and built voxels.

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('bench'))

local WorkCounters = {}

local _listeners = {}   -- radiant listener handles ({destroy=fn}, events.lua:216-222)
local _crafts = 0
local _harvests = 0
local _completed_buildings = 0
local _mining = {}      -- [zone_id]     = { zone = entity, initial = voxels }
local _buildings = {}   -- [building_id] = { entity = e,   baseline = voxels }
local _subscribed = {}  -- [citizen_id]  = true, guards double-subscription
local _installed = false

local function _sum_built_blocks(building_entity)
   local bc = building_entity:get_component('stonehearth:build2:building')
   if not bc then
      return 0
   end
   local total = 0
   -- get_all_structures returns a plain { building_id -> structure entity } table.
   for _, s_ent in pairs(bc:get_all_structures()) do
      if s_ent and s_ent:is_valid() then
         local sc = s_ent:get_component('stonehearth:build2:structure')
         if sc then
            total = total + sc:get_current_color_region():get_area()
         end
      end
   end
   return total
end

local function _mining_remaining(zone)
   if not zone or not zone:is_valid() then
      return 0   -- fully mined zones destroy their own entity
   end
   local comp = zone:get_component('stonehearth:mining_zone')
   if not comp then
      return 0
   end
   local boxed = comp:get_region()   -- boxed region, zone-local coords
   local origin = radiant.entities.get_world_grid_location(zone)
   if not boxed or not origin then
      return 0
   end
   return radiant.terrain.intersect_region(boxed:get():translated(origin)):get_area()
end

-- Explicit status contract: returns true when the citizen is already
-- covered or no longer a valid target (both are healthy no-ops), and
-- false, err ONLY when a mandatory listener could not be created.
local function _listen_on_citizen(citizen)
   -- listen() on a destroyed entity keys to nil and errors (events.lua:145-148)
   if not citizen or not citizen:is_valid() or _subscribed[citizen:get_id()] then
      return true
   end
   -- Commit the subscription flag only after both listeners exist.
   -- Roll back the first listener if the second registration fails.
   -- V301-EXEMPT: Failures are reported through the owning result channel.
   local ok1, h1 = pcall(radiant.events.listen, citizen, 'stonehearth:crafter:craft_item',
      function()
         _crafts = _crafts + 1
      end)
   if not ok1 then
      log:always('WORKCOUNTERS listen(craft) failed: %s', tostring(h1))
      return false, h1
   end
   -- V301-EXEMPT: Failures are reported through the owning result channel.
   local ok2, h2 = pcall(radiant.events.listen, citizen, 'stonehearth:harvest_one_crop',
      function()
         -- ACE may reset e.crop_uri, so count the event rather than its payload.
         _harvests = _harvests + 1
      end)
   if not ok2 then
      -- V301-EXEMPT: rollback of a just-created handle; the failure
      -- itself is logged on the next line.
      pcall(function() h1:destroy() end)
      log:always('WORKCOUNTERS listen(harvest) failed; craft listener rolled back: %s', tostring(h2))
      return false, h2
   end
   table.insert(_listeners, h1)
   table.insert(_listeners, h2)
   _subscribed[citizen:get_id()] = true
   return true
end

-- Same explicit status contract as _listen_on_citizen.
function WorkCounters.register_building(b)
   if not b or not b:is_valid() or _buildings[b:get_id()] then
      return true
   end
   local entry = { entity = b, baseline = _sum_built_blocks(b), last = 0 }
   -- Publish the entry only after listener registration succeeds.
   -- V301-EXEMPT: Failures are reported through the owning result channel.
   local ok, h = pcall(radiant.events.listen, b, 'stonehearth:build2:building_complete',
      function()
         _completed_buildings = _completed_buildings + 1
         -- Snapshot the completed block count before the house treadmill
         -- destroys the building entity.
         if b:is_valid() then
            entry.last = math.max(0, _sum_built_blocks(b) - entry.baseline)
         end
      end)
   if not ok then
      log:always('WORKCOUNTERS listen(building_complete) failed: %s', tostring(h))
      return false, h
   end
   table.insert(_listeners, h)
   _buildings[b:get_id()] = entry
   return true
end

function WorkCounters.register_mining_zone(zone)
   if zone and zone:is_valid() and not _mining[zone:get_id()] then
      _mining[zone:get_id()] = { zone = zone, initial = _mining_remaining(zone) }
   end
end

-- Healthy only after the complete installation succeeds.
local _healthy = false

-- Exactly one population listener across retries.
local _pop_listener = nil

function WorkCounters.install(player_id)
   if _installed then
      return
   end

   local complete = true
   local first_err = nil
   local function note(ok, err)
      if not ok then
         complete = false
         first_err = first_err or err
      end
   end

   -- Keep installation retryable until every listener and census step
   -- succeeds; succeeded subscriptions and baselines are idempotent and
   -- are NEVER rolled back (they may hold already-measured work).
   local ok, err = pcall(function()
      -- Citizens are stored in a number map and must be traversed with :each().
      local pop = stonehearth.population:get_population(player_id)
      if not pop then
         -- A missing population is a FAILED install, never a healthy no-op.
         complete = false
         first_err = 'population missing for ' .. tostring(player_id)
         return
      end
      for _, citizen in pop:get_citizens():each() do
         note(_listen_on_citizen(citizen))
      end
      -- Roster changes fire on the population controller. Exactly one
      -- listener, kept across retries.
      if not _pop_listener then
         _pop_listener = radiant.events.listen(pop, 'stonehearth:population:citizen_count_changed',
            function()
               for _, citizen in pop:get_citizens():each() do
                  local ok_c, err_c = _listen_on_citizen(citizen)
                  if not ok_c then
                     -- A missed subscription silently under-counts work:
                     -- drop BOTH flags so autoinstall completes the gap.
                     _healthy = false
                     _installed = false
                     log:always('WORKCOUNTERS roster subscribe FAILED health=broken err=%s', tostring(err_c))
                  end
               end
            end)
         table.insert(_listeners, _pop_listener)
      end

      -- Register buildings that existed before the counters were installed.
      for _, b in stonehearth.building:get_buildings():each() do
         note(WorkCounters.register_building(b))
      end
   end)
   if not ok then
      complete = false
      first_err = first_err or err
   end

   if complete then
      _installed = true
      _healthy = true
      log:always('BENCH work_counters installed health=ok')
   else
      -- Partial: leave both flags down so the next autoinstall fills
      -- only the gaps; nothing succeeded is rolled back.
      _installed = false
      _healthy = false
      log:always('BENCH work_counters INSTALL INCOMPLETE health=broken err=%s', tostring(first_err))
   end
end

-- Unhealthy counters must invalidate throughput normalization.
function WorkCounters.is_healthy()
   return _healthy == true
end

-- Save diagnostics install these counters lazily so cost can be normalized
-- against completed work outside the benchmark world as well.
local _autotried = 0

function WorkCounters.try_autoinstall()
   if _installed or _autotried > 40 then
      return
   end
   _autotried = _autotried + 1

   -- V301-EXEMPT: Failures are reported through the owning result channel.
   local ok = pcall(function()
      local pops = stonehearth.population:get_non_npc_populations()
      if type(pops) ~= 'table' then
         return
      end
      -- Use the first populated non-NPC town; the selected player is logged.
      for player_id, pop in pairs(pops) do
         local citizens = pop:get_citizens()
         if citizens and citizens:get_size() > 0 then
            WorkCounters.install(player_id)
            log:always('BENCH work_counters AUTOINSTALL player=%s citizens=%d health=%s',
               tostring(player_id), citizens:get_size(), tostring(_healthy))
            -- Publish work alongside engine counters for normalized analysis.
            -- V301-EXEMPT: Failures are reported through the owning result channel.
            pcall(function()
               local PC = require 'lib.perf_counters'
               if type(PC.register_fn) == 'function' then
                  PC.register_fn('work', WorkCounters.get)
               end
            end)
            return
         end
      end
   end)
   if not ok and _autotried == 40 then
      log:always('BENCH work_counters autoinstall stopped after %d attempts', _autotried)
   end
end

function WorkCounters.get()
   local mined = 0
   for _, entry in pairs(_mining) do
      -- Clamp zones whose designation grows after a mid-window merge.
      mined = mined + math.max(0, entry.initial - _mining_remaining(entry.zone))
   end
   local built = 0
   for _, entry in pairs(_buildings) do
      local e = entry.entity
      if e and e:is_valid() then
         -- Clamp regions reduced by remove_blocks during construction.
         entry.last = math.max(0, _sum_built_blocks(e) - entry.baseline)
         built = built + entry.last
      else
         -- Retain the completion snapshot after treadmill teardown.
         built = built + (entry.last or 0)
      end
   end
   return {
      crafts = _crafts,                            -- event-driven (async, <=1 gameloop lag)
      harvests = _harvests,                        -- event-driven
      mined = mined,                               -- polled voxels
      built = built,                               -- polled voxels
      buildings_completed = _completed_buildings,  -- event-driven
   }
end

-- Read-only introspection for the V-025 fault fixture.
function WorkCounters.debug_state()
   local subs = 0
   for _ in pairs(_subscribed) do subs = subs + 1 end
   local mines = 0
   for _ in pairs(_mining) do mines = mines + 1 end
   local builds = 0
   for _ in pairs(_buildings) do builds = builds + 1 end
   return {
      listeners = #_listeners, subscribed = subs,
      mining = mines, buildings = builds,
      installed = _installed, healthy = _healthy,
   }
end

-- Test hook: forget one citizen's subscription WITHOUT touching its
-- live handles, so a roster pass can be forced to re-subscribe (and
-- fail under an injected listen error). Fixture-only.
function WorkCounters.test_forget_subscription(citizen_id)
   _subscribed[citizen_id] = nil
end

function WorkCounters.uninstall()
   -- Per-handle fail-closed: one bad handle must not strand the rest.
   for _, handle in ipairs(_listeners) do
      local ok = pcall(function() handle:destroy() end)
      if not ok then
         log:always('WORKCOUNTERS uninstall: handle destroy failed')
      end
   end
   _listeners = {}
   _pop_listener = nil
   _mining = {}
   _buildings = {}
   _subscribed = {}
   _crafts = 0
   _harvests = 0
   _completed_buildings = 0
   _installed = false
   _healthy = false
   _autotried = 0
end

return WorkCounters
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 476d1ae5
