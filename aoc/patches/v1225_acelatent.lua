--[[
   V-1225 Lua errors on rarely reached ACE and stock paths, found by tools/code_audit.py (gate v1225_fix, default on;
   one switch per part, v1225_<part>=false; server; MP runs stock via lib.mp_gate in every replaced body).

   Parts:
     globals      ACE component_to_filter_fn_action.lua:40 and stock uri_to_filter_fn_action.lua:40 read the global
                  entity_forms_lib; no file assigns it (each file's own `local x = require` is missing). The library
                  is published under that name when the global is still nil. (ACE 0.9.6.22 gave
                  ace_eat_feed_adjacent_action.lua its own `local item_quality_lib`; that global is no longer read.)
     storage      ACE UniversalStorage:_transfer_all_queued_items (universal_storage.lua:432-445) resets the filter
                  caches through the misspelled global `desination`; the replica uses the loop variable.
     (not autocraft: ACE's _try_crafting also reads the never-assigned self._enabled_orders one line earlier and no
                  ACE entity uses the auto-crafter mixin; reviving it is a gameplay choice, churn_fixes' opt-in.)
     connection   ACE ConnectionComponent:set_connected_stats indexes a previous status that does not exist
                  (patches/v1225_b.lua).
     donation     ACE's and stock's DonationDialogEncounter:start index the global `portraits` for
                  info.choose_ctx_portrait (patches/v1225_c.lua).
   Every replaced body is pinned (source, lines, body hash); another shape stays as it is.
]]

local MPGate = require 'lib.mp_gate'
local TIG = require 'patches.thought_icon_guard'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1225'))

V.PIN_STORAGE = { 'stonehearth_ace/services/server/universal_storage/universal_storage.lua', 432, 445, 'fb14151f:894' }
V.GLOBALS = {
   entity_forms_lib = 'stonehearth.lib.entity_forms.entity_forms_lib',
}

local _installed = false
local _c = { storage_resets = 0, delivered = 0 }
V.counters = _c
V.parts = {}
V._cell_active = false

function V.receipt(part)
   if _c.delivered == 0 and not V._cell_active then
      _c.delivered = 1
      log:always('V1225 DELIVERED #1 a rarely reached ACE/stock path ran without its Lua error (%s)', tostring(part))
   end
end

-- universal_storage.lua:432-445 with `destination` for the misspelled `desination`
function V._wrap_storage(orig)
   return function(self)
      if MPGate.latched() then
         return orig(self)
      end
      local destinations = {}
      for id, items in pairs(self._queued_items) do
         local destination = self:_transfer_queued_items(items, self._queued_destination_storage[id], true)
         if destination then
            destinations[destination:get_id()] = destination
         end
      end
      for id, destination in pairs(destinations) do
         destination:get_component('stonehearth:storage'):reset_storage_filter_caches()
         _c.storage_resets = _c.storage_resets + 1
         V.receipt('storage')
      end
      self._queued_destination_storage = {}
      self._queued_items = {}
   end
end

local PARTS = {}

function PARTS.globals()
   local set = {}
   for name, path in pairs(V.GLOBALS) do
      if rawget(_G, name) == nil then
         local lib = radiant.mods.require(path)
         -- without ACE its library is absent, and so is its reader
         if type(lib) == 'table' then
            rawset(_G, name, lib)
            set[#set + 1] = name
         end
      end
   end
   table.sort(set)
   return #set > 0 and table.concat(set, ',') or 'already present'
end

function PARTS.storage()
   local C = radiant.mods.require('stonehearth_ace.services.server.universal_storage.universal_storage')
   if C == nil then return 'absent' end
   assert(rawget(C, '_aoc_v1225') == nil, 'already patched')
   local ok, why = TIG._matches(rawget(C, '_transfer_all_queued_items'), V.PIN_STORAGE)
   assert(ok, '_transfer_all_queued_items is not the pinned ACE body: ' .. tostring(why))
   C._aoc_v1225 = true
   C._transfer_all_queued_items = V._wrap_storage(rawget(C, '_transfer_all_queued_items'))
   return 'ok'
end

function PARTS.autocraft()
   local C = radiant.mods.require('stonehearth_ace.components.auto_craft.auto_craft_component')
   if C == nil then return 'absent' end
   local B = require 'patches.v1225_b'
   return B.install_autocraft(C) or 'ok'
end

function PARTS.connection()
   local C = radiant.mods.require('stonehearth_ace.components.connection.connection_component')
   if C == nil then return 'absent' end
   local B = require 'patches.v1225_b'
   return B.install_connection(C) or 'ok'
end

function PARTS.donation()
   local Cm = require 'patches.v1225_c'
   return Cm.install(radiant.mods.require('stonehearth.services.server.game_master.controllers.encounters.donation_dialog_encounter'),
      function(msg) log:always('%s', msg) end) or 'ok'
end

V.PART_ORDER = { 'globals', 'storage', 'connection', 'donation' }

function V.state()
   local out = { delivered = _c.delivered, storage_resets = _c.storage_resets }
   for _, name in ipairs(V.PART_ORDER) do out['part_' .. name] = V.parts[name] or 'none' end
   return out
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v1225_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v1225_fix', true) == false then
      log:always('PATCH v1225_fix SKIPPED (kill switch mods.aoc.v1225_fix=false)')
      return
   end
   local done, skipped = {}, {}
   for _, name in ipairs(V.PART_ORDER) do
      if radiant.util.get_config('v1225_' .. name, true) == false then
         V.parts[name] = 'off'
         skipped[#skipped + 1] = name .. '=off'
      else
         local ok, res = pcall(PARTS[name])
         if ok and res == 'absent' then
            V.parts[name] = 'absent'
         elseif ok then
            V.parts[name] = 'installed'
            done[#done + 1] = name .. '(' .. tostring(res) .. ')'
         else
            V.parts[name] = 'skipped'
            skipped[#skipped + 1] = name .. ': ' .. tostring(res)
         end
      end
   end
   pcall(function() require('lib.perf_counters').register('v1225', _c) end)
   log:always('PATCH v1225_fix INSTALLED (rarely reached ACE/stock Lua errors: %s%s)', table.concat(done, ' '),
      #skipped > 0 and ('; not installed: ' .. table.concat(skipped, '; ')) or '')
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file df344f02
