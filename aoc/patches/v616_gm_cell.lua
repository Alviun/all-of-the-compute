--[[
   V-616 delivery fixture, SERVER side (route aoc:drive_v616_gm -> call_handlers/v616_gm_call_handler.lua; gated by
   mods.aoc.drive_rpc; harness only, the world is never saved). It drives ACE's GameMaster music registry exactly as a
   real encounter does: AceEncounter:start registers (ace_encounter.lua:28) and stop_encounter_music unregisters
   (:72-76). The music tables are what the live Encounter:get_encounter_music (ACE :53-70, behind V-507's delegating
   guard when installed) resolves from real encounter files: firstbloom egg_hunt_quest (music only) and the finding's
   raid carrier ogre_doorbreaker_raid_7 (combat only through ACE's mixinto), or ACE's own ace_alligator_raid_4 (same
   combat key) when that mixinto is not visible at the path; the reply names the file. The GM's own election
   (ace_game_master.lua:31-80) writes _sv.encounter_music and marks the datastore changed; the client sees the post
   only through its live GM trace.
   No encounter script runs, nothing is spawned, and nothing here reaches the client, the sound service or V-616.
     setup     every precondition before any write, both musics resolved; nothing is registered
     hunt      the hunt encounter starts: register its music (the fixture: a music-only post)
     raid      the raid encounter starts: register its music (the GM elects the combat-only post)
     raid_end  the raid ends: unregister it (the GM re-elects the hunt post)
     cleanup   unregister every fixture id still registered; the post returns to its pre-setup value
     state     read-only readback
   Replies carry numbers and strings only, never the key `n`.
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v616_gm_cell'))

local ENCOUNTER = 'stonehearth.services.server.game_master.controllers.encounter'
-- String ids cannot collide with the GM's integer encounter ids (ace_game_master.lua:26-29).
local HUNT_ID, RAID_ID = 'aoc_v616_deliver_hunt', 'aoc_v616_deliver_raid'
-- The paths the GM nodelists load: firstbloom_arc.json:24; ambient_threats_arc.json:78 with the mixinto of
-- stonehearth_ace/manifest.json:5474; then ACE's own ambient_threats_arc.json entry for its alligator raid.
local HUNT_JSON = '/stonehearth_ace/data/gm/campaigns/firstbloom/arcs/trigger/encounters/egg_hunt_quest.json'
local RAID_JSONS = {
   '/stonehearth/data/gm/campaigns/ambient_threats/arcs/trigger/ambient_threats/encounters/trash_mobs/ogre_doorbreaker_raid_7.json',
   '/stonehearth_ace/data/gm/campaigns/ambient_threats/arcs/trigger/ambient_threats/encounters/trash_mobs/ace_alligator_raid_4.json',
}
CELL.HUNT_JSON, CELL.RAID_JSONS = HUNT_JSON, RAID_JSONS

local fx = {}

local function _count(t)
   local c = 0
   for _ in pairs(t or {}) do c = c + 1 end
   return c
end

local function _kind(m)
   if m == nil then return 'nil' end
   local parts = {}
   for _, k in ipairs({ 'combat', 'music', 'ambient' }) do
      if m[k] ~= nil then parts[#parts + 1] = k end
   end
   return #parts > 0 and table.concat(parts, '+') or 'empty'
end

local function _label(m)
   if m == nil then return 'nil' end
   if fx.hunt ~= nil and rawequal(m, fx.hunt) then return 'HUNT' end
   if fx.raid ~= nil and rawequal(m, fx.raid) then return 'RAID' end
   return 'other'
end

local function _first_track(info)
   local t = type(info) == 'table' and info.track
   if type(t) == 'table' then return tostring(t[1]) end
   return tostring(t)
end

local function _gm(player_id)
   local gm = stonehearth.game_master:get_game_master(player_id)
   assert(gm, 'no game master for ' .. tostring(player_id))
   return gm
end

local function _fixture_gm()
   assert(fx.player ~= nil, 'setup has not run')
   return _gm(fx.player)
end

-- The live class method on the encounter's own JSON, the way a started encounter asks for its music.
local function _music(Encounter, path)
   local info = radiant.resources.load_json(path, true, false)
   assert(type(info) == 'table' and type(info.encounter_music) == 'table', 'no encounter_music in ' .. path)
   local probe = setmetatable({ _sv = { _info = info } }, { __index = Encounter })
   local m = probe:get_encounter_music()
   assert(type(m) == 'table', 'get_encounter_music resolved nothing for ' .. path)
   return m
end

-- The first file whose music is exactly the wanted kind; every refusal is named in the error.
local function _first_music(Encounter, paths, want)
   local why = {}
   for _, path in ipairs(paths) do
      local ok, m = pcall(_music, Encounter, path)
      if ok and _kind(m) == want then
         return m, path:match('[^/]+$')
      end
      why[#why + 1] = tostring(path:match('[^/]+$')) .. ': ' .. (ok and _kind(m) or tostring(m))
   end
   error('no ' .. want .. '-only encounter music: ' .. table.concat(why, '; '))
end

local function _read(gm, out)
   local map = gm._encounter_music_map
   local post = gm._sv.encounter_music
   out.post = _label(post)
   out.post_kind = _kind(post)
   out.cur_id = tostring(gm._cur_music_encounter_id)
   out.map_size = _count(map)
   out.hunt_in_map = (type(map) == 'table' and map[HUNT_ID] ~= nil) and 1 or 0
   out.raid_in_map = (type(map) == 'table' and map[RAID_ID] ~= nil) and 1 or 0
   return out
end

function CELL.setup(_, player_id)
   assert(fx.player == nil, 'the fixture already ran in this boot')
   local gm = _gm(player_id)
   for _, name in ipairs({ 'register_music', 'unregister_music', '_is_encounter_music_higher_priority' }) do
      assert(type(gm[name]) == 'function', 'ACE GameMaster:' .. name .. ' missing')
   end
   local map = gm._encounter_music_map
   assert(type(map) == 'table', 'ACE GameMaster has no _encounter_music_map')
   -- A live real encounter would change the election under the fixture: refuse before any write.
   assert(next(map) == nil, 'real encounter music is registered (' .. _count(map) .. '); no clean fixture in this world')
   assert(gm._sv.encounter_music == nil, 'a real encounter music post is live')
   local Encounter = radiant.mods.require(ENCOUNTER)
   assert(type(Encounter) == 'table' and type(Encounter.get_encounter_music) == 'function', 'Encounter:get_encounter_music missing')
   local hunt = _music(Encounter, HUNT_JSON)
   assert(_kind(hunt) == 'music', 'hunt music is not music-only: ' .. _kind(hunt))
   local raid, raid_src = _first_music(Encounter, RAID_JSONS, 'combat')
   assert(gm:_is_encounter_music_higher_priority(hunt, raid) == true, 'the GM would not elect the raid over the hunt')
   fx.player, fx.hunt, fx.raid, fx.used = player_id, hunt, raid, {}
   fx.pre = _read(gm, {})
   local out = _read(gm, {})
   out.hunt_kind, out.raid_kind, out.raid_src = _kind(hunt), _kind(raid), raid_src
   out.hunt_track, out.raid_track = _first_track(hunt.music), _first_track(raid.combat)
   out.hunt_priority = tonumber(hunt.music.priority) or -1
   out.raid_priority = tonumber(raid.combat.priority) or -1
   log:always('V616GM fixture ready for %s: hunt %s (music), raid %s (combat, %s); nothing registered yet',
      tostring(player_id), out.hunt_track, out.raid_track, raid_src)
   return out
end

function CELL.hunt()
   local gm = _fixture_gm()
   assert(not fx.used.hunt, 'the hunt was already registered once')
   fx.used.hunt = true
   gm:register_music(HUNT_ID, fx.hunt)
   return _read(gm, {})
end

function CELL.raid()
   local gm = _fixture_gm()
   assert(fx.used.hunt and not fx.used.raid, 'raid needs a registered hunt and runs once')
   fx.used.raid = true
   gm:register_music(RAID_ID, fx.raid)
   return _read(gm, {})
end

function CELL.raid_end()
   local gm = _fixture_gm()
   assert(fx.used.raid and not fx.used.raid_end, 'raid_end needs a registered raid and runs once')
   fx.used.raid_end = true
   gm:unregister_music(RAID_ID)
   return _read(gm, {})
end

-- Idempotent and owner-exact: only the fixture's own ids leave the registry.
function CELL.cleanup()
   local out = { removed = 0, ran_setup = fx.player ~= nil and 1 or 0 }
   if fx.player == nil then
      return out
   end
   local gm = _gm(fx.player)
   local map = gm._encounter_music_map
   for _, id in ipairs({ RAID_ID, HUNT_ID }) do
      if type(map) == 'table' and map[id] ~= nil then
         gm:unregister_music(id)
         out.removed = out.removed + 1
      end
   end
   _read(gm, out)
   local pre = fx.pre or {}
   out.pre_post, out.pre_cur_id, out.pre_map_size = pre.post or 'none', pre.cur_id or 'none', pre.map_size or -1
   out.exact_n = (out.post == pre.post and out.cur_id == pre.cur_id and out.map_size == pre.map_size
                  and out.hunt_in_map == 0 and out.raid_in_map == 0) and 1 or 0
   log:always('V616GM fixture cleanup: removed %d, post %s, registry %d entries, exact %d', out.removed, out.post,
      out.map_size, out.exact_n)
   return out
end

function CELL.state()
   if fx.player == nil then
      return { ran_setup = 0 }
   end
   local out = _read(_gm(fx.player), {})
   out.ran_setup = 1
   return out
end

function CELL.drive(cmd, arg, player_id)
   local fn = CELL[tostring(cmd)]
   assert(type(fn) == 'function' and cmd ~= 'drive', 'v616_gm_cell: unknown command ' .. tostring(cmd))
   return fn(arg, player_id or 'player_1')
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 2e45c6e2
