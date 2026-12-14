--[[
   V-824 restock pickup with a full backpack (gate v824_fix, kill switch false; SP only via lib.mp_gate). ACE's
   PickupItemIntoBackpack.start_thinking (pickup_item_into_backpack_action.lua:20-25) gives its think output only while
   the backpack is not full; otherwise it neither outputs, rejects nor listens. In the restock errand
   (execute_restock_errand_action.lua:193-220) that think runs before the chain's drop_backpack_contents_on_ground has
   emptied the backpack (it empties in run), so a worker with a full backpack holds the errand until the consider
   timeout, which marks the errand failed and its main item failed for every worker (restock_director.lua
   _on_errand_failed). For is_restocking calls only -- the restock chain, whose earlier step empties the backpack -- a
   full backpack gives the output too; every other call runs the ACE body.
   Receipt: one bounded `V824 DELIVERED #1` the first time a full backpack is let through.
]]
local MPGate = require 'lib.mp_gate'

local V824 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v824'))
local _installed = false
local _c = { thinks = 0, full_restock = 0, delegated_mp = 0, delivered = 0 }
V824.counters = _c

local PATH = 'stonehearth.ai.actions.pickup_item_into_backpack_action'
local FILE = 'ai/actions/pickup_item_into_backpack_action.lua'

local function _install()
   local F = radiant.mods.require(PATH)
   assert(type(F) == 'table', 'PickupItemIntoBackpack missing')
   local A = F._base_action or F
   assert(rawget(A, '_aoc_v824') == nil, 'already patched')
   assert(type(A.args) == 'table' and A.args.is_restocking ~= nil, 'not the ACE form (no is_restocking argument)')
   local old = rawget(A, 'start_thinking')
   local d = type(old) == 'function' and debug.getinfo(old, 'S')
   assert(d and tostring(d.source):gsub('\\', '/'):find(FILE, 1, true) and d.linedefined == 20 and d.lastlinedefined == 25,
      'start_thinking has an unknown owner')
   A.start_thinking = function(self, ai, entity, args)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return old(self, ai, entity, args)
      end
      _c.thinks = _c.thinks + 1
      if args and args.is_restocking then
         local sc = entity:get_component('stonehearth:storage')
         if sc and sc:is_full() then
            _c.full_restock = _c.full_restock + 1
            if _c.delivered == 0 then
               _c.delivered = 1
               pcall(function()
                  log:always('V824 DELIVERED #1 a restock pickup with a full backpack was planned (the errand empties the backpack first)')
               end)
            end
            ai:set_think_output()
            return
         end
      end
      return old(self, ai, entity, args)
   end
   rawset(A, '_aoc_v824', true)
end

function V824.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v824_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v824_fix', true) == false then
      log:always('PATCH v824_fix SKIPPED (kill switch mods.aoc.v824_fix=false)')
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v824_fix %s', ok and 'INSTALLED (a restock pickup plans with a full backpack, which the errand empties first; MP delegates to stock)'
      or ('SKIPPED err=' .. tostring(err)))
   if ok then
      pcall(function() require('lib.perf_counters').register('v824', _c) end)
   end
end

return V824
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 017c3e91
