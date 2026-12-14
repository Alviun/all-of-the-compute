--[[
   V-1573 the option show_wild_game_sightings (default on: the notice as the game and ACE give it; kill switch
   mods.aoc.v1573_fix=false; server; lib.mp_gate first: a session latched as multiplayer runs stock). Alviun through
   Codex G-1430 (2026-12-12): a player in a Northern Alliance town wants the «Wild game has been sighted!» notice gone,
   and nothing else.

   The hunting campaign's encounters (Northern Alliance; ACE data/gm/campaigns/hunting/arcs/encounters/*.json) make
   missions whose sighted_bulletin has the title i18n(northern_alliance:data.gm.campaigns.hunting.wild_game). ACE's
   Mission (services/server/game_master/controllers/missions/mission.lua) posts it when the first member of the
   mission's party is seen (:135-147 _on_player_new_threat): _create_sighted_bulletins (:149-164) sets
   _sv.sighted_bulletins and makes one zoom bulletin per player (only the owner when only_notify_owner).

   With the option off, a mission whose sighted bulletin has exactly that title key takes the body's own first step
   (the mission counts as sighted, :150-151) and posts nothing; the animals come and can be hunted as before. Every
   other sighted bulletin (raids, camps, any other title) goes to the body. The filter is the title key, not the
   English text, not every animal and not the whole campaign. Mission is mixed into the five mission roles
   (radiant.mixin copies its functions at class creation), so every class copy that still is the pinned body is
   wrapped; a class with its own body keeps it.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1573'))
local _installed = false
local _c = { hidden = 0, shown = 0, other = 0, mp = 0, delivered = 0 }
V.counters = _c
V._cell_active = false

V.TITLE = 'i18n(northern_alliance:data.gm.campaigns.hunting.wild_game)'
V.PIN = { 'stonehearth_ace/services/server/game_master/controllers/missions/mission.lua', 149, 164, 'e38841de:1036' }
V.BASE = 'stonehearth.services.server.game_master.controllers.missions.mission'
V.ROLES = {
   'stonehearth.services.server.game_master.controllers.missions.pillage_mission',
   'stonehearth.services.server.game_master.controllers.missions.raid_crops_mission',
   'stonehearth.services.server.game_master.controllers.missions.raid_stockpiles_mission',
   'stonehearth.services.server.game_master.controllers.missions.spawn_enemies_mission',
   'stonehearth.services.server.game_master.controllers.missions.wander_mission',
}

V._deps = {
   -- false only when the player turned the option off; the default (on) is the game's and ACE's notice
   show = function() return radiant.util.get_global_config('mods.aoc.show_wild_game_sightings', true) ~= false end,
   body_hash = function(fn) return require('patches.thought_icon_guard').body_hash(fn) end,
}

local function _pinned(fn)
   if type(fn) ~= 'function' then return false, 'missing' end
   local pin = V.PIN
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   local h = V._deps.body_hash(fn)
   if src:sub(-#pin[1]) == pin[1] and d.linedefined == pin[2] and d.lastlinedefined == pin[3] and h == pin[4] then return true end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(h)
end
V._pinned = _pinned

function V.wrap(orig)
   return function(self, party_member, ...)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return orig(self, party_member, ...)
      end
      local sv = self._sv
      local data = type(sv) == 'table' and sv.sighted_bulletin_data or nil
      if type(data) ~= 'table' or data.title ~= V.TITLE then
         _c.other = _c.other + 1
         return orig(self, party_member, ...)
      end
      local oks, show = pcall(V._deps.show)
      if not oks or show ~= false or sv.sighted_bulletins then
         _c.shown = _c.shown + 1
         return orig(self, party_member, ...)
      end
      -- the body's own first step (mission.lua:150-151): the mission counts as sighted; no notice is posted
      sv.sighted_bulletins = {}
      self.__saved_variables:mark_changed()
      _c.hidden = _c.hidden + 1
      if _c.delivered == 0 and not V._cell_active then
         _c.delivered = 1
         log:always('V1573 DELIVERED #1 a wild game sighting was not posted as a notice (show_wild_game_sightings off); the animals are there as before')
      end
   end
end

-- base: ACE's Mission class; roles: the classes it is mixed into. Returns how many were wrapped and how many classes
-- keep a body of their own.
function V._install(base, roles)
   assert(type(base) == 'table' and rawget(base, '_aoc_v1573') == nil, 'Mission missing or already patched')
   local ok, why = _pinned(rawget(base, '_create_sighted_bulletins'))
   assert(ok, '_create_sighted_bulletins is not the pinned body: ' .. tostring(why))
   local done, own = 0, 0
   local list = { base }
   for _, C in ipairs(roles) do list[#list + 1] = C end
   for _, C in ipairs(list) do
      assert(type(C) == 'table', 'mission class missing')
      if rawget(C, '_aoc_v1573') == nil then
         rawset(C, '_aoc_v1573', true)
         if _pinned(rawget(C, '_create_sighted_bulletins')) then
            C._create_sighted_bulletins = V.wrap(rawget(C, '_create_sighted_bulletins'))
            done = done + 1
         else
            own = own + 1
         end
      end
   end
   return done, own
end

function V.state()
   local oks, show = pcall(V._deps.show)
   return { show = (not oks or show ~= false) and 1 or 0, hidden = _c.hidden, shown = _c.shown, other = _c.other, mp = _c.mp, delivered = _c.delivered }
end

function V._reset()
   _installed = false
   for k in pairs(_c) do _c[k] = 0 end
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v1573_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v1573_fix', true) == false then
      log:always('PATCH v1573_fix SKIPPED (kill switch mods.aoc.v1573_fix=false)')
      return
   end
   if rawget(_G, 'stonehearth_ace') == nil then
      log:always('PATCH v1573_fix SKIPPED (ACE not present)')   -- the hunting encounters and this Mission body are ACE's
      return
   end
   local ok, done, own = pcall(function()
      local roles = {}
      for _, p in ipairs(V.ROLES) do roles[#roles + 1] = radiant.mods.require(p) end
      return V._install(radiant.mods.require(V.BASE), roles)
   end)
   if not ok then
      log:always('PATCH v1573_fix SKIPPED err=%s', tostring(done))
      return
   end
   pcall(function() require('lib.perf_counters').register('v1573', _c) end)
   local oks, show = pcall(V._deps.show)
   log:always('PATCH v1573_fix INSTALLED (show_wild_game_sightings=%s: the wild game notice is %s; Mission and %d role copies, %d class(es) with their own body; every other sighted notice is the body\'s)',
      tostring(not oks or show ~= false), (not oks or show ~= false) and 'posted as the game posts it' or 'not posted', done - 1, own)
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file d4c1fc91
