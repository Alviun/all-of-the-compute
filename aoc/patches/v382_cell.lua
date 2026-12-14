--[[
   V-382 host cell, client (route aoc:drive_v382 through call_handlers/cell_dispatch_handler.lua, CLIENT endpoint,
   gated by mods.aoc.drive_rpc; harness only). The REAL client sound service (stonehearth.sound, ACE's
   recommend_combat_music, ace_sound_service.lua:70-108) and the REAL realtime timer: combat ends (the stock end branch
   arms its fade timer of kill_combat_music.fade_in ms), restarts and ends again at once, so two fade timers are pending
   inside one fade window, and after it the cell reads what the service recommended since the second end. A restart
   alone is no carrier since ACE 0.9.6.22: the stock callback keeps the music when combat has restarted (:99-101).
     fix (v382_fix on):        the first timer is destroyed when the second is taken: one cleared channel, one stinger
     control (v382_fix=false): both timers fire with combat over: the channel is cleared twice and the stinger plays
                               twice (the defect, the positive control)
   The three calls run under V382._cell_active, so the V-804 hold does not delay the end branch and no receipt is used.
   Recording: instance-level pass-through wrappers on recommend_game_music and _play_sound record channel and value,
   then call the class method. Commands: setup | end_restart | read | teardown.
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v382cell'))
local _fx = nil

local function _now_ms() return radiant.get_realtime() * 1000 end

function CELL.setup()
   assert(_fx == nil, 'already set up')
   local svc = assert(stonehearth.sound, 'client sound service missing')
   local Sound = radiant.mods.require('stonehearth.services.client.sound.sound_service')
   assert(type(svc.recommend_combat_music) == 'function', 'recommend_combat_music missing')
   _fx = { svc = svc, rec = {}, restart_at = nil,
           saved = { svc._is_in_combat, svc._threat_level, svc._combat_started, svc._combat_music_override } }
   local cls_music, cls_sound = svc.recommend_game_music, svc._play_sound
   local kill = svc._constants and svc._constants.music and svc._constants.music.combat and svc._constants.music.combat.kill_combat_music
   rawset(svc, 'recommend_game_music', function(self, req, ch, info)
      pcall(function()
         local v = (info == nil and 'nil') or (kill ~= nil and info == kill and 'kill') or 'set'
         _fx.rec[#_fx.rec + 1] = { t = _now_ms(), what = tostring(ch) .. '=' .. v }
      end)
      return cls_music(self, req, ch, info)
   end)
   rawset(svc, '_play_sound', function(self, s, ...)
      pcall(function() _fx.rec[#_fx.rec + 1] = { t = _now_ms(), what = 'sound=' .. tostring(s) } end)
      return cls_sound(self, s, ...)
   end)
   local fade = svc._constants and svc._constants.music and svc._constants.music.combat
      and svc._constants.music.combat.kill_combat_music and svc._constants.music.combat.kill_combat_music.fade_in
   local V = require 'patches.v382_combatmusic'
   V._v804_cell = true   -- cleared at teardown
   return { ok_n = 1, kingdom = tostring(svc._kingdom), fade_ms = tonumber(fade) or -1,
            fix_n = (Sound and rawget(Sound, '_sperf_v382') == true) and 1 or 0, timers_owned = V.counters.timers_owned }
end

-- combat ends (stock end branch: kill music queued, fade timer armed), a new fight starts and ends again at once
function CELL.end_restart()
   assert(_fx, 'setup first')
   local svc = _fx.svc
   local V = require 'patches.v382_combatmusic'
   local s0 = V.counters.stale_destroyed
   local was = V._cell_active
   V._cell_active = true
   local ok, err = pcall(function()
      svc._is_in_combat, svc._threat_level, svc._combat_started = false, 0, true
      svc:recommend_combat_music(nil)
      svc._is_in_combat, svc._threat_level = true, 0.5
      svc:recommend_combat_music(nil)
      svc._is_in_combat, svc._threat_level = false, 0
      _fx.restart_at = _now_ms()
      svc:recommend_combat_music(nil)
   end)
   V._cell_active = was
   if not ok then error(err, 0) end
   return { ok_n = 1, combat_started_n = svc._combat_started and 1 or 0, stale_destroyed = V.counters.stale_destroyed - s0,
            recs = #_fx.rec }
end

-- what the service recommended since the second end: a second cleared music channel or a second stinger is the defect
function CELL.read()
   assert(_fx and _fx.restart_at, 'end_restart first')
   local after, cleared, stinger = {}, 0, 0
   for _, r in ipairs(_fx.rec) do
      if r.t >= _fx.restart_at then
         after[#after + 1] = r.what
         if r.what == 'music=nil' then cleared = cleared + 1 end
         if r.what:find('^sound=') then stinger = stinger + 1 end
      end
   end
   return { ok_n = 1, after = table.concat(after, ','), cleared = cleared, stinger = stinger,
            in_combat_n = _fx.svc._combat_started and 1 or 0, waited_ms = math.floor(_now_ms() - _fx.restart_at) }
end

-- V-804: records since a mark, as a list and as counts of the fade start (kill), a cleared channel and the stinger
local function _since(t0)
   local after, kill, cleared, stinger = {}, 0, 0, 0
   for _, r in ipairs(_fx.rec) do
      if r.t >= t0 then
         after[#after + 1] = r.what
         if r.what == 'music=kill' then kill = kill + 1 end
         if r.what == 'music=nil' then cleared = cleared + 1 end
         if r.what:find('^sound=') then stinger = stinger + 1 end
      end
   end
   return table.concat(after, ','), kill, cleared, stinger
end

-- V-804: a fight ends and resumes a moment later (inside the hold when V-804 is on)
function CELL.hold_resume()
   assert(_fx, 'setup first')
   local svc = _fx.svc
   local V = require 'patches.v382_combatmusic'
   local h0, r0 = V.counters.v804_holds, V.counters.v804_resumed
   svc._is_in_combat, svc._threat_level = true, 0.5
   svc:recommend_combat_music(nil)
   local t0 = _now_ms()
   svc._is_in_combat, svc._threat_level = false, 0
   svc:recommend_combat_music(nil)
   local _, kill_end = _since(t0)
   local started_after_end = svc._combat_started and 1 or 0
   svc._is_in_combat, svc._threat_level = true, 0.5
   svc:recommend_combat_music(nil)
   local list, kill, cleared, stinger = _since(t0)
   return { ok_n = 1, kill_at_end = kill_end, started_after_end_n = started_after_end, kill = kill, cleared = cleared,
            stinger = stinger, after = list, holds = V.counters.v804_holds - h0, resumed = V.counters.v804_resumed - r0,
            v804_on_n = V.v804 and 1 or 0, hold_ms = V.HOLD_MS }
end

-- V-804: a fight ends and stays over; hold_read after the hold and the fade reads what followed
function CELL.hold_end()
   assert(_fx, 'setup first')
   local svc = _fx.svc
   svc._is_in_combat, svc._threat_level = true, 0.5
   svc:recommend_combat_music(nil)
   _fx.end_at = _now_ms()
   svc._is_in_combat, svc._threat_level = false, 0
   svc:recommend_combat_music(nil)
   local _, kill = _since(_fx.end_at)
   return { ok_n = 1, kill_at_end = kill, started_after_end_n = svc._combat_started and 1 or 0 }
end

function CELL.hold_read()
   assert(_fx and _fx.end_at, 'hold_end first')
   local V = require 'patches.v382_combatmusic'
   local list, kill, cleared, stinger = _since(_fx.end_at)
   local first_kill = -1
   for _, r in ipairs(_fx.rec) do
      if r.t >= _fx.end_at and r.what == 'music=kill' then first_kill = math.floor(r.t - _fx.end_at); break end
   end
   return { ok_n = 1, kill = kill, cleared = cleared, stinger = stinger, after = list, first_kill_ms = first_kill,
            in_combat_n = _fx.svc._combat_started and 1 or 0, waited_ms = math.floor(_now_ms() - _fx.end_at),
            released = V.counters.v804_released }
end

-- back to the state before setup; a fight the cell left running is ended through the stock end branch
function CELL.teardown()
   if not _fx then return { ok_n = 1, torn = 0 } end
   local svc, s = _fx.svc, _fx.saved
   local out = { ok_n = 1, torn = 1 }
   pcall(function()
      if svc._combat_started and not s[3] then
         svc._is_in_combat, svc._threat_level = false, 0
         svc:recommend_combat_music(nil)
      end
   end)
   rawset(svc, 'recommend_game_music', nil)
   rawset(svc, '_play_sound', nil)
   pcall(function() require('patches.v382_combatmusic')._v804_cell = false end)
   svc._is_in_combat, svc._threat_level = s[1], s[2]
   svc._combat_music_override = s[4]
   out.restored_n = (rawget(svc, 'recommend_game_music') == nil and rawget(svc, '_play_sound') == nil) and 1 or 0
   _fx = nil
   log:always('V382HOSTCELL teardown restored=%d', out.restored_n)
   return out
end

function CELL.drive(cmd, arg)
   local f = ({ setup = CELL.setup, end_restart = CELL.end_restart, read = CELL.read, teardown = CELL.teardown,
                hold_resume = CELL.hold_resume, hold_end = CELL.hold_end, hold_read = CELL.hold_read })[tostring(cmd)]
   assert(f, 'v382_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file c4e6bb60
