--[[
   Trade batch, 2026-11-25 (Codex G-1352, CR-622; Alviun approved both changes of outcome in a dialog the same day). Two
   server fixes, one kill switch each (default on), MPGate.latched_for first, one bounded receipt each (never while
   V._cell_active). Both are pinned replicas (file, lines and body hash): the reference body with the one edit named
   here (offline: tools/tests/v1348_trade.test.lua compares the replica texts with the reference lines and runs both
   against the real bodies).
   V-1348 (v1348_fix) ACE's AceBuildingDestructionJob:_create_banked_resource_entities (ace_building_destruction_job.lua
     28-49) turns the unused material bank of a demolished building into default resource items and subtracts each
     whole item from the bank, so the last item of a material is a full stack although the bank held only part of one
     (48 thatch came back as one 120 bale). The last item now holds only what the bank had left, set with set_stacks
     as the stock structure refund sets its part stacks (building_destruction_job.lua 214-223). Exact multiples, the
     resource, owner and drop place are unchanged, and so is the separate 70 % refund of material already built into
     the structure (stock _refund_resources_for_structure). V-908 (v908_bankreturn.lua) wraps the bank's
     try_bank_resource and _on_plan_complete, not this job: the two compose.
   V-1349 (v1349_fix) a traveler buying at the player's sales shelf (ShopAdjacent:run, shop_adjacent_action.lua 31,
     calls sell_next_items(1)) is charged by the quality of the stored entity. Furniture is stored in its iconic form,
     which has no quality component (radiant.entities.get_item_quality then reads 1), so every quality sold at the
     quality 1 price. The quality is now the root entity's, as ACE's player purchase (:36-37) and the inventory tracker
     read it; the stored item's uri for the price, the booster bonus and the rounding stay. An item that is not an
     iconic form keeps its own quality; a root that cannot be read, or a quality the net worth bonus table lacks, keeps
     the stored item's reading. Since ACE 0.9.6.23 ACE reads the root's quality itself
     (ace_player_market_stall_component.lua 76-111, AOC small fixes #5): with that body nothing is installed. The
     replica stands on the game's own body without ACE (player_market_stall_component.lua 93-127).
]]
local MPGate = require 'lib.mp_gate'
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1348'))

local V = {}
local _installed = false
local _c = { demolitions = 0, banked_items = 0, cut_items = 0, units_not_made = 0,
             sales = 0, root_reads = 0, quality_changed = 0, quality_kept = 0,
             delivered_v1348 = 0, delivered_v1349 = 0 }
V.counters = _c
V._cell_active = false
V.on = {}
V.orig = {}

local function _receipt(key, msg)
   if V._cell_active or _c['delivered_' .. key] ~= 0 then return end
   _c['delivered_' .. key] = 1
   pcall(function() log:always('%s DELIVERED #1 %s', key:upper(), msg) end)
end

-- a function's chunk source (the full path: short_src is cut at 60 characters) ends with the pinned path
local function _src(fn)
   local d = debug.getinfo(fn, 'S')
   local s = tostring(d and (d.source or d.short_src) or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   return d, s
end
local function _ends(src, suffix)
   if src == suffix then return true end
   local n = #suffix
   return #src > n and src:sub(-n) == suffix and src:sub(-n - 1, -n - 1) == '/'
end
local function _pin(fn, suffix, first, last)
   if type(fn) ~= 'function' then return false, 'not a function' end
   local d, src = _src(fn)
   if not _ends(src, suffix) or d.linedefined ~= first or d.lastlinedefined ~= last then
      return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined)
   end
   return true
end

