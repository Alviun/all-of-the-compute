--[[
   V-1230 The roster keeps one main trait per hearthling after a reroll (gate v1230_fix, default on; kill switch
   mods.aoc.v1230_fix=false; server; MP runs stock via lib.mp_gate). Alviun's decision 2026-11-19 ("gör alla dem").

   At embarkation every hearthling gets a "prime" trait no one else in the roster has (_assign_citizen_traits:
   at least K different traits for K hearthlings). generate_roster clears the list once per roster, but
   PopulationFaction:regenerate_stats (population_faction.lua:341-359), which both "reroll all" and "reroll one" go
   through, clears it for every hearthling it rerolls: after the first reroll two hearthlings can share a main trait.

   Fix: the prime a hearthling gets is noted (the key _assign_citizen_traits adds to _prime_traits, ACE's or stock's
   body alike) and follows a gender swap (copy_citizen_stats). The regenerate_stats replica starts the rerolled
   hearthling's prime list from the primes of the other hearthlings now in the roster instead of an empty list;
   everything else is stock's body. Outside a roster (no generated citizens) the list starts empty as before.
]]

local MPGate = require 'lib.mp_gate'
local TIG = require 'patches.thought_icon_guard'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1230'))

local CLASS = 'stonehearth.services.server.population.population_faction'
local SRC = 'stonehearth/services/server/population/population_faction.lua'
V.PINS = {
   regenerate_stats = { SRC, 341, 359, 'e2f8748d:750' },
   copy_citizen_stats = { SRC, 633, 663, 'a858c44b:1337' },
}

local _installed, _wrapped = false, false
local _c = { primes_noted = 0, rerolls = 0, kept_out = 0, swaps = 0, mp = 0, delivered = 0 }
V.counters = _c
V._cell_active = false
V._prime_of = {}   -- citizen entity id -> { uri, group (or false) }

function V._wrap_assign(orig)
   return function(self, citizen, options, ...)
      if MPGate.latched() or not (options and options.embarking) then return orig(self, citizen, options, ...) end
      local before = {}
      for k, v in pairs(self._prime_traits or {}) do before[k] = v end
      local r1, r2 = orig(self, citizen, options, ...)
      if citizen and citizen:is_valid() then
         for k, v in pairs(self._prime_traits or {}) do
            if before[k] == nil then
               V._prime_of[citizen:get_id()] = { uri = k, group = v }
               _c.primes_noted = _c.primes_noted + 1
               break
            end
         end
      end
      return r1, r2
   end
end

function V._wrap_copy(orig)
   return function(self, citizen, new_citizen, ...)
      local r = orig(self, citizen, new_citizen, ...)
      if citizen and new_citizen and citizen:is_valid() and new_citizen:is_valid() then
         local p = V._prime_of[citizen:get_id()]
         if p then
            V._prime_of[new_citizen:get_id()] = p
            _c.swaps = _c.swaps + 1
         end
      end
      return r
   end
end

-- the primes of the other hearthlings now in the roster (the current gender of each other entry)
function V._others(pop, citizen)
   local out = {}
   local ok, gen = pcall(function() return pop:get_generated_citizens() end)
   if not ok or type(gen) ~= 'table' then return out end
   local id = citizen:get_id()
   for _, entry in pairs(gen) do
      local e = type(entry) == 'table' and entry.current_gender and entry[entry.current_gender]
      if (type(e) == 'userdata' or type(e) == 'table') and e:is_valid() and e:get_id() ~= id then
         local p = V._prime_of[e:get_id()]
         if p then out[p.uri] = p.group end
      end
   end
   return out
end

-- population_faction.lua:341-359; only the line that cleared _prime_traits differs
function V._wrap_regenerate(orig)
   return function(self, citizen, options)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return orig(self, citizen, options)
      end
      assert(options)
      local role_data = self:get_role_data()

      self:_allocate_attribute_points(citizen, role_data, options)

      local tc = citizen:get_component('stonehearth:traits')
      if tc then
         local others = V._others(self, citizen)
         self._prime_traits = others
         local n = 0
         for _ in pairs(others) do n = n + 1 end
         _c.rerolls = _c.rerolls + 1
         _c.kept_out = _c.kept_out + n
         if n > 0 and _c.delivered == 0 and not V._cell_active then
            _c.delivered = 1
            pcall(function() log:always('V1230 DELIVERED #1 a roster reroll kept the other hearthlings\' main traits out of the new one') end)
         end
         local smc = citizen:get_component('stonehearth:subject_matter')
         if smc then
            smc:reset()
         end
         tc:clear_all_traits()
         self:_assign_citizen_traits(citizen, options)
      end

      self:_assign_citizen_item_preferences(citizen, options)
   end
end

function V._install(P)
   assert(type(P) == 'table', 'PopulationFaction missing')
   assert(rawget(P, '_aoc_v1230') == nil, 'already patched')
   for name, pin in pairs(V.PINS) do
      local ok, why = TIG._matches(rawget(P, name), pin)
      assert(ok, name .. ' is not the pinned stock body: ' .. tostring(why))
   end
   assert(type(P._assign_citizen_traits) == 'function', '_assign_citizen_traits missing')
   P._aoc_v1230 = true
   P._assign_citizen_traits = V._wrap_assign(P._assign_citizen_traits)
   -- Swamp Goblins mixes its own copy of _assign_citizen_traits into the class, on about half of its installs after
   -- this install (players' diagnostics 2026-11-22: 10 of 22): the wrapper then goes on top of that copy, which
   -- writes _prime_traits as stock's does
   pcall(function()
      local RS = require('lib.reseat')
      RS.over('v1230_fix', P, '_assign_citizen_traits', V._wrap_assign, P._assign_citizen_traits, function(msg) log:always('%s', msg) end)
      RS.note('v1230_fix', P, '_assign_citizen_traits', P._assign_citizen_traits)
   end)
   P.copy_citizen_stats = V._wrap_copy(rawget(P, 'copy_citizen_stats'))
   P.regenerate_stats = V._wrap_regenerate(rawget(P, 'regenerate_stats'))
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
      log:always('PATCH v1230_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v1230_fix', true) == false then
      log:always('PATCH v1230_fix SKIPPED (kill switch mods.aoc.v1230_fix=false)')
      return
   end
   local ok, err = pcall(function() V._install(radiant.mods.require(CLASS)) end)
   _wrapped = ok
   if not ok then
      log:always('PATCH v1230_fix SKIPPED err=%s', tostring(err))
      return
   end
   pcall(function() require('lib.perf_counters').register('v1230', _c) end)
   log:always('PATCH v1230_fix INSTALLED (a roster reroll keeps one main trait per hearthling; MP runs stock)')
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 2cf8d43e
