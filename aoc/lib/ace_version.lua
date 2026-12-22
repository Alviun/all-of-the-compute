-- The ACE releases this AOC build is checked against (version.json's `version`). ACE 0.9.6.22b (Workshop, 2026-11-28)
-- changed 14 files against 0.9.6.22: the bee skep, item_quality_lib, the game creation service, the renewable resource
-- node, the town view, Bluebell's data, one raid timer, the campaign browser, locales, manifest and version. The AOC
-- patches on those files carry their own body or span pins and are handled per version there; every other version
-- check accepts both releases. ACE 0.9.6.22c (Workshop, 2026-12-01) changed 44 files against 0.9.6.22b: two combat
-- actions (join_combat_action is now ACE's own), solo basic needs, the farmer field and renewable resource node (their
-- methods moved, text unchanged), raid, game mode and monster data, pollination buffs, the bee skep, the dragon blood
-- buff, manifest and version (research/ACE_09622c_STABLE_COMPARE.json, Codex G-1404; the Workshop archive matches the
-- verified Git files up to line endings). The patches on those files accept each release's spans or bodies.
-- ACE 0.9.6.23 (Workshop, 2026-12-08, Frostfeast) changed 136 files against 0.9.6.22c: its own seasons service in
-- place of the game's file and the old monkey patch, the merchant selection, the market stall's sale, the storage
-- component's add_item, the transform's additional items, Jacko's script, the workshop, palette, storage, farm and
-- town pages, the seasonal campaigns and the mining tables (research/ACE_09623_PIN_AUDIT_GAME.json, Codex G-1425 and
-- G-1426). The patches on those bodies are pinned to 0.9.6.23's and skip on an older release; the fixes ACE took in
-- (V-1314, V-1396, V-1401, V-1315, V-1316, V-1318, V-1320, and V-1349's ACE part) are gone from AOC.
-- Any other version: a fix named in the call installs when the code it replaces is unchanged (lib/ace_pins.lua, code
-- pins in place of the version lock, Alviun 2026-12-07); without a name, or without pins, it keeps the game's own code.
local M = {}

M.KNOWN = { ['0.9.6.22'] = true, ['0.9.6.22b'] = true, ['0.9.6.22c'] = true, ['0.9.6.23'] = true }
M.LABEL = '0.9.6.22/0.9.6.22b/0.9.6.22c/0.9.6.23'

-- Harness only: mods.aoc.ace_version_test is the version every check sees (an unknown version on this ACE's code).
local _test = nil
local function _version(version)
   if _test == nil then
      local ok, v = pcall(function() local value = radiant.util.get_config('ace_version_test', ''); return value end)
      _test = (ok and v ~= nil and v ~= false) and tostring(v) or ''
      if _test ~= '' then
         pcall(function()
            require('lib.quiet_log').wrap(radiant.log.create_logger('aoc.ace_version')):always('ACE version test: every version check sees %s', _test)
         end)
      end
   end
   if _test ~= '' then return _test end
   return version
end

-- the pin a named fix's check found not holding, for why()
local _why = {}

-- known(version) -> whether the version is one of KNOWN. known(version, name) -> true for a known version, else
-- whether the named fix's code pins hold; false comes with the reason as a second value.
function M.known(version, name)
   version = _version(version)
   local known = M.KNOWN[tostring(version)] == true
   if name == nil then return known end
   local ok, AP = pcall(function() local m = require('lib.ace_pins'); return m end)
   if not ok or type(AP) ~= 'table' then return known end
   local allowed, why = AP.allowed(name, version, known)
   if allowed then return true end
   _why[name] = tostring(why)
   return false, string.format('ACE %s != locked %s: %s', tostring(version), M.LABEL, tostring(why))
end

-- The text a module asserts when known(version, name) refused: 'ACE version mismatch' and the pin that did not hold,
-- whose file names the mod that holds the slot (the bare words left the players' diagnostics without a mod name).
function M.why(name)
   local r = _why[name]
   return r and ('ACE version mismatch: ' .. r) or 'ACE version mismatch'
end

return M
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 95f5233f
