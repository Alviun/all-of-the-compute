--[[
   V-1133 The title screen is drawn at a bounded frame rate (gate v1133_fix, default on; kill switch
   mods.aoc.v1133_fix=false; mods.aoc.menu_fps sets the rate, default 60; client only).

   With nothing to play the client loop presents as fast as it can: measured on one PC on the title screen at
   3840x2160, 692 frames a second, 2.4 processor cores in use and 0.62 ms of graphics card time a frame (237 frames
   a second with vsync on a 240 Hz display). The engine has no frame limit a mod can set: vsync follows the display's
   own rate, its call rebuilds far more than the swap interval and a later settings save can persist it.

   While the title screen itself is on the page, each frame start waits until 1/menu_fps s has passed since the
   previous one. The client loop has no wait and Lua has no safe blocking one, so the wait reads the realtime clock
   in a loop: what is saved is drawn frames (60 a second, 1.6 cores and 0.45 ms a frame in the same measurement). A
   lower processor load is not guaranteed on another machine.
   The title page tells this module that it is up (aoc:menucap_title, sent again every 2 s) and that it is gone; the
   limit holds only for 3 s after the last such word and only while the engine's own screen state is the title
   screen. Loading, world generation and the game itself are never held: the frame trace is destroyed the moment the
   title is gone or its word is late.

   V-1162 (gate v1162_fix, default on since the load pair loadpair_1724499587466sp_20261130_131705 showed the load no
   longer: 29.58 / 29.92 s load, 35.55 / 35.52 s to playable, held 678-700 of 705-735 frames; kill switch
   mods.aoc.v1162_fix=false): the
   loading screen is drawn the same way. It is its own page (ui/root/loading.html, where the mod's page scripts do not
   run) shown while the engine's screen is 'loading_screen', and the client's Lua starts again for the load
   (loadpair_1724499587466sp_20261130_130615), so the limit follows the engine's screen state in the client that
   shows it: held from the moment the screen is the loading screen (at install or at the screen change) until it is
   not, checked every LOAD_CHECK frames and at every screen change, at most LOAD_MAX_US. One row per held loading
   screen: `V1162 loading screen held <held> of <frames> frames (<why>)`.
]]

local V1133 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1133'))
local _installed = false
local _enabled = false
local _trace = nil
local _last = nil          -- realtime us of the previous frame start under the limit
local _alive_until = 0     -- realtime us until which the title page's last word holds
local _blocked = false     -- a game session started after the title page's first word
local _seen_game = false
local _c = { words = 0, starts = 0, stops = 0, held_frames = 0, frames = 0, late = 0, faults = 0,
             load_words = 0, load_starts = 0, load_held = 0, load_frames = 0 }
local _v1162 = false       -- the loading screen is held too (mods.aoc.v1162_fix)
local _mode = nil          -- 'title' or 'loading' while the trace holds frames
local _load_mark = nil     -- load_held / load_frames when the current loading hold began
V1133.counters = _c
V1133.ALIVE_US = 3000000
V1133.period_us = 16667

V1133._deps = {
   now_us = function() return require('lib.clock_us').now_us() end,   -- V-1197: whole across the clock's wrap
   screen = function() return _radiant.client.get_current_ui_screen() end,
   trace = function(fn) return _radiant.client.trace_render_frame():on_frame_start('aoc menu frame limit', fn) end,
}

local function _stop(why)
   if _trace ~= nil then
      local t = _trace
      _trace = nil
      pcall(function() t:destroy() end)
      _c.stops = _c.stops + 1
      if why == 'late' then _c.late = _c.late + 1 end
      if _mode == 'loading' and _load_mark then
         local held, frames = _c.load_held - _load_mark[1], _c.load_frames - _load_mark[2]
         _load_mark = nil
         pcall(function() log:always('V1162 loading screen held %d of %d frames (%s)', held, frames, tostring(why)) end)
      end
   end
   _mode = nil
   _last = nil
end
V1133._stop = _stop

-- One frame start under the limit.
function V1133._frame()
   local now = V1133._deps.now_us()
   if now > _alive_until then
      _stop('late')
      return
   end
   _c.frames = _c.frames + 1
   local loading = _mode == 'loading'
   if loading then
      _c.load_frames = _c.load_frames + 1
      if _c.load_frames % V1133.LOAD_CHECK == 0 then
         local ok, screen = pcall(V1133._deps.screen)
         if not (ok and screen == 'loading_screen') then
            _alive_until = 0
            _stop('left')
            return
         end
      end
   end
   if _last ~= nil then
      local due = _last + V1133.period_us
      if now < due then
         _c.held_frames = _c.held_frames + 1
         if loading then _c.load_held = _c.load_held + 1 end
         local spins = 0
         -- bounded: a clock that stands still or runs backwards ends the wait
         repeat
            local t = V1133._deps.now_us()
            spins = spins + 1
            if t < now then break end
            now = t
         until now >= due or spins >= 4000000
      end
   end
   _last = now
end

-- A game session starts (a load or a new game from the title screen): the limit ends and stays off until the
-- engine has shown the game and is back on the title screen. The title session's own server_ready comes before the
-- title page's first word and is not counted.
function V1133.session_started()
   if _c.words == 0 then return end
   _blocked = true
   -- a held loading screen (V-1162) goes on through the session start of the load it shows
   if _mode ~= 'loading' then
      _alive_until = 0
      _stop('session')
   end
