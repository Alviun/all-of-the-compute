--[[
   V-1443 ACE's recipe choice for a craft request reads the request's linked orders once, not once per candidate recipe
   (gate v1443_fix, default on; kill switch mods.aoc.v1443_fix=false; server; MPGate first).

   AcePlayerJobsController:_get_recipe_info_from_products (ACE monkey_patches/ace_player_jobs_controller.lua:143-198)
   counts, for every candidate recipe, how often that recipe already sits in the request's linked orders: it walks all
   linked orders and asks each for its recipe again per candidate (12 candidates x 25 linked orders: 300 get_recipe calls
   instead of 25, Codex G-1381). get_recipe is a plain read (craft_order.lua:126) and nothing in the loop changes the
   linked orders, so this copy reads them once, at the first candidate that needs them, into a count per job alias and
   recipe key compared the way ACE compares them (==; a nil field matches nil), and looks each candidate up there. The
   choices, their order and fields, the invalid count, the error rows and the return values are ACE's; a request with
   only auto-craft or impossible candidates reads no order at all, as ACE. Pinned to ACE's body (span and body hash).
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1443'))
local plog = require('lib.quiet_log').wrap(radiant.log.create_logger('player_jobs_controller'))   -- ACE's own category for the method's rows
local _installed = false
local _c = { calls = 0, mp = 0, order_reads = 0, reads_left_out = 0, delivered = 0, cell_calls = 0 }
V.counters = _c
V._cell_active = false
V.PIN = { 'ace_player_jobs_controller.lua', 143, 198, '6b397eca:3040' }   -- ACE 0.9.6.21b, 0.9.6.22 and 0.9.6.22b

function V._pinned(fn)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or d.short_src or ''):gsub('\\', '/'):lower()
   local h = require('patches.thought_icon_guard').body_hash(fn)
   local p = V.PIN
   if src:sub(-#p[1]) == p[1] and d.linedefined == p[2] and d.lastlinedefined == p[3] and h == p[4] then return true end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(h)
end

local NILKEY = {}
local function _k(v) if v == nil then return NILKEY end return v end

-- ACE's body with the linked orders' recipes read once
local function get_recipe_info_from_products(self, products, amount, associated_orders, current_recipe)
   -- Take the cheapest recipe on a per-product basis
   local choices = {}
   local crafter_info = stonehearth_ace.crafter_info:get_crafter_info(self._sv.player_id)
   local inventory = stonehearth.inventory:get_inventory(self._sv.player_id)
   local invalid_choices = 0
   local linked   -- job alias -> recipe key -> how many linked orders hold that recipe, read at the first need
   local looked_up = 0

   for product, consider in pairs(products) do
      if consider then
         local possible = crafter_info:get_possible_recipes(product)
         for recipe_info, count in pairs(possible) do
            -- don't consider auto-craft recipes
            local allowed = recipe_info.recipe.is_auto_craft ~= true
            -- first make sure the recipe isn't already included in our associated orders or current recipe
            if current_recipe and recipe_info.recipe.job_alias == current_recipe.job_alias and recipe_info.recipe.recipe_key == current_recipe.recipe_key then
               allowed = false
            end
            if allowed and associated_orders then
               if not linked then
                  linked = {}
                  for _, associated_order in ipairs(associated_orders) do
                     local recipe = associated_order.order:get_recipe()
                     local ja, rk = _k(recipe.job_alias), _k(recipe.recipe_key)
                     local by_key = linked[ja]
                     if not by_key then by_key = {}; linked[ja] = by_key end
                     by_key[rk] = (by_key[rk] or 0) + 1
                  end
                  _c.order_reads = _c.order_reads + #associated_orders
               else
                  _c.reads_left_out = _c.reads_left_out + #associated_orders
               end
               looked_up = looked_up + 1
               local by_key = linked[_k(recipe_info.recipe.job_alias)]
               local num_duplicates = by_key and by_key[_k(recipe_info.recipe.recipe_key)] or 0
               if num_duplicates >= stonehearth.constants.crafting.MAX_DUPLICATE_ASSOCIATED_RECIPES then
                  allowed = false
                  plog:error('cannot queue recipe %s (%s) because it has already been queued %s times in this order',
                        recipe_info.recipe.recipe_key, recipe_info.recipe.job_alias, num_duplicates)
               end
            end

            -- verify that the recipe is accessible (if it requires unlocking, it is unlocked)
            if not allowed then
               invalid_choices = invalid_choices + 1
               plog:debug('queuing %s recipe %s would create a loop!', recipe_info.recipe.job_alias, recipe_info.recipe.recipe_key)
            elseif recipe_info.job_info:is_recipe_unlocked(recipe_info.recipe.recipe_key) then
               -- if we only want to craft one, we don't want to divide the cost by the number produced
               table.insert(choices, {
                  recipe_info = recipe_info,
                  produces = count,
                  cost = recipe_info.recipe.cost / math.min(count, amount),
                  has_job = recipe_info.job_info:has_members(),
                  can_craft = self:_can_craft_recipe(inventory, recipe_info),
               })
            end
         end
      end
   end

   if #choices == 0 and invalid_choices > 0 then
      plog:error('skipped %s invalid choices and failed to queue a recipe to produce %s', invalid_choices, radiant.util.table_tostring(products))
   end

   if looked_up > 1 and _c.delivered == 0 and not V._cell_active then
      _c.delivered = 1
      pcall(function() log:always('V1443 DELIVERED #1 a craft request read its %d linked orders once for %d candidate recipes', #associated_orders, looked_up) end)
   end
   return choices, invalid_choices
end
V._replica = get_recipe_info_from_products

function V._wrap(old)
   return function(self, products, amount, associated_orders, current_recipe)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return old(self, products, amount, associated_orders, current_recipe)
      end
      if V._cell_active then _c.cell_calls = _c.cell_calls + 1 else _c.calls = _c.calls + 1 end
      return get_recipe_info_from_products(self, products, amount, associated_orders, current_recipe)
   end
end

-- exposed for the offline test
function V._install(C)
   assert(type(C) == 'table', 'PlayerJobsController missing')
   assert(rawget(C, '_aoc_v1443_installed') == nil, 'already patched')
   local ok, why = V._pinned(C._get_recipe_info_from_products)
   assert(ok, '_get_recipe_info_from_products is not ACE\'s pinned body: ' .. tostring(why))
   rawset(C, '_aoc_v1443_installed', true)
   V._original = C._get_recipe_info_from_products
   C._get_recipe_info_from_products = V._wrap(C._get_recipe_info_from_products)
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1443_fix', true) == false then
      log:always('PATCH v1443_fix SKIPPED (kill switch mods.aoc.v1443_fix=false)')
      return
   end
   local ok, err = pcall(function()
      V._install(radiant.mods.require('stonehearth.services.server.job.player_jobs_controller'))
   end)
   if ok then pcall(function() require('lib.perf_counters').register('v1443', _c) end) end
   log:always('PATCH v1443_fix %s', ok and 'INSTALLED (a craft request reads its linked orders once for all candidate recipes)'
      or ('SKIPPED err=' .. tostring(err)))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 6e6d1a85
