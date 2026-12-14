--[[
   V-1585 (gate v1585_fix, default on; kill switch mods.aoc.v1585_fix=false; server, with ACE; MPGate.latched_for
   first): Frostfeast's return year ends once every recipe is known.

   A year that starts with some but not all Frostfeast recipes takes ACE's return path (crossroads_check_not_all ->
   tomtee_return, is_return=1). Its ending, return_quest/return_completion_dialogue.json, needs every recipe AND the
   campaign counter quests_completed >= 10; the counter starts at 0 in each year's new campaign and only quest_cleanup
   raises it. Tomtee's quests (quest_entry.json) are denied as soon as every recipe is known, and each reward hands out
   3-6 recipe items that unlock locked recipes, so a player missing fewer recipes than ten quests give learns them all,
   gets no more quests and never reaches ten: the quest generator ticks forever (two players, 2026-12-13).

   Fix (Alviun 2026-12-13, form A): on the live Encounter.check_requirement_met (after V-647's and V-949's wrappers),
   when ACE denies the rule quests_completed_test of the Frostfeast return_completion_dialogue node, ACE's own
   recipes_unlocked_can_start runs with that node's dialog_tree_info (type all, the Frostfeast list); when it answers
   that every recipe is known, the rule passes. Every other rule, node and answer is ACE's. The ending's other tests
   (no quest active, every recipe known, return year) stay ACE's. Installed only while ACE's data still has this
   shape: the ending's counter rule and recipe gate and quest_entry's recipe gate; any other shape SKIPPED.
]]
local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1585'))
local _installed = false
local _c = { checks = 0, admitted = 0, still_denied = 0, faults = 0, delivered = 0 }
V.counters = _c
V._cell_active = false
V.on = false

V.RULE = 'quests_completed_test'
V.IN_EDGE = 'return_completion_dialogue'
V.CAMPAIGN = '/frostfeast_ace/'
V.RECIPES = 'stonehearth_ace:game_master:script:recipes_unlocked_can_start'
V.ENDING = '/stonehearth_ace/data/gm/campaigns/frostfeast_ace/arcs/trigger/encounters/return_quest/return_completion_dialogue.json'
V.QUEST_ENTRY = '/stonehearth_ace/data/gm/campaigns/frostfeast_ace/arcs/trigger/encounters/quest_entry.json'

-- the exact rule on the exact node
function V.is_target(node, name, rule)
   if name ~= V.RULE or type(rule) ~= 'table' or rule.item ~= 'counter' or rule.key ~= 'quests_completed'
         or rule.type ~= 'deny_if_less_than' then
      return false
   end
   local sv = type(node) == 'table' and rawget(node, '_sv')
   local info = type(sv) == 'table' and sv._info
   local path = type(sv) == 'table' and sv.json_path
   return type(info) == 'table' and info.in_edge == V.IN_EDGE and info.encounter_type == 'dialog_tree'
      and type(path) == 'string' and path:find(V.CAMPAIGN, 1, true) ~= nil
end

-- ACE's data still has the shape this rests on
function V.data_guard(load)
   local ending = load(V.ENDING)
   local tests = ending and ending.can_start and ending.can_start.all_tests
   local q = tests and tests[V.RULE]
   if not (q and q.item == 'counter' and q.key == 'quests_completed' and q.type == 'deny_if_less_than' and type(q.value) == 'number') then
      return false, 'the ending has no quests_completed rule of the known shape'
   end
   local r = tests.recipe_check
   if not (r and r.item == 'script' and r.script == V.RECIPES and r.type == 'deny_if' and r.value == false) then
      return false, 'the ending has no recipe gate of the known shape'
   end
   local d = ending.dialog_tree_info
   if not (type(d) == 'table' and d.type == 'all' and type(d.recipe_list) == 'string') then
      return false, 'the ending has no all-recipes list'
   end
   local entry = load(V.QUEST_ENTRY)
   local et = entry and entry.can_start and entry.can_start.all_tests
   local er = et and et.recipe_check
   if not (er and er.item == 'script' and er.script == V.RECIPES and er.type == 'deny_if' and er.value == true) then
      return false, 'quest_entry is no longer denied once every recipe is known'
   end
   return true
end

function V.wrap(old)
   return function(self, ctx, name, rule)
      local ok = old(self, ctx, name, rule)
      if ok or not V.on or MPGate.latched_for('v1585_fix') or not V.is_target(self, name, rule) then
         return ok
      end
      _c.checks = _c.checks + 1
      local okr, all = pcall(function()
         local einfo = self._sv._info.dialog_tree_info
         if type(einfo) ~= 'table' or einfo.type ~= 'all' then return false end
         local script = radiant.mods.load_script(V.RECIPES)
         return script:start(ctx, einfo) == true
      end)
      if not okr then
         _c.faults = _c.faults + 1
         pcall(function() log:always('V1585 recipe check fault: %s', tostring(all)) end)
         return ok
      end
      if not all then
         _c.still_denied = _c.still_denied + 1
         return ok
      end
      _c.admitted = _c.admitted + 1
      if _c.delivered == 0 and not V._cell_active then
         _c.delivered = 1
         pcall(function()
            log:always('V1585 DELIVERED #1 Frostfeast\'s return ending admitted with every recipe known at %s of %s quests',
               tostring(ctx and ctx.campaign and ctx.campaign:get_counter_value('quests_completed')), tostring(rule.value))
         end)
      end
      return true
   end
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v1585_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v1585_fix', true) == false then
      log:always('PATCH v1585_fix SKIPPED (kill switch mods.aoc.v1585_fix=false)')
      return
   end
   local ok, err = pcall(function()
      local guard, why = V.data_guard(function(p) return radiant.resources.load_json(p, true, false) end)
      assert(guard, why)
      local Enc = radiant.mods.require('stonehearth.services.server.game_master.controllers.encounter')
      assert(type(Enc) == 'table' and type(Enc.check_requirement_met) == 'function', 'Encounter.check_requirement_met missing')
      assert(rawget(Enc, '_aoc_v1585') == nil, 'already patched')
      Enc._aoc_v1585 = true
      Enc.check_requirement_met = V.wrap(Enc.check_requirement_met)
      V.on = true
   end)
   if not ok then
      log:always('PATCH v1585_fix SKIPPED (%s)', tostring(err))
      return
   end
   log:always('PATCH v1585_fix INSTALLED (Frostfeast\'s return year ends once every recipe is known, also below ten quests)')
   pcall(function() require('lib.perf_counters').register('v1585', _c) end)
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 41dc4f65
