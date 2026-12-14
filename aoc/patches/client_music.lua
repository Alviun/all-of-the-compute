--[[
   Client music scheduling and loading-screen audio handoff.

   Music recommendations mark the selector dirty and retain a low-frequency
   fallback. Loading audio uses the browser clock because the native client loop
   can stop during world transitions.
]]

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('music'))
local RF = require 'lib.runtime_fault'

local ClientMusic = {}

local _installed = false
local _loading_track = nil   -- nil disables the hook and acts as its feature gate
local _silence_track = { track = '', fade_in = 2500, loop = false, volume = 55 }
-- V-143 owned handoff (gate v143_fix, default on): the kill switch keeps the v9 handoff below unchanged.
local _v143 = false
local MAX_DISPLACE = 3

-- Request silence from the UI load hook before navigation. The native fade
-- advances on the next frame while the old loop is alive; priority 1000 wins
-- every known game recommendation.
-- G-974: reason 'new_world_embark' (aoc/ui/perf_probe/v143_embark_fade.js, default on since 0.89.0) logs one 'queued' row. recommend_music
-- only records the recommendation (sound_service.lua:292-299); a native play happens on a later music tick, which a
-- title->game switch can overtake, so no receipt and no native dispatch is claimed here.
local _new_world_queued = false
function ClientMusic.menu_fade_out(reason)
   if not _loading_track then
      return false
   end
   local svc = rawget(_G, 'stonehearth') and stonehearth.sound
   if not svc or type(svc.recommend_music) ~= 'function' then
      return false
   end
   local scr = svc._current_ui_screen or 'title_screen'
   local ok, ferr = pcall(function()
      svc:recommend_music('sperf_fade', scr, 'music',
         { track = '', fade_in = 1300, priority = 1000 })
   end)
   if ok then
      log:always('z44 v9: pre-fade started for menu music (screen %s)', tostring(scr))
      if reason == 'new_world_embark' and not _new_world_queued then
         _new_world_queued = true
         log:always('V143 new world: title music fade recommendation queued with the embark (screen %s; the native fade runs only on a later music tick and is not bound here)', tostring(scr))
      end
   else
      RF.once('z44.menu_fade', ferr)
   end
   return ok
end

-- The engine carries the previous screen's music into loading
-- (sound_service.lua:304). The into-game path pre-fades the menu music, but
-- on quit-to-menu and in-session loads the client VM restarts and the old
-- game track keeps playing in FMOD. Replace the channel content with a real
-- track at volume zero: an empty track name may be ignored, but a real
-- track swap must displace whatever was playing.
local function _displace_engine_channel(svc)
   -- V301-EXEMPT: Failures are reported through the owning result channel.
   local ok, err = pcall(function()
      svc:_update_music_channel('music', {
         track = 'aoc:music:loading',
         volume = 0,
         loop = false,
         fade_in = 1,
      })
   end)
   log:always('z44: engine channel displaced ok=%s%s', tostring(ok),
      ok and '' or (' err=' .. tostring(err)))
end

-- V-143 owned displacement (G-967). Stock _update_music_channel (sound_service.lua:339-366) writes its cache entry
-- before native play and returns nothing, so a returned call proves only that the Lua call finished, never audible
-- output. The attempt counts only when the call returned and the cache still holds this attempt's own table. After a
-- throw the previous entry is put back only while the cache still holds that table, so a later writer is never
-- overwritten.
local function _displace_owned(svc)
   local cache = svc._current_music_info
   local before = cache and rawget(cache, 'music')
   local attempt = { track = 'aoc:music:loading', volume = 0, loop = false, fade_in = 1 }
   local ok, err = pcall(svc._update_music_channel, svc, 'music', attempt)
   -- G-969: ownership is judged on the service and cache current after the call; an attempt written into a replaced
   -- cache, or on a replaced service, owns nothing, and the previous entry goes back only into the service's own cache
   local live = rawget(_G, 'stonehearth') ~= nil and stonehearth.sound == svc and svc._current_music_info == cache
   local mine = type(cache) == 'table' and rawget(cache, 'music') == attempt
   local own = live and mine
   if not ok and mine and svc._current_music_info == cache then
      cache.music = before
   elseif ok and not own then
      err = live and 'superseded by another channel writer' or 'service or cache replaced during the call'
   end
   -- another writer's entry, or a replaced service/cache, is newer than this attempt: never displace over it again
   local now = live and rawget(cache, 'music') or nil
   local superseded = not live or (now ~= attempt and now ~= before)
   log:always('z44: engine channel displaced ok=%s%s', tostring(ok and own),
      (ok and own) and '' or (' err=' .. tostring(err) .. (superseded and ' (superseded)' or '')))
   return ok and own, err, superseded