-- Lua 5.1 dump minus the chunk name (V-282's body hash): code, constants, line info and nested closures
function V.body_hash(fn)
   if type(fn) ~= 'function' then return nil, 'not a function' end
   local ok, d = pcall(function()
      local BD = require('lib.body_dump')
      local s = BD.dump(fn)
      return s
   end)
   if not ok or type(d) ~= 'string' or #d < 21 then return nil, 'dump failed' end
   local sizet = d:byte(9)
   if sizet ~= 4 and sizet ~= 8 then return nil, 'unexpected size_t ' .. tostring(sizet) end
   local len = 0
   for k = sizet, 1, -1 do len = len * 256 + d:byte(12 + k) end
   local b = d:sub(12 + sizet + len + 1)
   if #b == 0 then return nil, 'empty body' end
   local h = 5381
   for k = 1, #b do h = (h * 33 + b:byte(k)) % 4294967296 end
   return string.format('%08x:%d', h, #b)
end

-- V-1348 ---------------------------------------------------------------------------------------------------------------
-- the stacks the new item counts against the bank; an item holding more than the bank has left is set to the rest
local function _take(item, num)
   local sc = item:get_component('stonehearth:stacks')
   local stacks = sc:get_stacks()
   _c.banked_items = _c.banked_items + 1
   if stacks > num then
      local rest = math.ceil(num)   -- the bank counts whole blocks; a fraction keeps its unit
      if rest < stacks then
         sc:set_stacks(rest)
         _c.cut_items = _c.cut_items + 1
         _c.units_not_made = _c.units_not_made + (stacks - rest)
         _receipt('v1348', string.format('a demolished building gave back %d units in its last item instead of a full %d stack', rest, stacks))
         return rest
      end
   end
   return stacks
end

-- ace_building_destruction_job.lua 28-49, the last item of a material holding what the bank had left
local function R1348(self, banked_resources)
   local player_id = radiant.entities.get_player_id(self._building_entity)
   local items = {}
   
   for material, resource in pairs(banked_resources) do
      local num = resource.count
      if num > 0 then
         local resource_data = stonehearth.constants.resources[material]
         local res = resource_data and resource_data.default_resource

         if res then
            while num > 0 do
               local item = radiant.entities.create_entity(res, {owner = player_id})
               num = num - _take(item, num)   -- V-1348: ACE subtracted the item's full stacks
               items[item:get_id()] = item
            end
         end
      end
   end
   
   return items
end

-- V-1349 ---------------------------------------------------------------------------------------------------------------
local _get_root = nil   -- entity_forms_lib.get_root_entity, bound at install

local function _priced(q)
   local ok, has = pcall(function() return stonehearth.constants.item_quality.bonuses.net_worth[q] ~= nil end)
   return ok and has
end

-- the quality a traveler pays for: the root's for an item stored in its iconic form, else the item's own
local function _quality(entity)
   local own = radiant.entities.get_item_quality(entity)
   _c.sales = _c.sales + 1
   local ok, q = pcall(function()
      local root = _get_root(entity)
      if root == nil or rawequal(root, entity) or root == entity or not root:is_valid() then return nil end
      return radiant.entities.get_item_quality(root)
   end)
   if not ok or q == nil then return own end
   _c.root_reads = _c.root_reads + 1
   if q == own then return own end
   if type(q) ~= 'number' or not _priced(q) then
      _c.quality_kept = _c.quality_kept + 1
      return own
   end
   _c.quality_changed = _c.quality_changed + 1
   _receipt('v1349', string.format('a traveler paid for quality %d of an item stored in its iconic form (stock read %d)', q, own))
   return q
end

-- player_market_stall_component.lua 93-127 (without ACE), the quality read through _quality
local function R1349_stock(self, max_quantity)
   local storage = self._entity:get_component('stonehearth:storage')

   local item_list = {}
   local item_count = 0
   for id, item in pairs(storage:get_items()) do
      item_count = item_count + 1
      item_list[item_count] = item

      if item_count >= max_quantity then
         break
      end
   end

   if item_count <= 0 then
      return false
   end

   local player_id = radiant.entities.get_player_id(self._entity)
   local from_inventory = stonehearth.inventory:get_inventory(player_id)

   for _, entity in ipairs(item_list) do
      local item_catalog_data = stonehearth.catalog.get_catalog_data(stonehearth.catalog, entity:get_uri())
      local quality = _quality(entity)   -- V-1349: the root's quality for an item stored in its iconic form
      local item_cost = radiant.entities.apply_item_quality_bonus('net_worth', item_catalog_data.net_worth, quality)

      from_inventory:remove_item(entity:get_id())
      from_inventory:add_gold(item_cost)
      radiant.effects.run_effect(self._entity, 'stonehearth:effects:poof_sell_effect:small')
      radiant.entities.destroy_entity(entity)
   end

   stonehearth.ai:reconsider_entity(self._entity, 'purchased item was removed from storage')
   return true
end

-- the wrappers ----------------------------------------------------------------------------------------------------------
local function _w1348(orig)
   return function(self, banked_resources, ...)
      if MPGate.latched_for('v1348_fix') then return orig(self, banked_resources, ...) end
      _c.demolitions = _c.demolitions + 1
      return R1348(self, banked_resources)
   end
end
local function _w1349(orig, replica)
   return function(self, max_quantity, ...)
      if MPGate.latched_for('v1349_fix') then return orig(self, max_quantity, ...) end
      return replica(self, max_quantity)
   end
end

V.R = { banked = R1348, take = _take, quality = _quality, sell_stock = R1349_stock }
local JOB = 'stonehearth.components.building2.building_destruction_job'
local STALL = 'stonehearth.components.player_market_stall.player_market_stall_component'
V.PINS = {
   v1348 = { JOB, '_create_banked_resource_entities', 'monkey_patches/ace_building_destruction_job.lua', 28, 49, '11ae5d33:1062' },
   -- ACE's own body since 0.9.6.23, which reads the root's quality: seen in the slot, V-1349 is not needed
   v1349_ace_own = { STALL, 'sell_next_items', 'monkey_patches/ace_player_market_stall_component.lua', 76, 111, 'dda8885d:1940' },
   v1349_stock = { STALL, 'sell_next_items', 'components/player_market_stall/player_market_stall_component.lua', 93, 127, 'f910c8ed:1898' },
}

local TEXT = {
   v1348_fix = 'a demolished building gives back only the material its bank holds; its last item is a part stack',
   v1349_fix = 'a traveler at the sales shelf pays for the quality of an item stored in its iconic form (%s body)',
}

-- the pinned body in the class slot, or nil and why
local function _slot(id)
   local P = V.PINS[id]
   local C = radiant.mods.require(P[1])
   if type(C) ~= 'table' then return nil, nil, P[1] .. ' missing' end
   local f = rawget(C, P[2])
   local ok, got = _pin(f, P[3], P[4], P[5])
   if not ok then return C, nil, P[2] .. ' is not the pinned body ' .. P[3] .. ':' .. P[4] .. '-' .. P[5] .. ' (read ' .. tostring(got) .. ')' end
   local h, e = V.body_hash(f)
   if h ~= P[6] then return C, nil, P[2] .. ' body differs: read ' .. tostring(h or e) .. ' pinned ' .. P[6] end
   return C, f
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   local keys = { 'v1348_fix', 'v1349_fix' }
   if radiant.util.get_config('patches_enabled', true) == false then
      for _, k in ipairs(keys) do log:always('PATCH %s SKIPPED (patches disabled -- baseline mode)', k) end
      return
   end
   local want, err, text = {}, {}, {}
   for _, k in ipairs(keys) do want[k] = radiant.util.get_config(k, true) ~= false end
   local p48, p49
   if want.v1348_fix then
      if rawget(_G, 'stonehearth_ace') == nil then
         err.v1348_fix = 'ACE not present'
      else
         local ok, why = pcall(function()
            local C, f, e = _slot('v1348')
            assert(f, e)
            p48 = { C = C, f = f }
         end)
         if not ok then err.v1348_fix = tostring(why) end
      end
   end
   if want.v1349_fix then
      local ok, why = pcall(function()
         local _, own = _slot('v1349_ace_own')
         if own then error('ACE has it', 0) end
         local C, f, e = _slot('v1349_stock')
         assert(f, e)
         local body, replica = 'stock', R1349_stock
         local efl = radiant.mods.require('stonehearth.lib.entity_forms.entity_forms_lib')
         assert(type(efl) == 'table' and type(efl.get_root_entity) == 'function', 'entity_forms_lib.get_root_entity missing')
         assert(type(radiant.entities.get_item_quality) == 'function', 'radiant.entities.get_item_quality missing')
         p49 = { C = C, f = f, body = body, replica = replica, root = efl.get_root_entity }
      end)
      if not ok then err.v1349_fix = tostring(why) end
   end
   if p48 then
      V.orig._create_banked_resource_entities = p48.f
      p48.C._create_banked_resource_entities = _w1348(p48.f)
      V.on.v1348_fix = true
   end
   if p49 then
      _get_root = p49.root
      V.orig.sell_next_items = p49.f
      V.body = p49.body
      p49.C.sell_next_items = _w1349(p49.f, p49.replica)
      text.v1349_fix = string.format(TEXT.v1349_fix, p49.body)
      V.on.v1349_fix = true
   end
   for _, k in ipairs(keys) do
      if not want[k] then
         log:always('PATCH %s SKIPPED (kill switch mods.aoc.%s=false)', k, k)
      elseif err[k] == 'ACE not present' then
         log:always('PATCH %s SKIPPED (ACE not present)', k)
      elseif err[k] == 'ACE has it' then
         log:always('PATCH %s SKIPPED (not needed: ACE 0.9.6.23 reads the quality of the item behind its iconic form itself)', k)
      elseif err[k] then
         log:always('PATCH %s SKIPPED err=%s', k, err[k])
      else
         log:always('PATCH %s INSTALLED (%s)', k, text[k] or TEXT[k])
      end
   end
   pcall(function() require('lib.perf_counters').register('v1348', _c) end)
end

function V.state()
   local o = {}
   for k, v in pairs(_c) do o[k] = v end
   for _, k in ipairs({ 'v1348_fix', 'v1349_fix' }) do o['on_' .. k] = V.on[k] and 1 or 0 end
   o.body = V.body or ''
   return o
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file c89378fd
