--[[
   V-597 (gate v597_fix, default on; kill switch mods.aoc.v597_fix=false; SP only via lib.mp_gate; Alviun 2026-10-30
   "yes gör alla 10"). ACE's dynasty gong (data/transform/dynasty_gong/transform_dynasty_gong.lua:3-10) requests the
   dynasty track for the gong's player and starts a 12 h timer whose callback requests track '' unconditionally, with
   the player read from the gong entity at that time. A second gong, a celebration or any other music request made in
   those 12 hours is therefore cleared by the first gong's timer (and a gong destroyed meanwhile makes the callback
   fail on the dead entity).

   Every music request is the event stonehearth:request_music_track {player_id, track}; stock's MusicCallHandler
   (call_handlers/music_call_handler.lua:15-21) stores the last one per player. This module listens to the same event
   and keeps, per player, the last request's payload table (identity only, never its contents). The gong's transform
   is replicated with the player captured at the strike and its own payload table; the 12 h expiry requests '' only
   while that payload is still the player's last request: a later request owns the music and is left alone. The
   transform script is the engine's cached module (load_script returns the same table every time; checked), so the
   replica replaces its `transform` field. Multiplayer at the strike: the original transform. The broken
   module-level destroy (it reads an undefined global) is not called by the transform loader and is left as it is.
]]

local MPGate = require 'lib.mp_gate'

local V597 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v597'))
local _installed = false
local _c = { strikes = 0, cleared = 0, kept_newer = 0, cell_kept = 0, delivered = 0 }
V597.counters = _c
V597._cell_active = false

local ALIAS = 'stonehearth_ace:scripts:transform:dynasty_gong'
local SRC = 'data/transform/dynasty_gong/transform_dynasty_gong.lua'
-- stonehearth_ace 0.9.6.22 transform_dynasty_gong.lua: span and string.dump body hash (V-630's body_hash form)
local PIN = { 3, 10, 'e1c2cf3c:885' }
V597.PIN = PIN
local _last = {}          -- player_id -> the payload table of that player's last music request
V597._last = _last
local _orig = nil

local function _pinned(fn)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source):gsub('\\', '/')
   if src:sub(-#SRC) ~= SRC or d.linedefined ~= PIN[1] or d.lastlinedefined ~= PIN[2] then
      return false, tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined)
   end
   local h, why = require('patches.v630_legacylist').body_hash(fn)
   if h ~= PIN[3] then return false, 'body ' .. tostring(h or why) end
   return true
end

local function _transform(entity, ...)
   if MPGate.latched() then return _orig(entity, ...) end
   local player_id = entity:get_player_id()
   local payload = { player_id = player_id, track = 'dynasty' }
   _c.strikes = _c.strikes + 1
   radiant.events.trigger(radiant, 'stonehearth:request_music_track', payload)
   stonehearth.calendar:set_timer('Dynasty_gong_stop', '12h', function()
      if _last[player_id] == payload then
         _c.cleared = _c.cleared + 1
         radiant.events.trigger(radiant, 'stonehearth:request_music_track', { player_id = player_id, track = '' })
      elseif V597._cell_active then
         _c.cell_kept = _c.cell_kept + 1
      else
         _c.kept_newer = _c.kept_newer + 1
         if _c.delivered == 0 then
            _c.delivered = 1
            log:always('V597 DELIVERED #1 a dynasty gong\'s 12 h stop left a newer music request in place')
         end
      end
   end)
end
V597._transform = _transform

function V597.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v597_fix', true) == false then
      log:always('PATCH v597_fix SKIPPED (kill switch mods.aoc.v597_fix=false)')
      return
   end
   local okS, G = pcall(function() return radiant.mods.load_script(ALIAS) end)
   local okS2, G2 = pcall(function() return radiant.mods.load_script(ALIAS) end)
   if not (okS and okS2 and type(G) == 'table' and rawequal(G, G2)) then
      log:always('PATCH v597_fix SKIPPED (the gong script is not one cached module)')
      return
   end
   if rawget(G, '_aoc_v597') ~= nil then
      log:always('PATCH v597_fix SKIPPED (already applied)')
      return
   end
   local live = rawget(G, 'transform')
   local ok, why = _pinned(live)
   if not ok then
      log:always('PATCH v597_fix SKIPPED (transform differs: %s)', tostring(why))
      return
   end
   local okL, lerr = pcall(function()
      V597._listener = radiant.events.listen(radiant, 'stonehearth:request_music_track', function(e)
         if type(e) == 'table' and e.player_id ~= nil then _last[e.player_id] = e end
      end)
   end)
   if not okL or V597._listener == nil then
      log:always('PATCH v597_fix SKIPPED (request listener: %s)', tostring(lerr))
      return
   end
   _orig = live
   rawset(G, '_aoc_v597', { transform = live })
   rawset(G, 'transform', _transform)
   pcall(function() require('lib.perf_counters').register('v597', _c) end)
   log:always('PATCH v597_fix INSTALLED (the dynasty gong\'s 12 h stop clears only its own still-last music request; player captured at the strike; MP original)')
end

return V597
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 4cfea7d2
