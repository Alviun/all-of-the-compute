--[[
   V-1350 (kill switch mods.aoc.v1350_fix, default on; server; with and without ACE).

   A rescue request has two owners: the patient's task tracker (the request flag and its effect) and the
   incapacitation component's one-shot town task (incapacitation_component.lua:139-152). The component's own cleanup
   drops both (clear_rescue_task, :101-111), but the town's cancel (town.lua:706-711, reached by the box Cancel through
   remove_previous_task_on_item; ACE's resource call handler :53-74 also sends a bed's occupant) cancels only the
   tracker. The task lives on, so a worker can still carry the patient off after the player cancelled it, and the next
   Rescue sets the flag again and stops on _start_rescue_task's assert (:140; field signature 574b16be).

   The wrapper lets the task follow its flag on that one path: when the town's cancel removed a rescue request from an
   entity with an incapacitation component, the component's own cleanup (_destroy_rescue_task) drops the task. A
   second cancel finds no request and does nothing; a cancel the town refuses (another player's request) leaves both.
   The assert stays. Nothing is saved: the task handle is rebuilt from the flag at load (:393-407). MP: the stock body.
]]

local MPGate = require 'lib.mp_gate'
local TIG = require 'patches.thought_icon_guard'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1350'))
local CLASS = 'stonehearth.services.server.town.town'
V.PIN = { 'stonehearth/services/server/town/town.lua', 706, 711, '7e85d8c4:275' }
V.RESCUE = 'stonehearth:action:rescue_member'
local _c = { rescue_cancels = 0, dropped = 0, no_task = 0, kept = 0, mp = 0, delivered = 0 }
V.counters = _c
V._cell_active = false
local _installed, _wrapped = false, false

local function _receipt()
   if V._cell_active or _c.delivered ~= 0 then return end
   _c.delivered = 1
   pcall(function() log:always('V1350 DELIVERED #1 a cancelled rescue request took its town task with it') end)
end

-- the rescue request on an entity that can be rescued: its incapacitation and task tracker components, or nil
local function _rescue_request(item)
   if type(item) ~= 'userdata' or not item:is_valid() then return nil end
   local ic = item:get_component('stonehearth:incapacitation')
   if not ic then return nil end
   local tt = item:get_component('stonehearth:task_tracker')
   if not tt or not tt:is_activity_requested(V.RESCUE) then return nil end
   return ic, tt
end

function V._wrap(orig)
   return function(self, item, ...)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return orig(self, item, ...)
      end
      local ic, tt = _rescue_request(item)
      if not ic then
         return orig(self, item, ...)
      end
      _c.rescue_cancels = _c.rescue_cancels + 1
      orig(self, item, ...)
      if tt:is_activity_requested(V.RESCUE) then
         _c.kept = _c.kept + 1          -- the stock body left the request (it never does today)
      elseif ic._rescue_task == nil then
         _c.no_task = _c.no_task + 1    -- a flag without a task: nothing to follow
      else
         ic:_destroy_rescue_task()
         _c.dropped = _c.dropped + 1
         _receipt()
      end
   end
end

function V._install(Town)
   assert(type(Town) == 'table', 'Town class missing')
   assert(rawget(Town, '_aoc_v1350') == nil, 'already patched')
   local fn = Town.remove_town_tasks_on_item
   local ok, why = TIG._matches(fn, V.PIN)
   assert(ok, 'remove_town_tasks_on_item is not the pinned stock body: ' .. tostring(why))
   Town._aoc_v1350 = true
   Town.remove_town_tasks_on_item = V._wrap(fn)
end

function V.state()
   local out = { installed = _wrapped and 1 or 0 }
   for k, v in pairs(_c) do out[k] = v end
   return out
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v1350_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v1350_fix', true) == false then
      log:always('PATCH v1350_fix SKIPPED (kill switch mods.aoc.v1350_fix=false)')
      return
   end
   local ok, err = pcall(function() V._install(radiant.mods.require(CLASS)) end)
   _wrapped = ok
   if not ok then
      log:always('PATCH v1350_fix SKIPPED err=%s', tostring(err))
      return
   end
   pcall(function() require('lib.perf_counters').register('v1350', _c) end)
   log:always('PATCH v1350_fix INSTALLED (the town\'s cancel of a rescue request also drops its rescue task; MP runs the stock body)')
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 48ad8f4e
