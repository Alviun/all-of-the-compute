--[[
   V-971 A citizen at zero social satisfaction keeps looking for someone to talk to (gate v971_fix, default on since its
   fix/control cells c123; kill switch mods.aoc.v971_fix=false; server, MPGate first).

   InitiateConversation (conversation_initiate_action.lua:10-80) listens only to social_satisfaction changes and creates
   its zero-satisfaction retry, MAX_LONELINESS_TALK_RETRY_INTERVAL = 15m (constants.json:246), only on the ready ->
   unready branch (:60-72). A citizen that is already at zero without a partner when thinking starts, or that reaches
   zero while not ready, never gets it; at zero the resource is clamped and sends no further change (social_component.lua
   :99-101), so nothing calls the evaluation again.

   Fix: after the stock _on_social_attr_changed, while the thinking generation is live (its listener exists), the action
   is not ready, satisfaction is zero and no retry exists, the stock retry is created in the stock field with the stock
   name, interval and callback, so stop_thinking (:22-31) tears it down as before. A retry this patch created goes once
   satisfaction is above zero again. Thresholds, target choice and conversation rules are stock.
]]

local MPGate = require 'lib.mp_gate'

local V971 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v971'))
local _installed = false
local _c = { evals = 0, armed = 0, dropped = 0, mp = 0, faults = 0, delivered = 0 }
V971.counters = _c
V971._cell_active = false

local SCRIPT = 'stonehearth:actions:conversation:initiate'
local PIN = { 'stonehearth/ai/actions/conversation/conversation_initiate_action.lua', 33, 80, '27ebd4a7:2323' }
local SATISFACTION = 'social_satisfaction'

local function _matches(fn)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or d.short_src or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   local h = require('patches.thought_icon_guard').body_hash(fn)
   if src:sub(-#PIN[1]) == PIN[1] and d.linedefined == PIN[2] and d.lastlinedefined == PIN[3] and h == PIN[4] then return true end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(h)
end

function V971._after(self, ai, entity, args)
   if not self._social_attr_listener then return end   -- not thinking: stop_thinking already ran
   local resources = entity:get_component('stonehearth:expendable_resources')
   local value = resources and resources:get_value(SATISFACTION)
   if type(value) ~= 'number' then return end
   if value == 0 and not self._ready and not self._zero_satisfaction_timer then
      local t
      t = stonehearth.calendar:set_interval('zero satisfaction timer', stonehearth.constants.conversation.MAX_LONELINESS_TALK_RETRY_INTERVAL, function()
         self:_on_social_attr_changed(ai, entity, args)
      end)
      self._zero_satisfaction_timer = t
      self._aoc_v971_timer = t
      _c.armed = _c.armed + 1
      if not V971._cell_active and _c.delivered == 0 then
         _c.delivered = 1
         pcall(function() log:always('V971 DELIVERED #1 a citizen at zero social satisfaction got the stock retry to find someone to talk to') end)
      end
   elseif value ~= 0 and self._aoc_v971_timer and rawequal(self._zero_satisfaction_timer, self._aoc_v971_timer) then
      self._zero_satisfaction_timer:destroy()
      self._zero_satisfaction_timer = nil
      self._aoc_v971_timer = nil
      _c.dropped = _c.dropped + 1
   end
end

function V971._wrap(orig)
   return function(self, ai, entity, args)
      local r = orig(self, ai, entity, args)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return r
      end
      _c.evals = _c.evals + 1
      local ok = pcall(V971._after, self, ai, entity, args)
      if not ok then _c.faults = _c.faults + 1 end
      return r
   end
end

function V971._install(C)
   assert(type(C) == 'table' and C.does == 'stonehearth:conversation:initiate', 'InitiateConversation missing')
   assert(rawget(C, '_aoc_v971') == nil, 'already patched')
   local orig = rawget(C, '_on_social_attr_changed')
   local ok, why = _matches(orig)
   assert(ok, '_on_social_attr_changed is not the pinned stock body: ' .. tostring(why))
   assert(type(rawget(C, 'stop_thinking')) == 'function', 'stop_thinking missing')
   C._aoc_v971 = true
   C._on_social_attr_changed = V971._wrap(orig)
end

function V971.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v971_fix', true) == false then
      log:always('PATCH v971_fix SKIPPED (kill switch mods.aoc.v971_fix=false)')
      return
   end
   local ok, err = pcall(function() V971._install(radiant.mods.load_script(SCRIPT)) end)
   if ok then pcall(function() require('lib.perf_counters').register('v971', _c) end) end
   log:always('PATCH v971_fix %s', ok and 'INSTALLED (a citizen at zero social satisfaction gets the stock 15m retry to find someone to talk to)'
      or ('SKIPPED err=' .. tostring(err)))
end

return V971
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 37b8d956
