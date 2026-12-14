--[[
   V-894 (gate v894_fix, default on; kill switch mods.aoc.v894_fix=false; on in multiplayer too (Alviun G-1256; v894_mp=false -> stock in MP); Codex G-1232 SP11-H1,
   Alviun 2026-10-30 "yes gör alla 10 plus dem från codex"). ACE's CraftOrder:_has_multiple_qualities_material_ingredient
   (stonehearth_ace/monkey_patches/ace_craft_order.lua:366-388) answers whether the tracked items of a material ingredient
   come in more than one quality: it builds a set of every quality key seen and calls radiant.size on it after each
   tracked URI. The orchestrator asks before each ingredient task (:110-145) to pick its rating filter.

   Fix: the same method with the set replaced by the first key seen and a rawequal test against it (table keys are equal
   exactly when raw-equal, so the set has more than one member exactly when a key differs from the first). The catalog,
   contains and get calls, their order, the whole per-URI quality loop and the point where the answer is returned are
   unchanged; no cache. Multiplayer: the same replica unless mp_safe_fixes/v894_mp is false. V-098 certifies this method as a reviewed reader of the materials map;
   the original behind this replica is registered on the class (__v894) so V-098 checks the body it replaced.

   V-1017 (inside v894_fix, no switch of its own). The sibling for a uri ingredient,
   CraftOrder:_has_multiple_qualities_uri_ingredient (:341-364), counts every quality key of the tracked entry and
   answers count > 1 after the loop. The replica is the same method answering true at the second key. It goes in only
   over ACE's pinned body; a different body keeps ACE's method and the install row says so. It does not read the
   materials map, so V-098 has nothing to certify for it.
]]

local MPGate = require 'lib.mp_gate'

local V894 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v894'))
local _installed = false
local _c = { calls = 0, multiple = 0, single = 0, sets_avoided = 0, cell_calls = 0, delivered = 0 }
V894.counters = _c
V894._cell_active = false

local NAME = '_has_multiple_qualities_material_ingredient'
-- the V-098 consumer pin of this method (same span and body hash)
local PIN = { 'CO', NAME, { 'stonehearth_ace/monkey_patches/ace_craft_order.lua' }, 366, 388, 'b71520b2:1197' }
V894.PIN = PIN
local _original = nil

local function _replica(self, ingredient, tracking_data)
   if MPGate.latched_for('v894_fix') then return _original(self, ingredient, tracking_data) end
   local material_id = stonehearth.catalog:get_material_object(ingredient.material):get_id()
   -- Get cached uris that match the material. Speeds up material checking tremendously.
   local uris_matching_material = stonehearth.catalog:get_materials_to_matching_uris()[material_id]

   local ingredient_count = 0
   -- no tracking data (an orchestrator before its tracker is ready; diagnostics 2026-11-28): nothing is tracked, the
   -- answer ACE's body gives for an empty tracker, where it threw
   if tracking_data == nil then
      _c.no_tracking = (_c.no_tracking or 0) + 1
      return false
   end
   if uris_matching_material then
      if V894._cell_active then _c.cell_calls = _c.cell_calls + 1 else _c.calls = _c.calls + 1 end
      local seen, first = false, nil
      local tracked = 0
      for uri, _ in pairs(uris_matching_material) do
         if tracking_data:contains(uri) then
            local tracking_data_for_key = tracking_data:get(uri)
            local multiple = false
            for item_quality_key, entry in pairs(tracking_data_for_key.item_qualities) do
               if not seen then
                  seen, first = true, item_quality_key
               elseif not rawequal(item_quality_key, first) then
                  multiple = true
               end
            end
            tracked = tracked + 1
            if multiple then
               _c.multiple = _c.multiple + 1
               return true
            end
         end
      end
      _c.single = _c.single + 1
      if tracked >= 2 and not V894._cell_active then
         _c.sets_avoided = _c.sets_avoided + 1
         if _c.delivered == 0 then
            _c.delivered = 1
            log:always('V894 DELIVERED #1 a material ingredient quality check over %d tracked items answered without building a quality set', tracked)
         end
      end
   end

   return false
end
V894._replica = _replica

-- V-1017: ACE ace_craft_order.lua:341-364 with the count ending at the second quality key
local NAME_URI = '_has_multiple_qualities_uri_ingredient'
local PIN_URI = { 'CO', NAME_URI, { 'stonehearth_ace/monkey_patches/ace_craft_order.lua' }, 341, 364, '5602327a:930' }
V894.PIN_URI = PIN_URI
local _original_uri = nil

local function _replica_uri(self, ingredient, tracking_data)
   if MPGate.latched_for('v894_fix') then return _original_uri(self, ingredient, tracking_data) end
   local data = radiant.entities.get_component_data(ingredient.uri , 'stonehearth:entity_forms')
   local lookup_key
   if data and data.iconic_form then
      lookup_key = data.iconic_form
   else
      lookup_key = ingredient.uri
   end

   if not tracking_data:contains(lookup_key) then
      return false
   end

   local tracking_data_for_key = tracking_data:get(lookup_key)
   if tracking_data_for_key then
      local count = 0
      for item_quality_key, entry in pairs(tracking_data_for_key.item_qualities) do
         count = count + 1
         if count > 1 then
            return true
         end
      end
      return false
   end

   return false
end
V894._replica_uri = _replica_uri

function V894.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v894_fix', true) == false then
      log:always('PATCH v894_fix SKIPPED (kill switch mods.aoc.v894_fix=false)')
      return
   end
   local okR, CO = pcall(function() return radiant.mods.require('stonehearth.components.workshop.craft_order') end)
   if not okR or type(CO) ~= 'table' then
      log:always('PATCH v894_fix SKIPPED (CraftOrder class missing)')
      return
   end
   if rawget(CO, '__v894') ~= nil then
      log:always('PATCH v894_fix SKIPPED (already applied)')
      return
   end
   local live = rawget(CO, NAME)
   local V098
   pcall(function() V098 = require 'patches.v098_lazy_matmap' end)
   if type(V098) ~= 'table' or type(V098.matches) ~= 'function' then
      log:always('PATCH v894_fix SKIPPED (V-098 matcher unavailable)')
      return
   end
   local ok, why = V098.matches(live, PIN)
   if not ok then
      log:always('PATCH v894_fix SKIPPED (%s differs: %s)', NAME, tostring(why))
      return
   end
   _original = live
   rawset(CO, '__v894', { replica = _replica, original = live })
   rawset(CO, NAME, _replica)
   -- V-1017: the uri sibling, only over ACE's pinned body
   local live_uri = rawget(CO, NAME_URI)
   local uri_note = 'the uri check is not ACE\'s body and stays as it is'
   if V098.matches(live_uri, PIN_URI) then
      _original_uri = live_uri
      rawset(CO, NAME_URI, _replica_uri)
      uri_note = 'the uri check stops at the second quality'
   end
   pcall(function() require('lib.perf_counters').register('v894', _c) end)
   log:always('PATCH v894_fix INSTALLED (material ingredient quality check without a quality set; %s %d-%d %s; MP original; %s)',
      NAME, PIN[4], PIN[5], PIN[6], uri_note)
end

return V894
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file cc406467
