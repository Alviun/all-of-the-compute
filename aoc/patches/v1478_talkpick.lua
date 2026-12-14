--[[
   V-1478 A conversation partner pick drops the dense list's known last slot instead of calling table.remove (kill
   switch v1478_fix, default on; server; MPGate first; live switch). Codex G-1390 point 3.
   Stock SocialComponent:get_citizen_to_talk_to (social_component.lua:101-143) and AnimalSocialComponent's
   (animal_social_component.lua:63-94) cut a town's citizen list down to 10 by swapping a random entry with the last one
   and calling table.remove(citizen_ids), once per citizen over 10 (95 library calls at 105 citizens), on every pick.
   The list comes from citizen_lookup:get_keys() and is dense with exactly num_citizens entries, so table.remove
   removes citizen_ids[num_citizens]; the replicas below are the stock bodies line for line with that slot set to nil
   while the list is dense (checked once, #citizen_ids == num_citizens; otherwise table.remove as stock). The same
   random draws, swaps, candidates, weights and partner. The game's debug library has no getupvalue, so the file
   locals come from where the files take them: the engine's default RNG (_radiant.math.get_default_rng(), one object),
   the WeightedSet class and pet_lib modules, and the stonehearth constants.
]]
local MPGate = require 'lib.mp_gate'
local LiveSwitch = require 'lib.live_switch'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1478'))
local _installed = false
local _c = { calls = 0, removes_saved = 0, sparse = 0, mp = 0, live_off = 0 }
V.counters = _c

V.PINS = {
   human = { 'stonehearth/components/social/social_component.lua', 101, 143, '3c0ae573:2037' },
   animal = { 'stonehearth/components/social/animal_social_component.lua', 63, 94, 'b238c281:1551' },
}

-- the files' locals (social_component.lua:1-3, animal_social_component.lua:1-4), from where the files take them
V._deps = {
   resolve = function()
      return { rng = _radiant.math.get_default_rng(), WeightedSet = radiant.mods.require('stonehearth.lib.algorithms.weighted_set'),
               constants = stonehearth.constants, pet_lib = radiant.mods.require('stonehearth.ai.lib.pet_lib') }
   end,
}
local function _upvalues(fn, names)
   local out = V._deps.resolve()
   for _, n in ipairs(names) do assert(out[n] ~= nil, 'file local ' .. n .. ' missing') end
   return out
end

-- the list cut of both bodies: stock's loop with the dense list's last slot set to nil
local function _cut(rng, citizen_ids, num_citizens)
   local dense = #citizen_ids == num_citizens
   if not dense then _c.sparse = _c.sparse + 1 end
   while num_citizens > 10 do
      local loser = rng:get_int(1, num_citizens)
      citizen_ids[loser] = citizen_ids[num_citizens]
      if dense then
         citizen_ids[num_citizens] = nil
         _c.removes_saved = _c.removes_saved + 1
      else
         table.remove(citizen_ids)
      end
      num_citizens = num_citizens - 1
   end
   return num_citizens
end
V._cut = _cut

-- social_component.lua:101-143
function V._make_human(u)
   local rng, WeightedSet, constants = u.rng, u.WeightedSet, u.constants
   return function(self)
      if radiant.entities.has_property(self._entity, 'avoids_conversations_with_citizens') then
         return -- entity doesn't initiate conversations with fellow citizens
      end

      local range = self._max_friend_range
      local weighted_set = WeightedSet(rng)
      local own_player_id = self._entity:get_player_id()

      -- To make sure we don't always consider the same players in the same order.
      local players = radiant.util.shuffle(stonehearth.player:get_non_hostile_players(own_player_id))

      for player_id, _ in pairs(players) do
            local town = stonehearth.town:get_town(player_id)
            local citizen_lookup = town:get_citizens()
            local num_citizens = citizen_lookup:get_size()
            local citizen_ids = citizen_lookup:get_keys()
            if num_citizens > 10 then
               num_citizens = _cut(rng, citizen_ids, num_citizens)
            else
               radiant.util.shuffle_list(citizen_ids)
            end

            for _, target_id in ipairs(citizen_ids) do
               local target = citizen_lookup:get(target_id)
               if stonehearth.conversation:can_talk_to_entity(self._entity, target) then
                  weighted_set:add(target, constants.conversation.TALK_TO_CITIZEN_WEIGHT)
               end
            end

            if not weighted_set:is_empty() then
               break
            end
      end

      -- choose a random friend
      return weighted_set:choose_random()
   end
end

