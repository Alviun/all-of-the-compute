--[[
   Two slips in ACE's data files, put right where the game reads them (server; MPGate first; ACE only).

   V-1655 (v1655_fix, default on; kill switch mods.aoc.v1655_fix=false): the fifth raid of undead goblins listens for the
   fourth one's name ("in_edge": "undead_goblin_raid_4" in undead_goblin_raid_5.json). The table for the highest danger
   (epic_4_raids.json) asks for the fifth and nothing answers, so that day has no raid, and the table below it can draw
   the fifth, with its giant skeletons, in the fourth one's place. Encounter:get_in_edge answers with the fifth's own name.

   V-1656 (v1656_fix, default on; kill switch mods.aoc.v1656_fix=false): an effect whose data says
   "visible_to_player": false is meant to be hidden, but the game reads "invisible_to_player". ACE's rest after Divine
   Extension therefore stands for 23 hours among a hearthling's effects without a name, a text or a picture. The effect
   itself is not touched.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1655'))
local _installed = false
local _c = { raid = 0, hidden = 0, faults = 0, raid_seen = 0, hidden_seen = 0 }
V.counters = _c
V._cell_active = false
V.RAID_FILE = 'ambient_threats/encounters/trash_mobs/undead_goblin_raid_5.json'
V.RAID_WRONG = 'undead_goblin_raid_4'
V.RAID_RIGHT = 'undead_goblin_raid_5'

local function delivered(which, fmt, ...)
   if _c[which] > 0 or V._cell_active then return end
   _c[which] = 1
   local args = { ... }
   pcall(function() log:always(fmt, unpack(args)) end)
end

function V._install_raid(E)
   assert(type(E) == 'table' and rawget(E, '_aoc_v1655') == nil, 'Encounter missing or already patched')
   local orig = E.get_in_edge
   assert(type(orig) == 'function', 'get_in_edge missing')
   rawset(E, '_aoc_v1655', true)
   E.get_in_edge = function(self, ...)
      local edge = orig(self, ...)
      if edge ~= V.RAID_WRONG or MPGate.latched() then return edge end
      local path = self._sv.json_path
      if type(path) ~= 'string' or path:sub(-#V.RAID_FILE) ~= V.RAID_FILE then return edge end
      _c.raid = _c.raid + 1
      return V.RAID_RIGHT
   end
end

function V._install_hidden(B)
   assert(type(B) == 'table' and rawget(B, '_aoc_v1656') == nil, 'Buff missing or already patched')
   local orig = B.activate
   assert(type(orig) == 'function', 'Buff.activate missing')
   rawset(B, '_aoc_v1656', true)
   B.activate = function(self, ...)
      orig(self, ...)
      if MPGate.latched() then return end
      local json = rawget(self, '_json')
      if type(json) ~= 'table' or json.visible_to_player ~= false or json.invisible_to_player ~= nil or self._should_be_destroyed then return end
      local sv = rawget(self, '_sv')
      if type(sv) ~= 'table' then return end
      rawset(sv, 'invisible_to_player', true)
      self.__saved_variables:mark_changed()
      _c.hidden = _c.hidden + 1
      delivered('hidden_seen', 'V1656 DELIVERED #1 %s is hidden, as its data asks', tostring(sv.uri))
   end
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   local function part(key, fn, path, text)
      if radiant.util.get_config(key, true) == false then
         log:always('PATCH %s SKIPPED (kill switch mods.aoc.%s=false)', key, key)
         return
      end
      local ok, err = pcall(function() fn(radiant.mods.require(path)) end)
      log:always('PATCH %s %s', key, ok and 'INSTALLED (' .. text .. ')' or 'SKIPPED err=' .. tostring(err))
   end
   part('v1655_fix', V._install_raid, 'stonehearth.services.server.game_master.controllers.encounter', 'the fifth raid of undead goblins answers to its own name')
   part('v1656_fix', V._install_hidden, 'stonehearth.components.buffs.buff', 'effects marked as not visible are hidden')
   pcall(function() require('lib.perf_counters').register('v1655', _c) end)
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 57afaf90
