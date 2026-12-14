--[[
   V-1234 Embark world generation pauses only when it has worked a while (gate v1234_fix, default on; kill switch
   mods.aoc.v1234_fix=false; server; MP runs stock via lib.mp_gate).

   After the spot is picked, WorldGenerationService:generate_tiles runs in a background task and
   _generate_tile_internal calls _yield (world_generation_service.lua:485-489) after each of its six phases, so 25
   tiles pause 150 times; each pause waits for the next server tick. Measured (newgame_round, CR-486): the phases
   themselves take about 3.6 s, the whole generation 6.6 s: about 2.9 s of the loading screen is waiting.

   Fix: the pinned _yield still yields the first time and then only when at least BUDGET_MS of work has passed since
   the coroutine last resumed, so the server keeps answering (the loading screen's progress, other players) at least
   that often. Which phases run, in which order, with which random numbers, is unchanged: the world is the same.
]]

local MPGate = require 'lib.mp_gate'
local TIG = require 'patches.thought_icon_guard'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1234'))

local CLASS = 'stonehearth.services.server.world_generation.world_generation_service'
V.PIN = { 'stonehearth/services/server/world_generation/world_generation_service.lua', 485, 489, '78aa5c80:163' }
V.BUDGET_MS = 40

local _installed, _wrapped = false, false
local _c = { yields = 0, skipped = 0, mp = 0, delivered = 0 }
V.counters = _c
V._cell_active = false
V._deps = { now_us = function() return require('lib.clock_us').now_us() end, yield = coroutine.yield }
local _resumed = nil   -- when the generation coroutine last resumed

function V._wrap(orig)
   return function(self, ...)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return orig(self, ...)
      end
      if not self._async then return end
      local now = V._deps.now_us()
      if _resumed and now - _resumed < V.BUDGET_MS * 1000 then
         _c.skipped = _c.skipped + 1
         if _c.delivered == 0 and _c.skipped >= 10 and not V._cell_active then
            _c.delivered = 1
            pcall(function() log:always('V1234 DELIVERED #1 world generation kept working through short phases instead of pausing after each') end)
         end
         return
      end
      V._deps.yield()
      _resumed = V._deps.now_us()
      _c.yields = _c.yields + 1
   end
end

function V._install(W)
   assert(type(W) == 'table', 'WorldGenerationService missing')
   assert(rawget(W, '_aoc_v1234') == nil, 'already patched')
   local ok, why = TIG._matches(rawget(W, '_yield'), V.PIN)
   assert(ok, '_yield is not the pinned stock body: ' .. tostring(why))
   W._aoc_v1234 = true
   W._yield = V._wrap(rawget(W, '_yield'))
end

function V._reset() _resumed = nil end

function V.state()
   local out = { installed = _wrapped and 1 or 0 }
   for k, v in pairs(_c) do out[k] = v end
   return out
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v1234_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v1234_fix', true) == false then
      log:always('PATCH v1234_fix SKIPPED (kill switch mods.aoc.v1234_fix=false)')
      return
   end
   local ok, err = pcall(function() V._install(radiant.mods.require(CLASS)) end)
   _wrapped = ok
   if not ok then
      log:always('PATCH v1234_fix SKIPPED err=%s', tostring(err))
      return
   end
   pcall(function() require('lib.perf_counters').register('v1234', _c) end)
   log:always('PATCH v1234_fix INSTALLED (embark world generation pauses after %d ms of work instead of after every phase; MP runs stock)', V.BUDGET_MS)
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 344f0b0a
