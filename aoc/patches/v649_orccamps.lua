--[[
   V-649 the base game's orc camps get every group their files name (v649_fix, default on without ACE; kill switch
   mods.aoc.v649_fix=false; server). Alviun 2026-12-13: «på som standard om ACE inte är på».

   Three camps of the orc war (stonehearth/data/gm/campaigns/orc_war/arcs/trigger/old_khan/encounters:
   create_green_tier_camp, create_purple_tier_camp, create_warchief_boss_camp) name one citizen group twice in
   create_camp_info.citizens, and the game's JSON reader keeps the last of the two (read in the game without ACE,
   cells_fix_20261213_132743): the green camp lost 1 orc footman, the purple camp 4 orc footmen, the warchief's camp
   1 orc footman. ACE overrides all three lists, so with ACE nothing is lost and this module does nothing.

   Fix: without ACE, the lost group is added back under a key of its own (orc_footmen_v649), as the file writes it, to
   the table the game master reads: each encounter file is found through the arc's own list (the string NodeList and
   Node load, node_list.lua:111, node.lua:361) and radiant.resources.load_json's cache, so the next camp the arc makes
   has it. A camp whose loaded groups are not the stock ones is left alone. No class slot, no per-call work; nothing
   references these group keys (camp citizens are registered by key, read by no orc war encounter). A camp made before
   the install keeps the groups it was made with.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v649'))

V.ARC = '/stonehearth/data/gm/campaigns/orc_war/arcs/trigger/old_khan/old_khan_arc.json'
V.KEY = 'orc_footmen_v649'
-- per camp: the same-named key, the group the game keeps (checked) and the group it loses (added back)
V.CAMPS = {
   create_green_tier_camp = {
      key = 'orc_footmen',
      kept = { tuning = 'stonehearth:monster_tuning:orcs:knight', min = 1, max = 1 },
      lost = { from_population = { role = 'orc', min = 1, max = 1, location = { x = 0, z = 0 }, range = 5 }, combat_leash_range = 20,
               tuning = 'stonehearth:monster_tuning:orcs:footman' },
   },
   create_purple_tier_camp = {
      key = 'orcs',
      kept = { tuning = 'stonehearth:monster_tuning:orcs:cleric', min = 1, max = 1 },
      lost = { from_population = { role = 'orc', min = 4, max = 4, location = { x = 2, z = 2 }, range = 10 }, combat_leash_range = 20,
               tuning = 'stonehearth:monster_tuning:orcs:footman' },
   },
   create_warchief_boss_camp = {
      key = 'orc_footmen',
      kept = { tuning = 'stonehearth:monster_tuning:orcs:knight', min = 3, max = 3 },
      lost = { from_population = { role = 'orc', min = 1, max = 1, location = { x = 0, z = 0 }, range = 5 }, combat_leash_range = 20,
               tuning = 'stonehearth:monster_tuning:orcs:footman' },
   },
}

local _installed = false
local _c = { camps = 0, added = 0, left = 0 }
V.counters = _c
V.result = {}

V._deps = {
   load_json = function(uri) return radiant.resources.load_json(uri, true, false) end,
}

local function copy(t)
   if type(t) ~= 'table' then return t end
   local o = {}
   for k, v in pairs(t) do o[k] = copy(v) end
   return o
end

-- 'added', 'had' (already added), or why the camp is left alone
function V.fix_camp(name, file)
   local spec = V.CAMPS[name]
   local json = file and V._deps.load_json(file)
   local citizens = type(json) == 'table' and type(json.create_camp_info) == 'table' and json.create_camp_info.citizens
   if type(citizens) ~= 'table' then return 'no citizens' end
   if citizens[V.KEY] ~= nil then return 'had' end
   local g = citizens[spec.key]
   local fp = type(g) == 'table' and g.from_population
   if type(fp) ~= 'table' or g.tuning ~= spec.kept.tuning or fp.min ~= spec.kept.min or fp.max ~= spec.kept.max then
      return 'not the stock groups'
   end
   citizens[V.KEY] = copy(spec.lost)
   return 'added'
end

function V._install()
   local arc = V._deps.load_json(V.ARC)
   local encounters = type(arc) == 'table' and arc.encounters
   assert(type(encounters) == 'table', 'the old khan arc has no encounter list')
   for name in pairs(V.CAMPS) do
      _c.camps = _c.camps + 1
      local r = V.fix_camp(name, encounters[name])
      V.result[name] = r
      if r == 'added' then _c.added = _c.added + 1 else _c.left = _c.left + 1 end
   end
end

function V.state()
   local s = {}
   for k, v in pairs(_c) do s[k] = v end
   for k, v in pairs(V.result) do s['camp_' .. k] = v end
   return s
end

function V._reset()
   _installed = false
   for k in pairs(_c) do _c[k] = 0 end
   V.result = {}
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v649_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v649_fix', true) == false then
      log:always('PATCH v649_fix SKIPPED (kill switch mods.aoc.v649_fix=false)')
      return
   end
   if rawget(_G, 'stonehearth_ace') ~= nil then
      log:always('PATCH v649_fix SKIPPED (ACE replaces these camps\' groups; nothing is lost with ACE)')
      return
   end
   if MPGate.latched() then
      log:always('PATCH v649_fix SKIPPED (MP latched: the game\'s camps)')
      return
   end
   local ok, err = pcall(V._install)
   if ok then
      log:always('PATCH v649_fix INSTALLED (the orc camps get every group their files name: %d of %d camps given their lost group; %s)',
         _c.added, _c.camps, (function()
            local parts = {}
            for name, r in pairs(V.result) do parts[#parts + 1] = name .. '=' .. r end
            table.sort(parts)
            return table.concat(parts, ' ')
         end)())
   else
      log:always('PATCH v649_fix SKIPPED (%s)', tostring(err))
   end
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 7f3989be
