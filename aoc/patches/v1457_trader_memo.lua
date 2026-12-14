--[[
   V-1457 ACE's returning trader asks the inventory about each ingredient once per offer (gate v1457_fix, default on;
   kill switch mods.aoc.v1457_fix=false; server; MPGate first).

   AceReturningTrader:_get_desired_items (ACE monkey_patches/ace_returning_trader_script.lua:117-159) asks
   _is_item_craftable (:161-180) for every wanted item it does not own, and that walks every craftable recipe asking the
   inventory how much of each ingredient sits in storage; recipes of one offer share their materials, so the same
   question is asked again and again (four stone furniture recipes: 512 storage row checks instead of 128, Codex
   G-1383). get_amount_in_storage is a read and nothing in the offer changes storage, so while one _get_desired_items
   call runs, this keeps each (uri, material) answer of that inventory and _is_item_craftable reads it from there; the
   keep is dropped when the call returns or throws, never kept between offers. The items, counts, weights and every
   random draw are ACE's. Pinned to ACE's two bodies (span and body hash).
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1457'))
local _installed = false
local _c = { offers = 0, asked = 0, reused = 0, mp = 0, delivered = 0, cell_offers = 0 }
V.counters = _c
V._cell_active = false
V.PINS = {
   desired = { 'ace_returning_trader_script.lua', 117, 159, '1ec14172:2441' },   -- ACE 0.9.6.21b-0.9.6.22b
   craftable = { 'ace_returning_trader_script.lua', 161, 180, '397b7e01:884' },
}
local MEMO = '_aoc_v1457_memo'

local function _matches(fn, p)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or d.short_src or ''):gsub('\\', '/'):lower()
   local h = require('patches.thought_icon_guard').body_hash(fn)
   if src:sub(-#p[1]) == p[1] and d.linedefined == p[2] and d.lastlinedefined == p[3] and h == p[4] then return true end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(h)
end
V._matches = _matches

local NILKEY = {}
local function _k(v) if v == nil then return NILKEY end return v end

-- inventory:get_amount_in_storage(uri, material), answered once per offer for that inventory
local function amount(memo, inventory, uri, material)
   if memo.inventory ~= inventory then
      _c.asked = _c.asked + 1
      return inventory:get_amount_in_storage(uri, material)
   end
   local by_uri = memo.amounts[_k(uri)]
   if not by_uri then by_uri = {}; memo.amounts[_k(uri)] = by_uri end
   local mk = _k(material)
   local n = by_uri[mk]
   if n == nil then
      _c.asked = _c.asked + 1
      n = inventory:get_amount_in_storage(uri, material)
      by_uri[mk] = n
   else
      _c.reused = _c.reused + 1
      memo.reused = memo.reused + 1
   end
   return n
end

-- ace_returning_trader_script.lua:161-180 with the storage question through the offer's keep
local function is_item_craftable(self, inventory, jobs_controller, uri)
   local memo = rawget(self, MEMO)
   local craftable = jobs_controller:get_craftable_recipes_for_product(uri)

   -- check each ingredient to see if we have any in our inventory
   for _, recipe_info in ipairs(craftable) do
      local is_craftable = true
      for _, ingredient in ipairs(recipe_info.recipe.ingredients) do
         local n
         if memo then n = amount(memo, inventory, ingredient.uri, ingredient.material)
         else n = inventory:get_amount_in_storage(ingredient.uri, ingredient.material) end
         if n < 1 then
            is_craftable = false
            break
         end
      end

      if is_craftable then
         return true
      end
   end

   return false
end
V._replica = is_item_craftable

function V._wrap_desired(old)
   return function(self, ...)
      if MPGate.latched() or rawget(self, MEMO) then
         if MPGate.latched() then _c.mp = _c.mp + 1 end
         return old(self, ...)
      end
      if V._cell_active then _c.cell_offers = _c.cell_offers + 1 else _c.offers = _c.offers + 1 end
      local inventory = stonehearth.inventory:get_inventory(rawget(self, '_sv') and self._sv._player_id)
      local memo = { inventory = inventory, amounts = {}, reused = 0 }
      rawset(self, MEMO, memo)
      local res = { pcall(old, self, ...) }
      rawset(self, MEMO, nil)
      if not res[1] then error(res[2], 0) end
      if memo.reused > 0 and _c.delivered == 0 and not V._cell_active then
         _c.delivered = 1
         pcall(function() log:always('V1457 DELIVERED #1 a returning trader\'s offer asked about %d repeated ingredients once', memo.reused) end)
      end
      return unpack(res, 2, table.maxn(res))
   end
end

function V._wrap_craftable(old)
   return function(self, inventory, jobs_controller, uri)
      if MPGate.latched() or not rawget(self, MEMO) then
         return old(self, inventory, jobs_controller, uri)
      end
      return is_item_craftable(self, inventory, jobs_controller, uri)
   end
end

-- exposed for the offline test
function V._install(C)
   assert(type(C) == 'table', 'ReturningTrader missing')
   assert(rawget(C, '_aoc_v1457_installed') == nil, 'already patched')
   local ok1, why1 = _matches(C._get_desired_items, V.PINS.desired)
   assert(ok1, '_get_desired_items is not ACE\'s pinned body: ' .. tostring(why1))
   local ok2, why2 = _matches(C._is_item_craftable, V.PINS.craftable)
   assert(ok2, '_is_item_craftable is not ACE\'s pinned body: ' .. tostring(why2))
   rawset(C, '_aoc_v1457_installed', true)
   V._original = { desired = C._get_desired_items, craftable = C._is_item_craftable }
   C._is_item_craftable = V._wrap_craftable(C._is_item_craftable)
   C._get_desired_items = V._wrap_desired(C._get_desired_items)
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1457_fix', true) == false then
      log:always('PATCH v1457_fix SKIPPED (kill switch mods.aoc.v1457_fix=false)')
      return
   end
   local ok, err = pcall(function()
      V._install(radiant.mods.require('stonehearth.services.server.game_master.controllers.script_encounters.returning_trader_script'))
   end)
   if ok then pcall(function() require('lib.perf_counters').register('v1457', _c) end) end
   log:always('PATCH v1457_fix %s', ok and 'INSTALLED (a returning trader\'s offer asks about each ingredient once)'
      or ('SKIPPED err=' .. tostring(err)))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 90f16a6c
