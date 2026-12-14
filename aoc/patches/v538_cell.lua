--[[
   V-538 view-leg server cell (route aoc:drive_v538 via call_handlers/cell_dispatch_handler.lua, gated by
   mods.aoc.drive_rpc; harness only). The remaining V-538 leg (G-924) is the REAL mercantile view with the guard
   installed. The view only exercises its merchant callback with an ACTIVE merchant, so this cell spawns one real
   merchant through the real ACE path -- PlayerMercantile:spawn_merchant (player_mercantile_controller.lua:286-334):
   a human_npcs citizen with the merchant component, placed near the town landing point, AI injected -- and
   removes it again through MercantileService:remove_merchant (:202-213) plus entity destruction. The page steps
   (open/read/close the view) are the driver's; nothing here touches the UI.
     spawn    ensure the player's controller, spawn 'general_goods.container_shop_1' (tier 1, not exclusive, no
              biome limit; data/mercantile/merchants/general_goods.json:3), return ids/counts
     inject   G-928 clean-fixture delivery: register a synthetic merchant definition (a copy of container_shop_1
              under the key 'general_goods.aoc_v538_unknown') in the live service's _all_merchants AFTER the page
              fetched its mercantile data, then spawn it through the same real path -- the page's cached data does
              not know the id, exactly the batch120/v106_on3 shape (archipelago merchant unknown to the client);
              explicit harness provenance
     state    the merchants still valid + active count (read between page steps)
     cleanup  remove every cell merchant from the controller and destroy them, drop the injected definition
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v538_cell'))
local KEY = 'general_goods.container_shop_1'
local UNKNOWN_KEY = 'general_goods.aoc_v538_unknown'
local PID = 'player_1'
local fx = { merchants = {} }

local function _count(t)
   local c = 0
   for _ in pairs(t or {}) do c = c + 1 end
   return c
end

local function _controller()
   return stonehearth_ace.mercantile:add_player_controller(PID)
end

local function _facts(out, prefix)
   local ok, err = pcall(function()
      local c = stonehearth_ace.mercantile:get_player_controller(PID)
      out[prefix .. '_controller_n'] = c and 1 or 0
      out[prefix .. '_active_count'] = c and _count(c._sv.active_merchants) or -1
      out[prefix .. '_enabled_n'] = (c and c._sv.enabled) and 1 or 0
      local valid = 0
      for _, m in ipairs(fx.merchants) do
         if m and m:is_valid() then valid = valid + 1 end
      end
      out[prefix .. '_cell_merchants'] = #fx.merchants
      out[prefix .. '_cell_merchants_valid'] = valid
   end)
   if not ok then out[prefix .. '_err'] = tostring(err) end
end

local function _spawn(out, key)
   -- server-side trail (batch172 v172b: the control leg's spawn RPC never answered; the rows bound where it stops)
   log:always('V538CELL spawn begin key=%s', tostring(key))
   local c = _controller()
   assert(c, 'no player controller')
   if not c._sv.enabled then
      c:set_enabled(true)
      out.enabled_by_cell_n = 1
   else
      out.enabled_by_cell_n = 0
   end
   log:always('V538CELL spawn controller ok enabled=%s', tostring(c._sv.enabled))
   local m = c:spawn_merchant(key, false)
   log:always('V538CELL spawn returned entity=%s', tostring(m and m:get_id() or 'nil'))
   assert(m and m:is_valid(), 'spawn_merchant returned no entity for ' .. tostring(key) .. ' (town missing?)')
   fx.merchants[#fx.merchants + 1] = m
   out.merchant_id = m:get_id()
   out.merchant_uri = m:get_uri()
   local mc = m:get_component('stonehearth_ace:merchant')
   out.component_n = mc and 1 or 0
   out.owner = mc and tostring(mc:get_player_id()) or ''
   out.in_active_n = (c._sv.active_merchants[m:get_id()] ~= nil) and 1 or 0
   return m
end

function CELL.spawn(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      assert(stonehearth_ace and stonehearth_ace.mercantile, 'stonehearth_ace.mercantile missing')
      local data = stonehearth_ace.mercantile:get_merchant_data(KEY)
      assert(data, 'merchant data missing for ' .. KEY)
      out.key = KEY
      out.category = tostring(data.category)
      _facts(out, 'before')
      _spawn(out, KEY)
      _facts(out, 'after')
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.inject(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      local svc = stonehearth_ace.mercantile
      assert(svc and svc._all_merchants, 'mercantile service or _all_merchants missing')
      local base = svc:get_merchant_data(KEY)
      assert(base, 'base merchant data missing for ' .. KEY)
      if svc._all_merchants[UNKNOWN_KEY] == nil then
         local def = radiant.deep_copy(base)
         def.key = UNKNOWN_KEY
         def.category = base.category
         svc._all_merchants[UNKNOWN_KEY] = def
         fx.injected = true
      end
      out.key = UNKNOWN_KEY
      out.injected_n = svc._all_merchants[UNKNOWN_KEY] ~= nil and 1 or 0
      _facts(out, 'before')
      _spawn(out, UNKNOWN_KEY)
      _facts(out, 'after')
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.state(arg)
   local out = { ok_n = 1 }
   _facts(out, 'now')
   return out
end

function CELL.cleanup(arg)
   local out = { ok_n = 0, destroyed_n = 0 }
   local ok, err = pcall(function()
      for _, m in ipairs(fx.merchants) do
         -- trail row per merchant: a merchant already invalid here was destroyed by something outside the cell
         local valid_before = (m ~= nil) and m:is_valid() or false
         if valid_before then
            stonehearth_ace.mercantile:remove_merchant(m)
            radiant.entities.destroy_entity(m)
            if not m:is_valid() then out.destroyed_n = out.destroyed_n + 1 end
         end
         log:always('V538CELL cleanup id=%s valid_before=%s valid_after=%s', tostring(m and m:get_id() or -1), tostring(valid_before), tostring((m ~= nil) and m:is_valid() or false))
      end
      fx.merchants = {}
      if fx.injected then
         stonehearth_ace.mercantile._all_merchants[UNKNOWN_KEY] = nil
         fx.injected = false
         out.injection_removed_n = 1
      else
         out.injection_removed_n = 0
      end
      _facts(out, 'end')
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v538_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 7d1c368e
