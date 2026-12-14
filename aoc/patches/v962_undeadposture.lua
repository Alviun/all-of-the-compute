--[[
   V-962 undead walk and stand with their own animations in the default posture (v962_fix, default on; kill switch
   mods.aoc.v962_fix=false; server). Alviun 2026-12-13 (CR-876 «öppna dem 2 igen», then «gör 5 idn lösta»).

   Five posture maps of the game and ACE (corrupt hearthlings, skeletons, zombies, zombie bosses, ACE's zombie
   goblin) name their walk and idle animations under the key "default". The posture component asks for
   'stonehearth:default_posture' (posture_component.lua:10, :23), and neither the game's
   EffectManager:_get_mapped_action (radiant/modules/effects/effect_manager.lua:105-119) nor ACE's
   _get_posture_mapped_action (ace_effect_manager.lua:17-36) reads "default" while that posture is set, so these
   undead run and idle with the hearthlings' animations (c99, cells_fix_20261103_185807). Every other posture map of
   the game and ACE carries the key itself.

   Fix: the key the game asks for is added to those maps beside "default", as the same table, once at install. A map is
   found through each rig's own "postures" field and radiant.resources.load_json, whose cache is the table every
   effect manager of that rig holds (effect_manager.lua:28), so creatures made before the install see it too. A map
   that already has the key, or has no "default" table, is left alone. No class slot, no per-call work. Only how these
   undead look in the default posture changes; patrol, combat, carrying, panic and sitting keep their maps.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v962'))

local KEY = 'stonehearth:default_posture'
V.RIGS = {
   '/stonehearth/data/rigs/entities/monster/undead/skeletons/male.json',
   '/stonehearth/data/rigs/entities/monster/undead/skeletons/female.json',
   '/stonehearth/data/rigs/entities/monster/undead/zombie/zombies/male.json',
   '/stonehearth/data/rigs/entities/monster/undead/zombie/zombies/female.json',
   '/stonehearth/data/rigs/entities/monster/undead/zombie/zombie_boss/boss/boss_male.json',
   '/stonehearth/data/rigs/entities/monster/undead/zombie/zombie_boss/boss/boss_female.json',
   '/stonehearth/data/rigs/entities/corruption/corrupt_hearthling/corrupt_hearthling.json',
   '/aoc/data/v960/zombie_male_rig.json',
}
V.ACE_RIGS = {
   '/stonehearth_ace/data/rigs/entities/monster/undead/zombie/zombie_goblin/zombie_goblin.json',
}

local _installed = false
local _c = { rigs = 0, maps = 0, patched = 0, had_key = 0 }
V.counters = _c
V.patched = {}   -- the maps this module added the key to (for a cell or a test to read)

V._deps = {
   load_json = function(uri) return radiant.resources.load_json(uri, true, false) end,
}

-- adds the key to the rig's posture map; returns 'patched', 'had', 'none' or 'no map'
function V.fix_rig(uri, seen)
   local rig = V._deps.load_json(uri)
   if type(rig) ~= 'table' or type(rig.postures) ~= 'string' then return 'none' end
   _c.rigs = _c.rigs + 1
   local map = V._deps.load_json(rig.postures)
   if type(map) ~= 'table' then return 'no map' end
   if seen[map] then return seen[map] end
   _c.maps = _c.maps + 1
   local r
   if map[KEY] ~= nil then
      _c.had_key = _c.had_key + 1
      r = 'had'
   elseif type(map.default) == 'table' then
      map[KEY] = map.default
      _c.patched = _c.patched + 1
      V.patched[#V.patched + 1] = map
      r = 'patched'
   else
      r = 'none'
   end
   seen[map] = r
   return r
end

function V._install(with_ace)
   local seen = {}
   for _, uri in ipairs(V.RIGS) do V.fix_rig(uri, seen) end
   if with_ace then
      for _, uri in ipairs(V.ACE_RIGS) do V.fix_rig(uri, seen) end
   end
   return _c.patched
end

function V.state()
   local s = {}
   for k, v in pairs(_c) do s[k] = v end
   return s
end

function V._reset()
   _installed = false
   for k in pairs(_c) do _c[k] = 0 end
   V.patched = {}
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v962_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v962_fix', true) == false then
      log:always('PATCH v962_fix SKIPPED (kill switch mods.aoc.v962_fix=false)')
      return
   end
   if MPGate.latched() then
      log:always('PATCH v962_fix SKIPPED (MP latched: the game\'s posture maps)')
      return
   end
   local ok, n = pcall(V._install, rawget(_G, 'stonehearth_ace') ~= nil)
   if ok then
      log:always('PATCH v962_fix INSTALLED (undead walk and stand with their own animations in the default posture; %d posture maps given the key, %d had it, %d rigs read)',
         _c.patched, _c.had_key, _c.rigs)
   else
      log:always('PATCH v962_fix SKIPPED (%s)', tostring(n))
   end
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 7fbc7392
