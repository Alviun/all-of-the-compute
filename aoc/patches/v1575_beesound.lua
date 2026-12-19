--[[
   V-1575 (sound; default on, kill switch mods.aoc.v1575_fix=false; server; ACE only).

   A pollinated crop's effect (ACE data/effects/bee_skep/pollinated_crop.json, run by the buff
   stonehearth_ace:buffs:pollinated:crop with restore_effect=true) puts a short starter sound beside a sparkle that loops
   for the crop's life. The client's sound track keeps its finished sf::Sound, and with it an OpenAL source, while a
   sibling track of the same effect runs (engine 0xbf2ef0, Codex G-1524), so every pollinated crop holds a source until
   harvest, and a save restores them all at once. OpenAL Soft has 256 sources and the engine's own pool holds about 200:
   in Rhekholm (186 pollinated crops) the sources were at the limit 30-80 % of the time; a new music stream then gets no
   source, stays silent and spins a core, and the game crashed once in OpenAL32.dll. Stopping these effects alone took
   the source count off the limit (cells_fix_20261217_083557: before 112-183 sources outside the pool, after about 0).

   Fix: a pass-through on the live Buff:_create_effect (stock buff.lua:126-131, pinned; installed after V-637, whose
   wrapper on the same slot is accepted as the inner function). For that buff and that effect the crop gets AOC's copy
   of the effect without the sound track (aoc/data/effects/v1575/pollinated_crop_glitter.json: the same three particle
   tracks), and a new pollination (not a restore) also plays the starter sound alone in an effect that ends after
   2 400 ms (the clip is 2 371 ms), so the source is let go. A save that loads plays no starter sound for its crops.
   The copy is used only when ACE's file is exactly the copy's tracks plus that sound; MP latch, another effect or any
   error keeps the game's call.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1575'))

V.BUFF = 'stonehearth_ace:buffs:pollinated:crop'
V.EFFECT = 'stonehearth_ace:effects:bee_skep:pollinated_crop'
V.SOURCE = '/stonehearth_ace/data/effects/bee_skep/pollinated_crop.json'
V.GLITTER = '/aoc/data/effects/v1575/pollinated_crop_glitter.json'
V.STARTER = '/aoc/data/effects/v1575/pollinated_crop_starter.json'
V.STARTER_MS = 2400
V.PIN = { 'stonehearth/components/buffs/buff.lua', 126, 131, 'db7bac07:317' }

local _installed, _on = false, false
local _c = { split_new = 0, split_restored = 0, other = 0, mp = 0, faults = 0, delivered = 0 }
V.counters = _c
V._cell_active = false

V._deps = {
   load_json = function(path) return radiant.resources.load_json(path, true, false) end,
   run_effect = function(entity, path) return radiant.effects.run_effect(entity, path) end,
   body_hash = function(fn) return require('patches.v691_qualityoptout').body_hash(fn) end,
}

local function _same(a, b)
   if type(a) ~= type(b) then return false end
   if type(a) ~= 'table' then return a == b end
   for k, v in pairs(a) do if not _same(v, b[k]) then return false end end
   for k in pairs(b) do if a[k] == nil then return false end end
   return true
end

-- ACE's file must be the copy's tracks plus one sound track equal to the starter's but for its duration
function V.check_split(source, glitter, starter)
   if type(source) ~= 'table' or type(source.tracks) ~= 'table' then return false, 'source unreadable' end
   if type(glitter) ~= 'table' or type(starter) ~= 'table' then return false, 'copy unreadable' end
   local rest, sound = {}, nil
   for k, v in pairs(source.tracks) do
      if type(v) == 'table' and v.type == 'sound_effect' then
         if sound then return false, 'more than one sound track' end
         sound = v
      else
         rest[k] = v
      end
   end
   if not sound or sound.loop then return false, 'no one-shot sound track' end
   if not _same(rest, glitter.tracks) then return false, 'particle tracks differ' end
   local s = starter.tracks and starter.tracks.sound
   if type(s) ~= 'table' then return false, 'starter has no sound' end
   local copy = {}
   for k, v in pairs(s) do if k ~= 'duration' then copy[k] = v end end
   if not _same(copy, sound) then return false, 'starter sound differs' end
   return true
end

local function _matches(fn)
   local p = V.PIN
   if type(fn) ~= 'function' then return false end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source):gsub('^@', ''):gsub('\\', '/'):lower()
   local cut = #src - #p[1]
   if src:sub(-#p[1]) ~= p[1] or (cut > 0 and src:sub(cut, cut) ~= '/') then return false end
   if d.linedefined ~= p[2] or d.lastlinedefined ~= p[3] then return false end
   return V._deps.body_hash(fn) == p[4]
end
V._matches = _matches

function V.wrap(orig)
   return function(self, effect)
      if effect == V.EFFECT and _on then
         local sv = rawget(self, '_sv')
         if MPGate.latched() then
            _c.mp = _c.mp + 1
         elseif sv and sv.uri == V.BUFF and rawget(self, '_effect') == nil then
            local restored = rawget(self, '_is_restore') == true
            local ok, err = pcall(function()
               self._effect = V._deps.run_effect(sv._entity, V.GLITTER)
               if not restored then V._deps.run_effect(sv._entity, V.STARTER) end
            end)
            if ok then
               if restored then _c.split_restored = _c.split_restored + 1 else _c.split_new = _c.split_new + 1 end
               if _c.delivered == 0 and not V._cell_active then
                  _c.delivered = 1
                  pcall(function() log:always('V1575 DELIVERED #1 a pollinated crop sparkles without keeping its starter sound (and its OpenAL source)') end)
               end
               return
            end
            _c.faults = _c.faults + 1
            pcall(function() log:always('V1575 split failed, the game\'s effect is used: %s', tostring(err)) end)
            if rawget(self, '_effect') ~= nil then return end
         else
            _c.other = _c.other + 1
         end
      end
      return orig(self, effect)
   end
end

local function _install()
   local okc, why = V.check_split(V._deps.load_json(V.SOURCE), V._deps.load_json(V.GLITTER), V._deps.load_json(V.STARTER))
   assert(okc, 'ACE pollinated_crop effect changed: ' .. tostring(why))
   local C = radiant.mods.require('stonehearth.components.buffs.buff')
   assert(type(C) == 'table' and rawget(C, '_aoc_v1575') == nil, 'Buff missing or already patched')
   local inner = rawget(C, '_create_effect')
   -- V-637 (v637_iceeffect.lua) wraps the same slot first; its wrapper calls the pinned body for every other buff
   assert(_matches(inner) or rawget(C, '_aoc_v637') == true, '_create_effect drifted or wrapped by an unknown hand')
   rawset(C, '_aoc_v1575', true)
   rawset(C, '_create_effect', V.wrap(inner))
   _on = true
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v1575_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v1575_fix', true) == false then
      log:always('PATCH v1575_fix SKIPPED (kill switch mods.aoc.v1575_fix=false)')
      return
   end
   local ok, err = pcall(_install)
   if not ok then
      _on = false
      log:always('PATCH v1575_fix SKIPPED err=%s', tostring(err))
      return
   end
   pcall(function() require('lib.perf_counters').register('v1575', _c) end)
   log:always('PATCH v1575_fix INSTALLED (a pollinated crop sparkles from AOC\'s copy without the sound track; a new pollination plays the starter sound alone for %d ms; MP keeps the game\'s effect)', V.STARTER_MS)
end

function V.on() return _on end

function V._reset()
   _installed, _on = false, false
   for k in pairs(_c) do _c[k] = 0 end
   V._cell_active = false
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 1b510165
