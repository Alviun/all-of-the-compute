--[[
   V-1005 Selling an old bed after an upgrade no longer destroys the bed that replaced it (gate v1005_fix, default on;
   kill switch mods.aoc.v1005_fix=false; ACE path; MPGate first).

   ACE's bed upgrades (mixins/beds/tier_1_bed_mixin.json, tier 2 alike: destroy_ingredient false, undeploy_entity true)
   reuse the carried replacement. transform_adjacent.lua:86-100 drops the replacement's iconic into the old bed
   (drop_carrying_into_entity_adjacent -> radiant.entities.add_child), transform_lib.lua:76-77 and :283 place the
   replacement's root where the old bed stood and :348-354 hand back the old bed's iconic; up to ACE 0.9.6.21b nothing
   took the replacement's iconic out of the old bed's root, which stays alive off-world behind its iconic. Selling the
   old bed (ace_shop.lua:332 kill_entity) destroys its iconic, its root, the root's children
   (stonehearth_common.lua:17-58) and so the replacement's iconic and the placed replacement with it: dinolover sold 18
   stone beds and lost the 18 comfy beds that replaced them, paid for the stone beds only (Codex G-1279,
   research/bed_upgrade_sale_cascade_20261107.json).

   ACE 0.9.6.22 took the transform half in: TransformComponent:transform (transform_component.lua:334-343) takes the
   ingredient's iconic out of the transformed entity when the ingredient's root stands in the world, so a new upgrade
   leaves no link and AOC's wrap of that function is gone. ACE does not touch the links earlier upgrades left in saves.

   Fix (the part that is still AOC's):
     * when a game is loaded, every placed item in every inventory whose iconic is a child of another item's root (the
       link upgrades before 0.9.6.22 left in saves) is taken out of it (radiant.entities.remove_child), the state of any
       placed item's iconic. Beds already destroyed cannot come back.
]]

local MPGate = require 'lib.mp_gate'

local V1005 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1005'))
local _installed = false
local _c = { scanned = 0, repaired = 0, loads = 0, delegated_mp = 0, faults = 0, delivered = 0 }
V1005.counters = _c
V1005._cell_active = false

local function _same(a, b)
   return a ~= nil and b ~= nil and a:get_id() == b:get_id()
end

-- The iconic of a placed root and the other item's root it sits in (the stale upgrade link), or nil.
function V1005.stale_link(root)
   if not (root and root:is_valid()) then return nil end
   local efc = root:get_component('stonehearth:entity_forms')
   local iconic = efc and efc:get_iconic_entity()
   if not (iconic and iconic:is_valid()) or not radiant.entities.exists_in_world(root) then return nil end
   local parent = radiant.entities.get_parent(iconic)
   if not (parent and parent:is_valid()) or _same(parent, root) or not parent:get_component('stonehearth:entity_forms') then
      return nil
   end
   return iconic, parent
end

local function _receipt(what)
   if V1005._cell_active or _c.delivered > 0 then return end
   _c.delivered = 1
   log:always('V1005 DELIVERED #1 %s', what)
end

-- Every inventory's placed items: a placed item whose iconic sits in another item's root is taken out of it.
function V1005.repair_all()
   local svc = stonehearth.inventory
   local invs = svc and svc._sv and svc._sv.inventories or {}
   local n = 0
   for _, inv in pairs(invs) do
      for _, item in pairs(inv:get_all_items() or {}) do
         _c.scanned = _c.scanned + 1
         local iconic, parent = V1005.stale_link(item)
         if iconic then
            radiant.entities.remove_child(parent, iconic)
            n = n + 1
         end
      end
   end
   _c.repaired = _c.repaired + n
   return n
end

function V1005._on_loaded()
   if MPGate.latched() then
      _c.delegated_mp = _c.delegated_mp + 1
      return
   end
   _c.loads = _c.loads + 1
   local ok, n = pcall(V1005.repair_all)
   if not ok then
      _c.faults = _c.faults + 1
      log:always('V1005 fault in the load repair: %s', tostring(n))
   elseif n > 0 then
      log:always('V1005 load repair: %d placed items taken out of the items they replaced', n)
      _receipt(string.format('%d placed items from earlier upgrades taken out of the items they replaced', n))
   end
end

function V1005.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1005_fix', true) == false then
      log:always('PATCH v1005_fix SKIPPED (kill switch mods.aoc.v1005_fix=false)')
      return
   end
   local ok, err = pcall(function()
      -- the install marker the cell probe reads (v1960_cell v1005_state); ACE's transform itself is left as it is
      local TC = radiant.mods.require('stonehearth_ace.components.transform.transform_component')
      assert(type(TC) == 'table' and type(TC.transform) == 'function', 'TransformComponent missing')
      TC._aoc_v1005 = true
      radiant.events.listen_once(radiant, 'radiant:game_loaded', function() V1005._on_loaded() end)
   end)
   if ok then pcall(function() require('lib.perf_counters').register('v1005', _c) end) end
   log:always('PATCH v1005_fix %s', ok and 'INSTALLED (an upgraded item no longer sits inside the item it replaced; saves repaired at load; MP runs stock)'
      or ('SKIPPED err=' .. tostring(err)))
end

return V1005
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 02711ddd
