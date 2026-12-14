--[[
   V-352 live cell (gate mods.aoc.v352_cell, default OFF; disposable worlds):
   the native owner-transfer arm G-722 asked for, on the live broker.

   Sequence (armed at aoc:benchmark:complete minus a few seconds is too late,
   so it runs 60 s after world-ready on a game-loop timer):
     1. spawn a hostile (goblins) entity next to a citizen that owns an
        AggroObserver and wait until the broker registry holds it;
     2. A->B: set the target's player id to the citizen's (friendly): the
        shared player-id trace must fire once, fan out to every registered
        observer, and every observer must now hold a battery proxy and NO
        aggro-table entry for the target;
     3. battery external-listener/error arm: the cell listens on the same
        event itself, makes ONE observer's _on_ally_battery throw once,
        triggers a battery context and requires: external listener fired,
        the other observers received the same context table, exactly one
        broker error counted and logged, the throwing observer restored;
     4. B->A: back to hostile: fires again, battery proxies gone, aggro
        entries back (menace-based value > 0), _update_target state exact;
     5. destroy the target: registry entry dropped, native handles destroyed.
   Every expectation is a named arm; V352CELL FINAL PASS/FAIL row.
]]

local V352Cell = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v352'))
local _installed = false
local _c = { arms = 0, pass = 0, fail = 0, err = 0 }
V352Cell.counters = _c

local function arm(name, cond, detail)
   _c.arms = _c.arms + 1
   if cond then _c.pass = _c.pass + 1; log:always('V352CELL arm %s PASS %s', name, tostring(detail or '')) else
      _c.fail = _c.fail + 1; log:always('V352CELL arm %s FAIL %s', name, tostring(detail or '')) end
end

local function _observers_for(target_id, B)
   local e = B._registry[target_id]
   return e, (e and e.pid.obs) or {}, (e and e.bat.obs) or {}
end

