--[[
   V-382 (gate v382_fix, default ON, kill switch
   mods.aoc.v382_fix=false; cell gate v382_cell; client): ACE's
   recommend_combat_music creates an UNOWNED realtime timer at combat
   end (ace_sound_service.lua:98-106). Since ACE 0.9.6.22 its callback
   returns when combat has restarted (:99-101), so a restart inside the
   fade window no longer loses the new combat music. Still open: when
   combat restarts AND ends again inside one fade window, the first
   end's timer fires with combat over, cuts the second fade short and
   plays the finished stinger, and the second timer plays it again.

   Fix: own the timer (_sperf_v382_timer). Taking a new end timer
   releases the previous owner first, and each callback runs the stock
   body only while its own handle is still the owned one, so a
   superseded callback can neither cut a newer fade short nor play a
   second stinger. The stock body runs untouched, its own restart check
   included; the timer is captured via a scoped, name-matched swap of
   radiant.set_realtime_timer during exactly this call.

   Receipt: one bounded `V382 DELIVERED #1` the first time a real
   (non-cell) end timer replaced one that was still pending -- the
   moment the original would have faded and played the stinger twice.
   Owning a timer alone is not a delivery. Calls while
   V382._cell_active is set book cell_events instead.

   Owner-exact release (CR-69 named defect): a release whose destroy
   throws is counted, reported once and kept for retry at the next call;
   it is never booked as released, and its callback stays superseded.
   Service destroy is not wrapped here: V-616 (and V-384 when on)
   already own the Sound destroy slot and pin it, so a release at
   destroy needs that shared owner (open rest of CR-69).

   V-804 (gate v804_fix, default on since 0.95, Alviun 2026-10-29; lives in
   this wrapper because it shares the pinned slot): when combat ends, the
   combat music keeps playing for HOLD_MS before the stock end branch runs.
   Combat that resumes inside the hold cancels it; the stock active branch
   then recommends the same playlist table, which ACE's
   _update_music_channel keeps playing, so no fade, no clock track and no
   new combat track (each opening decompressed its OGG synchronously,
   20-62 ms). While held, only stock's override assignment (:73) runs. The
   hold timer is owned like the end timer (owner-exact, a throwing release
   is retained). The V-382 cell runs without the hold. One bounded
   `V804 DELIVERED #1` the first time resumed combat cancelled a hold.
]]

local V382 = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v382'))
local _installed = false
local _c = { calls = 0, timers_owned = 0, stale_destroyed = 0,
             blocked_restarts = 0, faded = 0, err = 0,
             cell_events = 0, delivered = 0,
             superseded = 0, release_err = 0, retried = 0,
             v804_holds = 0, v804_held_calls = 0, v804_resumed = 0, v804_released = 0, v804_delivered = 0, v804_cell_resumed = 0 }
V382.counters = _c
V382._cell_active = false
V382._v804_cell = false    -- the V-804 cell drives the hold itself: its resumes are booked, never delivered
V382.v804 = false          -- set at install from mods.aoc.v804_fix
V382.HOLD_MS = 15000

local TIMER_NAME = 'Sound _on_threat_changed'
local HOLD_NAME = 'aoc v804 combat music hold'

local function _prevented(what)
   if V382._cell_active then
      _c.cell_events = _c.cell_events + 1
      return
   end
   if _c.delivered == 0 then
      _c.delivered = 1
      log:always('V382 DELIVERED #1 %s', what)
   end
end