end

-- One bounded claim, reached only through the overlay cue once the page reports real HTML playback (G-968: the
-- loading hold never claims by itself): 'cued' once the channel is displaced, 'retry' after a failed attempt,
-- 'terminal' after the last one, which releases the hold so stock's next pass owns the channel, and 'stopped' when a
-- release or a newer claim happened while the native call ran (no filled, no acknowledgement).
local function _claim(svc)
   if svc._sperf_loading_filled then
      return 'cued'
   end
   if svc._sperf_loading_released then
      return 'stopped'
   end
   local tries = (svc._sperf_displace_tries or 0) + 1
   svc._sperf_displace_tries = tries
   local gen = (svc._sperf_claim_gen or 0) + 1
   svc._sperf_claim_gen = gen
   local ok, err, superseded = _displace_owned(svc)
   -- a release, a newer claim, a replaced service or a screen that is no longer a loading hold wins: no filled, no ACK
   local current = rawget(_G, 'stonehearth') and stonehearth.sound
   local scr = svc._current_ui_screen
   if svc._sperf_loading_released or svc._sperf_claim_gen ~= gen or current ~= svc or (not ok and superseded)
         or (scr ~= 'game_screen' and scr ~= 'loading_screen') then
      log:always('z44 v143: claim %d superseded during the native call (released=%s service=%s screen=%s); nothing acknowledged',
         gen, tostring(svc._sperf_loading_released == true), tostring(current == svc), tostring(scr))
      return 'stopped'
   end
   if ok then
      svc._sperf_loading_filled = true
      log:always('z44 v143: loading hold owns the engine channel (attempt %d)', tries)
      return 'cued'
   end
   RF.once('z44.displace', err)
   if tries >= MAX_DISPLACE then
      svc._sperf_loading_released = true
      svc._sperf_music_dirty = true
      log:always('z44 v143: displacement failed %d times; the channel returns to stock', tries)
      return 'terminal'
   end
   return 'retry'
end

-- Record the overlay handoff. The overlay owns audio after filled becomes true;
-- returning true stops its polling loop. Under v143_fix the answer is a status: 'cued', 'retry', 'terminal', or
-- 'stopped' when the feature is off, the hold was already released, or the screen is not a loading hold (title).
-- The page sends playing=true only while its HTML audio really plays; without that admission nothing is claimed.
function ClientMusic.overlay_cue(html_mode, playing)
   if not _loading_track then
      return _v143 and 'stopped' or true   -- Stop polling when the feature is gated off.
   end
   local svc = rawget(_G, 'stonehearth') and stonehearth.sound
   if not svc then
      return _v143 and 'retry' or false
   end
   if _v143 then
      if svc._sperf_loading_released then
         return 'stopped'
      end
      local scr = svc._current_ui_screen
      if scr ~= 'game_screen' and scr ~= 'loading_screen' then
         return 'stopped'
      end
      if playing ~= true then
         return 'retry'
      end
      return _claim(svc)
   end
   if not svc._sperf_loading_filled then
      svc._sperf_loading_filled = true
      log:always('z44 v9: loading overlay owns audio')
      _displace_engine_channel(svc)
   end
   return true
end

-- Release the overlay shortly before navigation so ownership can transfer.
-- Stock's next _change_music pass selects the screen music while the loop lives.
function ClientMusic.overlay_release()
   local svc = rawget(_G, 'stonehearth') and stonehearth.sound
   if not svc then
      return false
   end
   svc._sperf_loading_released = true
   svc._sperf_music_dirty = true
   log:always('z44 v9: released channel before navigation')
   return true
end

local function _arm_loading_music()
   -- V301-EXEMPT: Failures are reported through the owning result channel.
   local ok, err = pcall(function()
      if radiant.util.get_config('ui_loading_music', true) == false then
         log:always('PATCH z44_loading_music SKIPPED (ui_loading_music=false)')
         return
      end
      _loading_track = {
         track = 'aoc:music:loading',
         loop = true,
         volume = 55,
         fade_in = 3500,
      }
      log:always('PATCH z44_loading_music INSTALLED v9 (pre-fade and overlay-owned HTML audio)')
   end)
   if not ok then
      log:always('PATCH z44_loading_music SKIPPED err=%s', tostring(err))
   end
