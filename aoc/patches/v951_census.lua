--[[
   V-951 read-only census (gate v951_census, default off; server; no product change): where a hungry citizen's time
   goes between "ready to eat" and the end of the meal, in game seconds (gs; 3600 per game hour):
     ready   stonehearth:entity:looking_for_food (ACE Eat:_mark_ready: hunger reached the eat-now threshold)
     pick    get_food_from_container_adjacent:run starts (the citizen stands at the food and takes a serving)
     eat     eat_item:run starts (seated on a chair or the ground), and its end
     redos   marked_unready / stopped_looking_for_food before the meal (the food search was dropped and redone)
   Split: ready->pick (search, finishing the current task, walking to the food), pick->eat (serving effect, walking to a
   seat, sitting down; with the walk distance), eat (the meal itself, the intended part). One V951MEAL row per finished
   meal while the first 60 last; every 60 real seconds one V951SUM row. The wait is split into the time asleep (between
   SleepinessObserver start_sleeping and finish_sleeping) and awake; unready = ACE's hour/weather reconsider, stopped =
   the meal chain started and stopped before eating.
]]

local V951 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v951'))
local _installed = false
local _c = { meals = 0, wait_s = 0, wait_max = 0, pick_s = 0, seat_s = 0, seat_max = 0, walk = 0, meal_s = 0, redos = 0,
   chair = 0, ground = 0, rows = 0, unmatched = 0,
   awake_wait = 0, slept_wait = 0, awake_long = 0, asleep_at_ready = 0, stopped = 0, unready = 0,
   stop_threshold = 0, stop_abort = 0, stop_rows = 0, readies = 0, last_wait = 0, last_wait_max = 0,
   arrive_total = 0, arrive_empty = 0, search_starts = 0, target_gone = 0 }
local _stop_keys = {}   -- what citizens do right after an aborted meal chain -> count
V951.counters = _c
local _st = {}   -- citizen id -> false | { ready, redos, pick, pick_loc }

local function now() return stonehearth.calendar:get_elapsed_time() end   -- game seconds (9 ticks each; 1 game hour = 3600)

local function _asleep(cit)
   local o = radiant.entities.get_observer(cit, 'stonehearth:observers:sleepiness')
   return o and o:is_asleep() and 1 or 0
end

local function _watch(cit)
   local id = cit:get_id()
   if _st[id] ~= nil then return end
   _st[id] = false
   radiant.events.listen(cit, 'stonehearth:entity:looking_for_food', function()
      if not _st[id] then
         _st[id] = { ready = now(), redos = 0, unready = 0, stopped = 0, slept = 0, asleep = _asleep(cit), readies = 1, last_ready = now() }
      else
         _st[id].readies = _st[id].readies + 1
         _st[id].last_ready = now()
      end
   end)
   radiant.events.listen(cit, 'stonehearth_ace:entity:looking_for_food:marked_unready', function()
      local s = _st[id]
      if s then s.redos = s.redos + 1; s.unready = s.unready + 1 end
   end)
   -- Eat:stop: the meal chain had started and stopped (preempted or failed) before eating
   -- the same event comes from Eat:stop (the chain had started and stopped) and from _mark_unready (hunger fell below
   -- the eat-now threshold, which rises outside meal times): told apart by hunger against the threshold, with what
   -- the citizen does instead (its AI status text) and whether it sleeps
   radiant.events.listen(cit, 'stonehearth:entity:stopped_looking_for_food', function()
      local s = _st[id]
      if not s then return end
      s.redos = s.redos + 1
      s.stopped = s.stopped + 1
      pcall(function()
         local cons = cit:get_component('stonehearth:consumption')
         local below = cons and cons:get_hunger_score() < cons:get_min_hunger_to_eat_now()
         local ai = cit:get_component('stonehearth:ai')
         local key = tostring(ai and ai:get_status_text_key() or '?'):gsub('^stonehearth:ai%.actions%.status_text%.', '')
         if below then
            _c.stop_threshold = _c.stop_threshold + 1
         else
            _c.stop_abort = _c.stop_abort + 1
            _stop_keys[key] = (_stop_keys[key] or 0) + 1
            if _c.stop_rows < 40 then
               _c.stop_rows = _c.stop_rows + 1
               log:always('V951STOP citizen=%d hunger=%.1f eat_now=%.1f asleep=%d doing=%s', id, cons:get_hunger_score(),
                  cons:get_min_hunger_to_eat_now(), _asleep(cit), key)
            end
         end
      end)
   end)
end

local function _wrap_sleep()
   local SO = radiant.mods.require('stonehearth.ai.observers.sleepiness_observer')
   assert(type(SO) == 'table' and type(SO.finish_sleeping) == 'function', 'SleepinessObserver.finish_sleeping missing')
   -- only finish_sleeping is wrapped (V-568 pins the live start_sleeping); the sleep's start is the observer's own
   -- saved started_sleeping_time, which also covers a sleep resumed after the load
   local o_finish = SO.finish_sleeping
   SO.finish_sleeping = function(self, ...)
      pcall(function()
         local e = self._sv.entity
         local id = e and e:is_valid() and e:get_id()
         local a = self._sv.started_sleeping_time
         local s = id and _st[id]
         if s and a then s.slept = s.slept + math.max(0, now() - math.max(a, s.ready)) end
      end)
      return o_finish(self, ...)
   end