-- destroys h; a throwing destroy is counted, reported once and kept on the service for retry (never booked released)
local function _release(self, h, why)
   if h == nil then return true end
   local ok, err = pcall(function() h:destroy() end)
   if ok then return true end
   _c.err = _c.err + 1
   _c.release_err = _c.release_err + 1
   local kept = rawget(self, '_sperf_v382_retained')
   if not kept then
      kept = {}
      rawset(self, '_sperf_v382_retained', kept)
   end
   kept[#kept + 1] = h
   if _c.release_err == 1 then
      log:always('V382 release of an owned combat-end timer failed (%s): %s; the handle is kept for retry and its callback stays blocked',
         why, tostring(err))
   end
   return false
end

local function _retry_retained(self)
   local kept = rawget(self, '_sperf_v382_retained')
   if not kept or #kept == 0 then return end
   rawset(self, '_sperf_v382_retained', nil)
   for _, h in ipairs(kept) do
      _c.retried = _c.retried + 1
      _release(self, h, 'retry')
   end
end

-- V-804: true when this call is held (the combat music keeps playing). Stock's thresholds (:85, :90).
local function _v804(self, music)
   local level = self._threat_level
   local active = self._is_in_combat and level and level > 0.109
   local hold = rawget(self, '_aoc_v804_hold')
   if active then
      if hold ~= nil then
         rawset(self, '_aoc_v804_hold', nil)
         _release(self, hold, 'combat resumed inside the hold')
         _c.v804_resumed = _c.v804_resumed + 1
         if V382._v804_cell then
            _c.v804_cell_resumed = _c.v804_cell_resumed + 1
         elseif _c.v804_delivered == 0 then
            _c.v804_delivered = 1
            log:always('V804 DELIVERED #1 combat resumed inside the %d ms hold: the combat music kept playing (no fade, no new track)', V382.HOLD_MS)
         end
      end
      return false
   end
   if not (self._combat_started and level and level <= 0.11) or rawget(self, '_aoc_v804_release') then
      return false
   end
   self._combat_music_override = music   -- stock :73; the rest of the body waits for the hold
   _c.v804_held_calls = _c.v804_held_calls + 1
   if hold == nil then
      local handle
      handle = radiant.set_realtime_timer(HOLD_NAME, V382.HOLD_MS, function()
         if rawget(self, '_aoc_v804_hold') ~= handle then return end
         rawset(self, '_aoc_v804_hold', nil)
         _c.v804_released = _c.v804_released + 1
         rawset(self, '_aoc_v804_release', true)
         local ok, err = pcall(self.recommend_combat_music, self, self._combat_music_override)
         rawset(self, '_aoc_v804_release', nil)
         if not ok then
            _c.err = _c.err + 1
            log:always('V804 hold release fault: %s', tostring(err))
         end
      end)
      rawset(self, '_aoc_v804_hold', handle)
      _c.v804_holds = _c.v804_holds + 1
   end
   return true
end

local function _install()
   assert(rawget(_G, 'stonehearth_ace'), 'ACE not present')
   local Sound = radiant.mods.require('stonehearth.services.client.sound.sound_service')
   assert(type(Sound) == 'table', 'Sound saknas')
   assert(rawget(Sound, '_sperf_v382') == nil, 'already patched')
   local old = Sound.recommend_combat_music
   assert(type(old) == 'function', 'recommend_combat_music saknas')
   local d = debug.getinfo(old, 'S')
   assert(d.short_src:find('ace_sound_service', 1, true)
      and d.linedefined == 70 and d.lastlinedefined == 108,
      'recommend_combat_music driftad: ' .. tostring(d.short_src) .. ':'
         .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   Sound._sperf_v382 = true

   Sound.recommend_combat_music = function(self, music, ...)
      _c.calls = _c.calls + 1
      pcall(_retry_retained, self)
      if V382.v804 and not V382._cell_active then
         local okh, held = pcall(_v804, self, music)
         if okh and held then return end
         if not okh then _c.err = _c.err + 1 end
      end
      -- Scoped, name-matched capture of the end timer.
      local saved = radiant.set_realtime_timer
      radiant.set_realtime_timer = function(name, delay, cb, ...)
         if name == TIMER_NAME and type(cb) == 'function' then
            local handle
            local guarded = function(...)
               local fire = true
               pcall(function()
                  if rawget(self, '_sperf_v382_timer') ~= handle then
                     -- a newer end timer (or none) owns the fade: this callback was superseded
                     _c.superseded = _c.superseded + 1
                     fire = false
                  else
                     self._sperf_v382_timer = nil
                  end
               end)
               if fire then
                  -- the stock callback keeps the music itself when combat has restarted (:99-101)
                  if not self._combat_started then _c.faded = _c.faded + 1 end
                  return cb(...)
               end
            end
            handle = saved(name, delay, guarded, ...)
            pcall(function()
               local prev = rawget(self, '_sperf_v382_timer')
               if prev ~= nil and prev ~= handle then
                  -- combat restarted and ended again before the earlier fade completed
                  _release(self, prev, 'replaced by a newer end timer')
                  _c.stale_destroyed = _c.stale_destroyed + 1
                  _prevented('combat ended again inside the fade window: the earlier end-timer was destroyed before it could cut the new fade short and play a second stinger')
               end
               self._sperf_v382_timer = handle
               _c.timers_owned = _c.timers_owned + 1
            end)
            return handle
         end
         return saved(name, delay, cb, ...)
      end
      local ok, r = pcall(old, self, music, ...)
      radiant.set_realtime_timer = saved
      if not ok then error(r, 0) end
      return r
   end
end

-- Arms 5-9 live outside the arm-1-4 closure on purpose: one giant
-- closure per cell is how Lua 5.1's per-closure ceilings get hit.
-- `env` carries the shared fixture (fake service, pending timers and
-- the recs sink) so this function keeps its own upvalues at zero.
local function _extra_arms(env, check)
   local fake, pending = env.fake, env.pending

   -- Threshold parity with the stock branches
   -- (ace_sound_service.lua:85/:90): 0.109 is NOT > 0.109, so with
   -- _combat_started true it takes the END branch and arms a timer.
   local p0 = #pending
   fake._sperf_v382_timer = nil
   fake._is_in_combat = true
   fake._threat_level = 0.109
   fake._combat_started = true
   env.reset()
   fake:recommend_combat_music(nil)
   check(#pending == p0 + 1 and #env.recs() == 1,
      'arm5: 0.109 gar till end-grenen exakt som stock (timers=' .. (#pending - p0) .. ')')

   local p1 = #pending
   fake._is_in_combat = true
   fake._threat_level = 0.1091
   fake._combat_started = false
   env.reset()
   fake:recommend_combat_music(nil)
   local r6 = env.recs()
   check(#pending == p1 and #r6 == 2 and r6[1] == 'music=pl',
      'arm6: strax over troskeln ger aktiv strid utan timer')

   local p2 = #pending
   fake._is_in_combat = false
   fake._threat_level = 0
   fake._combat_started = false
   env.reset()
   fake:recommend_combat_music(nil)
   check(#pending == p2 and #env.recs() == 0,
      'arm7: ingen strid och inget pagaende slut -> ingen atgard')

   -- 20 combat cycles (end, restart) inside one fade window: every end
   -- timer but the last is released when its successor is taken.
   local first = #pending   -- arm 5's end timer, still pending and owned
   for _ = 1, 20 do
      fake._is_in_combat = false
      fake._threat_level = 0
      fake._combat_started = true
      fake:recommend_combat_music(nil)
      fake._is_in_combat = true
      fake._threat_level = 0.5
      fake:recommend_combat_music(nil)
   end
   local alive = 0
   for i = first, #pending do
      if not pending[i].destroyed then alive = alive + 1 end
   end
   check(#pending == first + 20 and alive == 1 and rawequal(fake._sperf_v382_timer, pending[#pending]),
      'arm8: 20 stridscykler lamnar bara den senaste timern agd (odestruerade=' .. alive .. ')')

   -- The owned callback that fires after a restart clears its ownership
   -- and leaves the music to the stock restart check.
   local h = pending[#pending]
   env.reset()
   h.cb()
   check(fake._sperf_v382_timer == nil and #env.recs() == 0, 'arm9: agd callback efter omstart nollar agarskapet och rensar ingenting')
end

local function _run_cell()
   local fails = {}
   local function check(cond, name)
      if not cond then fails[#fails + 1] = name end
   end
   local Sound = radiant.mods.require('stonehearth.services.client.sound.sound_service')
   if rawget(Sound, '_sperf_v382') == nil then
      log:always('V382CELL FAIL fails=[fixen inte installerad (v382_fix=true kravs)]')
      return
   end
   local saved_timer = radiant.set_realtime_timer
   local d0 = _c.delivered
   V382._cell_active = true
   local ok, err = pcall(function()
      -- Deterministic timer stub: capture callbacks, fire manually.
      local pending = {}
      radiant.set_realtime_timer = function(name, delay, cb)
         local h = { cb = cb, destroyed = false }
         h.destroy = function() h.destroyed = true end
         pending[#pending + 1] = h
         return h
      end
      local recs = {}
      local fake = setmetatable({
         _log = { error = function() end },
         _kingdom = 'stonehearth:kingdoms:ascendancy',
         _constants = { music = { combat = {
               kingdoms = { ['stonehearth:kingdoms:ascendancy'] = { combat_playlist = 'pl' } },
               ambient = 'amb',
               kill_combat_music = { fade_in = 2000 },
            } },
            sounds = { combat_finished_sound = 'sting' } },
         recommend_game_music = function(self2, req, ch, m)
            recs[#recs + 1] = tostring(ch) .. '=' .. tostring(m)
         end,
         _play_sound = function(self2, s) recs[#recs + 1] = 'sound=' .. tostring(s) end,
      }, { __index = Sound })

      -- Arm 1: combat end arms an OWNED end-timer.
      fake._is_in_combat = false
      fake._threat_level = 0
      fake._combat_started = true
      local o0 = _c.timers_owned
      fake:recommend_combat_music(nil)
      check(#pending == 1 and _c.timers_owned == o0 + 1
         and fake._sperf_v382_timer ~= nil,
         'arm1: end-branchen ger en agd timer')

      -- Arm 2: a restart leaves the pending end-timer to the stock
      -- restart check: its callback clears nothing.
      fake._is_in_combat = true
      fake._threat_level = 0.5
      local s0 = _c.stale_destroyed
      fake:recommend_combat_music(nil)
      local kept = not pending[1].destroyed and rawequal(fake._sperf_v382_timer, pending[1]) and _c.stale_destroyed == s0
      recs = {}
      pending[1].cb()
      check(kept and #recs == 0 and fake._sperf_v382_timer == nil,
         'arm2: omstart lamnar fade-timern at stockens egen omstartskontroll')

      -- Arm 3: end, restart and end again inside one fade window: the
      -- first end-timer is released when the second is taken and its
      -- late callback is inert.
      fake._is_in_combat = false
      fake._threat_level = 0
      fake:recommend_combat_music(nil)
      local h = pending[#pending]
      fake._is_in_combat = true
      fake._threat_level = 0.5
      fake:recommend_combat_music(nil)
      fake._is_in_combat = false
      fake._threat_level = 0
      fake:recommend_combat_music(nil)
      local h2 = pending[#pending]
      local sup0, f0 = _c.superseded, _c.faded
      recs = {}
      h.cb()
      check(h.destroyed and h2 ~= h and _c.stale_destroyed == s0 + 1 and rawequal(fake._sperf_v382_timer, h2)
         and _c.superseded == sup0 + 1 and _c.faded == f0 and #recs == 0,
         'arm3: ersatt slut-timer rivs och dess sena callback ar verkningslos')

      -- Arm 4: the owned fade completes stock-exact, once
      -- (music nil + ambient nil + stinger).
      recs = {}
      h2.cb()
      check(_c.faded == f0 + 1 and #recs == 3 and recs[3] == 'sound=sting' and fake._sperf_v382_timer == nil,
         'arm4: normal fade kor stockcallbacken exakt, en gang')

      _extra_arms({
         fake = fake,
         pending = pending,
         reset = function() recs = {} end,
         recs = function() return recs end,
      }, check)
   end)
   radiant.set_realtime_timer = saved_timer
   V382._cell_active = false
   check(_c.delivered == d0 and _c.cell_events >= 3, 'provenance: cell events booked as cell_events, no receipt')
   if not ok then
      log:always('V382CELL FAIL err=%s', tostring(err))
      return
   end
   log:always('V382CELL %s arms=10 (agd timer, omstart utan rivning, ersatt timer riven, stockfade, trosklar 0.109/0.11, 20 cykler, agarnollning, kvittoprovenans; paus/save-ben kraver live-session)%s',
      #fails == 0 and 'PASS' or 'FAIL',
      #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
end

function V382.install(ctx)
   if _installed or ctx ~= 'client' then
      return
   end
   _installed = true
   local want_fix = radiant.util.get_config('v382_fix', true) == true
   local want_cell = radiant.util.get_config('v382_cell', false) == true
   local want_hold = radiant.util.get_config('v804_fix', true) ~= false
   if not want_fix then
      log:always('PATCH v382_fix SKIPPED (kill switch mods.aoc.v382_fix=false)')
      log:always('PATCH v804_fix SKIPPED (%s)', want_hold and 'needs v382_fix, whose wrapper carries the hold' or 'kill switch mods.aoc.v804_fix=false')
   end
   if not want_fix and not want_cell then
      return
   end
   if want_fix then
      local ok, err = pcall(_install)
      log:always('PATCH v382_fix %s%s',
         ok and 'INSTALLED (agd combat-end-timer med statusguard)' or 'SKIPPED',
         ok and '' or (' err=' .. tostring(err)))
      if ok then
         pcall(function()
            require('lib.perf_counters').register('v382', _c)
         end)
         V382.v804 = want_hold
         if want_hold then
            log:always('PATCH v804_fix INSTALLED (combat music keeps playing %d ms after combat ends; combat that resumes in that time keeps the same track)', V382.HOLD_MS)
         else
            log:always('PATCH v804_fix SKIPPED (kill switch mods.aoc.v804_fix=false)')
         end
      else
         log:always('PATCH v804_fix SKIPPED (v382_fix did not install)')
      end
   end
   if want_cell then
      radiant.set_realtime_timer('sperf v382 cell', 34000, function()
         local ok, err = pcall(_run_cell)
         if not ok then
            log:always('V382CELL FAIL err=%s', tostring(err))
         end
      end)
   end
end

return V382
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 1526fdf8
