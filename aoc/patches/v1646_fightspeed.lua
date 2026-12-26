--[[
   V-1646 Slow down or pause when a fight starts, a hearthling goes down or an alarm arrives, or while the building editor
   is open (player settings fight_speed, downed_speed, alert_speed and build_speed: off | normal | pause; all default
   off; kill switch mods.aoc.v1646_fix=false; server; with and without ACE's population, incapacitation and bulletin
   bodies).

   The game already knows when a town's fight starts: PopulationFaction:_on_combat_started (the game's
   population_faction.lua:756-772, ACE's ace_population_faction.lua:623-641) sets threat_data.in_combat for a player's
   town, which is what starts the battle music, and _update_threat_level clears it when no enemy is near any more. With
   the setting on, the change from "no fight" to "fight" sets the game's speed once, through the game's own
   set_game_speed as a choice of the player: the buttons show it and the player starts the game again as usual.

   downed_speed: IncapacitationComponent registers what happens when a hearthling goes from "normal" to "awaiting
   rescue" or, knocked out in bed, to "recuperating" (_declare_state_transitions, on every new game and load). After
   the transition has run, the same speed change follows for a hearthling of the player's own town.

   alert_speed: Bulletin:set_type runs once for every notice; a notice that becomes an "alert" (raiders on their way, a
   death, a giant's warning) in a player's own town makes the same change.

   build_speed: the page tells when the building editor opens and closes (ui/perf_probe/v1646_buildspeed.js,
   aoc:v1646_building). Opening makes the same change; closing gives the player's own speed back, unless the player chose
   another one meanwhile or one of the occasions above answered.

   The three occasions never speed the game up and never answer twice within a minute (a fight that flickers; ten seconds
   for hearthlings who go down together and for alarms). Nothing here acts in a session with several players, where the
   speed belongs to everybody.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1646'))
local _installed = false
local _c = { fights = 0, downed = 0, alerts = 0, slowed = 0, slowed_downed = 0, slowed_alert = 0, off = 0, slower_already = 0, soon = 0, builds = 0, built = 0, mp = 0, faults = 0 }
V.counters = _c
V._cell_active = false
V.SPEEDS = { normal = 1, pause = 0 }
-- per occasion: the setting, its receipt and how long (real ms) before the same occasion may answer again
V.KINDS = {
   fight = { setting = 'fight_speed', again = 60000, count = 'slowed', row = 1, what = 'a fight started' },
   downed = { setting = 'downed_speed', again = 10000, count = 'slowed_downed', row = 2, what = 'a hearthling went down' },
   alert = { setting = 'alert_speed', again = 10000, count = 'slowed_alert', row = 3, what = 'an alarm arrived' },
}
V._last = {}
V._build = nil   -- while the editor is open: { set = the speed we chose, was = the player's own }

V._deps = {
   setting = function(key) return radiant.util.get_global_config('mods.aoc.' .. key, 'off') end,
   game_speed = function() return stonehearth.game_speed end,
   now = function() return radiant.get_realtime() * 1000 end,
}

local function _slow(kind)
   local K = V.KINDS[kind]
   local setting = V._deps.setting(K.setting)
   local want = V.SPEEDS[setting]
   if not want then _c.off = _c.off + 1; return false end
   if MPGate.is_mp_now() then _c.mp = _c.mp + 1; return false end
   if V._build then V._build = {} end   -- what happened decides from here, not the editor that closes
   local gs = V._deps.game_speed()
   local cur = gs and gs:get_game_speed()
   if type(cur) ~= 'number' or cur <= want then _c.slower_already = _c.slower_already + 1; return false end
   local now = V._deps.now()
   if V._last[kind] and now - V._last[kind] < K.again then _c.soon = _c.soon + 1; return false end
   if not gs:set_game_speed(want, true) then return false end
   V._last[kind] = now
   _c[K.count] = _c[K.count] + 1
   if _c[K.count] == 1 and not V._cell_active then
      pcall(function() log:always('V1646 DELIVERED #%d %s: game speed %s -> %s (%s=%s)', K.row, K.what, tostring(cur), tostring(want), K.setting, tostring(setting)) end)
   end
   return true
end

-- the building editor opened or closed (one player)
function V.building(open)
   local B = V._build
   local gs = V._deps.game_speed()
   if not open then
      V._build = nil
      if B and B.set and gs and gs:get_game_speed() == B.set then
         gs:set_game_speed(B.was, true)
         _c.built = _c.built + 1
         return true
      end
      return false
   end
   local want = V.SPEEDS[V._deps.setting('build_speed')]
   if not want or B then return false end
   if MPGate.is_mp_now() then _c.mp = _c.mp + 1; return false end
   V._build = {}
   local cur = gs and gs:get_game_speed()
   if type(cur) ~= 'number' or cur <= want or not gs:set_game_speed(want, true) then return false end
   V._build = { set = want, was = cur }
   _c.builds = _c.builds + 1
   if _c.builds == 1 and not V._cell_active then
      log:always('V1646 DELIVERED #4 the building editor opened: game speed %s -> %d until it closes', tostring(cur), want)
   end
   return true
end

function V.on_fight()
   _c.fights = _c.fights + 1
   return _slow('fight')
end

local function _town_of(pid)
   return pid and pid ~= '' and not stonehearth.player:is_player_npc(pid) and stonehearth.population:get_population(pid) or nil
end

function V.on_downed(entity)
   local pop = _town_of(entity and entity:is_valid() and entity:get_player_id())
   if not pop or not pop:is_citizen(entity) then return false end
   _c.downed = _c.downed + 1
   return _slow('downed')
end

function V.on_alert(bulletin)
   if not _town_of(stonehearth.bulletin_board:get_player_id_for_bulletin(bulletin)) then return false end
   _c.alerts = _c.alerts + 1
   return _slow('alert')
end

local function _guarded(fn, ...)
   local ok, err = pcall(fn, ...)
   if not ok then
      _c.faults = _c.faults + 1
      if _c.faults == 1 then log:always('V1646 the speed was left alone: %s', tostring(err)) end
   end
end

-- the notice's type is set once, right after it is posted; "alert" is the game's word for the red ones that make a sound
function V._install_alert(C)
   assert(type(C) == 'table', 'Bulletin missing')
   assert(rawget(C, '_aoc_v1646_installed') == nil, 'already patched')
   local old = C.set_type
   assert(type(old) == 'function' and type(C.is_alert_bulletin) == 'function', 'Bulletin.set_type missing')
   rawset(C, '_aoc_v1646_installed', true)
   C.set_type = function(self, ...)
      local ok, was = pcall(self.is_alert_bulletin, self)
      local r = old(self, ...)
      if ok and not was then
         _guarded(function() if self:is_alert_bulletin() then V.on_alert(self) end end)
      end
      return r
   end
end

local DOWN = { 'awaiting_rescue', 'recuperating' }
function V._install_downed(C)
   assert(type(C) == 'table', 'IncapacitationComponent missing')
   assert(rawget(C, '_aoc_v1646_installed') == nil, 'already patched')
   local old = C._declare_state_transitions
   assert(type(old) == 'function', '_declare_state_transitions missing')
   rawset(C, '_aoc_v1646_installed', true)
   C._declare_state_transitions = function(self, sm, ...)
      local r = old(self, sm, ...)
      local row = type(sm) == 'table' and type(sm._full_transitions) == 'table' and sm._full_transitions.normal
      for _, state in ipairs(type(row) == 'table' and DOWN or {}) do
         local fn = row[state]
         if type(fn) == 'function' then
            row[state] = function(...)
               local r2 = fn(...)
               _guarded(V.on_downed, self._entity)
               return r2
            end
         end
      end
      return r
   end
end

local function _fighting(pop)
   local sv = pop._sv
   local d = sv and sv.threat_data and sv.threat_data:get_data()
   return d ~= nil and d.in_combat == true
end

function V._install(C)
   assert(type(C) == 'table', 'PopulationFaction missing')
   assert(rawget(C, '_aoc_v1646_installed') == nil, 'already patched')
   local old = C._on_combat_started
   assert(type(old) == 'function', '_on_combat_started missing')
   rawset(C, '_aoc_v1646_installed', true)
   C._on_combat_started = function(self, ...)
      local ok, was = pcall(_fighting, self)
      local r = old(self, ...)
      if ok and not was then
         _guarded(function() if _fighting(self) then V.on_fight() end end)
      end
      return r
   end
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1646_fix', true) == false then
      log:always('PATCH v1646_fix SKIPPED (kill switch mods.aoc.v1646_fix=false)')
      return
   end
   local left = {}
   local function part(what, uri, fn)
      local ok, err = pcall(function() fn(radiant.mods.require(uri)) end)
      if not ok then left[#left + 1] = what .. ' left alone: ' .. tostring(err) end
   end
   part('fights', 'stonehearth.services.server.population.population_faction', V._install)
   part('hearthlings going down', 'stonehearth.components.incapacitation.incapacitation_component', V._install_downed)
   part('alarms', 'stonehearth.services.server.bulletin_board.bulletin', V._install_alert)
   if #left < 3 then V._live = true; pcall(function() require('lib.perf_counters').register('v1646', _c) end) end
   log:always('PATCH v1646_fix %s', #left == 3 and 'SKIPPED err=' .. table.concat(left, '; ')
      or string.format('INSTALLED (settings fight_speed=%s, downed_speed=%s, alert_speed=%s, build_speed=%s%s)', tostring(V._deps.setting('fight_speed')),
         tostring(V._deps.setting('downed_speed')), tostring(V._deps.setting('alert_speed')), tostring(V._deps.setting('build_speed')), #left > 0 and '; ' .. table.concat(left, '; ') or ''))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 5182852e
