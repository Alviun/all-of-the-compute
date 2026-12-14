--[[
   V-1322 sounds that share one track key (v1322_fix, default on; kill switch mods.aoc.v1322_fix=false; server;
   lib.mp_gate first). Alviun 2026-12-12 listened to the clips: «du kan göra 1322 och 1417 lösta».

   An effect's tracks are a JSON object, and the game's reading keeps one value per key. Five effect files name several
   sound tracks "sound", so only one of them plays:
     the tower shot `fire` of ACE's gourd and potato shooters and the base game's turnip shooter
       (data/rigs/entities/gizmos/<tower>/effects/fire.json: fire 0 ms, pull 370 ms, lock 400 ms);
     the hearthling's and the rabbit's `chop_and_light` (ACE's files in place of the base game's
       rigs/entities/{humans,rabbit_biped}/effects/chop_and_light.json: a chop at 200 ms and three flint strikes;
       the cook makes the giant pumpkin soup with it, mega_pumpkin.json:64).
   AOC carries a copy of each with every track kept and the sound keys given their own names
   (aoc/data/effects/v1322/, written by tools/gen_v1322_effects.py from the real files).

   Fix: a wrapper on the live EffectManager:_get_effect_path (radiant/modules/effects/effect_manager.lua:141-154, the
   one place an effect name becomes a file for the server's EffectTracks, the effect list the client plays from,
   get_effect_json and has_effect). For the names `fire` and `chop_and_light` a resolved path that is one of the five
   files becomes its copy. The animation inside a copy is found through the entity's own rig, as for every effect (ACE's
   own data/effects/monument/monument_radiant_shrine_effect.json is played the same way). A pair is armed only when the
   game's reading of the source equals the copy but for the sound tracks and keeps exactly one of the copy's sound
   tracks (which one is logged): a source that changed keeps its own path. The class is reached at the first effect
   manager the game makes (V-638's discovery).
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1322'))

local _installed = false
local _c = { armed = 0, swapped = 0, swapped_fire = 0, swapped_chop = 0, mp = 0, faults = 0, delivered = 0 }
V.counters = _c
V._cell_active = false

V.PIN = { 'radiant/modules/effects/effect_manager.lua', 141, 154, '2311c8d5:666' }
V.NAMES = { fire = 'swapped_fire', chop_and_light = 'swapped_chop' }
V.COPY_ROOT = '/aoc/data/effects/v1322/'
-- the source path as the game resolves it (normalized) -> the copy and its renamed sound keys in file order
V.PAIRS = {
   ['stonehearth_ace/data/rigs/entities/gizmos/gourd_shooter/effects/fire.json'] =
      { copy = 'gourd_shooter_fire', sounds = { 'sound_fire', 'sound_pull', 'sound_lock' } },
   ['stonehearth_ace/data/rigs/entities/gizmos/potato_shooter/effects/fire.json'] =
      { copy = 'potato_shooter_fire', sounds = { 'sound_fire', 'sound_pull', 'sound_lock' } },
   ['stonehearth/data/rigs/entities/gizmos/turnip_shooter/effects/fire.json'] =
      { copy = 'turnip_shooter_fire', sounds = { 'sound_fire', 'sound_pull', 'sound_lock' } },
   ['stonehearth/data/rigs/entities/humans/effects/chop_and_light.json'] =
      { copy = 'humans_chop_and_light', sounds = { 'sound_chop', 'sound_flint_1', 'sound_flint_2', 'sound_flint_3' } },
   ['stonehearth/data/rigs/entities/rabbit_biped/effects/chop_and_light.json'] =
      { copy = 'rabbit_biped_chop_and_light', sounds = { 'sound_chop', 'sound_flint_1', 'sound_flint_2', 'sound_flint_3' } },
}
-- normalized source path -> copy path, for the pairs that passed their check
local _armed = {}
V.armed = _armed
-- normalized source path -> the copy's key of the one sound the game's reading keeps, or the reason it is not armed
V.kept = {}

V._deps = {
   body_hash = function(fn) return require('patches.thought_icon_guard').body_hash(fn) end,
   load_json = function(path) return radiant.resources.load_json(path, true, false) end,
   discover = function(on_class) return require('patches.v638_rabbitchop').discover(radiant.effects, on_class) end,
}

local function _pinned(fn, pin)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   local h = V._deps.body_hash(fn)
   if src:sub(-#pin[1]) == pin[1] and d.linedefined == pin[2] and d.lastlinedefined == pin[3] and h == pin[4] then return true end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(h)
end
V._pinned = _pinned

-- lower case, forward slashes, no leading slash, "dir/../" folded
function V.norm(path)
   local p = tostring(path):gsub('\\', '/'):lower():gsub('^/+', '')
   local out = {}
   for seg in p:gmatch('[^/]+') do
      if seg == '..' and #out > 0 and out[#out] ~= '..' then
         out[#out] = nil
      elseif seg ~= '.' then
         out[#out + 1] = seg
      end
   end
   return table.concat(out, '/')
end

local function _same(a, b)
   if type(a) ~= type(b) then return false end
   if type(a) ~= 'table' then return a == b end
   for k, v in pairs(a) do if not _same(v, b[k]) then return false end end
   for k in pairs(b) do if a[k] == nil then return false end end
   return true
end
V._same = _same

-- the copy's key of the one sound track the game kept, or nil and why the pair is not armed
function V.check_pair(source, copy, sounds)
   if type(source) ~= 'table' or type(source.tracks) ~= 'table' then return nil, 'source not loaded' end
   if type(copy) ~= 'table' or type(copy.tracks) ~= 'table' then return nil, 'copy not loaded' end
   for k, v in pairs(source) do if k ~= 'tracks' and not _same(v, copy[k]) then return nil, 'top level ' .. tostring(k) end end
   for k in pairs(copy) do if k ~= 'tracks' and source[k] == nil then return nil, 'top level ' .. tostring(k) end end
   local renamed = {}
   for _, key in ipairs(sounds) do renamed[key] = true end
   for k, v in pairs(source.tracks) do
      if k ~= 'sound' and (renamed[k] or not _same(v, copy.tracks[k])) then return nil, 'track ' .. tostring(k) end
   end
   for k in pairs(copy.tracks) do
      if not renamed[k] and source.tracks[k] == nil then return nil, 'track ' .. tostring(k) end
      if renamed[k] and source.tracks[k] ~= nil then return nil, 'track ' .. tostring(k) .. ' in the source' end
   end
   if source.tracks.sound == nil then return nil, 'no sound track in the source' end
   local kept
   for _, key in ipairs(sounds) do
      if copy.tracks[key] == nil then return nil, 'copy lacks ' .. key end
      if _same(source.tracks.sound, copy.tracks[key]) then
         if kept then return nil, 'two copy tracks equal the kept one' end
         kept = key
      end
   end
   if not kept then return nil, 'the kept sound is none of the copy\'s' end
   return kept
end

function V.arm_pairs()
   local n = 0
   for key, pair in pairs(V.PAIRS) do
      local copy_path = V.COPY_ROOT .. pair.copy .. '.json'
      local ok, kept, why = pcall(function() return V.check_pair(V._deps.load_json('/' .. key), V._deps.load_json(copy_path), pair.sounds) end)
      if ok and kept then
         _armed[key] = copy_path
         V.kept[key] = kept
         n = n + 1
      else
         V.kept[key] = 'not armed: ' .. tostring(ok and why or kept)
      end
   end
   _c.armed = n
   return n
end

function V.wrap_path(orig)
   return function(self, effect_name)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return orig(self, effect_name)
      end
      local path = orig(self, effect_name)
      local counter = V.NAMES[effect_name]
      if counter then
         local ok, copy = pcall(function() return _armed[V.norm(path)] end)
         if not ok then
            _c.faults = _c.faults + 1
         elseif copy then
            _c.swapped = _c.swapped + 1
            _c[counter] = _c[counter] + 1
            if _c.delivered == 0 and not V._cell_active then
               _c.delivered = 1
               pcall(function() log:always('V1322 DELIVERED #1 the effect %s played all its sounds from AOC\'s copy %s', tostring(effect_name), tostring(copy)) end)
            end
            return copy
         end
      end
      return path
   end
end

function V.arm(cls)
   assert(type(cls) == 'table' and rawget(cls, '_aoc_v1322') == nil, 'EffectManager class missing or already patched')
   local ok, why = _pinned(rawget(cls, '_get_effect_path'), V.PIN)
   assert(ok, '_get_effect_path is not the pinned body: ' .. tostring(why))
   local n = V.arm_pairs()
   assert(n > 0, 'no pair passed its check')
   rawset(cls, '_aoc_v1322', true)
   cls._get_effect_path = V.wrap_path(rawget(cls, '_get_effect_path'))
   return n
end

function V.state()
   local s = {}
   for k, v in pairs(_c) do s[k] = v end
   return s
end

function V._reset()
   _installed = false
   for k in pairs(_c) do _c[k] = 0 end
   for k in pairs(_armed) do _armed[k] = nil end
   for k in pairs(V.kept) do V.kept[k] = nil end
end

local function _kept_text()
   local parts = {}
   for key, pair in pairs(V.PAIRS) do parts[#parts + 1] = pair.copy .. '=' .. tostring(V.kept[key]) end
   table.sort(parts)
   return table.concat(parts, ', ')
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v1322_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v1322_fix', true) == false then
      log:always('PATCH v1322_fix SKIPPED (kill switch mods.aoc.v1322_fix=false)')
      return
   end
   local ok, err = pcall(V._deps.discover, function(cls)
      local oka, n = pcall(V.arm, cls)
      if oka then
         pcall(function() require('lib.perf_counters').register('v1322', _c) end)
         log:always('PATCH v1322_fix INSTALLED (%d effects play every sound track from AOC\'s copies; the game\'s reading kept: %s)', n, _kept_text())
      else
         log:always('PATCH v1322_fix SKIPPED err=%s', tostring(n))
      end
   end)
   if not ok then
      log:always('PATCH v1322_fix SKIPPED err=%s', tostring(err))
   else
      log:always('V1322 armed: waiting for the first effect manager to bind the live class')
   end
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 6a819f01
