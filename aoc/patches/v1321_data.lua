--[[
   Batch 3 data group (Alviun 2026-11-25; server, with ACE; one kill switch each, default on; MPGate.latched_for
   first). Two mistakes in ACE's data, corrected on the Lua path that reads them. No game or ACE file is replaced and no
   manifest mixinto is used, so each switch restores ACE's data exactly.

   V-1321 (v1321_fix): ACE's Rayya's Children and Northern Alliance engineer lists (rc_recipes.json, na_recipes.json)
   put the Golden Gourd Gun (gourd_shooter_recipe.json) and the Potato Pounder (potato_shooter_recipe.json) in the
   turnip_shooter slot, and both recipe files name the Turnip Thrower's three text keys (lines 5-7). Every crafter job's
   recipe list is rebuilt from the files on each load (ACE _build_craftable_recipe_list, ace_job_info_controller.lua
   273-304) and hands each recipe's own copy to ACE's _initialize_recipe_data (308-352). The wrapper there sets the three
   keys to the recipe's own (gourd_shooter_recipe / potato_shooter_recipe, present in every ACE locale that has the
   turnip text) when the first product is the gourd or potato shooter and all three keys are exactly the Turnip
   Thrower's. Anything else (the Turnip Thrower itself, a recipe ACE has fixed, another mod's text) is untouched, as are
   recipe IDs, products, unlocks, prices and ammunition. V-788's wrapper may hold the slot (it calls ACE's pinned body);
   this one goes around it, so it installs after V-788. The list is rebuilt on every load, so the switch off restores
   ACE's text at the next load; a craft order queued earlier keeps the name it was made with.

   V-1287 (v1287_fix): ACE's Candledark return dialog (elbezar_return.json 79-82): the rejection page's "We'll do it!"
   has out_edge "msg2", but msg2 is a page of the same dialog and no encounter of the arc has that in-edge, so the
   stock DialogTreeEncounter:_on_dialog_tree_choice (dialog_tree_encounter.lua 132-160) ends the encounter and the arc
   finds nothing to run. For exactly that choice key, while its bulletin choice has out_edge "msg2" and no next_node and
   the dialog's own tree has a msg2 page, the wrapper moves to msg2 the way a next_node choice does (stock :159). Every
   other choice, and the same choice once ACE's data is fixed, runs the stock body.
]]
local MPGate = require 'lib.mp_gate'
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1321'))

local V = {}
local _installed = false
local _c = { recipes = 0, recipe_texts_fixed = 0, recipe_faults = 0, dialog_choices = 0, dialog_continued = 0,
             dialog_faults = 0, delivered_v1321 = 0, delivered_v1287 = 0 }
V.counters = _c
V._cell_active = false
V.on = {}
V.orig = {}

local function _receipt(key, msg_fn)
   if V._cell_active or _c['delivered_' .. key] ~= 0 then return end
   _c['delivered_' .. key] = 1
   pcall(function() log:always('%s DELIVERED #1 %s', key:upper(), msg_fn()) end)
