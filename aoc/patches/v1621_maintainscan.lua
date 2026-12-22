--[[
   V-1621 (CPU/AI; default on, kill switch mods.aoc.v1621_fix=false; server; ACE 0.9.6.23b only; MPGate first;
   Codex G-1533 proposal 1).

   A maintain order without a crafter asks ACE's AceCraftOrder:conditions_fulfilled (ace_craft_order.lua :550-599)
   whether it still needs crafting. V-130 memoises the answer per game time and inventory generation; on a miss the
   body walks every item of the product's type: public_container_for (inventory.lua :982-996: the item's id, the
   container map, the container's storage component and is_public), the container's consumer component and, for a
   consumer, its storage again and passes. Rhekholm's profiles name those rows in 363 of 58 093 active samples.

   This module answers the same question with fewer lookups and gives it to V-130's miss through its seam
   (V130._v1621): the item's id is the tracker's own key (basic_inventory_tracker_controller.lua :48), proven per item
   by the inventory's own entry for that key being that item (inventory.lua :1006); the container comes from the same
   map (_container_for, :999); the last container's answer (a public storage, and its storage when it is a consumer)
   is kept within one walk; passes is still asked for every item a consumer holds, in the walk's own order. It returns
   nil, and V-130 asks ACE's body, for anything it cannot prove: a key that is not the item's, a missing map, an
   unknown shape, an error or an MP latch. With the inventory logger at DETAIL (whose detail line the body writes for a
   non-public container) the module stays off. Diagnosis bit mods.aoc.v1621_verify (cells only): every answer is
   compared with ACE's body.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1621'))

local INV_FILE = 'stonehearth/services/server/inventory/inventory.lua'
V.PINS = {
   cf = { 'stonehearth_ace/monkey_patches/ace_craft_order.lua', 550, 599, '10080316:1987' },
   primary = { 'stonehearth_ace/monkey_patches/ace_craft_order.lua', 601, 609, '3589f8b1:392' },
   items_of_type = { INV_FILE, 707, 714, '33cfc5f6:396' },
   public_container_for = { INV_FILE, 982, 996, '9832d237:527' },
   container_for = { INV_FILE, 998, 1000, '0cc41a5e:166' },
}

local _installed, _on = false, false
local _c = { asked = 0, answered = 0, deferred = 0, faults = 0, mp = 0, verified = 0, mismatch = 0, delivered = 0 }
V.counters = _c
V.verify = false
V._cell_active = false

