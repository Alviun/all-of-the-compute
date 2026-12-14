--[[
   V-217 census-before-fix (G-557). Two gates, default OFF:

     v217_census   record-only counters over the task-cross-product
                   surfaces: TaskFeeder._feed attempts (transform
                   split out via each feeder's real activity), and
                   actually injected/removed TaskActions on the AI
                   component, walls on the raw clock. The feed wrap
                   sits on TOP of whatever chain is live (stock,
                   v591/v060, v078, v590) -- attribution is by count,
                   not by body, and the top owner is logged once.
     v217_scale    the well-scaling fixture (DISPOSABLE bench worlds
                   only): an own NPC town staged through G-557's
                   matrix -- wells 0/1/10/50/200 at 1 worker, then
                   workers 4 and 8 at 200 wells -- with a census row
                   per stage. Reuses v078_2pfixture's proven carrier
                   (simple water well: worker/carpenter requirement,
                   missing ingredient, so every task stays alive).

   Run twice on frozen bytes: --mods.aoc.v078_fix=false and =true
   (G-557's both-modes requirement). start-thinks and winner/fallback
   are NOT measurable from Lua (C++ ActionIndex) and stay named as the
   row's remaining legs.
]]

local V217 = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v217'))
local _installed = false

local _c = { feed_attempts = 0, feed_transform = 0,
             ta_adds = 0, ta_removes = 0,
             add_wall_s = 0, remove_wall_s = 0,
             feeders = 0, err = 0 }

local _clock, _clock_name = nil, 'none'

local TRANSFORM_ACTS = {
   ['stonehearth_ace:transform_entity'] = true,
   ['stonehearth_ace:transform_entity_with_ingredient'] = true,
}

local function _us(s) return math.floor(s * 1000000 + 0.5) end

local function _row(tag, wells, workers)
   log:always('V217CENSUS %s wells=%d workers=%d feed_attempts=%d feed_transform=%d ta_adds=%d ta_removes=%d add_wall_us=%d remove_wall_us=%d feeders=%d err=%d',
      tag, wells or -1, workers or -1, _c.feed_attempts, _c.feed_transform,
      _c.ta_adds, _c.ta_removes, _us(_c.add_wall_s), _us(_c.remove_wall_s),
      _c.feeders, _c.err)
end

local function _install_census()
   local ok = pcall(function()
      local SP = require 'lib.sub_profiler'
      local now, name = SP.pick_clock()
      if now then _clock, _clock_name = now, name end
   end)
   if not ok then _clock, _clock_name = nil, 'none' end
   assert(_clock, 'no raw clock')

   local TF = radiant.mods.require('stonehearth.services.server.tasks.task_feeder')
   local AC = radiant.mods.require('stonehearth.components.ai.ai_component')
   assert(type(TF) == 'table' and type(AC) == 'table', 'task/ai-klasser saknas')
   assert(rawget(TF, '_sperf_v217c') == nil, 'already censused')
   assert(type(AC.add_custom_action) == 'function'
      and type(AC.remove_custom_action) == 'function', 'custom_action-ytor saknas')
   TF._sperf_v217c = true

   local seen_feeders = setmetatable({}, { __mode = 'k' })
   local transform_actions = setmetatable({}, { __mode = 'k' })
   V217._transform_actions = transform_actions

   local top = debug.getinfo(TF._feed, 'S')
   log:always('PATCH v217_census INSTALLED (feed-top=%s:%d; clock=%s)',
      tostring(top.short_src), top.linedefined or -1, _clock_name)

   local old_feed = TF._feed
   TF._feed = function(self, worker, ...)
      _c.feed_attempts = _c.feed_attempts + 1
      pcall(function()
         if not seen_feeders[self] then
            seen_feeders[self] = true
            _c.feeders = _c.feeders + 1
         end
         local task = self._task
         local act = task and type(task.get_activity) == 'function'
            and task:get_activity()
         if act and TRANSFORM_ACTS[act] then
            _c.feed_transform = _c.feed_transform + 1
            if self._task_action ~= nil then
               transform_actions[self._task_action] = true
            end
         end
      end)
      return old_feed(self, worker, ...)
   end

   local old_add = AC.add_custom_action
   AC.add_custom_action = function(self, action, ...)
      if action ~= nil and transform_actions[action] then
         local t0 = _clock()
         local r = { old_add(self, action, ...) }
         _c.add_wall_s = _c.add_wall_s + (_clock() - t0)
         _c.ta_adds = _c.ta_adds + 1
         return unpack(r)
      end
      return old_add(self, action, ...)
   end

   local old_remove = AC.remove_custom_action
   AC.remove_custom_action = function(self, action, ...)
      if action ~= nil and transform_actions[action] then
         local t0 = _clock()
         local r = { old_remove(self, action, ...) }
         _c.remove_wall_s = _c.remove_wall_s + (_clock() - t0)
         _c.ta_removes = _c.ta_removes + 1
         return unpack(r)
      end
      return old_remove(self, action, ...)
   end

   _row('SUMMARY', 0, 0)
   radiant.events.listen_once(radiant, 'aoc:benchmark:complete', function()
      _row('FINAL', -1, -1)
   end)
end

--------------------------------------------------------------------
-- Scaling fixture (gate v217_scale). Own NPC town; wells staged in
-- batches so the game loop is never starved; a census row per stage.
--------------------------------------------------------------------
local KINGDOM = 'stonehearth:kingdoms:ascendancy'
local PID = 'v217_fx'
local WELL_URI = 'stonehearth_ace:construction:simple:water_well'
local WELL_OPTION = 'wooden_well'

local _wells = {}
local _workers = {}

local function _mk_worker(x, z)
   local pop = stonehearth.population:get_population(PID)
   assert(pop, 'ingen population for ' .. PID)
   local citizen = pop:create_new_citizen()
   citizen:add_component('stonehearth:job'):promote_to('stonehearth:jobs:worker')
   radiant.terrain.place_entity(citizen, _radiant.csg.Point3(x, 1, z))
   _workers[#_workers + 1] = citizen
   return citizen
end

local function _mk_well(x, z)
   local item = radiant.entities.create_entity(WELL_URI, { owner = PID })
   radiant.terrain.place_entity(item, _radiant.csg.Point3(x, 1, z))
   local tc = item:get_component('stonehearth_ace:transform')
   assert(tc, 'ingen transformkomponent')
   tc:set_transform_option(WELL_OPTION)
   tc:_set_transformable(PID, true)
   _wells[#_wells + 1] = item
end

local function _grow_wells(target, done)
   local BATCH = 25
   local function step()
      local ok, err = pcall(function()
         local n = 0
         while #_wells < target and n < BATCH do
            local i = #_wells
            -- 14x15-grid in the far NE quadrant, 3-block pitch.
            _mk_well(40 + (i % 14) * 3, 40 + math.floor(i / 14) * 3)
            n = n + 1
         end
      end)
      if not ok then
         _c.err = _c.err + 1
         log:always('V217SCALE vaxtfel: %s', tostring(err))
         done()
         return
      end
      if #_wells < target then
         radiant.set_realtime_timer('v217 grow', 400, step)
      else
         done()
      end
   end
   step()
end

local function _run_scale()
   local okp = pcall(function()
      stonehearth.player:add_player(PID, KINGDOM, { is_npc = true })
   end)
   assert(okp, 'add_player fallerade')
   _mk_worker(36, 36)

   local stages = {
      { wells = 1, workers = 1 },
      { wells = 10, workers = 1 },
      { wells = 50, workers = 1 },
      { wells = 200, workers = 1 },
      { wells = 200, workers = 4 },
      { wells = 200, workers = 8 },
   }
   local si = 0
   local function next_stage()
      si = si + 1
      local st = stages[si]
      if not st then
         log:always('V217SCALE KLAR wells=%d workers=%d', #_wells, #_workers)
         return
      end
      while #_workers < st.workers do
         local i = #_workers
         local ok2, err2 = pcall(_mk_worker, 34 + i, 36)
         if not ok2 then
            _c.err = _c.err + 1
            log:always('V217SCALE workerfel: %s', tostring(err2))
            break
         end
      end
      _grow_wells(st.wells, function()
         -- Settle one interval so feeds/injections land, then row.
         radiant.set_realtime_timer('v217 stage row', 6000, function()
            _row('SUMMARY', #_wells, #_workers)
            next_stage()
         end)
      end)
   end
   next_stage()
end

function V217.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v217_census', false) == true then
      local ok, err = pcall(_install_census)
      if not ok then
         log:always('PATCH v217_census SKIPPED err=' .. tostring(err))
         return
      end
      if radiant.util.get_config('v217_scale', false) == true then
         -- Start after world-ready; realtime timers from this phase
         -- are proven to fire (PerfCounters interval class).
         radiant.set_realtime_timer('v217 scale start', 25000, function()
            local ok2, err2 = pcall(_run_scale)
            if not ok2 then
               log:always('V217SCALE FAIL korfel=' .. tostring(err2))
            end
         end)
      end
   end
end

return V217
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 77487f71
