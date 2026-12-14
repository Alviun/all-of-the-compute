--[[
   V-665 (gate v665_fix, default on; kill switch mods.aoc.v665_fix=false; SP only via lib.mp_gate; Alviun 2026-10-29).
   Two ACE campaign NPCs list their gear under a bare `equipment` key in their entity JSON: Thorulf (bonecarving camp,
   stonehearth_ace:weapons:na_bow) and Karuna (mountain folk, iron_axe + light_iron_shield). Nothing reads that key:
   the equipment component reads `items`, jobs never equip NPCs (ACE job_component.lua:277-280 leaves that to the game
   master) and game_master_lib gears a citizen only from its spawn info or tuning file (game_master_lib.lua:264-279),
   which their camps do not name. Both spawn without the weapons their files list.

   Fix. After game_master_lib.create_citizens (ACE's version) returns, each citizen created from the population whose
   entity JSON carries such an `equipment` table, and whose spawn info names neither `tuning` nor `equipment`, equips
   every listed piece the way the tuning path does (EquipmentComponent:equip_item). Only single-candidate entries (a
   string or a one-element list) of URIs that are equipment pieces are used, so no random draw is added, and a slot
   that is already filled is left alone. Anything else keeps stock behavior.
]]

local MPGate = require 'lib.mp_gate'

local V665 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v665'))
local _installed = false
local _c = { citizens = 0, geared = 0, pieces = 0, skipped_slot = 0, skipped_shape = 0, faults = 0, mp = 0, delivered = 0 }
V665.counters = _c
V665._cell_active = false

local GML = 'stonehearth.lib.game_master.game_master_lib'

-- the single piece URI an entry names, or nil (several candidates would need a random draw)
local function _single(entry)
   if type(entry) == 'string' then return entry end
   if type(entry) == 'table' and #entry == 1 and type(entry[1]) == 'string' then return entry[1] end
   return nil
end

local function _gear(citizen)
   local spec = radiant.entities.get_component_data(citizen, 'equipment')
   if type(spec) ~= 'table' then return end
   _c.citizens = _c.citizens + 1
   local ec = citizen:add_component('stonehearth:equipment')
   local n = 0
   for _, entry in pairs(spec) do
      local uri = _single(entry)
      -- the piece is created first: its slot comes from its own (mixed-in) equipment_piece component
      local item = uri and radiant.entities.create_entity(uri)
      local ep = item and item:get_component('stonehearth:equipment_piece')
      local slot = ep and ep:get_slot()
      if not slot then
         _c.skipped_shape = _c.skipped_shape + 1
         if item then radiant.entities.destroy_entity(item) end
      elseif ec:get_item_in_slot(slot) then
         _c.skipped_slot = _c.skipped_slot + 1
         radiant.entities.destroy_entity(item)
      else
         ec:equip_item(item)
         n = n + 1
      end
   end
   if n > 0 then
      _c.geared = _c.geared + 1
      _c.pieces = _c.pieces + n
      if _c.delivered == 0 and not V665._cell_active then
         _c.delivered = 1
         pcall(function() log:always('V665 DELIVERED #1 %s equipped %d piece(s) from its entity file', tostring(citizen:get_uri()), n) end)
      end
   end
end

function V665._wrap(orig)
   return function(population, info, origin, ctx)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return orig(population, info, origin, ctx)
      end
      local citizens = orig(population, info, origin, ctx)
      if type(info) == 'table' and info.from_population and info.tuning == nil and info.equipment == nil and type(citizens) == 'table' then
         for _, citizen in ipairs(citizens) do
            if citizen and citizen:is_valid() then
               local ok, err = pcall(_gear, citizen)
               if not ok then
                  _c.faults = _c.faults + 1
                  if _c.faults == 1 then log:always('V665 gear fault: %s', tostring(err)) end
               end
            end
         end
      end
      return citizens
   end
end

local function _install()
   local gml = radiant.mods.require(GML)
   assert(type(gml) == 'table', 'game_master_lib missing')
   assert(rawget(gml, '_aoc_v665') == nil, 'already patched')
   local orig = rawget(gml, 'create_citizens')
   assert(type(orig) == 'function', 'create_citizens missing')
   rawset(gml, '_aoc_v665', true)
   rawset(gml, 'create_citizens', V665._wrap(orig))
end

function V665.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v665_fix', true) == false then
      log:always('PATCH v665_fix SKIPPED (kill switch mods.aoc.v665_fix=false)')
      return
   end
   local ok, err = pcall(_install)
   if not ok then
      log:always('PATCH v665_fix SKIPPED (fault: %s)', tostring(err))
      return
   end
   pcall(function() require('lib.perf_counters').register('v665', _c) end)
   log:always('PATCH v665_fix INSTALLED (campaign NPCs equip the gear their entity file lists when their spawn names none; MP keeps stock)')
end

return V665
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file efa2e07e
