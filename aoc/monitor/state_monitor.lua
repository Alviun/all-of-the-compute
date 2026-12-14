--[[
   Server-side game-state monitor.

   Each interval writes a PERFSTATE line for correlation with frame-time data:

      PERFSTATE t=123.4 entities=5321 citizens=16 items=812 ace=true

   Each section is isolated with pcall because services become available at
   different points during loading. Missing data is omitted.

   Config:
     mods.aoc.state_interval_s (default 30, min 10)
]]

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('state'))

local StateMonitor = {}

local _timer = nil
local _t0 = 0
local _ace = false

local function _count_map(m)
   local n = 0
   for _ in pairs(m) do
      n = n + 1
   end
   return n
end

local function _get_entity_count()
   local ok, result = pcall(function()
      return _count_map(_radiant.sim.get_all_entities())
   end)
   return ok and result or nil
end

local function _get_citizen_count()
   local ok, result = pcall(function()
      local total = 0
      local pops = stonehearth.population:get_all_populations()
      for _, pop in pairs(pops) do
         total = total + pop:get_citizen_count()
      end
      return total
   end)
   return ok and result or nil
end

local function _get_item_count()
   local ok, result = pcall(function()
      local inventory = stonehearth.inventory:get_inventory('player_1')
      if not inventory then
         return nil
      end
      return _count_map(inventory:get_all_items())
   end)
   return ok and result or nil
end

local IDLE_KEY = 'stonehearth:ai.actions.status_text.idle'
local SLEEP_PREFIX = 'stonehearth:ai.actions.status_text.sleep'   -- sleep_in_bed / sleep_on_ground

-- idle/sleeping/total via the AI status text key (idle_action.lua:20,
-- sleeping/*.lua:4-7). Separate counters so night rest is never mistaken
-- for work starvation in the logs.
local function _get_idle_counts()
   local ok, idle, sleeping, total = pcall(function()
      local town = stonehearth.town:get_town('player_1')
      if not town then
         return nil, nil, nil
      end
      local idle, sleeping, total = 0, 0, 0
      for _, citizen in town:get_citizens():each() do
         if citizen and citizen:is_valid() then
            total = total + 1
            local ai = citizen:get_component('stonehearth:ai')
            local key = ai and ai.get_status_text_key and ai:get_status_text_key() or nil
            if key == IDLE_KEY then
               idle = idle + 1
            elseif key and key:find(SLEEP_PREFIX, 1, true) == 1 then
               sleeping = sleeping + 1
            end
         end
      end
      return idle, sleeping, total
   end)
   if ok then
      return idle, sleeping, total
   end
   return nil, nil, nil
end

local function _sample()
   local t = radiant.get_realtime() - _t0

   local entities = _get_entity_count()
   local citizens = _get_citizen_count()
   local items = _get_item_count()
   local idle, sleeping, total = _get_idle_counts()

   -- V-339 (G-352): sleep is a FRACTION over the same town total as
   -- idle. The former naked integer invited division by the
   -- all-populations 'citizens' count (NPCs included), which silently
   -- deflated the share (66 vs town 22, caught 2026-08-20).
   log:always('PERFSTATE t=%.1f entities=%s citizens=%s items=%s idle=%s/%s sleep=%s/%s ace=%s',
      t,
      entities and string.format('%d', entities) or '-',
      citizens and string.format('%d', citizens) or '-',
      items and string.format('%d', items) or '-',
      idle and string.format('%d', idle) or '-',
      total and string.format('%d', total) or '-',
      sleeping and string.format('%d', sleeping) or '-',
      total and string.format('%d', total) or '-',
      tostring(_ace))
end

-- V-850 (gate v850_fix, default on): each sample copies every world entity (_radiant.sim.get_all_entities, 39 ms on
-- Ottoman every 30 s), so the monitor runs only in telemetry or benchmark sessions, where the pair tools read PERFSTATE;
-- v850_fix=false keeps the old form that starts in every game.
function StateMonitor.should_start()
   if radiant.util.get_config('v850_fix', true) == false then
      return true
   end
   return require('lib.telemetry_gate').enabled()
end

function StateMonitor.start()
   if _timer then
      return
   end

   local interval_s = radiant.util.get_config('state_interval_s', 30)
   if type(interval_s) ~= 'number' or interval_s < 10 then
      interval_s = 30
   end

   _t0 = radiant.get_realtime()
   _ace = rawget(_G, 'stonehearth_ace') ~= nil

   _timer = radiant.set_realtime_interval('aoc state monitor', interval_s * 1000, _sample)
   log:always('state monitor started: interval=%ds', interval_s)
end

return StateMonitor
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 3e0a1a43
