--[[
   V-1281 Removing all children of an entity skips a child that is no longer a valid entity (gate v1281_fix, default
   on; kill switch mods.aoc.v1281_fix=false; server; MP runs stock via lib.mp_gate). A player's report 2026-11-23
   (n7_vanguard_, on destroying a building):
       radiant/lib/check.lua:39: assertion failed!
       stonehearth_ace/monkey_patches/ace_entities.lua:19: in function 'remove_child'
       radiant/modules/entities.lua:220: in function 'remove_all_children'
       stonehearth/components/building2/structure.lua:86 (Structure:_pre_destroy)

   radiant.entities.remove_all_children (entities.lua:210-222) copies the container's children and then removes them
   one by one. When removing one child destroys a sibling (a component's parent trace does that synchronously), the
   sibling is still in the copy as an invalid entity, and remove_child's is_entity check (stock's and ACE's alike)
   raises. In Structure:_pre_destroy the error ends the function before the building's items are dropped as iconics
   (structure.lua:89 on).

   Fix: a replica of :210-222 that hands only children that are still valid entities to remove_child. A child that is
   gone has nothing left to remove: it is counted and left alone. Everything else is the shipped body, including the
   call through radiant.entities.remove_child, so ACE's water backfill runs as before.
   One bounded receipt the first time a child is skipped outside a cell.
]]

local MPGate = require 'lib.mp_gate'
local TIG = require 'patches.thought_icon_guard'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1281'))
local _installed = false
local _c = { calls = 0, removed = 0, skipped = 0, mp = 0, delivered = 0 }
V.counters = _c
V._cell_active = false
V.PIN = { 'radiant/modules/entities.lua', 210, 222, '6983b1c1:707' }

-- what radiant.check.is_entity asks, without raising
local function _valid(child)
   local ok, v = pcall(function()
      return child ~= nil and child.get_type_name ~= nil and child:get_type_name() == 'class radiant::om::Entity' and child:is_valid()
   end)
   return ok and v == true
end
V._valid = _valid

-- entities.lua:210-222; only the marked test differs
function V._replica(orig)
   return function(parent)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return orig(parent)
      end
      _c.calls = _c.calls + 1
      local ec = parent:get('entity_container')
      if not ec then
         return
      end
      local ec_children = {}
      for id, child in ec:each_child() do
         ec_children[id] = child
      end
      for id, child in pairs(ec_children) do
         -- V-1281: a child destroyed while its siblings were removed is not handed to remove_child
         if _valid(child) then
            radiant.entities.remove_child(parent, child)
            _c.removed = _c.removed + 1
         else
            _c.skipped = _c.skipped + 1
            if _c.delivered == 0 and not V._cell_active then
               _c.delivered = 1
               pcall(function() log:always('V1281 DELIVERED #1 a child that was destroyed while its siblings were removed was skipped instead of raising') end)
            end
         end
      end
   end
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v1281_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v1281_fix', true) == false then
      log:always('PATCH v1281_fix SKIPPED (kill switch mods.aoc.v1281_fix=false)')
      return
   end
   local E = rawget(radiant, 'entities')
   local orig = type(E) == 'table' and rawget(E, 'remove_all_children') or nil
   local ok, why = TIG._matches(orig, V.PIN)
   if not ok then
      log:always('PATCH v1281_fix SKIPPED (radiant.entities.remove_all_children is not the pinned body: %s)', tostring(why))
      return
   end
   V.orig = orig
   V.fn = V._replica(orig)
   E.remove_all_children = V.fn
   log:always('PATCH v1281_fix INSTALLED (removing all children of an entity skips a child that was destroyed meanwhile; MP runs stock)')
end

-- tests only
function V._reset()
   _installed = false
   V.orig, V.fn = nil, nil
   for k in pairs(_c) do _c[k] = 0 end
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 48cf9cf3
