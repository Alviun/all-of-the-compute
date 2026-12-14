--[[
   V-930 census (gate v930_census, default off; harness/observation only). Does a crafter's ingredient search that is
   cancelled before it runs leave the crafter's watchdog running into the next order?
   ACE collect_ingredient.lua: start_thinking triggers 'started_looking_for_ingredients', stop_thinking only drops its
   listener, stop() triggers 'stop_missing_ingredient_timer'; crafter_component.lua:174-180 starts the 45m+5m interval
   only when none exists. Counted per crafter on the live class (pass-through, nothing changed):
     thinks, cancels (a think that stopped and never reached start, seen at the next think; the AI calls stop_thinking
     before start for every run), cancels_timer_alive = inherited (at that next think the crafter's
     _missing_ingredient_timer is still the one that ran when the cancelled think stopped), stuck_marks ('stonehearth:entity:stopped_looking_for_ingredients') and how many of them came
     within SEARCH_FOR_INGREDIENTS_TIMEOUT of an inherited think (early_stuck).
   Row every 60 s realtime: V930CENSUS SUMMARY ...
]]

local V930C = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v930c'))
local _installed = false
local _c = { thinks = 0, starts = 0, cancels = 0, cancels_timer_alive = 0, inherited = 0, stuck_marks = 0, early_stuck = 0 }
V930C.counters = _c
local _per = setmetatable({}, { __mode = 'k' })   -- crafter entity -> { started, cancelled_timer, inherited_at }
local _listening = setmetatable({}, { __mode = 'k' })

local function _now() return stonehearth.calendar:get_elapsed_time() * 1000 end
local function _timer(entity)
   local cc = entity and entity:is_valid() and entity:get_component('stonehearth:crafter')
   return cc and rawget(cc, '_missing_ingredient_timer') or nil
end
local function _p(entity)
   local p = _per[entity]
   if not p then p = {}; _per[entity] = p end
   return p
end

local TIMEOUT_MS = nil
local function _timeout_ms()
   if TIMEOUT_MS == nil then
      local ok, s = pcall(function() return stonehearth.calendar:parse_duration(stonehearth.constants.crafting.SEARCH_FOR_INGREDIENTS_TIMEOUT) end)
      TIMEOUT_MS = (ok and tonumber(s) or 3000) * 1000   -- calendar seconds -> ms (fallback 50 min)
   end
   return TIMEOUT_MS
end

local function _listen(entity)
   if _listening[entity] then return end
   _listening[entity] = radiant.events.listen(entity, 'stonehearth:entity:stopped_looking_for_ingredients', function()
      _c.stuck_marks = _c.stuck_marks + 1
      local p = _per[entity]
      if p and p.inherited_at and _now() - p.inherited_at < _timeout_ms() then _c.early_stuck = _c.early_stuck + 1 end
   end)
end

local function _install()
   local f = radiant.mods.require('stonehearth.ai.actions.collect_ingredient')
   local A = type(f) == 'table' and (f._base_action or f)
   assert(type(A) == 'table' and A.does == 'stonehearth:collect_ingredient', 'CollectIngredient missing')
   assert(rawget(A, '_aoc_v930c') == nil, 'already wrapped')
   rawset(A, '_aoc_v930c', true)
   local o_st, o_sp, o_start, o_stop = A.start_thinking, A.stop_thinking, A.start, A.stop
   -- The AI calls stop_thinking before start whenever a thought action begins to run, so a cancel is only known at the
   -- NEXT think: the previous think stopped and never reached start. Its watchdog timer is compared at that point.
   A.start_thinking = function(self, ai, entity, args, ...)
      _c.thinks = _c.thinks + 1
      local p = _p(entity)
      if p.pending then
         _c.cancels = _c.cancels + 1
         local t = _timer(entity)
         if t and p.timer_at_stop == t then
            _c.cancels_timer_alive = _c.cancels_timer_alive + 1
            _c.inherited = _c.inherited + 1
            p.inherited_at = _now()
         end
      end
      p.pending = false
      pcall(_listen, entity)
      return o_st(self, ai, entity, args, ...)
   end
   A.start = function(self, ai, entity, args, ...)
      _c.starts = _c.starts + 1
      _p(entity).pending = false
      if o_start then return o_start(self, ai, entity, args, ...) end
   end
   A.stop_thinking = function(self, ai, entity, args, ...)
      local p = _p(entity)
      p.pending = true
      p.timer_at_stop = _timer(entity)
      return o_sp(self, ai, entity, args, ...)
   end
   A.stop = function(self, ai, entity, args, ...)
      _p(entity).pending = false
      return o_stop(self, ai, entity, args, ...)
   end
end

function V930C.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v930_census', false) ~= true then return end
   local ok, err = pcall(_install)
   log:always('PATCH v930_census %s', ok and 'INSTALLED (read-only: ingredient searches cancelled before they run, the crafter watchdog after them)'
      or ('SKIPPED err=' .. tostring(err)))
   if not ok then return end
   radiant.set_realtime_interval('aoc v930 census', 60000, function()
      log:always('V930CENSUS SUMMARY thinks=%d starts=%d cancels=%d cancels_timer_alive=%d inherited=%d stuck_marks=%d early_stuck=%d',
         _c.thinks, _c.starts, _c.cancels, _c.cancels_timer_alive, _c.inherited, _c.stuck_marks, _c.early_stuck)
   end)
end

return V930C
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 49110871
