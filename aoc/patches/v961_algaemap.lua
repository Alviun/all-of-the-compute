--[[
   V-961 (gate v961_fix, default on; kill switch mods.aoc.v961_fix=false; server, ACE-bound).
   ACE's CrafterInfoController:_format_recipe (stonehearth_ace/services/server/crafter_info/crafter_info_controller.lua
   :115-243) leaves a recipe out of the smart crafter's map when every product's catalog category is resources or
   wealth and the recipe sets neither ace_smart_crafter_skip_category_filter nor ace_smart_crafter_ignore; _create_maps
   (:92-93) then logs 'no produced item exists as an alias in its manifest'. Of 1 925 recipes only the herbalist's
   algae_drying_recipe.json (dried algae, category resources) has neither flag, so an order for sushi (2 dried algae)
   never queues the drying on its own.
   Fix (Alviun 2026-11-03 left the choice to Claude, CR-260): for exactly that recipe the formatted products become
   { dried algae = 1 }, so get_possible_recipes finds it for the dried algae item (the uri lookup of ACE's
   _get_recipe_info_from_products) but never for a material such as "herb resource": skip_category_filter would add
   every material tag and let bandages, salves and tonics queue algae drying too. The recipe, its ingredients, cost and
   unlocks are unchanged. Any other recipe, a later ACE shape (a flag set, products not empty) or MP goes stock.
   Must install after V-789, which pins _format_recipe's body at its own install (INSTALL_ACE order).
]]

local MPGate = require 'lib.mp_gate'

local V961 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v961'))
local _installed = false
local _c = { formats = 0, mapped = 0, mp = 0, delivered = 0 }
V961.counters = _c
V961.URI = 'stonehearth_ace:resources:herb:dried_algae'
V961.NAME = 'i18n(stonehearth_ace:jobs.herbalist.recipes.algae_drying_recipe.recipe_name)'
V961.PIN = { 'stonehearth_ace/services/server/crafter_info/crafter_info_controller.lua', 115, 243 }
V961._cell_active = false

-- the shipped recipe: one product, the dried algae, and neither smart crafter flag
function V961.is_target(recipe)
   if type(recipe) ~= 'table' or recipe.recipe_name ~= V961.NAME then return false end
   if recipe.ace_smart_crafter_ignore or recipe.ace_smart_crafter_skip_category_filter or recipe.ace_smart_crafter_consider_as then
      return false
   end
   local p = recipe.produces
   return type(p) == 'table' and #p == 1 and type(p[1]) == 'table' and p[1].item == V961.URI
end

-- formatted: _format_recipe's result for `recipe`; returns true when the uri key was added
function V961.map(formatted, recipe)
   if type(formatted) ~= 'table' or type(formatted.products) ~= 'table' or next(formatted.products) ~= nil then return false end
   if not V961.is_target(recipe) then return false end
   formatted.products = { [V961.URI] = 1 }
   _c.mapped = _c.mapped + 1
   if not V961._cell_active and _c.delivered == 0 then
      _c.delivered = 1
      log:always('V961 DELIVERED #1 the smart crafter can queue algae drying for dried algae (sushi) without mapping it to herb materials')
   end
   return true
end

local function _install()
   assert(rawget(_G, 'stonehearth_ace'), 'ACE not present')
   local CIC = radiant.mods.require('stonehearth_ace.services.server.crafter_info.crafter_info_controller')
   assert(type(CIC) == 'table', 'CrafterInfoController missing')
   local orig = rawget(CIC, '_format_recipe')
   assert(type(orig) == 'function', '_format_recipe missing')
   assert(rawget(CIC, '_aoc_v961') == nil, 'already patched')
   local d = debug.getinfo(orig, 'S')
   local src = tostring(d.source or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   assert(src:sub(-#V961.PIN[1]) == V961.PIN[1] and d.linedefined == V961.PIN[2] and d.lastlinedefined == V961.PIN[3],
      '_format_recipe is not ACE\'s body: ' .. src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   CIC._aoc_v961 = true
   V961._orig = orig
   CIC._format_recipe = function(self, name, recipe, ...)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return orig(self, name, recipe, ...)
      end
      _c.formats = _c.formats + 1
      local formatted = orig(self, name, recipe, ...)
      local ok, err = pcall(V961.map, formatted, recipe)
      if not ok then log:error('V961 map fault: %s', tostring(err)) end
      return formatted
   end
end

function V961.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v961_fix', true) == false then
      log:always('PATCH v961_fix SKIPPED (kill switch mods.aoc.v961_fix=false)')
      return
   end
   local ok, err = pcall(_install)
   if not ok then
      log:always('PATCH v961_fix SKIPPED err=%s', tostring(err))
      return
   end
   pcall(function() require('lib.perf_counters').register('v961', _c) end)
   log:always('PATCH v961_fix INSTALLED (the smart crafter maps ACE\'s algae drying for the dried algae item)')
end

return V961
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 0be0664e
