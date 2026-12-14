--[[
   V-983 A pet moved near the town on load is the pet itself, not its item form (gate v983_fix, default on since its
   save/load fix/control cells c135; kill switch mods.aoc.v983_fix=false; server, MPGate first; ACE only).

   On every load ACE's PetComponent:activate (ace_pet_component.lua:18-52) moves each owned, unmounted pet that is in the
   world to a point near the town's landing location (the banner). Up to ACE 0.9.6.21b it called
   radiant.terrain.place_entity(self._entity, location) without options, which places the entity's iconic form instead
   of the entity (terrain.lua:104-117, force_iconic defaults to true). A pet with an item form -- ACE's cabbageling
   ("Place it on the ground and... See what happens?!") -- therefore got its iconic form put next to the banner while
   the pet stayed where it was: a second, selectable "item" of the same pet. Placing it moves the real pet, destroying it
   kills the pet. Pets without an item form (dogs, cats) are moved as ACE intends.

   ACE 0.9.6.22 passes { force_iconic = false } itself (:29), so the pet is moved and no new item form is put down. The
   item forms earlier loads left on the ground are still in players' saves and ACE does not touch them.

   Fix (the part that is still AOC's): the same body (pinned) and, in the branch that moves the pet, an iconic form that
   lies on the terrain while its pet stands in the world is taken off the terrain (stock never has both forms in the
   world). Everything else -- the condition, the place near the landing location, the self-tame wait -- is ACE's.
]]

local MPGate = require 'lib.mp_gate'

local V983 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v983'))
local _installed = false
local _c = { restores = 0, moved = 0, moved_with_form = 0, stray_removed = 0, mp = 0, faults = 0, delivered = 0 }
V983.counters = _c
V983._cell_active = false

local CLASS = 'stonehearth.components.pet.pet_component'
local PIN = { 'stonehearth_ace/monkey_patches/ace_pet_component.lua', 18, 52, '71e590f0:1997' }

local function _matches(fn, pin)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or d.short_src or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   local h = require('patches.thought_icon_guard').body_hash(fn)
   if src:sub(-#pin[1]) == pin[1] and d.linedefined == pin[2] and d.lastlinedefined == pin[3] and h == pin[4] then return true end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(h)
end

local function _receipt(what)
   if not V983._cell_active and _c.delivered == 0 then
      _c.delivered = 1
      pcall(function() log:always('V983 DELIVERED #1 %s', what) end)
   end
end

-- the pet's iconic form when it lies on the terrain (parented to the root entity) while the pet is in the world
function V983._stray_iconic(entity)
   local ef = entity:get_component('stonehearth:entity_forms')
   local iconic = ef and ef:get_iconic_entity()
   if not (iconic and iconic:is_valid()) then return nil, ef ~= nil end
   local parent = radiant.entities.get_parent(iconic)
   if parent and parent:get_id() == radiant._root_entity_id then return iconic, true end
   return nil, true
end

-- ace_pet_component.lua:18-52; the only addition takes a stray iconic off the terrain in the branch that moves the pet
function V983._activate(self)
   self._json = radiant.entities.get_json(self) or {}

   if self._is_restore then
      _c.restores = _c.restores + 1
      if radiant.entities.exists(self._sv.owner) and radiant.entities.get_world_location(self._entity) then
         local parent = radiant.entities.get_parent(self._entity)
         if not parent or not parent:get_component('stonehearth:mount') then
            local town = stonehearth.town:get_town(self._sv.owner)
            local location = town and radiant.terrain.find_placement_point(town:get_landing_location(), 0, 10)
            local ok, err = pcall(function()
               local stray, has_forms = V983._stray_iconic(self._entity)
               if location then
                  radiant.terrain.place_entity(self._entity, location, { force_iconic = false })
                  _c.moved = _c.moved + 1
                  if has_forms then
                     _c.moved_with_form = _c.moved_with_form + 1   -- ACE's own move from 0.9.6.22: counted, no receipt
                  end
               end
               if stray then
                  radiant.terrain.remove_entity(stray)
                  _c.stray_removed = _c.stray_removed + 1
                  _receipt('an item form left on the ground by an earlier load was taken off while its pet stands in the world')
               end
            end)
            if not ok then
               _c.faults = _c.faults + 1
               pcall(function() log:always('V983 fault in the load move: %s', tostring(err)) end)
            end
         end
      end
   end

   self:_ace_old_activate()

   if self._json.self_tame and not self._sv.owner then
      self._self_tame_game_loop_listener = radiant.on_game_loop_once('pet self tame', function()
            self._self_tame_game_loop_listener = nil
            if not self._sv.owner and not self:self_tame() then
               self._player_id_trace = self._entity:trace_player_id('owner observer')
                  :on_changed(function()
                        if self:self_tame() then
                           self:_destroy_player_id_trace()
                        end
                     end)
            end
         end)
   end
end

function V983._install(P)
   assert(type(P) == 'table', 'PetComponent missing')
   assert(rawget(P, '_aoc_v983') == nil, 'already patched')
   local orig = rawget(P, 'activate')
   local ok, why = _matches(orig, PIN)
   assert(ok, 'activate is not the pinned ACE body: ' .. tostring(why))
   for _, name in ipairs({ '_ace_old_activate', 'self_tame', '_destroy_player_id_trace' }) do
      assert(type(P[name]) == 'function', name .. ' missing')
   end
   P._aoc_v983 = true
   P.activate = function(self, ...)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return orig(self, ...)
      end
      return V983._activate(self, ...)
   end
end

function V983.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v983_fix', true) == false then
      log:always('PATCH v983_fix SKIPPED (kill switch mods.aoc.v983_fix=false)')
      return
   end
   -- the save/load cell's boots: the load-time moves go to the cell's counters, never the receipt
   if radiant.util.get_config('v983_cell_book', false) == true then V983._cell_active = true end
   local ok, err = pcall(function()
      assert(rawget(_G, 'stonehearth_ace'), 'ACE not present')
      V983._install(radiant.mods.require(CLASS))
   end)
   if ok then pcall(function() require('lib.perf_counters').register('v983', _c) end) end
   log:always('PATCH v983_fix %s', ok and 'INSTALLED (a pet moved near the town on load is the pet, not its item form)'
      or ('SKIPPED err=' .. tostring(err)))
end

return V983
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 5e347ffb