end

-- ACE's Eat.stop (eat_action.lua:62-64) runs for every started chain, finished or not, and only then triggers the
-- async stopped event the listener above classifies. Read synchronously: whether the chain had picked food or eaten,
-- what the citizen carries, hunger against the eat-now threshold, and the AI's status text; at most 40 rows plus counts.
local _sync = { stops = 0, after_meal = 0, before_pick = 0, after_pick = 0, carrying_food = 0, hungry = 0, rows = 0 }
V951.sync = _sync
local function _wrap_eat_stop()
   local f = radiant.mods.load_script('stonehearth:actions:eat')
   local base = type(f) == 'table' and rawget(f, '_base_action')
   assert(type(base) == 'table' and type(base.stop) == 'function', 'Eat base action missing')
   local o_stop = base.stop
   base.stop = function(self, ai, entity, args)
      pcall(function()
         local id = entity:get_id()
         local s = _st[id]
         _sync.stops = _sync.stops + 1
         local stage = (not s) and 'after_meal' or (s.pick and 'after_pick' or 'before_pick')
         _sync[stage] = _sync[stage] + 1
         local cb = entity:get_component('stonehearth:carry_block')
         local carried = cb and cb:get_carrying()
         local food = carried and carried:is_valid() and radiant.entities.get_entity_data(carried, 'stonehearth:food') and 1 or 0
         if food == 1 then _sync.carrying_food = _sync.carrying_food + 1 end
         local cons = entity:get_component('stonehearth:consumption')
         local h, t = cons and cons:get_hunger_score() or -1, cons and cons:get_min_hunger_to_eat_now() or -1
         if h >= t then _sync.hungry = _sync.hungry + 1 end
         if stage ~= 'after_meal' and _sync.rows < 40 then
            _sync.rows = _sync.rows + 1
            local aic = entity:get_component('stonehearth:ai')
            local key = tostring(aic and aic:get_status_text_key() or '?'):gsub('^stonehearth:ai%.actions%.status_text%.', '')
            log:always('V951STOPSYNC citizen=%d stage=%s started=%s ready=%s hunger=%.2f eat_now=%.2f carrying=%s food=%d status=%s',
               id, stage, tostring(self._started), tostring(self._ready), h, t, carried and tostring(carried:get_uri()) or '-', food, key)
         end
      end)
      return o_stop(self, ai, entity, args)
   end
end

