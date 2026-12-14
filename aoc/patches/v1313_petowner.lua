--[[
   V-1313 (Codex G-1345 #1, CR-614; server, with ACE; kill switch mods.aoc.v1313_fix; MPGate first).
   ACE's pet owner picker (ui/game/people_picker/pet_ownership_picker.js) sits on the generic people picker, which
   follows the player's selection: select a placed bed before choosing a citizen and the picker's model is the bed,
   while the pet's callback still sends 'stonehearth_ace:set_pet_owner'(<the bed>, <the citizen>). ACE's handler
   (call_handlers/pet_call_handler.lua:5-13) checks only that both belong to the caller and calls
   radiant.entities.add_pet (ace_entities.lua:374-385), which ADDS a pet component to the bed and runs convert_to_pet
   and set_owner on it: the bed becomes a pet (pet flag, the town's pet registry, a collar request, a pet description).
   Fix: the handler first requires the target to be a pet already (a 'stonehearth:pet' component whose is_pet() is
   true); anything else is refused before a component is added, with the same false the handler returns for a
   foreign entity. Pets are made by taming and ACE's own commands (convert_to_pet), never by this command, so a real
   pet's reassignment and a locked pet (add_pet leaves it as it is) are unchanged. Arguments the check cannot read go
   to ACE's handler, whose validator answers them as before. Offline: tools/tests/v1313_petowner.test.lua.
]]
local MPGate = require 'lib.mp_gate'
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1313'))

local V = {}
local _c = { calls = 0, refused = 0, passed = 0, unreadable = 0, delivered = 0 }
V.counters = _c
V._cell_active = false
V.on = false
V.orig = nil
local _installed = false

-- true: a pet; false: an entity that is not a pet; nil: the check could not read it
local function _is_pet(entity)
   local ok, res = pcall(function()
      if not entity or not entity:is_valid() then return nil end
      local pc = entity:get_component('stonehearth:pet')
      if not pc then return false end
      return pc:is_pet() == true
   end)
   if not ok then return nil end
   return res
end
V._is_pet = _is_pet

local function _set_pet_owner(self, session, response, pet, owner, ...)
   local orig = V.orig
   if not V.on or MPGate.latched_for('v1313_fix') then return orig(self, session, response, pet, owner, ...) end
   _c.calls = _c.calls + 1
   local p = _is_pet(pet)
   if p == false then
      _c.refused = _c.refused + 1
      if _c.delivered == 0 and not V._cell_active then
         _c.delivered = 1
         pcall(function() log:always('V1313 DELIVERED #1 a pet owner assignment to an entity that is not a pet was refused (no pet component added)') end)
      end
      return false
   end
   if p == nil then _c.unreadable = _c.unreadable + 1 else _c.passed = _c.passed + 1 end
   return orig(self, session, response, pet, owner, ...)
end
V._set_pet_owner = _set_pet_owner

function V.state()
   local out = { on = V.on and 1 or 0, installed = _installed and 1 or 0 }
   for k, v in pairs(_c) do out[k] = v end
   return out
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v1313_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v1313_fix', true) == false then
      log:always('PATCH v1313_fix SKIPPED (kill switch mods.aoc.v1313_fix=false)')
      return
   end
   local ok, err = pcall(function()
      local H = radiant.mods.require('stonehearth_ace.call_handlers.pet_call_handler')
      assert(type(H) == 'table', 'ACE pet call handler missing')
      local f = rawget(H, 'set_pet_owner')
      assert(type(f) == 'function', 'set_pet_owner missing')
      V.orig = f
      H.set_pet_owner = _set_pet_owner
      V.on = true
   end)
   if not ok then
      V.on = false
      log:always('PATCH v1313_fix SKIPPED err=%s', tostring(err))
      return
   end
   log:always('PATCH v1313_fix INSTALLED (a pet owner assignment needs a pet: a selected bed or other object is refused before a pet component is added)')
   pcall(function() require('lib.perf_counters').register('v1313', _c) end)
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 987949fa
