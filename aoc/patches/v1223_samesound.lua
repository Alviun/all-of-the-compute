--[[
   V-1223 A day/night boundary does not restart a weather sound whose description is the same (gate v1223_fix, default
   on; kill switch mods.aoc.v1223_fix=false; client; stock and ACE).

   The sound service changes a channel's track in _update_music_channel (stock sound_service.lua:339-366, ACE's copy
   ace_sound_service.lua:276-303) and keeps the playing one only when the new description is the same table (its own
   TODO: "don't compare tables pointers directly"). The weather's day and night descriptions are separate tables
   (data/sounds/sound_constants.json), and in the base game eight weathers (blizzard, foggy, rain, sandstorm, snow,
   thunderstorm, titanstorm, windy) give the same looping track with the same volume and fade for both, so every
   boundary at 7:00 and 22:00 sends play_music for the track already playing: the engine empties the channel's queue,
   fades out and opens the same track again (Codex G-1324; CR-631 measured the restart in game).

   Fix: when the new description is another table with exactly the same content (every field, no playlist), the cache
   takes the new table as stock leaves it and the random draw stock makes for the track list is made the same way
   (_choose_random_track), but nothing is sent to the engine: the track keeps playing. Any difference (ACE's day and
   night volumes differ, so with ACE the volume change still restarts the track as before), a playlist, the same table
   or a first description all run the original.
]]

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1223'))
local _installed = false
local _c = { kept = 0, passed = 0, faults = 0, delivered = 0 }
V.counters = _c
V.CLASS = 'stonehearth.services.client.sound.sound_service'
V.PINS = {
   { 'stonehearth/services/client/sound/sound_service.lua', 339, 366, '6d9f9725:1218' },
   { 'stonehearth_ace/monkey_patches/ace_sound_service.lua', 276, 303, '1fbaac03:1284' },
}

function V._pinned(fn)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or d.short_src or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   local h = require('patches.thought_icon_guard').body_hash(fn)
   for _, pin in ipairs(V.PINS) do
      if src:sub(-#pin[1]) == pin[1] and d.linedefined == pin[2] and d.lastlinedefined == pin[3] and h == pin[4] then return true end
   end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(h)
end

-- the same content: every key of either table, values equal or (tables) the same content, a few levels deep
local function _same(a, b, depth)
   if a == b then return true end
   if type(a) ~= 'table' or type(b) ~= 'table' or depth > 4 then return false end
   for k, v in pairs(a) do
      if not _same(v, rawget(b, k), depth + 1) then return false end
   end
   for k in pairs(b) do
      if rawget(a, k) == nil then return false end
   end
   return true
end
V._same = _same

function V._wrap(old)
   return function(self, channel_name, info, ...)
      local cache = self._current_music_info
      local cur = type(cache) == 'table' and cache[channel_name] or nil
      if type(cur) == 'table' and type(info) == 'table' and cur ~= info
            and cur.playlist == nil and info.playlist == nil and _same(cur, info, 1) then
         cache[channel_name] = info
         -- the draw stock's _get_trackinfo makes for a track list, so the client's random sequence is unchanged
         local ok = pcall(self._choose_random_track, self, info.track)
         if not ok then _c.faults = _c.faults + 1 end
         _c.kept = _c.kept + 1
         if _c.delivered == 0 then
            _c.delivered = 1
            pcall(function() log:always('V1223 DELIVERED #1 the %s channel kept playing a track whose description did not change', tostring(channel_name)) end)
         end
         return
      end
      _c.passed = _c.passed + 1
      return old(self, channel_name, info, ...)
   end
end

-- exposed for the offline test
function V._install(C)
   assert(type(C) == 'table', 'the sound service class is missing')
   assert(rawget(C, '_aoc_v1223') == nil, 'already patched')
   assert(type(C._choose_random_track) == 'function', '_choose_random_track missing')
   local ok, why = V._pinned(C._update_music_channel)
   assert(ok, '_update_music_channel is not the stock or ACE body: ' .. tostring(why))
   C._aoc_v1223 = true
   C._update_music_channel = V._wrap(C._update_music_channel)
end

function V.install(ctx)
   if _installed or ctx ~= 'client' then return end
   _installed = true
   if radiant.util.get_config('v1223_fix', true) == false then
      log:always('PATCH v1223_fix SKIPPED (kill switch mods.aoc.v1223_fix=false)')
      return
   end
   local ok, err = pcall(function()
      local C = radiant.mods.require(V.CLASS)
      local svc = rawget(_G, 'stonehearth') and stonehearth.sound
      assert(not (type(svc) == 'table' and rawget(svc, '_update_music_channel') ~= nil), 'the live service has its own _update_music_channel')
      V._install(C)
   end)
   if ok then pcall(function() require('lib.perf_counters').register('v1223', _c) end) end
   log:always('PATCH v1223_fix %s', ok and 'INSTALLED (a day/night boundary keeps a weather sound playing when its description is the same)'
      or ('SKIPPED err=' .. tostring(err)))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file cbc8ac83
