--[[
   V-638 rabbit iron/steel axe chop cadence (gate mods.aoc.v638_fix, default on; kill switch mods.aoc.v638_fix=false;
   master mods.aoc.patches_enabled; server VM; MPGate first). Alviun approved the cadence change (G-1099: "Ja, rätta den
   extra väntan och testa"); design G-1098.

   ACE overrides stonehearth/data/rigs/entities/rabbit_biped/effects/chop_block_2.json and _3.json (ACE manifest
   7998-7999) with files that mix in the base chop_block and add a typeless track `sound2 = { start_time = 1750 }`
   (iron) / `1325` (steel). EffectTracks (effect_tracks.lua:41-160) sends a typeless track through the generic branch to
   _get_duration, which returns its start_time, so the Lua completion timer of each chop waits max(A/speed, sound
   666+700 / 500+700, 1750 / 1325) game-ms instead of max(A/speed, 1366 / 1200). The native effect is created from the
   resource path before this getter runs (:19-20), so the native resource and track configuration are not changed;
   this is the completion seam only. When the deadline really shrinks, EffectTracks' completion runs its cleanup and
   remove_effect earlier, which ends the looping pose/sound sooner (explicitly allowed in G-1099).

   Fix: a wrapper on the live EffectManager:get_effect_json. For exactly the two resolved paths, after ONE call of the
   original getter, when the loaded table has exactly the known effective shape, a copy of the root and of `tracks`
   without `sound2` is returned; animation, grab_axe and sound are the same tables, unchanged; the cached resource table
   is never mutated. Unknown shape, a foreign metatable or a copy error returns the original table (no second call).
   EffectTracks resolves the path before calling (effect_manager.lua:158), so no resolver is called here.

   Live class: radiant.effects keeps EffectManager in a local, so the class is discovered from the first natural
   radiant.effects.get_effect_mgr call through a temporary owner-CAS wrapper (no throwaway entity); the slot is restored
   only while it still holds that wrapper. Only the pinned stock getter (effect_manager.lua:71-81) is wrapped; any other
   owner of the slot (e.g. an enabled V-640 getter) is refused and the stock path stays.
   One bounded row on the first natural (non-cell) copy. It reads the rig's real animation length and repeats
   EffectTracks' own sums (effect_tracks.lua:74, :95, :149) for the stock table and for the copy: `V638 DELIVERED #1`
   when the copy's completion time is the shorter one, `V638 COPY #1` when the animation is long enough to leave it
   unchanged. The real timer is measured by tools/cells/v638.ps1 on a real rabbit.
]]

local MPGate = require 'lib.mp_gate'

local V638 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v638'))
local _installed = false
local _c = { discovered = 0, calls = 0, copied = 0, cell_copied = 0, shape_refused = 0, copy_err = 0, mp = 0, delivered = 0, shorter = 0 }
V638.counters = _c
V638._cell_active = false

V638.PIN_GETTER = { 'modules/effects/effect_manager.lua', 71, 81 }   -- radiant.smod, byte-identical to references
V638.GETTER_HASH = '413f5c2d:654'   -- measured by tools/tests/v638_rabbitchop.test.lua (it prints the live value)

local ROOT = '/stonehearth/data/rigs/entities/rabbit_biped/effects/'
-- path -> expected effective values (ACE chop_block_N.json over ACE chop_block.json)
V638.KNOWN = {
   [ROOT .. 'chop_block_2.json'] = { speed = 1.5, sound_start = 666, sound2_start = 1750, item = 'stonehearth_ace:tools:worker_axe_iron' },
   [ROOT .. 'chop_block_3.json'] = { speed = 2, sound_start = 500, sound2_start = 1325, item = 'stonehearth_ace:tools:worker_axe_steel' },
}

function V638.body_hash(fn)
   if type(fn) ~= 'function' or type(string.dump) ~= 'function' then return nil end
   local ok, d = pcall(require('lib.body_dump').dump, fn)
   if not ok or type(d) ~= 'string' or #d < 21 then return nil end
   local sizet = d:byte(9)
   if sizet ~= 4 and sizet ~= 8 then return nil end
   local len = 0
   for k = sizet, 1, -1 do len = len * 256 + d:byte(12 + k) end
   local body = d:sub(12 + sizet + len + 1)
   if #body == 0 then return nil end
   local h = 5381
   for k = 1, #body do h = (h * 33 + body:byte(k)) % 4294967296 end
   return string.format('%08x:%d', h, #body)
end

function V638.is_stock_getter(fn)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or d.short_src or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   local p = V638.PIN_GETTER
   local h = V638.body_hash(fn)
   if src:sub(-#p[1]) == p[1] and d.linedefined == p[2] and d.lastlinedefined == p[3] and h == V638.GETTER_HASH then return true end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(h)
end

local function _plain(t) return type(t) == 'table' and getmetatable(t) == nil end

-- A plain table whose keys are exactly those of `want` with equal scalar values (`want` values that are functions
-- check nested values instead).
local function _exact(t, want)
   if not _plain(t) then return false end
   for key in pairs(t) do if want[key] == nil then return false end end
   for key, w in pairs(want) do
      local v = t[key]
      if type(w) == 'function' then
         if not w(v) then return false end
      elseif v ~= w then
         return false
      end
   end
   return true
end

local SOUND_ITEMS = { 'stonehearth:sounds:axe_chopping_sound_01', 'stonehearth:sounds:axe_chopping_sound_02', 'stonehearth:sounds:axe_chopping_sound_03' }
local function _items_ok(items)
   if not _plain(items) then return false end
   local n = 0
   for key in pairs(items) do n = n + 1; if SOUND_ITEMS[key] == nil then return false end end
   if n ~= #SOUND_ITEMS then return false end
   for i, v in ipairs(SOUND_ITEMS) do if items[i] ~= v then return false end end
   return true
end
local function _track_ok(tr) return _exact(tr, { type = 'one_of', items = _items_ok }) end

-- Exactly the known effective shape for this path (ACE chop_block_N.json over ACE chop_block.json), every legitimate
-- track's full stock/ACE form and its nested plain data included; false when anything differs.
function V638.shape_ok(r, k)
   if not (_plain(r) and r.type == 'effect' and _plain(r.tracks)) then return false end
   for key in pairs(r) do
      if key ~= 'type' and key ~= 'tracks' and key ~= 'mixins' then return false end
   end
   if r.mixins ~= nil and type(r.mixins) ~= 'string' then return false end
   return _exact(r.tracks, {
      animation = function(a) return _exact(a, { type = 'animation_effect', start_time = 0, speed = k.speed, animation = 'chop_block.json', loop = true }) end,
      grab_axe = function(g) return _exact(g, { type = 'attach_item_effect', start_time = 0, end_time = 0, item = k.item, bone = 'mainHand' }) end,
      sound = function(s) return _exact(s, { type = 'sound_effect', duration = 700, start_time = k.sound_start, loop = true,
                                             min_distance = 70, falloff = 3, volume = 50, track = _track_ok }) end,
      sound2 = function(s2) return _exact(s2, { start_time = k.sound2_start }) end,
   })
end

function V638.copy_without_sound2(r)
   local out = {}
   for key, v in pairs(r) do out[key] = v end
   local tracks = {}
   for key, v in pairs(r.tracks) do
      if key ~= 'sound2' then tracks[key] = v end
   end
   out.tracks = tracks
   return out
end

-- The completion times EffectTracks sets for the copy and for the stock table of a known path, from the rig's real
-- animation: fix, stock, animation ms. Nil when the animation cannot be read.
function V638.deadlines(mgr, r, k)
   local root = type(mgr) == 'table' and mgr._animation_root or nil
   if type(root) ~= 'string' then return nil end
   local anim = _radiant.res.load_animation(root .. '/' .. r.tracks.animation.animation)
   if not anim then return nil end
   local a = anim:get_duration()
   local at = (stonehearth.physics._blink == true) and 0 or math.floor(a / k.speed)
   local fix = math.max(at, k.sound_start + r.tracks.sound.duration)
   return fix, math.max(fix, k.sound2_start), a
end

function V638.make_getter(old)
   return function(self, effect_name, effect_path, ...)
      if MPGate.latched() then _c.mp = _c.mp + 1; return old(self, effect_name, effect_path, ...) end
      local r = old(self, effect_name, effect_path, ...)
      _c.calls = _c.calls + 1
      local k = type(effect_path) == 'string' and V638.KNOWN[effect_path] or nil
      if not k then return r end
      local okS, good = pcall(V638.shape_ok, r, k)
      if not okS or not good then _c.shape_refused = _c.shape_refused + 1; return r end
      local okC, copy = pcall(V638.copy_without_sound2, r)
      if not okC or type(copy) ~= 'table' then _c.copy_err = _c.copy_err + 1; return r end
      if V638._cell_active then
         _c.cell_copied = _c.cell_copied + 1
      else
         _c.copied = _c.copied + 1
         -- G-1101: a copy alone is not a delivery; with a long animation the completion time is unchanged
         if _c.delivered == 0 then
            _c.delivered = 1
            pcall(function()
               local okD, fix, stock, a = pcall(V638.deadlines, self, r, k)
               if okD and fix and fix < stock then
                  _c.shorter = 1
                  log:always('V638 DELIVERED #1 %s completes after %d game-ms instead of %d (animation %d ms; the typeless sound2 left out) for %s',
                     tostring(effect_path), fix, stock, a, tostring(self._entity))
               else
                  log:always('V638 COPY #1 %s returned without the typeless sound2 (%d game-ms start); completion time unchanged or unread for %s',
                     tostring(effect_path), k.sound2_start, tostring(self._entity))
               end
            end)
         end
      end
      return copy
   end
end

-- Wraps the live class once; returns ok, reason.
function V638.arm(C)
   if type(C) ~= 'table' then return false, 'no class' end
   if rawget(C, '_aoc_v638') ~= nil then return false, 'already patched' end
   local old = rawget(C, 'get_effect_json')
   local ok, why = V638.is_stock_getter(old)
   if not ok then return false, 'get_effect_json is not the pinned stock getter (' .. tostring(why) .. ')' end
   V638.orig = old
   V638.getter = V638.make_getter(old)
   rawset(C, 'get_effect_json', V638.getter)
   rawset(C, '_aoc_v638', true)
   return true
end

function V638.state()
   return { installed = (V638.getter ~= nil) and 1 or 0, calls = _c.calls, copied = _c.copied, cell_copied = _c.cell_copied,
            shape_refused = _c.shape_refused, copy_err = _c.copy_err, delivered = _c.delivered, shorter = _c.shorter }
end

-- Temporary owner-CAS wrapper on radiant.effects.get_effect_mgr: the first natural call yields the live manager class.
function V638.discover(effects_mod, on_class)
   local orig = rawget(effects_mod, 'get_effect_mgr')
   assert(type(orig) == 'function', 'radiant.effects.get_effect_mgr missing')
   local probe
   probe = function(entity, ...)
      local mgr = orig(entity, ...)
      if rawequal(rawget(effects_mod, 'get_effect_mgr'), probe) then
         rawset(effects_mod, 'get_effect_mgr', orig)   -- restore only while the slot is still ours
         _c.discovered = _c.discovered + 1
         local cls = getmetatable(mgr)
         pcall(on_class, (type(cls) == 'table' and cls.__index == cls) and cls or nil)
      end
      return mgr
   end
   rawset(effects_mod, 'get_effect_mgr', probe)
   return probe
end

function V638.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v638_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v638_fix', true) == false then
      log:always('PATCH v638_fix SKIPPED (kill switch mods.aoc.v638_fix=false)')
      return
   end
   if MPGate.latched() then
      log:always('PATCH v638_fix SKIPPED (multiplayer)')
      return
   end
   local ok, err = pcall(V638.discover, radiant.effects, function(cls)
      local okA, why = V638.arm(cls)
      log:always('PATCH v638_fix %s', okA and 'INSTALLED (rabbit iron/steel chop completion without the typeless sound2; completion seam only; MP runs stock)'
         or ('SKIPPED err=' .. tostring(why)))
      if okA then pcall(function() require('lib.perf_counters').register('v638', _c) end) end
   end)
   if not ok then
      log:always('PATCH v638_fix SKIPPED err=%s', tostring(err))
   else
      log:always('V638 armed: waiting for the first effect manager to bind the live class')
   end
end

return V638
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 65edcaeb
