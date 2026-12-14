--[[
   V-1231 The roster makes the other gender of a hearthling only when it is needed (gate v1231_fix, default on; kill
   switch mods.aoc.v1231_fix=false; server; MP runs stock via lib.mp_gate).

   GameCreationService:_generate_initial_roster (game_creation_service.lua:339-380) makes a full set of starting
   hearthlings for each gender ("literally overkill") and then picks a random gender per slot; the other set waits
   in the population until the camp is placed. A gender change copies stats, name and appearance onto the copy anyway
   (change_gender_command :433-461), and a reroll that flips the gender renames and regenerates it (_randomize_citizen).

   Fix: the initial roster picks each slot's gender first and makes that one hearthling (generate_starting_citizen with
   the same options generate_roster passes; the prime-trait list is cleared once for the whole roster, so the five
   main traits differ across genders too). The other gender is made the moment it is first needed: in
   _select_citizen_at_index when a reroll flips the gender, and before change_gender_command runs. Every reader of
   the roster entries handles a missing gender key (_get_final_citizens, the reembark replacement, the re-init sweep).
   Measured: five hearthlings take 92-130 ms to make (CR-484), so the roster opens about that much sooner.
]]

local MPGate = require 'lib.mp_gate'
local TIG = require 'patches.thought_icon_guard'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1231'))

local CLASS = 'stonehearth.services.server.game_creation.game_creation_service'
local SRC = 'stonehearth/services/server/game_creation/game_creation_service.lua'
V.PINS = {
   _generate_initial_roster = { SRC, 339, 380, '195c8caf:2078' },
   _select_citizen_at_index = { SRC, 789, 813, '147174fd:711' },
   change_gender_command = { SRC, 433, 461, '87e41481:1400' },
}

local _installed, _wrapped = false, false
local _c = { rosters = 0, made = 0, made_later = 0, mp = 0, delivered = 0 }
V.counters = _c
V._cell_active = false

local function _constants()
   local constants = radiant.mods.require('stonehearth.constants')
   return constants.game_creation.num_starting_citizens, constants.population.genders
end

local function _valid(e) return (type(e) == 'userdata' or type(e) == 'table') and e:is_valid() end

-- the entry's citizen of this gender, made now when the roster has none yet
function V._ensure(pop, entry, gender)
   local e = entry[gender]
   if not _valid(e) then
      e = pop:generate_starting_citizen({ gender = gender, embarking = true })
      entry[gender] = e
      _c.made_later = _c.made_later + 1
   end
   return e
end

-- game_creation_service.lua:339-380 with one hearthling per slot of a gender picked first
function V._wrap_initial(orig)
   return function(self, pop)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return orig(self, pop)
      end
      if pop:get_roster_initialized() then
         local generated_citizens = pop:get_generated_citizens()
         for _, citizen_entry in pairs(generated_citizens) do
            for _, citizen in pairs(citizen_entry) do
               if type(citizen) == 'userdata' and radiant.entities.exists(citizen) then
                  radiant.entities.destroy_entity(citizen)
               end
            end
         end
         pop:unset_generated_citizens()
      end

      pop:reset_generated_citizens()

      local count = _constants()
      pop._prime_traits = {}
      for i = 1, count do
         local gender = self:_pick_random_gender()
         local citizen = pop:generate_starting_citizen({ gender = gender, embarking = true })
         pop:set_generated_citizen(i, { current_gender = gender, [gender] = citizen })
         _c.made = _c.made + 1
      end
      self.__saved_variables:mark_changed()

      pop:set_roster_initialized(true)
      _c.rosters = _c.rosters + 1
      if _c.delivered == 0 and not V._cell_active then
         _c.delivered = 1
         pcall(function() log:always('V1231 DELIVERED #1 the roster was made with one hearthling per slot instead of one per gender') end)
      end
      return self:_get_final_citizens(pop)
   end
end

-- game_creation_service.lua:789-813; the selected gender's citizen is made when the entry has none
function V._wrap_select(orig)
   return function(self, pop, index, options)
      if MPGate.latched() then return orig(self, pop, index, options) end
      local generated_citizens = pop:get_generated_citizens()
      local citizen_entry = generated_citizens[index]
      local gender = citizen_entry.current_gender

      if options then
         local previous_gender = gender
         if options.randomize_gender then
            gender = self:_pick_random_gender()
         elseif options.target_gender then
            gender = options.target_gender
         end

         if gender ~= previous_gender then
            citizen_entry.current_gender = gender
            local previous_citizen = citizen_entry[previous_gender]
            local selected_citizen = V._ensure(pop, citizen_entry, gender)
            self:_copy_name(previous_citizen, selected_citizen)
         end
      end

      return citizen_entry[gender], gender
   end
end

function V._wrap_change_gender(orig)
   return function(self, session, response, roster_index, target_gender, ...)
      if not MPGate.latched() and type(roster_index) == 'number' and type(target_gender) == 'string' then
         pcall(function()
            local _, genders = _constants()
            if not genders[target_gender] then return end
            local pop = stonehearth.population:get_population(session.player_id)
            local entry = pop and pop:get_generated_citizen(roster_index + 1)
            if type(entry) == 'table' and entry.current_gender then V._ensure(pop, entry, target_gender) end
         end)
      end
      return orig(self, session, response, roster_index, target_gender, ...)
   end
end

function V._install(G)
   assert(type(G) == 'table', 'GameCreationService missing')
   assert(rawget(G, '_aoc_v1231') == nil, 'already patched')
   for name, pin in pairs(V.PINS) do
      local ok, why = TIG._matches(rawget(G, name), pin)
      assert(ok, name .. ' is not the pinned stock body: ' .. tostring(why))
   end
   G._aoc_v1231 = true
   G._generate_initial_roster = V._wrap_initial(rawget(G, '_generate_initial_roster'))
   G._select_citizen_at_index = V._wrap_select(rawget(G, '_select_citizen_at_index'))
   G.change_gender_command = V._wrap_change_gender(rawget(G, 'change_gender_command'))
end

function V.state()
   local out = { installed = _wrapped and 1 or 0 }
   for k, v in pairs(_c) do out[k] = v end
   return out
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v1231_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v1231_fix', true) == false then
      log:always('PATCH v1231_fix SKIPPED (kill switch mods.aoc.v1231_fix=false)')
      return
   end
   local ok, err = pcall(function() V._install(radiant.mods.require(CLASS)) end)
   _wrapped = ok
   if not ok then
      log:always('PATCH v1231_fix SKIPPED err=%s', tostring(err))
      return
   end
   pcall(function() require('lib.perf_counters').register('v1231', _c) end)
   log:always('PATCH v1231_fix INSTALLED (the roster makes the other gender of a hearthling only when it is needed; MP runs stock)')
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 9663a3fb
