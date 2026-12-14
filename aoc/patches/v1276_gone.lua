--[[
   V-1276, V-1277 Two errors of the game's own code about state that is gone (each default on, each with its own
   kill switch: mods.aoc.v1276_fix / v1277_fix=false; server; Alviun 2026-11-22 on the
   diagnostics: "Laga dem i AOC").

   Players' diagnostics showed them under AOC's name: the failing statement sits in AOC's pinned copy of the
   function, at the same place as in the original, so the game raised them without AOC too.

     V-1276  an attribute entry without a type and without a value. The game stores one for every key a mod's JSON
             has inside "stonehearth:attributes" (cy_enemy_expansion's undead_orc_tent holds render_info and
             effect_list there), and AttributesComponent:restore() recalculates every stored entry at load
             (attributes_component.lua:112): arithmetic on the missing value, and the rest of the entity's attributes
             are not restored. V-565's copy of _recalculate leaves such an entry as it is (V565.skip_typeless).
     V-1277  a destroyed population. PopulationFaction:destroy() (population_faction.lua:243-246) destroys the threat
             data but never removes the stonehearth:amenity_changed listener of :154, so a later amenity change
             reaches _update_threat_level and indexes the missing datastore. V-926's wrapper returns when there is
             none (V926.skip_destroyed): a destroyed population has no threat level.
     V-1278  (a quest storage whose bulletin is gone) is retired: ACE 0.9.6.22 tests the bulletin's add_i18n_data
             itself before the call (quest_storage_component.lua:315), and V-1032's copy carries that line.

   The guarded branch lives in each copy, behind the multiplayer gate of its wrapper; this module switches it on when
   the copy is installed. One bounded DELIVERED row per fix the first time its branch is taken.
]]

local G = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1276'))
local _installed = false

-- key, the module that holds the copy, the flag on it, whether that copy is installed, and what the row says
G.FIXES = {
   { key = 'v1276_fix', host = 'patches.v565_visibleclamp', flag = 'skip_typeless', on = function(H) return H.orig ~= nil end, host_id = 'V-565',
     what = 'an attribute entry without type and value is left alone instead of raising at load' },
   { key = 'v1277_fix', host = 'patches.v926_workermusic', flag = 'skip_destroyed', on = function(H) return H._wrapped == true end, host_id = 'V-926',
     what = 'a destroyed population\'s threat level is not updated instead of raising' },
}

function G.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   local off = radiant.util.get_config('patches_enabled', true) == false
   for _, f in ipairs(G.FIXES) do
      if off then
         log:always('PATCH %s SKIPPED (patches disabled -- baseline mode)', f.key)
      elseif radiant.util.get_config(f.key, true) == false then
         log:always('PATCH %s SKIPPED (kill switch mods.aoc.%s=false)', f.key, f.key)
      else
         -- env.lua resolves a relative require from the calling module's stack frame: neither pcall(require, name) nor
         -- a tail call (`return require(name)`) leaves that frame, and both give nil (two fix boots, 2026-11-22)
         local ok, host = pcall(function()
            local m = require(f.host)
            return m
         end)
         if ok and type(host) == 'table' and f.on(host) then
            host[f.flag] = true
            log:always('PATCH %s INSTALLED (%s)', f.key, f.what)
         elseif ok and type(host) == 'table' then
            log:always('PATCH %s SKIPPED (%s is not installed: the original runs as it is)', f.key, f.host_id)
         else
            log:always('PATCH %s SKIPPED err=%s', f.key, tostring(host))
         end
      end
   end
end

-- tests only
function G._reset() _installed = false end

return G
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 8760aa87