function V._matches(fn, p)
   if type(fn) ~= 'function' then return false end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source):gsub('^@', ''):gsub('\\', '/'):lower()
   local cut = #src - #p[1]
   if src:sub(-#p[1]) ~= p[1] or (cut > 0 and src:sub(cut, cut) ~= '/') then return false end
   if d.linedefined ~= p[2] or d.lastlinedefined ~= p[3] then return false end
   return require('patches.v691_qualityoptout').body_hash(fn) == p[4]
end

-- ACE's answer for a maintain order without a crafter (ace_craft_order.lua :550-599), or nil when not proven
function V.answer(order)
   local sv = order._sv
   local condition = sv and sv.condition
   if type(condition) ~= 'table' or condition.type ~= 'maintain' then return nil end
   local at_least = condition.at_least
   local per = order._num_primary_product_per_craft
   local ccc = sv.curr_crafter_count
   if type(at_least) ~= 'number' or type(per) ~= 'number' or type(ccc) ~= 'number' then return nil end
   local num_being_made = ccc * per
   if at_least <= num_being_made then return false end
   local recipe = order._recipe
   if type(recipe) ~= 'table' or type(recipe.produces) ~= 'table' then return nil end
   local uris = { order:_get_primary_product_uri(recipe.produces) }
   if recipe.ace_smart_crafter_consider_as and #recipe.ace_smart_crafter_consider_as > 0 then
      table.insert(uris, order:_get_primary_product_uri(recipe.ace_smart_crafter_consider_as))
   end
   local inv = order._inventory
   local cfor = inv and rawget(inv, '_container_for')
   local isv = inv and rawget(inv, '_sv')
   local items_sv = type(isv) == 'table' and isv._items
   if type(cfor) ~= 'table' or type(items_sv) ~= 'table' then return nil end
   local we_have = num_being_made
   for _, uri in ipairs(uris) do
      local data = inv:get_items_of_type(uri)
      if data and data.items then
         local last, last_cs = nil, false   -- the last container and its consumer storage (false: it counts)
         for id, item in pairs(data.items) do
            if type(id) ~= 'number' or items_sv[id] ~= item then return nil end
            local container = cfor[id]
            local cs = false
            if container ~= nil then
               if container == last then
                  cs = last_cs
               else
                  local sc = container:get_component('stonehearth:storage')
                  if sc and sc:is_public() and container:get_component('stonehearth_ace:consumer') then cs = sc end
                  last, last_cs = container, cs
               end
            end
            if not cs or not cs:passes(item) then
               we_have = we_have + 1
               if we_have >= at_least then return false end
            end
         end
      end
   end
   return true
end

-- the seam V-130's miss asks (crafter nil, a maintain order): an answer, or nil for ACE's body
function V.seam(order, body)
   if not _on then return nil end
   if MPGate.latched() then
      _c.mp = _c.mp + 1
      return nil
   end
   _c.asked = _c.asked + 1
   local ok, r = pcall(V.answer, order)
   if not ok then
      _c.faults = _c.faults + 1
      return nil
   end
   if r == nil then
      _c.deferred = _c.deferred + 1
      return nil
   end
   _c.answered = _c.answered + 1
   if V.verify and body then
      local okb, rb = pcall(body, order, nil)
      _c.verified = _c.verified + 1
      if not okb or rb ~= r then _c.mismatch = _c.mismatch + 1 end
   end
   if _c.delivered == 0 and not V._cell_active then
      _c.delivered = 1
      pcall(function() log:always('V1621 DELIVERED #1 a maintain order was answered without its per-item lookups') end)
   end
   return r
end

local function _install()
   local CO = radiant.mods.require('stonehearth.components.workshop.craft_order')
   local Inv = radiant.mods.require('stonehearth.services.server.inventory.inventory')
   local V130 = require('patches.v130_wins')
   assert(type(CO) == 'table' and type(Inv) == 'table' and type(V130) == 'table', 'CraftOrder, Inventory or V-130 missing')
   assert(V._matches(rawget(CO, '_sperf_old_conditions_fulfilled'), V.PINS.cf), 'ACE conditions_fulfilled drifted (or V-130 not installed)')
   assert(V._matches(CO._get_primary_product_uri, V.PINS.primary), '_get_primary_product_uri drifted')
   for k, pin in pairs({ get_items_of_type = V.PINS.items_of_type, public_container_for = V.PINS.public_container_for,
                         container_for = V.PINS.container_for }) do
      assert(V._matches(Inv[k], pin), 'Inventory.' .. k .. ' drifted')
   end
   local lg = require('lib.quiet_log').wrap(radiant.log.create_logger('inventory'))   -- only its level is read
   assert(not (lg.is_enabled and lg:is_enabled(radiant.log.DETAIL)), 'the inventory logger is at DETAIL')
   V130._v1621 = V.seam
   _on = true
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v1621_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v1621_fix', true) == false then
      log:always('PATCH v1621_fix SKIPPED (kill switch mods.aoc.v1621_fix=false)')
      return
   end
   local ok, err = pcall(_install)
   if not ok then
      _on = false
      log:always('PATCH v1621_fix SKIPPED err=%s', tostring(err))
      return
   end
   V.verify = radiant.util.get_config('v1621_verify', false) == true
   pcall(function() require('lib.perf_counters').register('v1621', _c) end)
   log:always('PATCH v1621_fix INSTALLED (a maintain order without a crafter is answered without the per-item id and component lookups; MP keeps ACE\'s body)')
end

function V.on() return _on end

function V._reset()
   _installed, _on = false, false
   for k in pairs(_c) do _c[k] = 0 end
   V.verify, V._cell_active = false, false
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file bd92110a
