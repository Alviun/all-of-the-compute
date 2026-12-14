-- Optional counters for custom ActionIndex keys and logger allocation.

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v575census'))

local V575Census = {}

local _installed = false
local _c = {
   v128_custom_total = 0,
   v128_distinct = 0,
   v128_overflow = 0,
   v128_queue_records = 0,   -- Record tables entering the next-game-loop queue (:428-434).
   v128_queue_flushes = 0,   -- Scheduled flushes (:436-447).
   v127_creates = 0,
   v127_categories = 0,
   v127_returns = 0,
}
local _keys = {}
local _keys_n = 0
local KEYS_CAP = 50000
local _cats = {}

local function _v128()
   local AIC = require 'stonehearth.components.ai.ai_component'
   assert(type(AIC) == 'table', 'AIComponent is missing')
   assert(type(AIC._get_key_and_constructor_for_action) == 'function',
      '_get_key_and_constructor_for_action is missing')
   assert(rawget(AIC, '_sperf_v128') == nil, 'already probed')
   AIC._sperf_v128 = true

   local old = AIC._get_key_and_constructor_for_action
   AIC._get_key_and_constructor_for_action = function(self, action)
      local key, ctor = old(self, action)
      -- Table actions create the custom keys tracked here.
      if type(action) == 'table' and type(key) == 'string' then
         _c.v128_custom_total = _c.v128_custom_total + 1
         if _keys_n >= KEYS_CAP then
            _c.v128_overflow = _c.v128_overflow + 1
         elseif not _keys[key] then
            _keys[key] = true
            _keys_n = _keys_n + 1
            _c.v128_distinct = _keys_n
         end
      end
      return key, ctor
   end
end

local function _v128_queue()
   local AIC = require 'stonehearth.components.ai.ai_component'
   assert(type(AIC._queue_action_index_changed_notification) == 'function',
      '_queue_action_index_changed_notification is missing')
   assert(rawget(AIC, '_sperf_v128q') == nil, 'already probed')
   AIC._sperf_v128q = true

   local old_q = AIC._queue_action_index_changed_notification
   AIC._queue_action_index_changed_notification = function(self, ...)
      _c.v128_queue_records = _c.v128_queue_records + 1
      if self._changed_actions and #self._changed_actions == 0 then
         _c.v128_queue_flushes = _c.v128_queue_flushes + 1
      end
      local ret = old_q(self, ...)
      return ret
   end
end

local function _v127()
   assert(type(radiant.log.create_logger) == 'function', 'create_logger is missing')
   assert(rawget(radiant.log, '_sperf_v127') == nil, 'already probed')
   radiant.log._sperf_v127 = true

   local old_create = radiant.log.create_logger
   radiant.log.create_logger = function(category, ...)
      _c.v127_creates = _c.v127_creates + 1
      local cat = tostring(category)
      if not _cats[cat] then
         _cats[cat] = 0
         _c.v127_categories = _c.v127_categories + 1
      end
      _cats[cat] = _cats[cat] + 1
      -- Preserve the logger returned by the wrapped factory.
      local logger = old_create(category, ...)
      return logger
   end

   if type(radiant.log.return_logger) == 'function' then
      local old_return = radiant.log.return_logger
      radiant.log.return_logger = function(...)
         _c.v127_returns = _c.v127_returns + 1
         return old_return(...)
      end
   end
end

local function _top_categories(n)
   local arr = {}
   for cat, count in pairs(_cats) do
      arr[#arr + 1] = { cat = cat, count = count }
   end
   table.sort(arr, function(a, b) return a.count > b.count end)
   local parts = {}
   for i = 1, math.min(n, #arr) do
      parts[#parts + 1] = arr[i].cat .. '=' .. arr[i].count
   end
   return table.concat(parts, ' ')
end

function V575Census.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   -- Keep a stack frame around get_config; the API inspects its caller.
   local enabled = radiant.util.get_config('v575_census', false)
   if enabled ~= true then
      return
   end

   local any = false
   for name, fn in pairs({ v128_actionindex_census = _v128, v128_queue_census = _v128_queue, v127_logger_census = _v127 }) do
      local ok, err = pcall(fn)
      log:always('PATCH %s %s%s', name, ok and 'INSTALLED' or 'SKIPPED',
         ok and '' or (' err=' .. tostring(err)))
      any = any or ok
   end
   if not any then
      return
   end

   local ticks = 0
   local done = false
   local interval = nil
   interval = radiant.set_realtime_interval('sperf v575census summary', 5000, function()
      if done then
         return
      end
      ticks = ticks + 1
      local sp = rawget(_G, 'aoc')
      local finished = sp and sp.benchmark_done == true
      if finished or ticks % 12 == 0 then
         log:always('V575CENSUS %s v128_total=%d v128_distinct=%d v128_overflow=%d v128_queue_records=%d v128_queue_flushes=%d v127_creates=%d v127_categories=%d v127_returns=%d top=[%s]',
            finished and 'FINAL' or 'SUMMARY',
            _c.v128_custom_total, _c.v128_distinct, _c.v128_overflow,
            _c.v128_queue_records, _c.v128_queue_flushes,
            _c.v127_creates, _c.v127_categories, _c.v127_returns,
            _top_categories(5))
      end
      if finished then
         done = true
         if interval then
            interval:destroy()
            interval = nil
         end
      end
   end)
end

return V575Census
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 62c84699
