--[[
   V-1565 A pasture animal's select-shepherd action is not removed while the animal lives (gate v1565_fix, default on;
   kill switch mods.aoc.v1565_fix=false; server, MPGate first).

   A pasture collar injects stonehearth:actions:pasture_animal:select_shepherd_action. Taking the collar off (an ACE
   pasture transfer frees the animal and collars it again in the same step, a pasture that goes away, a harvest)
   removes it through AIComponent:remove_action (ai_component.lua:312-350), which queues the removal on the animal's
   AI thread. When that message reaches the stonehearth:select_shepherd frame while it is in starting_thinking, the
   engine has no transition for it (execution_frame.cpp:200, FUN_1810349f0's state switch) and the animal's AI stops:
   "bad frame transition to remove_action from starting_thinking" (error groups 3a4dd404 and 346c3554, seven
   installations; some sessions crashed).

   Fix: the last removal of that one action on a living animal is parked instead of queued; the action stays in the
   index with its count at 1. The next add of it (a new collar) only clears the parking, so the count is what the game
   would have reached (0 then 1) and no message is sent either way. Without a collar the action is inert: only the
   collar's follow-shepherd compound executes stonehearth:select_shepherd, and that compound is removed as before.
   Every other action, an animal being destroyed and MP are the game's.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1565'))
local _installed = false
local _c = { parked = 0, unparked = 0, passed = 0, delegated_mp = 0, delivered = 0 }
V.counters = _c
V._cell_active = false
V.ACTION = 'stonehearth:actions:pasture_animal:select_shepherd_action'

local SRC = 'stonehearth/components/ai/ai_component.lua'
local SPANS = { add_action = { 244, 253 }, remove_action = { 312, 350 } }

local function pinned(AI, name)
   local fn = rawget(AI, name)
   if type(fn) ~= 'function' then return nil, name .. ' missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source):gsub('\\', '/')
   if not src:find(SRC, 1, true) or src:find('stonehearth_ace/', 1, true)
      or d.linedefined ~= SPANS[name][1] or d.lastlinedefined ~= SPANS[name][2] then
      return nil, name .. ' is not the expected body: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined)
   end
   return fn
end

function V._wrap(AI)
   if type(AI) ~= 'table' then error('AIComponent missing', 0) end
   if rawget(AI, '_aoc_v1565') ~= nil then error('already patched', 0) end
   local old_add, e1 = pinned(AI, 'add_action')
   if not old_add then error(e1, 0) end
   local old_remove, e2 = pinned(AI, 'remove_action')
   if not old_remove then error(e2, 0) end
   AI._aoc_v1565 = true
   V._old_add, V._old_remove = old_add, old_remove

   AI.remove_action = function(self, action, ...)
      if action ~= V.ACTION then return old_remove(self, action, ...) end
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return old_remove(self, action, ...)
      end
      local parked = rawget(self, '_aoc_v1565_parked')
      if parked and parked[action] then
         -- a second removal without an add in between: the game's own path, from its own count
         parked[action] = nil
         _c.passed = _c.passed + 1
         return old_remove(self, action, ...)
      end
      local rc, ent = self._ref_counts, self._entity
      if self._action_index and rc and rc:get_ref_count(action) == 1 and ent and ent:is_valid() then
         if not parked then parked = {}; rawset(self, '_aoc_v1565_parked', parked) end
         parked[action] = true
         _c.parked = _c.parked + 1
         if not V._cell_active and _c.delivered == 0 then
            _c.delivered = 1
            log:always('V1565 DELIVERED #1 a pasture animal kept its select-shepherd action when its collar came off')
         end
         return
      end
      _c.passed = _c.passed + 1
      return old_remove(self, action, ...)
   end

   AI.add_action = function(self, uri, ...)
      local parked = rawget(self, '_aoc_v1565_parked')
      if parked and parked[uri] then
         parked[uri] = nil
         _c.unparked = _c.unparked + 1
         return
      end
      return old_add(self, uri, ...)
   end
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1565_fix', true) == false then
      log:always('PATCH v1565_fix SKIPPED (kill switch mods.aoc.v1565_fix=false)')
      return
   end
   local ok, err = pcall(function()
      V._wrap(radiant.mods.require('stonehearth.components.ai.ai_component'))
   end)
   if ok then pcall(function() require('lib.perf_counters').register('v1565', _c) end) end
   log:always('PATCH v1565_fix %s', ok and 'INSTALLED (a pasture animal\'s select-shepherd action is parked, not removed, while it lives; MP runs the game\'s)'
      or ('SKIPPED (' .. tostring(err) .. ')'))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 3d562c6d
