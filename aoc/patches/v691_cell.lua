--[[
   V-691 real carrier (route aoc:drive_v691 via call_handlers/cell_dispatch_handler.lua, gated by mods.aoc.drive_rpc;
   harness only). The village's REAL player inventory trackers (created at world generation, after AOC installed) and a
   REAL item quality notice.
     trackers     every tracker in player_1's inventory: whether it holds the item_quality_added listener, by
                  controller name; the module's certified kind for each (fix leg) and its counters
     notice_arm   a disposable variable-quality table placed and added to the inventory (basic tracker entry under
                  quality 1), a cell listener on the event, then the real ItemQuality:initialize_quality(3) whose async
                  notice reaches the trackers that listen; the certified trackers' map membership is snapshotted
     notice_read  the notice arrived once; the basic tracker moved the item to quality 3; the certified trackers' map
                  membership is unchanged
     cleanup      the cell listener destroyed, the table destroyed
   Nothing here activates a tracker, so the module books no cell opt-out; the natural world-generation activations are
   the module's own (a natural receipt in the fix leg).
]]

local CELL = {}
local Point3 = _radiant.csg.Point3

local PLAYER = 'player_1'
local ITEM = 'stonehearth:furniture:table_for_one'
local CERT_NAMES = { ['stonehearth:resource_material_tracker'] = true, ['stonehearth:restocked_item_tracker'] = true,
                     ['stonehearth:workbench_item_tracker'] = true }
local fx = {}

local function _module()
   local V = require 'patches.v691_qualityoptout'
   return V
end

local function _inventory()
   local inv = stonehearth.inventory:get_inventory(PLAYER)
   assert(inv, 'no player inventory')
   assert(type(inv._trackers) == 'table', 'inventory without its tracker map')
   return inv
end

function CELL.trackers(arg)
   local out = { cell_ok = 0 }
   local ok, err = pcall(function()
      local V = _module()
      local inv = _inventory()
      local names = {}
      for name in pairs(inv._trackers) do names[#names + 1] = name end
      table.sort(names)
      local parts = {}
      local total, listening, cert_listening, cert_quiet, other_quiet, kinds = 0, 0, 0, 0, 0, 0
      for _, name in ipairs(names) do
         local t = inv._trackers[name]
         local has = t._item_quality_listener ~= nil
         local kind = V.kind_of(t)
         total = total + 1
         if has then listening = listening + 1 end
         if CERT_NAMES[name] then
            if has then cert_listening = cert_listening + 1 else cert_quiet = cert_quiet + 1 end
         elseif not has then
            other_quiet = other_quiet + 1
         end
         if kind then kinds = kinds + 1 end
         parts[#parts + 1] = name:gsub('^stonehearth_ace:', 'ace:'):gsub('^stonehearth:', '') .. '=' .. (has and 'L' or '-') .. (kind and ('/' .. kind) or '')
      end
      out.total = total
      out.listening = listening
      out.cert_listening = cert_listening
      out.cert_quiet = cert_quiet
      out.other_quiet = other_quiet
      out.kinds = kinds
      out.map = table.concat(parts, ',')
      for k, v in pairs(V.counters) do out['c_' .. k] = v end
      out.fix_live_n = rawget(radiant.mods.require('stonehearth.services.server.inventory.inventory_tracker'), '_aoc_v691') == 'fix' and 1 or 0
      out.cell_ok = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

local function _membership(inv, uri)
   local parts = {}
   for name in pairs(CERT_NAMES) do
      local t = inv._trackers[name]
      local td = t and t:get_tracking_data()
      parts[#parts + 1] = name .. '=' .. tostring(td and td:contains(uri) or false)
   end
   table.sort(parts)
   return table.concat(parts, ',')
end

local function _quality_slots(inv, id)
   local basic = inv:get_item_tracker('stonehearth:basic_inventory_tracker')
   local td = basic and basic:get_tracking_data()
   local data = td and td:contains(ITEM) and td:get(ITEM)
   local slots = {}
   for key, entry in pairs((data and data.item_qualities) or {}) do
      if entry.items and entry.items[id] then slots[#slots + 1] = tostring(key) end
   end
   table.sort(slots)
   return table.concat(slots, ',')
end

function CELL.notice_arm(arg)
   local out = { cell_ok = 0 }
   local ok, err = pcall(function()
      assert(fx.item == nil, 'notice fixture armed; cleanup first')
      local inv = _inventory()
      local town = stonehearth.town:get_town(PLAYER)
      local o = town and town:get_landing_location()
      assert(o, 'no landing location')
      local e = radiant.entities.create_entity(ITEM, { owner = PLAYER })
      fx.item = e
      radiant.terrain.place_entity(e, radiant.terrain.get_point_on_terrain(Point3(o.x + 9, 0, o.z + 17)), { force_iconic = false })
      if not inv:contains_item(e) then inv:add_item(e) end
      out.in_inventory_n = inv:contains_item(e) and 1 or 0
      fx.id = e:get_id()
      out.slots_before = _quality_slots(inv, fx.id)
      out.membership_before = _membership(inv, ITEM)
      fx.membership_before = out.membership_before
      fx.notices = 0
      fx.listener = radiant.events.listen(stonehearth, 'stonehearth:item_quality_added', function(args)
         if args and args.entity == fx.item then fx.notices = fx.notices + 1 end
      end)
      e:add_component('stonehearth:item_quality'):initialize_quality(3, nil, nil, { override_allow_variable_quality = true })
      out.sync_notices = fx.notices
      out.cell_ok = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.notice_read(arg)
   local out = { cell_ok = 0 }
   local ok, err = pcall(function()
      assert(fx.item, 'notice_arm first')
      local inv = _inventory()
      out.notices = fx.notices
      out.slots_after = _quality_slots(inv, fx.id)
      out.membership_after = _membership(inv, ITEM)
      out.membership_same_n = out.membership_after == fx.membership_before and 1 or 0
      out.quality = radiant.entities.get_item_quality(fx.item)
      out.cell_ok = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.cleanup()
   local out = { cell_ok = 0, destroyed = 0 }
   local errs = {}
   local function try(label, fn)
      local okd, ed = pcall(fn)
      if not okd then errs[#errs + 1] = label .. ': ' .. tostring(ed) end
   end
   try('listener', function()
      if fx.listener then fx.listener:destroy(); fx.listener = nil end
   end)
   try('item', function()
      if fx.item and fx.item:is_valid() then
         radiant.entities.destroy_entity(fx.item)
         out.destroyed = out.destroyed + 1
         out.item_gone_n = fx.item:is_valid() and 0 or 1
      end
   end)
   out.cleanup_err = table.concat(errs, ' | ')
   fx = {}
   out.cell_ok = 1
   return out
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v691_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 0708497b
