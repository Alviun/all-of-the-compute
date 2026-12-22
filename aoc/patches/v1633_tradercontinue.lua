--[[
   V-1633 A returning trader resumed without a saved wait time no longer stops the game master's resume (gate
   v1633_fix, default on; kill switch mods.aoc.v1633_fix=false; server; with and without ACE; MPGate first).

   The game pauses a player's town when a save loads without that player and when the player disconnects, and resumes
   it on (re)connect (town.lua:1496-1515: suspend_town / continue_town, through the game master's suspend/continue).
   ReturningTrader:suspend (returning_trader_script.lua:87-99) saves the remaining time only when a timer runs;
   continue (:102-108) always makes a new timer from _sv._wait_time, so a pause with no timer hands nil to
   _create_timer and TimerController:create adds nil to the start time (timer_controller.lua:15; field group 68e4642d,
   1.0.0.3). The error ends Arc/Campaign/GameMaster:continue's loops, so the player's other encounters stay paused, and
   continue_town never clears _is_suspended.

   Fix: when no time was saved, continue makes no timer (there was none to resume) and does the rest of the game's
   body (:105-107: the hourly timer while the trader waits for its return); a saved time goes to the game's body.
   Pinned on the game's body; ACE does not change it.
]]

local MPGate = require 'lib.mp_gate'
local TIG = require 'patches.thought_icon_guard'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1633'))

local CLASS = 'stonehearth.services.server.game_master.controllers.script_encounters.returning_trader_script'
V.PIN = { 'stonehearth/services/server/game_master/controllers/script_encounters/returning_trader_script.lua', 102, 108, '93e92808:510' }

local _installed = false
local _c = { continues = 0, no_time = 0, mp = 0, delivered = 0 }
V.counters = _c
V._cell_active = false
V.on = false

function V._wrap(orig)
   return function(self, ...)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return orig(self, ...)
      end
      _c.continues = _c.continues + 1
      local sv = rawget(self, '_sv')
      if type(sv) ~= 'table' or sv._wait_time ~= nil then
         return orig(self, ...)
      end
      _c.no_time = _c.no_time + 1
      if _c.delivered == 0 and not V._cell_active then
         _c.delivered = 1
         pcall(function() log:always('V1633 DELIVERED #1 a returning trader paused without a timer was resumed without one (the game raised there)') end)
      end
      -- the rest of the game's continue (:105-107)
      if sv._waiting_for_return then
         sv.hourly_timer = stonehearth.calendar:set_persistent_interval("ReturningTrader on_hourly", '1h', radiant.bind(self, '_on_hourly'))
      end
   end
end

function V._install(C)
   assert(type(C) == 'table', 'ReturningTrader missing')
   assert(rawget(C, '_aoc_v1633') == nil, 'already patched')
   local fn = rawget(C, 'continue')
   local ok, why = TIG._matches(fn, V.PIN)
   assert(ok, 'continue is not the game\'s pinned body: ' .. tostring(why))
   C._aoc_v1633 = true
   C.continue = V._wrap(fn)
end

function V.state()
   local out = { on = V.on and 1 or 0 }
   for k, v in pairs(_c) do out[k] = v end
   return out
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v1633_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v1633_fix', true) == false then
      log:always('PATCH v1633_fix SKIPPED (kill switch mods.aoc.v1633_fix=false)')
      return
   end
   local ok, err = pcall(function() V._install(radiant.mods.require(CLASS)) end)
   if not ok then
      log:always('PATCH v1633_fix SKIPPED err=%s', tostring(err))
      return
   end
   V.on = true
   pcall(function() require('lib.perf_counters').register('v1633', _c) end)
   log:always('PATCH v1633_fix INSTALLED (a returning trader resumed without a saved wait time makes no timer instead of an error; MP runs the game\'s body)')
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file a573d47e