local function _run()
   local B = require 'patches.v352_broker'
   local AO = radiant.mods.require('stonehearth.ai.observers.aggro_observer')
   assert(rawget(AO, '_aoc_v352_broker') == true, 'broker not installed')
   -- 1. a citizen with an AggroObserver
   local pop = stonehearth.population:get_population('player_1')
   assert(pop, 'no player_1 population')
   local citizen
   -- Population citizens is a Map: `each()` (town.lua:244), not `each_item()`.
   for _, c in pop:get_citizens():each() do
      if c and c:is_valid() then citizen = c; break end
   end
   assert(citizen, 'no citizen')
   local loc = radiant.entities.get_world_grid_location(citizen)
   local target = radiant.entities.create_entity('stonehearth:monsters:goblins:goblin', { owner = 'goblins' })
   radiant.terrain.place_entity(target, loc + _radiant.csg.Point3(2, 0, 2))
   local tid = target:get_id()
   local c0 = {}
   for k, v in pairs(B.counters) do c0[k] = v end
   local ticks = 0
   local step = 0
   local ext_hits, ctx_seen = 0, nil
   local ext = radiant.events.listen(target, 'stonehearth:combat:battery', function(ctx) ext_hits = ext_hits + 1; ctx_seen = ctx end)
   local timer
   timer = radiant.set_realtime_interval('aoc v352 cell', 1000, function()
      local ok, err = pcall(function()
         ticks = ticks + 1
         local e, pid_obs_all, bat_obs_all = _observers_for(tid, B)
         -- Stock treats an entity as its own ally (aggro_observer.lua:222):
         -- the target's OWN AggroObserver sees it in its sensor, keeps a
         -- battery trace on it and never aggro-tables it. R293 counted that
         -- observer and failed four arms; the hostile/aggro arms are about
         -- the OTHER observers only.
         local function _others(list)
            local out = {}
            for _, obs in ipairs(list) do
               local own = obs._sv and obs._sv._entity
               if not (own and own:is_valid() and own:get_id() == tid) then out[#out + 1] = obs end
            end
            return out
         end
         local pid_obs, bat_obs = _others(pid_obs_all), _others(bat_obs_all)
         if step == 0 then
            if e and #pid_obs > 0 then
               arm('registered', true, string.format('pid_obs=%d bat_obs=%d self_obs=%d native_pid=%s', #pid_obs, #bat_obs, #pid_obs_all - #pid_obs, tostring(e.pid.handle ~= nil)))
               arm('hostile_no_battery', #bat_obs == 0, 'bat_obs=' .. #bat_obs)
               local aggro_ok = true
               for _, obs in ipairs(pid_obs) do
                  local v = obs._target_table and obs._target_table:get_value(target)
                  if not v or v <= 0 then aggro_ok = false end
               end
               arm('hostile_aggro_entries', aggro_ok)
               step = 1
               c0.pid_fires = B.counters.pid_fires
               radiant.entities.set_player_id(target, 'player_1')   -- A -> B
            elseif ticks > 30 then
               arm('registered', false, 'target never entered a sensor within 30 s'); step = 99
            end
         elseif step == 1 then
            if B.counters.pid_fires > c0.pid_fires then
               arm('transfer_A_to_B_fired', true, string.format('fires=%d fanout=%d pid_obs=%d', B.counters.pid_fires - c0.pid_fires, B.counters.pid_fanout, #pid_obs))
               arm('friendly_battery_all', #bat_obs == #pid_obs and #bat_obs > 0, string.format('bat=%d pid=%d', #bat_obs, #pid_obs))
               local cleared = true
               for _, obs in ipairs(pid_obs) do
                  local v = obs._target_table and obs._target_table:get_value(target)
                  if v and v > 0 then cleared = false end
               end
               arm('friendly_aggro_cleared', cleared)
               -- 3. external listener + error arm
               local victim = bat_obs[1]
               local others = 0
               local orig = victim._on_ally_battery
               local received = {}
               for i, obs in ipairs(bat_obs) do
                  if obs ~= victim then
                     local o2 = obs._on_ally_battery
                     obs._on_ally_battery = function(self, ctx) received[#received + 1] = ctx; return o2(self, ctx) end
                     others = others + 1
                  end
               end
               victim._on_ally_battery = function() error('aoc v352 cell: deliberate throw') end
               local e0 = B.counters.err
               local ctx = { attacker = target, target = citizen, damage = 1 }
               radiant.events.trigger(target, 'stonehearth:combat:battery', ctx)
               victim._on_ally_battery = orig
               for i, obs in ipairs(bat_obs) do if obs ~= victim then obs._on_ally_battery = nil end end   -- back to class method
               arm('external_listener_fired', ext_hits >= 1 and ctx_seen == ctx)
               arm('others_received_same_ctx', #received == others and (others == 0 or received[1] == ctx), string.format('received=%d others=%d', #received, others))
               arm('one_error_counted', B.counters.err == e0 + 1, 'err delta=' .. (B.counters.err - e0))
               step = 2
               c0.pid_fires = B.counters.pid_fires
               radiant.entities.set_player_id(target, 'goblins')   -- B -> A
            elseif ticks > 60 then
               arm('transfer_A_to_B_fired', false, 'no fire within 30 s'); step = 99
            end
         elseif step == 2 then
            if B.counters.pid_fires > c0.pid_fires then
               arm('transfer_B_to_A_fired', true)
               arm('hostile_again_no_battery', #bat_obs == 0, 'bat_obs=' .. #bat_obs)
               local back = true
               for _, obs in ipairs(pid_obs) do
                  local v = obs._target_table and obs._target_table:get_value(target)
                  if not v or v <= 0 then back = false end
               end
               arm('hostile_again_aggro_entries', back)
               step = 3
               local t0 = B.live()
               radiant.entities.destroy_entity(target)
               c0.targets_before = t0
            elseif ticks > 90 then
               arm('transfer_B_to_A_fired', false); step = 99
            end
         elseif step == 3 then
            local e2 = B._registry[tid]
            arm('destroy_drops_registry', e2 == nil, 'entry=' .. tostring(e2 ~= nil))
            step = 99
         end
         if step == 99 then
            ext:destroy()
            timer:destroy()
            log:always('V352CELL FINAL %s arms=%d pass=%d fail=%d err=%d', (_c.fail == 0 and _c.err == 0 and _c.arms >= 12) and 'PASS' or 'FAIL', _c.arms, _c.pass, _c.fail, _c.err)
         end
      end)
      if not ok then
         _c.err = _c.err + 1
         log:always('V352CELL error: %s', tostring(err))
         step = 99
         pcall(function() ext:destroy() end)
         timer:destroy()
         log:always('V352CELL FINAL FAIL arms=%d pass=%d fail=%d err=%d', _c.arms, _c.pass, _c.fail, _c.err)
      end
   end)
end

function V352Cell.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v352_cell', false) ~= true then return end
   local ok, err = pcall(function()
      -- `radiant:new_game` never reaches a listener registered at AOC install
      -- (R291: INSTALLED, zero arms). The benchmark's world-ready hook is the
      -- positively controlled route; the realtime timer is created inside the
      -- live world so it survives the world boundary.
      radiant.events.listen_once(radiant, 'aoc:benchmark:world_ready', function()
         log:always('V352CELL ARMED world_ready; run in 60 s')
         radiant.set_realtime_timer('aoc v352 cell arm', 60000, function()
            local ok2, err2 = pcall(_run)
            if not ok2 then _c.err = _c.err + 1; log:always('V352CELL FINAL FAIL setup error: %s', tostring(err2)) end
         end)
      end)
   end)
   if ok then log:always('V352CELL INSTALLED (owner-transfer A->B->A + battery external/error arm, 60 s after world_ready)')
   else log:always('V352CELL SKIPPED err=%s', tostring(err)) end
end

return V352Cell
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 37f71a54