end
-- the defining chunk's path ends with `file` (and spans first-last when given)
local function _pin(fn, file, first, last)
   local info = type(fn) == 'function' and debug.getinfo(fn, 'S') or nil
   if not info then return false, 'not a function' end
   local src = tostring(info.source or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   if src:sub(-#file) ~= file or (first and (info.linedefined ~= first or info.lastlinedefined ~= last)) then
      return false, src .. ':' .. tostring(info.linedefined) .. '-' .. tostring(info.lastlinedefined)
   end
   return true
end

-------------------------------------------------------------------------------------------------- V-1321
V.JIC = 'stonehearth.services.server.job.job_info_controller'
V.ACE_JIC = 'stonehearth_ace/monkey_patches/ace_job_info_controller.lua'
V.V788 = 'patches/v788_recipeproduct.lua'
local TEXT = 'i18n(stonehearth_ace:jobs.engineer.recipes.'
V.TEXT_FIELDS = { 'recipe_name', 'description', 'flavor' }
-- first product -> the recipe's own text block in ACE's locales
V.RECIPE_TEXT = {
   ['stonehearth_ace:gizmos:gourd_shooter'] = 'gourd_shooter_recipe',
   ['stonehearth_ace:gizmos:potato_shooter'] = 'potato_shooter_recipe',
}
V.WRONG_TEXT = 'turnip_shooter_recipe'
function V.text_key(block, field) return TEXT .. block .. '.' .. field .. ')' end

-- Rewrites the three keys in place; returns the text block used, or nil when the recipe is not the known defect.
function V.fix_recipe(r)
   local p = r.produces
   local first = type(p) == 'table' and p[1] or nil
   local block = type(first) == 'table' and V.RECIPE_TEXT[first.item] or nil
   if not block then return nil end
   for _, f in ipairs(V.TEXT_FIELDS) do
      if r[f] ~= V.text_key(V.WRONG_TEXT, f) then return nil end
   end
   for _, f in ipairs(V.TEXT_FIELDS) do r[f] = V.text_key(block, f) end
   return block
end

local function _wrap_init(orig)
   local texts = V.RECIPE_TEXT
   return function(self, recipe_key, recipe_data, ...)
      if not MPGate.latched_for('v1321_fix') and type(recipe_data) == 'table' then
         _c.recipes = _c.recipes + 1
         -- every recipe of every crafter passes here on each load: the product test first, the rest only for the two
         local p = recipe_data.produces
         local first = type(p) == 'table' and p[1] or nil
         local ok, block = true, nil
         if type(first) == 'table' and texts[first.item] ~= nil then ok, block = pcall(V.fix_recipe, recipe_data) end
         if not ok then
            _c.recipe_faults = _c.recipe_faults + 1
         elseif block then
            _c.recipe_texts_fixed = _c.recipe_texts_fixed + 1
            _receipt('v1321', function()
               local alias = type(self) == 'table' and type(self._sv) == 'table' and self._sv.alias or '?'
               return string.format('%s\'s recipe %s shows its own name, description and flavor (%s) instead of the Turnip Thrower\'s',
                  tostring(alias), tostring(recipe_key), block)
            end)
         end
      end
      return orig(self, recipe_key, recipe_data, ...)
   end
end

-------------------------------------------------------------------------------------------------- V-1287
V.DTE = 'stonehearth.services.server.game_master.controllers.encounters.dialog_tree_encounter'
V.DTE_FILE = 'stonehearth/services/server/game_master/controllers/encounters/dialog_tree_encounter.lua'
V.CHOICE_YES = 'i18n(stonehearth_ace:data.gm.campaigns.candledark_ace.elbezar_return.dialog_tree_info.dialog_nodes.rejection.choice_000)'
V.PAGE = 'msg2'   -- named as an out edge by the choice above; a page of the same dialog

-- True when the bulletin's choice is the known dead end and the dialog has the page it names.
function V.dead_end_to_page(self, choice)
   local sv = self._sv
   local bulletin = sv and sv.bulletin
   if not bulletin then return false end
   local data = bulletin:get_data()
   local cd = type(data) == 'table' and type(data.choices) == 'table' and data.choices[choice] or nil
   if type(cd) ~= 'table' or cd.out_edge ~= V.PAGE or cd.next_node ~= nil then return false end
   local tree = sv.dialog_tree
   local page = type(tree) == 'table' and tree[V.PAGE] or nil
   return type(page) == 'table' and type(page.bulletin) == 'table'
end

local function _wrap_choice(orig)
   return function(self, session, response, choice, ...)
      if not MPGate.latched_for('v1287_fix') and choice == V.CHOICE_YES then
         _c.dialog_choices = _c.dialog_choices + 1
         local ok, take = pcall(V.dead_end_to_page, self, choice)
         if not ok then
            _c.dialog_faults = _c.dialog_faults + 1
         elseif take then
            _c.dialog_continued = _c.dialog_continued + 1
            _receipt('v1287', function()
               return 'Elbezar\'s return: "We\'ll do it!" after a first no went on to his next page instead of ending the encounter'
            end)
            -- stock :159 for a next_node choice; returns nothing like it
            self:_transition_to_node(V.PAGE)
            return
         end
      end
      return orig(self, session, response, choice, ...)
   end
end

-------------------------------------------------------------------------------------------------- install
local INSTALLED_TEXT = {
   v1321_fix = 'Rayya\'s Children\'s and the Northern Alliance\'s engineer recipes get their own name, description and flavor instead of the Turnip Thrower\'s',
   v1287_fix = 'Elbezar\'s return: "We\'ll do it!" after a no continues the conversation instead of ending it',
}

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   local keys = { 'v1321_fix', 'v1287_fix' }
   if radiant.util.get_config('patches_enabled', true) == false then
      for _, k in ipairs(keys) do log:always('PATCH %s SKIPPED (patches disabled -- baseline mode)', k) end
      return
   end
   local want, err = {}, {}
   for _, k in ipairs(keys) do want[k] = radiant.util.get_config(k, true) ~= false end
   if want.v1321_fix then
      local ok, why = pcall(function()
         local JIC = radiant.mods.require(V.JIC)
         assert(type(JIC) == 'table', 'JobInfoController class missing')
         local f = rawget(JIC, '_initialize_recipe_data')
         local okp, got = _pin(f, V.ACE_JIC, 308, 352)
         -- V-788's wrapper calls the ACE body it pinned at its own install
         if not okp and not _pin(f, V.V788) then
            error('_initialize_recipe_data is neither ACE\'s 308-352 nor V-788\'s wrapper (read ' .. tostring(got) .. ')')
         end
         V.orig.init = f
         JIC._initialize_recipe_data = _wrap_init(f)
      end)
      if not ok then err.v1321_fix = tostring(why) else V.on.v1321_fix = true end
   end
   if want.v1287_fix then
      local ok, why = pcall(function()
         local DTE = radiant.mods.require(V.DTE)
         assert(type(DTE) == 'table', 'DialogTreeEncounter class missing')
         local f = rawget(DTE, '_on_dialog_tree_choice')
         local okp, got = _pin(f, V.DTE_FILE, 132, 160)
         assert(okp, '_on_dialog_tree_choice is not the game\'s 132-160 (read ' .. tostring(got) .. ')')
         assert(type(DTE._transition_to_node) == 'function', '_transition_to_node missing')
         V.orig.choice = f
         DTE._on_dialog_tree_choice = _wrap_choice(f)
      end)
      if not ok then err.v1287_fix = tostring(why) else V.on.v1287_fix = true end
   end
   for _, k in ipairs(keys) do
      if not want[k] then
         log:always('PATCH %s SKIPPED (kill switch mods.aoc.%s=false)', k, k)
      elseif err[k] then
         log:always('PATCH %s SKIPPED err=%s', k, err[k])
      else
         log:always('PATCH %s INSTALLED (%s)', k, INSTALLED_TEXT[k])
      end
   end
   pcall(function() require('lib.perf_counters').register('v1321', _c) end)
end

function V.state()
   local o = {}
   for k, v in pairs(_c) do o[k] = v end
   for _, k in ipairs({ 'v1321_fix', 'v1287_fix' }) do o['on_' .. k] = V.on[k] and 1 or 0 end
   return o
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file d7050c10