-- animal_social_component.lua:63-94
function V._make_animal(u)
   local rng, WeightedSet, constants, pet_lib = u.rng, u.WeightedSet, u.constants, u.pet_lib
   return function(self)
      local range = constants.conversation.MAX_FRIEND_DISTANCE
      local weighted_set = WeightedSet(rng)

      local town = stonehearth.town:get_town(self._sv._target_player_id or self._entity)

      -- Don't iterate through everyone if there are too many citizens.
      local citizen_lookup = town:get_citizens()
      local num_citizens = citizen_lookup:get_size()
      local citizen_ids = citizen_lookup:get_keys()
      if num_citizens > 10 then
         num_citizens = _cut(rng, citizen_ids, num_citizens)
      else
         radiant.util.shuffle_list(citizen_ids)
      end

      for _, target_id in ipairs(citizen_ids) do
         local target = citizen_lookup:get(target_id)
         if stonehearth.conversation:can_talk_to_entity(self._entity, target) then
            local weight = pet_lib.get_talk_to_friend_weight(self._entity, target, num_citizens)
            weighted_set:add(target, weight)
         end
      end

      -- choose a random friend
      return weighted_set:choose_random()
   end
end

V.pick_loc = true
local _qmod = nil
local function _quick()
   if _qmod == nil then
      local ok, m = pcall(function() local q = require 'patches.quick_wins'; return q end)
      _qmod = ok and type(m) == 'table' and m or false
   end
   return _qmod or nil
end

local function _wrap(orig, replica)
   return function(self, ...)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return orig(self, ...)
      end
      if not LiveSwitch.on('v1478_fix') then
         _c.live_off = _c.live_off + 1
         return orig(self, ...)
      end
      _c.calls = _c.calls + 1
      -- CR-905 (Codex G-1446 #2): the initiator's grid location is read once for this one synchronous pick (quick_wins
      -- Q2 reuses it); cleared after the pick, also when it raises. v1478_pick_loc=false (diagnosis) reads it per candidate.
      if not V.pick_loc then return replica(self) end
      local Q = _quick()
      if type(Q) ~= 'table' then return replica(self) end
      local prev = Q._pick
      Q._pick = { entity = self._entity }
      local ok, a = pcall(replica, self)
      Q._pick = prev
      if not ok then error(a, 0) end
      return a
   end
end

-- exposed for the offline test: pins the body, reads its upvalues, wraps it
function V._install_one(C, pin, make, names)
   assert(type(C) == 'table', 'class missing')
   assert(rawget(C, '_aoc_v1478_installed') == nil, 'already patched')
   local orig = C.get_citizen_to_talk_to
   local ok, why = require('patches.thought_icon_guard')._matches(orig, pin)
   assert(ok, 'get_citizen_to_talk_to is not the pinned stock body: ' .. tostring(why))
   local replica = make(_upvalues(orig, names))
   rawset(C, '_aoc_v1478_installed', true)
   C.get_citizen_to_talk_to = _wrap(orig, replica)
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1478_fix', true) == false then
      log:always('PATCH v1478_fix SKIPPED (kill switch mods.aoc.v1478_fix=false)')
      return
   end
   local done, errs = {}, {}
   local ok1, e1 = pcall(V._install_one, radiant.mods.require('stonehearth.components.social.social_component'),
      V.PINS.human, V._make_human, { 'rng', 'WeightedSet', 'constants' })
   if ok1 then done[#done + 1] = 'citizens' else errs[#errs + 1] = 'citizens: ' .. tostring(e1) end
   local ok2, e2 = pcall(V._install_one, radiant.mods.require('stonehearth.components.social.animal_social_component'),
      V.PINS.animal, V._make_animal, { 'rng', 'WeightedSet', 'constants', 'pet_lib' })
   if ok2 then done[#done + 1] = 'animals' else errs[#errs + 1] = 'animals: ' .. tostring(e2) end
   if #done > 0 then
      pcall(function() require('lib.perf_counters').register('v1478', _c) end)
      LiveSwitch.register('v1478_fix', true)
      V.pick_loc = radiant.util.get_config('v1478_pick_loc', true) ~= false
      log:always('PATCH v1478_pick_loc %s', V.pick_loc and 'INSTALLED (one partner pick reads the initiator\'s grid location once)'
         or 'SKIPPED (diagnosis bit mods.aoc.v1478_pick_loc=false: once per candidate)')
      log:always('PATCH v1478_fix INSTALLED (a conversation partner pick drops the dense list\'s last slot without table.remove: %s%s)',
         table.concat(done, ', '), #errs > 0 and ('; left stock: ' .. table.concat(errs, '; ')) or '')
   else
      log:always('PATCH v1478_fix SKIPPED err=%s', table.concat(errs, '; '))
   end
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file a1c70392
