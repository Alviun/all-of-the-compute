--[[
   V-1486 An automatic combat potion is used only while it is the one that became usable and is still needed (gate
   v1486_fix, default on; kill switch mods.aoc.v1486_fix=false; server, with ACE, MPGate first).

   ACE's UseEquippedConsumable readies itself when the equipped consumable reports it is usable
   (use_equipped_consumable_action.lua:22-39: the item it read and the condition check, _recheck_fn) and later runs
   (:124-136, V-608's replica in AOC) with whatever item sits in the slot at that moment, without the condition again:
   a hearthling healed in between still drinks its healing potion, and an antidote swapped in for a healing potion is
   drunk with no poison (Codex G-1394, research/ace_bugpass_20261130/jobs_gameplay.lua).

   Fix: outermost on the live run (over V-608's), before the use: the slot item must be the one the action readied with
   (_equipped_consumable, by id) and the condition the usable event handed over (_recheck_fn) must still hold. Either
   failing, nothing is used and the run returns, as ACE's run does after a use; the action's next start_thinking resets
   its ready flag (:16) and the next usable event readies it again. A run without a readied item or a check keeps ACE's
   path. MP runs ACE's.

   Addendum 2026-12-11 (rule 9, under v1486_fix): the first form also called ACE's _unready_up from inside the run. The
   engine ignores clear_think_output from a running unit and logs it ("ignoring bad unit transition", seen on the real AI
   path in cell potionrun, cells_fix_20261211_141110, once per refusal). The call is gone; the refusal itself is unchanged.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1486'))
local _installed = false
local _c = { runs = 0, used = 0, swapped = 0, not_needed = 0, faults = 0, delegated_mp = 0, delivered = 0 }
V.counters = _c
V._cell_active = false
V.ALIAS = 'stonehearth_ace:actions:use_equipped_consumable'

local function _refuse(self, why, item)
   _c[why] = _c[why] + 1
   if not V._cell_active and _c.delivered == 0 then
      _c.delivered = 1
      log:always('V1486 DELIVERED #1 an automatic %s was not used (%s)', tostring(item and item:get_uri()),
         why == 'swapped' and 'another item was in the slot' or 'no longer needed')
   end
end

-- true when the run may use what sits in the slot now
function V.check(self, entity)
   local eq = entity and entity:get_component('stonehearth:equipment')
   local item = eq and eq:get_item_in_slot('consumable')
   if not item then   -- ACE 0.9.6.23b's run uses the readied item itself: an empty slot must not let it through
      local readied = rawget(self, '_equipped_consumable')
      if readied then _refuse(self, 'swapped', readied); return false end
      return true
   end
   local ready = rawget(self, '_equipped_consumable')
   if ready and ready:is_valid() and ready:get_id() ~= item:get_id() then
      _refuse(self, 'swapped', item)
      return false
   end
   local recheck = rawget(self, '_recheck_fn')
   if type(recheck) == 'function' and not recheck() then
      _refuse(self, 'not_needed', item)
      return false
   end
   return true
end

function V._wrap(C)
   if type(C) ~= 'table' or type(C.run) ~= 'function' then error(V.ALIAS .. ' missing', 0) end
   if rawget(C, '_aoc_v1486') ~= nil then error('already patched', 0) end
   if type(C._unready_up) ~= 'function' or type(C._on_equipped_consumable_usable) ~= 'function' then
      error('the action has no ready/unready pair', 0)
   end
   local old = C.run
   C._aoc_v1486 = true
   V._old = old
   C.run = function(self, ai, entity, args, ...)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return old(self, ai, entity, args, ...)
      end
      _c.runs = _c.runs + 1
      local ok, go = pcall(V.check, self, entity)
      if not ok then
         _c.faults = _c.faults + 1
         log:always('V1486 fault in the potion check (ACE\'s run used): %s', tostring(go))
         go = true
      end
      if not go then return end
      _c.used = _c.used + 1
      return old(self, ai, entity, args, ...)
   end
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1486_fix', true) == false then
      log:always('PATCH v1486_fix SKIPPED (kill switch mods.aoc.v1486_fix=false)')
      return
   end
   local ok, err = pcall(function() V._wrap(radiant.mods.load_script(V.ALIAS)) end)
   if ok then pcall(function() require('lib.perf_counters').register('v1486', _c) end) end
   log:always('PATCH v1486_fix %s', ok and 'INSTALLED (an automatic potion is used only while it is the one readied and still needed; outermost on run; MP runs ACE\'s)'
      or ('SKIPPED (' .. tostring(err) .. ')'))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file a9c852da
