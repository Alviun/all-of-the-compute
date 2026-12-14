--[[
   V-532 (gate v532_fix, default on; kill switch mods.aoc.v532_fix=false; server, with ACE; MPGate.latched_for first):
   a piece of equipment that is still worn gets its buff back when the stronger piece that blocked it comes off.

   The game's EquipmentPieceComponent:_inject_buffs (equipment_piece_component.lua:272-280) ignores that ACE's add_buff
   declines a lower or equal rank in the same unique category (ace_buffs_component.lua:295-312, before the reference
   count at :333-336), and nothing offers the buff again when the stronger donor leaves; ACE's _remove_buffs
   (ace_equipment_piece_component.lua:150-163) removes every listed buff whether or not the piece got it. prefprobe
   (cells_fix_20261204_084153): frosty outfit (freezing_resist rank 3) -> holiday hat (chilly_resist rank 1 declined)
   -> plain outfit: the hat is on and chilly_resist is missing until the hat is taken off and put on again.

   Fix: each piece keeps the injected buffs ACE admitted for it (its reference count rose during the game's
   _inject_buffs; _sv._aoc_v532 on the piece, saved with it). Its _remove_buffs (ACE's body with that one condition)
   removes only those; a piece without the list (equipped before the fix) removes every listed buff as ACE. After a
   piece comes off, every piece its owner still wears offers its listed buffs that are not active again through
   radiant.entities.add_buff (ACE's rank rule still decides; an active buff is never added twice) and notes what is
   admitted. A buff ACE evicted for a higher rank (all stacks) comes back the same way when that rank leaves.
]]
local MPGate = require 'lib.mp_gate'
local TIG = require 'patches.thought_icon_guard'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v532'))
local _installed = false
local _c = { injects = 0, declined = 0, removes = 0, kept = 0, offers = 0, readmitted = 0, faults = 0, delivered = 0 }
V.counters = _c
V._cell_active = false
V.on = false
V.PIN_INJECT = { 'components/equipment_piece/equipment_piece_component.lua', 272, 280, '62f1a3bf:522' }
V.PIN_REMOVE = { 'monkey_patches/ace_equipment_piece_component.lua', 150, 163, 'ebd3f136:790' }

local function _refs(owner, uri)
   local b = owner and owner:get_component('stonehearth:buffs')
   local rc = b and b._sv and b._sv.ref_counts
   return (rc and rc[uri]) or 0
end
V._refs = _refs

local function _ledger(piece)
   local l = piece._sv._aoc_v532
   return type(l) == 'table' and l or nil
end

-- offer the not active listed buffs of every piece the owner still wears (`gone`: the piece coming off)
function V._reoffer(owner, gone)
   local eq = owner and owner:is_valid() and owner:get_component('stonehearth:equipment')
   local items = eq and eq._sv and eq._sv.equipped_items
   if type(items) ~= 'table' then return end
   for _, item in pairs(items) do
      if item and item:is_valid() and item:get_id() ~= gone then
         local ep = item:get_component('stonehearth:equipment_piece')
         local list = ep and ep._json and ep._json.injected_buffs
         if list and ep._sv.owner and ep._sv.owner:is_valid() and ep._sv.owner:get_id() == owner:get_id() then
            local l = _ledger(ep)
            if not l then
               -- equipped before the fix: what is active counts as its own, as ACE assumes
               l = {}
               for _, uri in ipairs(list) do if _refs(owner, uri) > 0 then l[uri] = true end end
               ep._sv._aoc_v532 = l
            end
            local changed = false
            for _, uri in ipairs(list) do
               if _refs(owner, uri) == 0 then
                  _c.offers = _c.offers + 1
                  radiant.entities.add_buff(owner, uri)
                  if _refs(owner, uri) > 0 then
                     l[uri] = true
                     changed = true
                     _c.readmitted = _c.readmitted + 1
                     if _c.delivered == 0 and not V._cell_active then
                        _c.delivered = 1
                        pcall(function() log:always('V532 DELIVERED #1 a worn piece got its buff back when the stronger piece came off') end)
                     end
                  end
               end
            end
            if changed then ep.__saved_variables:mark_changed() end
         end
      end
   end
end

function V._wrap_inject(orig)
   return function(self, ...)
      local list = self._json and self._json.injected_buffs
      local owner = self._sv.owner
      if not list or MPGate.latched_for('v532_fix') then return orig(self, ...) end
      local before = {}
      for _, uri in ipairs(list) do before[uri] = _refs(owner, uri) end
      local a, b = orig(self, ...)
      local l = {}
      for _, uri in ipairs(list) do
         if _refs(owner, uri) > before[uri] then l[uri] = true else _c.declined = _c.declined + 1 end
      end
      self._sv._aoc_v532 = l
      self.__saved_variables:mark_changed()
      _c.injects = _c.injects + 1
      return a, b
   end
end

-- ACE's _remove_buffs (ace_equipment_piece_component.lua:150-163); only the marked test differs, then the offer
function V._wrap_remove(orig)
   return function(self, ...)
      if MPGate.latched_for('v532_fix') then return orig(self, ...) end
      local l = _ledger(self)
      local owner = self._sv.owner
      if self._json.injected_buffs then
         for _, buff in ipairs(self._json.injected_buffs) do
            -- V-532: a piece removes only the buffs ACE admitted for it (no list: every one, as ACE)
            if not l or l[buff] then
               radiant.entities.remove_buff(self._sv.owner, buff, false);
            else
               _c.kept = _c.kept + 1
            end
         end
      end

      -- Remove buffs that are not directly added by this item (injected) but have the item as a requirement for their persistence.
      if self._json.indirect_buffs then
         for _, buff in ipairs(self._json.indirect_buffs) do
            radiant.entities.remove_buff(self._sv.owner, buff, false);
         end
      end
      _c.removes = _c.removes + 1
      self._sv._aoc_v532 = nil
      local ok, err = pcall(V._reoffer, owner, self._entity and self._entity:get_id())
      if not ok then
         _c.faults = _c.faults + 1
         pcall(function() log:always('V532 reoffer fault: %s', tostring(err)) end)
      end
   end
end

function V.state()
   local out = { on = V.on and 1 or 0 }
   for k, v in pairs(_c) do out[k] = v end
   return out
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v532_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v532_fix', true) == false then
      log:always('PATCH v532_fix SKIPPED (kill switch mods.aoc.v532_fix=false)')
      return
   end
   local ok, err = pcall(function()
      local EP = radiant.mods.require('stonehearth.components.equipment_piece.equipment_piece_component')
      assert(type(EP) == 'table', 'EquipmentPieceComponent missing')
      local inject, remove = EP._inject_buffs, EP._remove_buffs
      local okI, whyI = TIG._matches(inject, V.PIN_INJECT)
      assert(okI, '_inject_buffs is not the pinned body: ' .. tostring(whyI))
      local okR, whyR = TIG._matches(remove, V.PIN_REMOVE)
      assert(okR, "ACE's _remove_buffs is not the pinned body: " .. tostring(whyR))
      EP._inject_buffs = V._wrap_inject(inject)
      EP._remove_buffs = V._wrap_remove(remove)
      V.on = true
   end)
   if not ok then
      log:always('PATCH v532_fix SKIPPED (%s)', tostring(err))
      return
   end
   log:always('PATCH v532_fix INSTALLED (a piece removes only the buffs it got; worn pieces get a blocked buff back when the stronger piece comes off)')
   pcall(function() require('lib.perf_counters').register('v532', _c) end)
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file b081b93b
