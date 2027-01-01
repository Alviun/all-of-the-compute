--[[
   V-1749 A festival's recipe scroll never picks a recipe the kingdom does not have (gate v1749_fix, default on; kill
   switch mods.aoc.v1749_fix=false; server; ACE only; MPGate first).

   ACE's scroll script (entities/consumables/scripts/unlock_random_recipes.lua) picks among the recipes that are not
   marked as unlocked and never asks whether the job has them. A recipe the job lacks cannot be marked, so it is picked
   again by every later scroll, and a list's "first_unlocks" are always picked first: in a kingdom whose weaver lacks
   the holiday outfit every Frostfeast scroll is used up for nothing. ACE's own kingdoms have every recipe of every
   list; three Workshop kingdoms do not. The notice about it has no recipe in it, which the window cannot draw.

   Fix, around ACE's own code:
     - use(): while it runs, the jobs that lack a recipe of this list answer it as already unlocked. The scroll picks
       another one, and with nothing left it is kept, as ACE means it to be. A list the kingdom has in full takes ACE's
       way untouched.
     - the notice about new recipes is not put up when it has none (scrolls, town bonuses and quests).
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1749'))
local _installed = false
local _c = { calls = 0, lacking = 0, kept = 0, notices = 0, failed = 0, mp = 0, delivered = 0 }
V.counters = _c
V._cell_active = false   -- holds the receipt while a game test uses scrolls
V.SCRIPT = 'stonehearth_ace:consumables:scripts:unlock_random_recipes'
V.JOB_LIB = 'stonehearth_ace.lib.job.job_lib'

-- { [job info] = { [recipe] = true } } for the recipes of the scroll's list its job does not have; nil when none
function V._lacking(consumable_data, player_id)
   local jobs = stonehearth.job:get_player_job_controller(player_id)
   local list = jobs and radiant.resources.load_json(consumable_data.recipe_list, true, false)
   if not list then return nil end
   local out
   local function look(part)
      for job, recipes in pairs(part or {}) do
         -- first_unlocks and last_unlocks are parts of their own, keyed by job
         local info = job ~= 'first_unlocks' and job ~= 'last_unlocks' and jobs:get_job(job) or nil
         if info then
            for _, recipe in ipairs(recipes) do
               if info:get_recipe(recipe) == nil then
                  out = out or {}
                  out[info] = out[info] or {}
                  out[info][recipe] = true
                  _c.lacking = _c.lacking + 1
               end
            end
         end
      end
   end
   look(list.first_unlocks)
   look(list)
   look(list.last_unlocks)
   return out
end

local function _receipt()
   if V._cell_active or _c.delivered ~= 0 then return end
   _c.delivered = 1
   pcall(function() log:always('V1749 DELIVERED #1 a recipe scroll passed over a recipe the kingdom does not have') end)
end

function V._make_use(old)
   return function(consumable, consumable_data, player_id, ...)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return old(consumable, consumable_data, player_id, ...)
      end
      _c.calls = _c.calls + 1
      local ok, lacking = pcall(V._lacking, consumable_data, player_id)
      if not ok then
         _c.failed = _c.failed + 1
         lacking = nil
      end
      if not lacking then
         return old(consumable, consumable_data, player_id, ...)
      end
      for info, missing in pairs(lacking) do
         local unlocked = info:get_manually_unlocked()
         rawset(info, 'get_manually_unlocked', function()
            return setmetatable({}, { __index = function(_, recipe) return missing[recipe] or unlocked[recipe] end })
         end)
      end
      local res = { pcall(old, consumable, consumable_data, player_id, ...) }
      for info in pairs(lacking) do rawset(info, 'get_manually_unlocked', nil) end
      if not res[1] then error(res[2], 0) end
      if res[2] then _receipt() else _c.kept = _c.kept + 1 end
      return unpack(res, 2, table.maxn(res))
   end
end

function V._make_notice(old)
   return function(player_id, job_alias, job_name, recipe_data, ...)
      if not MPGate.latched() and type(recipe_data) == 'table' and #recipe_data == 0 then
         _c.notices = _c.notices + 1
         return nil
      end
      return old(player_id, job_alias, job_name, recipe_data, ...)
   end
end

function V._install(script, job_lib)
   assert(type(script) == 'table' and type(rawget(script, 'use')) == 'function', 'the scroll script has no use()')
   assert(type(job_lib) == 'table' and type(job_lib.show_recipe_unlock_bulletin) == 'function', 'job_lib has no notice')
   assert(rawget(script, '_aoc_v1749') == nil, 'already patched')
   rawset(script, '_aoc_v1749', true)
   rawset(script, 'use', V._make_use(rawget(script, 'use')))
   job_lib.show_recipe_unlock_bulletin = V._make_notice(job_lib.show_recipe_unlock_bulletin)
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v1749_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v1749_fix', true) == false then
      log:always('PATCH v1749_fix SKIPPED (kill switch mods.aoc.v1749_fix=false)')
      return
   end
   if rawget(_G, 'stonehearth_ace') == nil then
      log:always('PATCH v1749_fix SKIPPED (without ACE there are no recipe scrolls)')
      return
   end
   local ok, err = pcall(function() V._install(radiant.mods.load_script(V.SCRIPT), radiant.mods.require(V.JOB_LIB)) end)
   if ok then pcall(function() require('lib.perf_counters').register('v1749', _c) end) end
   log:always('PATCH v1749_fix %s', ok and 'INSTALLED (a recipe scroll picks only recipes the kingdom has; no notice without a recipe)'
      or ('SKIPPED (' .. tostring(err) .. ')'))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 9b92eccc
