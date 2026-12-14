--[[
   V-502 Northern Alliance hunting animals leave after the mission's timeout, but not while they fight or are hunted (gate
   v502_fix, default on per Alviun 2026-11-02: "låt dem lämna efter 3 dygn men inte när den aktivt slåss eller blir
   jagad"; kill switch mods.aoc.v502_fix=false).

   ACE Mission:_create_party (services/server/game_master/controllers/missions/mission.lua:186-235) gives every party
   member raid_timeout_minutes (default 4300, about three days) and raid_timeout_variance_minutes. The only consumer is
   the stock RaidTimeoutObserver (ai/observers/raid_timeout_observer.lua), bound by a few enemy AI packs but by none of
   the animals the hunting campaign spawns (npc player 'animals'); Mission:destroy keeps the party. The carrier cell
   (tools/cells/v502hunt.ps1, 2026-11-02) had 11 of 11 hunt and hungry-raid animals alive at 4671 game minutes with no
   observer, so every hunt and hungry raid adds animals that stay until someone hunts them.

   Fix:
     * after _create_party on the live mission classes that copied it (radiant.mixin copies Mission's methods into each
       role's class at load), every member of the 'animals' player without a raid-timeout observer gets the stock
       observer through the observers component; it is saved with the entity and starts the stock persistent timer.
     * RaidTimeoutObserver:_on_timer_expire, for an 'animals' entity only: while it is in combat, has a primary target,
       is panicking or a player has requested it as hunting game (task tracker activity stonehearth_ace:hunt), the
       departure waits and is checked again an hour later; otherwise the stock departure runs, and an animal still
       there 12 game hours later (the stock depart task can fail, the observer's own TODO) is removed from the world.
   Every other observer owner keeps the stock body, except that a timer firing after its owner was destroyed (any owner)
   is dropped instead of reaching the stock body's nil index (V-1002, Dinolover 2026-11-06). MPGate first in both
   wrappers; MP runs the shipped bodies.
]]

local MPGate = require 'lib.mp_gate'

local V502 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v502'))
local _installed = false
local _c = { parties = 0, bound = 0, cell_bound = 0, expired = 0, delayed = 0, departed = 0, despawned = 0, delegated_mp = 0, faults = 0,
             delivered = 0, orphaned = 0 }
V502.counters = _c
V502._cell_active = false
V502.OBSERVER = 'stonehearth:observers:raid_timeout_observer'
V502.RECHECK = '1h'
V502.DESPAWN_AFTER = '12h'   -- after the depart task starts; the animal is removed if it is still here
V502.NPC = 'animals'

local MISSION_SRC = 'services/server/game_master/controllers/missions/mission'
local OBS_SRC = 'ai/observers/raid_timeout_observer'

local function _pin(fn, name, src, lo, hi)
   assert(type(fn) == 'function', name .. ' missing')
   local d = debug.getinfo(fn, 'S')
   assert(tostring(d.source):gsub('\\', '/'):find(src, 1, true) and d.linedefined == lo and d.lastlinedefined == hi,
      name .. ' is not the expected body: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   return fn
end

-- true when the entity already carries the stock raid-timeout observer (observers_component.lua:90)
function V502.has_observer(entity)
   local obs = entity:get_component('stonehearth:observers')
   return obs ~= nil and obs:has_observer(V502.OBSERVER) == true
end

-- fighting, targeting, fleeing, or requested as hunting game
function V502.busy(entity)
   if stonehearth.combat:is_in_combat(entity) then return true, 'combat' end
   if stonehearth.combat:get_primary_target(entity) then return true, 'target' end
   local cs = stonehearth.combat:get_combat_state(entity)
   if cs and cs.get_panicking_from and cs:get_panicking_from() then return true, 'panic' end
   local tt = entity:get_component('stonehearth:task_tracker')
   if tt and tt:is_activity_requested('stonehearth_ace:hunt') then return true, 'hunted' end
   return false
end

-- PartyComponent members are records { entity = member } keyed by id (party_component.lua add_member)
local function _bind_members(party_component)
   local n = 0
   for _, rec in pairs(party_component:get_members()) do
      local member = type(rec) == 'table' and rec.entity or nil
      if member and member:is_valid() and radiant.entities.get_player_id(member) == V502.NPC and not V502.has_observer(member) then
         member:add_component('stonehearth:observers'):add_observer(V502.OBSERVER)
         n = n + 1
      end
   end
   return n
end

function V502._wrap_mission(M, label)
   assert(type(M) == 'table', label .. ' missing')
   if rawget(M, '_aoc_v502') then return false end
   local old = _pin(rawget(M, '_create_party') or M._create_party, label .. '._create_party', MISSION_SRC, 186, 235)
   M._aoc_v502 = true
   M._aoc_v502_old = old
   M._create_party = function(self, ctx, info)
      local r1, r2 = old(self, ctx, info)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return r1, r2
      end
      local ok, err = pcall(function()
         if not (ctx and ctx.npc_player_id == V502.NPC) then return end
         -- the caller stores the party only after this returns: read it from the return value (mission.lua:234)
         local pc = r1 and r1.get_component and r1:get_component('stonehearth:party')
         if not pc then return end
         _c.parties = _c.parties + 1
         local n = _bind_members(pc)
         if V502._cell_active then
            _c.cell_bound = _c.cell_bound + n
         else
            _c.bound = _c.bound + n
            if n > 0 and _c.delivered == 0 then
               _c.delivered = 1
               log:always('V502 DELIVERED #1 hunting animals got the mission timeout (%d bound; they leave after it unless fighting or hunted)', n)
            end
         end
      end)
      if not ok then
         _c.faults = _c.faults + 1
         log:always('V502 fault binding party members (stock party kept): %s', tostring(err))
      end
      return r1, r2
   end
   return true
end

function V502._wrap_observer(O)
   assert(type(O) == 'table', 'RaidTimeoutObserver missing')
   assert(rawget(O, '_aoc_v502') == nil, 'observer already patched')
   local old = _pin(O._on_timer_expire, '_on_timer_expire', OBS_SRC, 55, 58)
   _pin(O._create_raid_timer, '_create_raid_timer', OBS_SRC, 43, 52)
   O._aoc_v502 = true
   O._aoc_v502_old = old
   O._on_timer_expire = function(self)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return old(self)
      end
      local e = self._sv and self._sv.entity
      -- The owner is already gone while its timer stayed armed: nothing can depart, and the stock body indexes the nil
      -- that add_component returns for a destroyed entity (raid_timeout_observer.lua:61-62; Dinolover 2026-11-06).
      -- Drop the timer so it cannot fire again.
      if not (e and e:is_valid()) then
         _c.orphaned = _c.orphaned + 1
         if self._sv.raid_timer then
            self._sv.raid_timer:destroy()
            self._sv.raid_timer = nil
            self.__saved_variables:mark_changed()
         end
         return
      end
      local wait, why = false, nil
      local ok = pcall(function()
         if e and e:is_valid() and radiant.entities.get_player_id(e) == V502.NPC then
            _c.expired = _c.expired + 1
            wait, why = V502.busy(e)
         end
      end)
      if not ok then _c.faults = _c.faults + 1 end
      if wait then
         _c.delayed = _c.delayed + 1
         if self._sv.raid_timer then self._sv.raid_timer:destroy() end
         self._sv.raid_timer = stonehearth.calendar:set_persistent_timer('RaidTimeoutObserver disperse timer', V502.RECHECK,
            radiant.bind(self, '_on_timer_expire'))
         self.__saved_variables:mark_changed()
         return
      end
      local animal = e and e:is_valid() and radiant.entities.get_player_id(e) == V502.NPC
      if animal and self._sv.departing then
         -- sent away once and still here: the stock depart task can fail and leave it standing (the observer's own TODO,
         -- raid_timeout_observer.lua:63-67), so it leaves the world now
         _c.despawned = _c.despawned + 1
         radiant.entities.destroy_entity(e)
         return
      end
      if animal then _c.departed = _c.departed + 1 end
      local r = old(self)
      if animal then
         -- the stock depart task now runs; the stock timer slot fires this check again DESPAWN_AFTER later
         if self._sv.raid_timer then self._sv.raid_timer:destroy() end
         self._sv.raid_timer = stonehearth.calendar:set_persistent_timer('RaidTimeoutObserver disperse timer', V502.DESPAWN_AFTER,
            radiant.bind(self, '_on_timer_expire'))
         self.__saved_variables:mark_changed()
      end
      return r
   end
end

local function _install()
   local base = 'stonehearth.services.server.game_master.controllers.missions.'
   local wrapped = {}
   for _, role in ipairs({ 'spawn_enemies_mission', 'raid_crops_mission' }) do
      if V502._wrap_mission(radiant.mods.require(base .. role), role) then wrapped[#wrapped + 1] = role end
   end
   assert(#wrapped == 2, 'mission classes not both wrapped')
   V502._wrap_observer(radiant.mods.require('stonehearth.ai.observers.raid_timeout_observer'))
   return table.concat(wrapped, ',')
end

function V502.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v502_fix', true) == false then
      log:always('PATCH v502_fix SKIPPED (kill switch mods.aoc.v502_fix=false)')
      return
   end
   local ok, res = pcall(_install)
   log:always('PATCH v502_fix %s', ok and ('INSTALLED (hunting animals carry the stock raid timeout and leave after it unless fighting or hunted; ' .. res .. '; MP runs the shipped bodies)')
      or ('SKIPPED err=' .. tostring(res)))
   if ok then
      pcall(function() require('lib.perf_counters').register('v502', _c) end)
   end
end

return V502
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file aaee1adf