local function _install()
   _wrap_eat_stop()
   local EatItem = radiant.mods.require('stonehearth.ai.actions.eat_item_action')
   local Adj = radiant.mods.require('stonehearth.ai.actions.get_food_from_container_adjacent')
   assert(type(EatItem) == 'table' and type(EatItem.run) == 'function', 'EatItem.run missing')
   assert(type(Adj) == 'table' and type(Adj.run) == 'function', 'GetFoodFromContainerAdjacent.run missing')
   _wrap_sleep()
   local old_adj = Adj.run
   Adj.run = function(self, ai, entity, args)
      pcall(function()
         local s = _st[entity:get_id()]
         if s then s.pick = now(); s.pick_loc = radiant.entities.get_world_grid_location(entity) end
         -- the citizen reached a container whose servings are gone (another citizen took the last one)
         _c.arrive_total = _c.arrive_total + 1
         local c = args.container
         local cd = c and c:is_valid() and radiant.entities.get_entity_data(c, 'stonehearth:food_container')
         local sc = c and c:is_valid() and c:get_component('stonehearth:stacks')
         if not cd or (sc and sc:get_stacks() < (cd.stacks_per_serving or 1)) then _c.arrive_empty = _c.arrive_empty + 1 end
      end)
      return old_adj(self, ai, entity, args)
   end
   -- the food search's chosen target is no longer valid when the chain starts (ACE find_best start aborts)
   local FB = radiant.mods.require('stonehearth.ai.actions.find_best_reachable_entity_by_type')
   if type(FB) == 'table' and type(FB.start) == 'function' then
      local old_fb = FB.start
      FB.start = function(self, ai, entity, args)
         pcall(function()
            local d = args and args.description
            if d == 'food container filter' or d == 'find path to food container' then
               _c.search_starts = _c.search_starts + 1
               local r = self._result
               if not radiant.entities.exists(r) or not args.filter_fn(r) then _c.target_gone = _c.target_gone + 1 end
            end
         end)
         return old_fb(self, ai, entity, args)
      end
   end   local old_run = EatItem.run
   EatItem.run = function(self, ai, entity, args)
      local t0 = now()
      local id = entity:get_id()
      local at = radiant.entities.get_world_grid_location(entity)
      local r = { old_run(self, ai, entity, args) }
      pcall(function()
         local t1 = now()
         local s = _st[id]
         _c.meals = _c.meals + 1
         _c.meal_s = _c.meal_s + (t1 - t0)
         local parent = radiant.entities.get_parent(entity)
         local chair = parent and radiant.entities.get_entity_data(parent, 'stonehearth:chair') and 1 or 0
         if chair == 1 then _c.chair = _c.chair + 1 else _c.ground = _c.ground + 1 end
         local wait, pick, seat, walk = -1, -1, -1, -1
         if s then
            wait = t0 - s.ready
            _c.wait_s = _c.wait_s + wait
            if wait > _c.wait_max then _c.wait_max = wait end
            _c.redos = _c.redos + s.redos
            if s.pick then
               pick = s.pick - s.ready
               seat = t0 - s.pick
               _c.pick_s = _c.pick_s + pick
               _c.seat_s = _c.seat_s + seat
               if seat > _c.seat_max then _c.seat_max = seat end
               if s.pick_loc and at then
                  walk = s.pick_loc:distance_to(at)
                  _c.walk = _c.walk + walk
               end
            end
         else
            _c.unmatched = _c.unmatched + 1
         end
         local slept = s and s.slept or 0
         if s and pick >= 0 then
            local awake = pick - slept
            _c.awake_wait = _c.awake_wait + awake
            _c.slept_wait = _c.slept_wait + slept
            if awake > 5000 then _c.awake_long = _c.awake_long + 1 end
            if s.asleep == 1 then _c.asleep_at_ready = _c.asleep_at_ready + 1 end
            _c.stopped = _c.stopped + s.stopped
            _c.unready = _c.unready + s.unready
            _c.readies = _c.readies + (s.readies or 1)
            if s.pick and s.last_ready and s.pick >= s.last_ready then
               local lw = s.pick - s.last_ready
               _c.last_wait = _c.last_wait + lw
               if lw > _c.last_wait_max then _c.last_wait_max = lw end
            end
         end
         if _c.rows < 60 then
            _c.rows = _c.rows + 1
            log:always('V951MEAL citizen=%d ready_to_pick_gs=%.0f slept_gs=%.0f pick_to_eat_gs=%.0f seat_walk=%.1f meal_gs=%.0f asleep_at_ready=%d unready=%d stopped=%d chair=%d',
               id, pick, slept, seat, walk, t1 - t0, s and s.asleep or -1, s and s.unready or 0, s and s.stopped or 0, chair)
         end
         _st[id] = false
      end)
      return unpack(r)
   end
   radiant.events.listen(radiant, 'aoc:benchmark:world_ready', function()
      for _, pop in pairs(stonehearth.population:get_all_populations()) do
         if not pop:is_npc() then
            for _, cit in pop:get_citizens():each() do pcall(_watch, cit) end
         end
      end
   end)
   radiant.set_realtime_interval('aoc v951 census', 60000, function()
      pcall(function()
         local m = math.max(1, _c.meals)
         log:always('V951SUM meals=%d chair=%d ground=%d unmatched=%d ready_to_pick_mean_gs=%.0f awake_wait_mean_gs=%.0f slept_wait_mean_gs=%.0f awake_long=%d asleep_at_ready=%d wait_max_gs=%.0f pick_to_eat_mean_gs=%.0f pick_to_eat_max_gs=%.0f seat_walk_mean=%.1f meal_mean_gs=%.0f unready=%d stopped=%d',
            _c.meals, _c.chair, _c.ground, _c.unmatched, _c.pick_s / m, _c.awake_wait / m, _c.slept_wait / m, _c.awake_long,
            _c.asleep_at_ready, _c.wait_max, _c.seat_s / m, _c.seat_max, _c.walk / m, _c.meal_s / m, _c.unready, _c.stopped)
         local keys = {}
         for k, n in pairs(_stop_keys) do keys[#keys + 1] = k .. '=' .. n end
         table.sort(keys)
         log:always('V951SYNCSUM stops=%d after_meal=%d before_pick=%d after_pick=%d carrying_food=%d hungry=%d',
            _sync.stops, _sync.after_meal, _sync.before_pick, _sync.after_pick, _sync.carrying_food, _sync.hungry)
         log:always('V951STOPSUM below_threshold=%d aborted=%d readies=%d last_ready_to_pick_mean_gs=%.0f last_ready_to_pick_max_gs=%.0f food_search_starts=%d target_gone_at_start=%d arrivals=%d arrived_empty=%d doing_after_abort=[%s]', _c.stop_threshold, _c.stop_abort, _c.readies, _c.last_wait / m, _c.last_wait_max, _c.search_starts, _c.target_gone, _c.arrive_total, _c.arrive_empty, table.concat(keys, ' '))
      end)
   end)
end

function V951.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v951_census', false) ~= true then return end
   local ok, err = pcall(_install)
   log:always('PATCH v951_census %s', ok and 'INSTALLED (read-only: ready, pick-up, seat and meal times per eaten meal)'
      or ('SKIPPED err=' .. tostring(err)))
end

return V951
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file d3f97863