end

function ClientMusic.install(ctx)
   if _installed or ctx ~= 'client' then
      return
   end
   _installed = true

   _arm_loading_music()
   -- default ON (C-720; G-970 accepted the G-969 fixes); mods.aoc.v143_fix=false is the kill switch
   _v143 = _loading_track ~= nil and radiant.util.get_config('v143_fix', true) ~= false
   if _loading_track then
      log:always('PATCH v143_handoff %s', _v143 and 'INSTALLED (owned channel displacement, bounded claim, terminal release to stock)'
         or 'SKIPPED (kill switch mods.aoc.v143_fix=false)')
   end

   local sp = rawget(_G, 'aoc')
   if sp then
      sp.overlay_music_cue = ClientMusic.overlay_cue
      sp.overlay_music_release = ClientMusic.overlay_release
      sp.menu_fade_out = ClientMusic.menu_fade_out
   end

   -- V301-EXEMPT: Failures are reported through the owning result channel.
   local ok, err = pcall(function()
      local Sound = require 'stonehearth.services.client.sound.sound_service'
      assert(type(Sound.recommend_music) == 'function', 'recommend_music missing')
      assert(type(Sound._change_music) == 'function', '_change_music missing')
      assert(type(Sound._choose_best_track) == 'function', '_choose_best_track missing')
      assert(type(Sound._update_music_channel) == 'function', '_update_music_channel missing')

      local old_recommend = Sound.recommend_music
      Sound.recommend_music = function(self, ...)
         self._sperf_music_dirty = true
         return old_recommend(self, ...)
      end

      local old_change = Sound._change_music
      Sound._change_music = function(self, now, ...)
         -- Hold the music channel during save loading. Browser time continues
         -- across screen changes and paused worlds. Release on UI readiness or
         -- an explicit overlay handoff.
         local scr = self._current_ui_screen
         local uw = rawget(_G, 'aoc')
         uw = uw and uw._ui_watch
         local ui_ready = uw and (uw.ui_ready or uw.game_joined) or false
         local nowRt = radiant.get_realtime()
         if _loading_track
               and (scr == 'game_screen' or scr == 'loading_screen')
               and not ui_ready
               and not self._sperf_loading_released then
            -- Wait 500 ms because a fresh menu VM briefly reports game_screen.
            if not self._sperf_hold_seen then
               self._sperf_hold_seen = nowRt
            elseif (nowRt - self._sperf_hold_seen) >= 0.5 then
               if _v143 then
                  -- G-968: the hold only holds; the claim waits for the page's playing cue
               elseif not self._sperf_loading_filled then
                  self._sperf_loading_filled = true
                  log:always('z44 v9: loading overlay owns audio')
                  _displace_engine_channel(self)
               end
               -- Release after 120 seconds if readiness never arrives; the
               -- next pass restores the screen's own music.
               if (nowRt - self._sperf_hold_seen) > 120 then
                  self._sperf_loading_released = true
                  local okSil, errSil = pcall(function()
                     self:_update_music_channel('music', _silence_track)
                  end)
                  if not okSil then
                     RF.once('z44.silence_release', errSil)
                  end
                  log:always('z44: releasing channel after 120 s without a UI-ready signal')
               end
            end
            return
         end
         self._sperf_hold_seen = nil
         if self._sperf_loading_filled and not self._sperf_loading_released then
            self._sperf_loading_released = true
            self._sperf_music_dirty = true
            log:always('z44 v9: UI ready; returning the channel to the stock service')
         end
         local t = radiant.get_realtime()
         if not self._sperf_music_dirty
               and self._sperf_last_scan
               and (t - self._sperf_last_scan) < 1 then
            return
         end
         self._sperf_music_dirty = nil
         self._sperf_last_scan = t
         return old_change(self, now, ...)
      end

      -- Replica of sound_service.lua:325-337 without the eager tostring call.
      Sound._choose_best_track = function(self, tracks)
         local best_priority, best_track
         for requestor, info in pairs(tracks) do
            local priority = info.priority or 0
            if not best_priority or priority > best_priority then
               best_priority, best_track = priority, info
            end
         end
         return best_track
      end
   end)

   if ok then
      log:always('PATCH e9_music_dirty_flag INSTALLED (1 Hz fallback active)')
   else
      log:always('PATCH e9_music_dirty_flag SKIPPED err=%s', tostring(err))
   end
end

return ClientMusic
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 8932c105
