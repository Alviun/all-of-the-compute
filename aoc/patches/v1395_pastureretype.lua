--[[
   V-1395 A pasture that changes its animal type releases its old animals as the game always did (gate v1395_fix,
   default on; kill switch mods.aoc.v1395_fix=false; server; ACE 0.9.6.22 only; MPGate first).

   ACE 0.9.6.22 gave _release_existing_animals (ace_shepherd_pasture_component.lua:779-819) a new first step: an
   animal of a pasture that goes away is moved to another pasture of the town with the same type and room for it. The
   same function also runs when a pasture CHANGES type: the stock setter (shepherd_pasture_component.lua:188-207)
   writes the NEW type (:194) and then calls it (:197). The transfer's test compares every pasture's type with this
   pasture's type, which is already the new one, and this pasture is still in the town's list. So the old sheep of a
   pasture that becomes a rabbit pasture are moved into another rabbit pasture, or back into this one just before its
   list of animals is emptied.

   Fix: while the type setter runs, the release is the game's own procedure (every animal is freed, none is moved),
   which is what every version before 0.9.6.22 did on a type change. The transfer when a pasture is removed is ACE's
   and untouched. The setter itself and everything after the release run unchanged.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1395'))
local _installed = false
local _c = { retypes = 0, released = 0, freed = 0, mp = 0, delivered = 0, cell_released = 0 }
V.counters = _c
V._cell_active = false
V.MODULE = 'stonehearth.components.shepherd_pasture.shepherd_pasture_component'
local ACE_SRC = 'stonehearth_ace/monkey_patches/ace_shepherd_pasture_component.lua'
V.PINS = { set = { ACE_SRC, 165, 178, '9d8b139e:576' }, release = { ACE_SRC, 779, 819, '760036d7:1970' } }

function V._pinned(fn, pin)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or d.short_src or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   local h = require('patches.thought_icon_guard').body_hash(fn)
   if src:sub(-#pin[1]) == pin[1] and d.linedefined == pin[2] and d.lastlinedefined == pin[3] and h == pin[4] then return true end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(h)
end

-- the game's own _release_existing_animals (stock shepherd_pasture_component.lua:369-385), which ACE's body keeps as
-- its second half: every tracked animal is freed from its shepherd and its pasture tag, none is moved
function V._stock_release(self)
   local freed = 0
   for id, animal_data in pairs(self._sv.tracked_critters) do
      local animal = animal_data.entity
      local equipment_component = animal:add_component('stonehearth:equipment')
      if equipment_component then
         local pasture_tag = equipment_component:has_item_type('stonehearth:pasture_equipment:tag')
         if pasture_tag then
            local shepherded_animal_component = pasture_tag:get_component('stonehearth:shepherded_animal')
            shepherded_animal_component:free_animal()
            freed = freed + 1
         end
      end
   end
   self._sv.tracked_critters = {}

   self.__saved_variables:mark_changed()
   return freed
end

function V._wrap_set(old)
   return function(self, ...)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return old(self, ...)
      end
      local before = rawget(self, '_aoc_v1395_retype')
      self._aoc_v1395_retype = true
      _c.retypes = _c.retypes + 1
      local ok, a, b = pcall(old, self, ...)
      self._aoc_v1395_retype = before
      if not ok then error(a, 0) end
      return a, b
   end
end

function V._wrap_release(old)
   return function(self, ...)
      if rawget(self, '_aoc_v1395_retype') ~= true or MPGate.latched() then
         return old(self, ...)
      end
      local freed = V._stock_release(self)
      if V._cell_active then
         _c.cell_released = _c.cell_released + 1
      else
         _c.released = _c.released + 1
         _c.freed = _c.freed + freed
         if freed > 0 and _c.delivered == 0 then
            _c.delivered = 1
            pcall(function() log:always('V1395 DELIVERED #1 a pasture that changed its animal type freed its %d old animals instead of moving them by the new type', freed) end)
         end
      end
   end
end

-- exposed for the offline test
function V._install(C)
   assert(type(C) == 'table', 'ShepherdPastureComponent missing')
   assert(rawget(C, '_aoc_v1395') == nil, 'already patched')
   local ok, why = V._pinned(C.set_pasture_type_command, V.PINS.set)
   assert(ok, 'set_pasture_type_command is not ACE 0.9.6.22\'s body: ' .. tostring(why))
   ok, why = V._pinned(C._release_existing_animals, V.PINS.release)
   assert(ok, '_release_existing_animals is not ACE 0.9.6.22\'s body: ' .. tostring(why))
   C._aoc_v1395 = true
   C.set_pasture_type_command = V._wrap_set(C.set_pasture_type_command)
   C._release_existing_animals = V._wrap_release(C._release_existing_animals)
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1395_fix', true) == false then
      log:always('PATCH v1395_fix SKIPPED (kill switch mods.aoc.v1395_fix=false)')
      return
   end
   local ok, err = pcall(function() V._install(radiant.mods.require(V.MODULE)) end)
   if ok then pcall(function() require('lib.perf_counters').register('v1395', _c) end) end
   log:always('PATCH v1395_fix %s', ok and 'INSTALLED (a pasture that changes its animal type frees its old animals; the move to another pasture stays for a removed pasture)'
      or ('SKIPPED err=' .. tostring(err)))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 44e6395e