end

function V1133.screen_changed()
   V1133.loading_screen()
   local ok, screen = pcall(V1133._deps.screen)
   if not ok then return end
   if screen == 'game_screen' then
      _seen_game = true
      _alive_until = 0
      _stop('game')
   elseif screen == 'title_screen' and _seen_game then
      _seen_game = false
      _blocked = false
   end
end

-- starts (or keeps) the frame trace for `mode`; a trace of the other mode is ended first
local function _hold(mode)
   if _trace ~= nil and _mode ~= mode then _stop('switch') end
   _alive_until = V1133._deps.now_us() + V1133.ALIVE_US
   if _trace == nil then
      local ok, trace = pcall(V1133._deps.trace, V1133._frame)
      if ok and trace ~= nil then
         _trace = trace
         _mode = mode
         _last = nil
         _c.starts = _c.starts + 1
         if mode == 'loading' then
            _c.load_starts = _c.load_starts + 1
            _load_mark = { _c.load_held, _c.load_frames }
         end
      else
         _c.faults = _c.faults + 1
         return { ok_n = 1, limited = 0, enabled = 1 }
      end
   end
   return { ok_n = 1, limited = 1, enabled = 1, fps = math.floor(1000000 / V1133.period_us + 0.5) }
end

-- The title page's word: alive == 1 while the title screen is on the page, anything else when it is gone.
function V1133.title(alive)
   _c.words = _c.words + 1
   if not _enabled then return { ok_n = 1, limited = 0, enabled = 0 } end
   -- a held loading screen (V-1162) is not taken over by a title word: the page sends none while it shows the loading
   -- screen, and a late one changes nothing
   local on = tonumber(alive) == 1 and not _blocked and _mode ~= 'loading'
   if on then
      local ok, screen = pcall(V1133._deps.screen)
      on = ok and screen == 'title_screen'
   end
   if not on then
      if _mode ~= 'loading' then
         _alive_until = 0
         _stop('gone')
      end
      return { ok_n = 1, limited = 0, enabled = 1 }
   end
   return _hold('title')
end

-- V-1162: held while the engine's screen is its loading screen; ended when it is not
V1133.LOAD_CHECK = 30
V1133.LOAD_MAX_US = 600000000
function V1133.loading_screen()
   if not (_enabled and _v1162) then return false end
   _c.load_words = _c.load_words + 1
   local ok, screen = pcall(V1133._deps.screen)
   if ok and screen == 'loading_screen' then
      local r = _hold('loading')
      if r.limited == 1 then _alive_until = V1133._deps.now_us() + V1133.LOAD_MAX_US end
      return r.limited == 1
   end
   if _mode == 'loading' then
      _alive_until = 0
      _stop('left')
   end
   return false
end

function V1133.state()
   return { enabled = _enabled and 1 or 0, limited = _trace ~= nil and 1 or 0, blocked = _blocked and 1 or 0,
            loading = _v1162 and 1 or 0, mode = _mode or '', load_words = _c.load_words, load_starts = _c.load_starts,
            load_held = _c.load_held, load_frames = _c.load_frames,
            period_us = V1133.period_us, words = _c.words,
            starts = _c.starts, stops = _c.stops, frames = _c.frames, held_frames = _c.held_frames, late = _c.late, faults = _c.faults }
end

function V1133._reset()
   _stop('reset')
   _installed, _enabled, _alive_until, _blocked, _seen_game, _v1162, _mode, _load_mark = false, false, 0, false, false, false, nil, nil
   for k in pairs(_c) do _c[k] = 0 end
end

function V1133.install(ctx)
   if _installed or ctx ~= 'client' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v1133_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v1133_fix', true) == false then
      log:always('PATCH v1133_fix SKIPPED (kill switch mods.aoc.v1133_fix=false)')
      return
   end
   local fps = tonumber(radiant.util.get_config('menu_fps', 60)) or 60
   fps = math.max(20, math.min(fps, 240))
   V1133.period_us = math.floor(1000000 / fps)
   local ok = type(_radiant.client) == 'table' or type(_radiant.client) == 'userdata'
   ok = ok and pcall(function() assert(type(_host.get_realtime_us) == 'function' and _radiant.client.trace_render_frame and _radiant.client.get_current_ui_screen) end)
   if not ok then
      log:always('PATCH v1133_fix SKIPPED (the client has no frame trace, realtime clock or screen state)')
      return
   end
   _enabled = true
   -- not a tail call: get_config names the mod from this frame
   local v1162 = radiant.util.get_config('v1162_fix', true)
   _v1162 = v1162 == true
   pcall(function()
      radiant.events.listen(radiant, 'radiant:client:server_ready', function() V1133.session_started() end)
      radiant.events.listen(radiant, 'radiant:client:ui_screen_changed', function() V1133.screen_changed() end)
   end)
   log:always('PATCH v1133_fix INSTALLED (the title screen is drawn at %d frames a second at most; loading and the game are not held)', fps)
   log:always('PATCH v1162_fix %s', _v1162 and ('INSTALLED (the loading screen is drawn at ' .. fps .. ' frames a second at most)')
      or 'SKIPPED (kill switch mods.aoc.v1162_fix=false)')
   -- a client started for a load shows the loading screen already
   pcall(V1133.loading_screen)
end

return V1133
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file b2b2029f
