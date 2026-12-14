--[[
   V-1484 A craft order keeps the recipe's ingredient count when the workshop UI sent it multiplied (kill switch
   v1484_fix, default on; server; MPGate first; ACE only). A player report (2026-11-30): with a Chest of Gold Coins in
   the recipe the crafter fetches the coins, stops, drops everything and starts the recipe over, again and again.

   ACE's workshop UI shows an ingredient with min_stacks (gold coins) as count * min_stacks and keeps the real count in
   original_count (ui/game/show_workshop/show_team_workshop.js:1193-1195); the order is sent with that table. ACE's
   AceCraftOrderList:add_order puts the count back (ace_craft_order_list.lua:268, ingredient.count =
   ingredient.original_count or ingredient.count), but only in the loop it reaches when the player's gameplay setting
   auto_craft_recipe_dependencies is on: with it off, :250-252 returns insert_order first. The order then lists the
   coins min_stacks times (IngredientList, ingredient_list.lua:22-28, one row per count), each row needing min_stacks
   coins: the crafter fetches pile after pile into its pack until the usable coins fall below min_stacks,
   is_missing_ingredient (ace_craft_order.lua:234-263) names gold, the collect run returns false and the order is reset.
   With every AOC fix off the same happens (cells_fix_20261130_063608; traced in cells_fix_20261130_064942: picked,
   packed, checked off, and the next gold row starts at once).

   Fix: a wrapper around the live CraftOrder.activate (ACE's, which every new and every loaded order runs) sets each
   ingredient of the order's recipe that carries original_count back to it, the same assignment ACE's loop makes, and
   marks the order changed. A new order is put right before it is used; an order saved with the multiplied count is put
   right when the save loads. An ingredient without original_count, and an order whose counts already agree, are left
   as they are. MP and the kill switch leave the recipe alone.
]]

local MPGate = require 'lib.mp_gate'
local LiveSwitch = require 'lib.live_switch'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1484'))
local _installed = false
local _c = { orders = 0, fixed_orders = 0, fixed_rows = 0, mp = 0, live_off = 0, delivered = 0 }
V.counters = _c
V._cell_active = false

-- sets every ingredient with original_count back to it; the number of ingredients changed
function V._restore(recipe)
   local ings = type(recipe) == 'table' and recipe.ingredients
   if type(ings) ~= 'table' then return 0 end
   local n = 0
   for _, ing in pairs(ings) do
      if type(ing) == 'table' then
         local oc = ing.original_count
         if type(oc) == 'number' and ing.count ~= oc then
            ing.count = oc
            n = n + 1
         end
      end
   end
   return n
end

function V._wrap(old)
   return function(self, ...)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return old(self, ...)
      end
      -- the live switch (lib/live_switch.lua): off, the order activates as ACE's
      if not LiveSwitch.on('v1484_fix') then
         _c.live_off = _c.live_off + 1
         return old(self, ...)
      end
      _c.orders = _c.orders + 1
      local sv = rawget(self, '_sv')
      local n = V._restore(type(sv) == 'table' and sv.recipe or nil)
      if n > 0 then
         _c.fixed_orders = _c.fixed_orders + 1
         _c.fixed_rows = _c.fixed_rows + n
         local svo = rawget(self, '__saved_variables')
         if svo and svo.mark_changed then svo:mark_changed() end
         if _c.delivered == 0 and not V._cell_active then
            _c.delivered = 1
            pcall(function() log:always('V1484 DELIVERED #1 a craft order had %d ingredient count(s) multiplied by the workshop UI; set back to the recipe', n) end)
         end
      end
      return old(self, ...)
   end
end

-- exposed for the offline test
function V._install(CO)
   assert(type(CO) == 'table' and type(CO.activate) == 'function', 'CraftOrder.activate missing')
   assert(rawget(CO, '_aoc_v1484_installed') == nil, 'already patched')
   rawset(CO, '_aoc_v1484_installed', true)
   CO.activate = V._wrap(CO.activate)
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1484_fix', true) == false then
      log:always('PATCH v1484_fix SKIPPED (kill switch mods.aoc.v1484_fix=false)')
      return
   end
   local ok, err = pcall(function()
      V._install(radiant.mods.require('stonehearth.components.workshop.craft_order'))
   end)
   if ok then
      pcall(function() require('lib.perf_counters').register('v1484', _c) end)
      LiveSwitch.register('v1484_fix', true)
   end
   log:always('PATCH v1484_fix %s', ok and 'INSTALLED (a craft order keeps the recipe count when the workshop UI sent count x min_stacks)'
      or ('SKIPPED err=' .. tostring(err)))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file ab331fc9
