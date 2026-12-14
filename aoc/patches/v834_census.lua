--[[
   V-834 census (investigate; gate mods.aoc.v834_census, default off; observation only).

   Alviun 2026-10-26: footmen stand idle for a moment between attacks in a fight. AOC's same-query path memo (V-784,
   real time since V-830) can make a FindPathToEntity that just exhausted from the same cell toward the same target cell
   wait 5-60 real s before it is asked again; a fighter's path search toward its target goes through that class.

   Two measures, written as one V834SUM row every 30 real s:
     samples     every 250 ms, each non-NPC citizen whose combat state has a valid primary target; idle = its AI status
                 key is the idle status; the three most frequent status keys of those samples
     memo        V-784's FindPathToEntity memo waits (through V784._on_memo): all, by an entity that has a primary
                 target, and toward that target
   Nothing is changed.
]]

local V834 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v834'))
local _installed = false
local _c = { samples = 0, idle = 0, no_status = 0, memo = 0, memo_combat = 0, memo_target = 0, memo_wait_s = 0, err = 0 }
V834.counters = _c
local _keys = {}
local IDLE_KEY = 'stonehearth:ai.actions.status_text.idle'

local function _target_of(e)
   local cs = e:get_component('stonehearth:combat_state')
   local t = cs and cs:get_primary_target()
   if t and t:is_valid() then return t end
   return nil
end

local function _sample()
   for _, pop in pairs(stonehearth.population:get_all_populations()) do
      if not pop:is_npc() then
         for _, e in pop:get_citizens():each() do
            if e:is_valid() and _target_of(e) then
               _c.samples = _c.samples + 1
               local ai = e:get_component('stonehearth:ai')
               local key = ai and ai:get_status_text_key()
               if key == nil then
                  _c.no_status = _c.no_status + 1
               else
                  _keys[key] = (_keys[key] or 0) + 1
                  if key == IDLE_KEY then _c.idle = _c.idle + 1 end
               end
            end
         end
      end
   end
end

local function _on_memo(kind, entity, dst, wait_s)
   if kind ~= 'fpe' then return end
   _c.memo = _c.memo + 1
   local t = entity and entity:is_valid() and _target_of(entity)
   if t then
      _c.memo_combat = _c.memo_combat + 1
      _c.memo_wait_s = _c.memo_wait_s + (wait_s or 0)
      if dst and dst:is_valid() and dst:get_id() == t:get_id() then _c.memo_target = _c.memo_target + 1 end
   end
end

local function _top3()
   local arr = {}
   for k, n in pairs(_keys) do arr[#arr + 1] = { k = k, n = n } end
   table.sort(arr, function(a, b) return a.n > b.n end)
   local out = {}
   for i = 1, math.min(3, #arr) do
      out[#out + 1] = string.format('%s:%d', (tostring(arr[i].k):gsub('^stonehearth[_%w]*:ai%.actions%.status_text%.', '')), arr[i].n)
   end
   return table.concat(out, ',')
end

function V834.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v834_census', false) ~= true then return end   -- no row when off
   local ok, err = pcall(function()
      local V784 = require 'patches.v784_reachbackoff'
      assert(type(V784) == 'table' and V784._on_memo == nil, 'V-784 memo hook missing or taken')
      V784._on_memo = _on_memo
      radiant.set_realtime_interval('v834 census sample', 250, function()
         local oks = pcall(_sample)
         if not oks then _c.err = _c.err + 1 end
      end)
      radiant.set_realtime_interval('v834 census summary', 30000, function()
         pcall(function()
            log:always('V834SUM samples=%d idle=%d no_status=%d memo=%d memo_combat=%d memo_target=%d memo_wait_s=%.1f exempted=%d err=%d keys=%s',
               _c.samples, _c.idle, _c.no_status, _c.memo, _c.memo_combat, _c.memo_target, _c.memo_wait_s,
               V784.counters.memo_combat_skips or 0, _c.err, _top3())
         end)
      end)
   end)
   log:always('PATCH v834_census %s', ok and 'INSTALLED (idle samples of citizens with a combat target; V-784 memo waits in combat; observation only)'
      or ('SKIPPED err=' .. tostring(err)))
end

return V834
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file a7af1b6e
