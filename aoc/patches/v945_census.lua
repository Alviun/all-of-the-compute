--[[
   V-945 / V-714 read-only census (gate v945_census, default OFF; server only; no product change). Happiness is the
   largest Lua source of changed-object streaming after V-943a (169 marks/s in MP on Ottoman, CR-226). Two questions:
     V-945  how many HappinessComponent:_update calls (stock happiness_component.lua:827-873, which always ends in
            mark_changed) leave every remoted field they can write unchanged: current_happiness, target_happiness,
            current_pressure, mood, current_mood_buff and the thought summary (no entry added or removed)
     V-714  how many keys _prune_thought_summary (:953-964) looks up that are already absent from the summary; on every
            time-average compile _prune_others_from_category (:1132-1142) queues all the other threshold keys
   Seams: outermost pass-throughs on the live class's _update, _prune_thought_summary and _add_to_thought_summary, plus
   call counts on the two compile methods (each ends in mark_changed). A raise in the original passes through and loses
   only that call's bookkeeping. Every 60 real seconds one V945SUM row. MP: no wrapping.
]]

local Clock = require 'lib.host_clock'
local MPGate = require 'lib.mp_gate'

local V945 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v945'))
local _installed = false
local _c = { updates = 0, quick = 0, full = 0, same = 0, same_quick = 0, same_full = 0, mood_changes = 0,
             us_update = 0, us_same = 0, untimed = 0,
             compile_normal = 0, compile_avg = 0,
             prunes = 0, prune_keys = 0, prune_absent = 0, prune_removed = 0, prunes_noop = 0, us_prune = 0,
             adds = 0, adds_changed = 0 }
V945.counters = _c
V945.INTERVAL_MS = 60000
local _summary_changes = 0   -- entries added or removed inside the current call tree

local function _snap(sv)
   return sv.current_happiness, sv.target_happiness, sv.current_pressure, sv.mood, sv.current_mood_buff
end

function V945._wrap_update(orig)
   return function(self, quick_update, ...)
      if MPGate.latched() then return orig(self, quick_update, ...) end
      local sv = self._sv
      local h0, t0v, p0, m0, b0 = _snap(sv)
      local s0 = _summary_changes
      local t0 = Clock.now_us()
      local res = { orig(self, quick_update, ...) }
      local t1 = Clock.now_us()
      pcall(function()
         local h1, t1v, p1, m1, b1 = _snap(sv)
         local us = (t0 and t1) and (t1 - t0) or nil
         if not us then _c.untimed = _c.untimed + 1; us = 0 end
         _c.updates, _c.us_update = _c.updates + 1, _c.us_update + us
         if quick_update then _c.quick = _c.quick + 1 else _c.full = _c.full + 1 end
         if m1 ~= m0 then _c.mood_changes = _c.mood_changes + 1 end
         if h1 == h0 and t1v == t0v and p1 == p0 and m1 == m0 and b1 == b0 and _summary_changes == s0 then
            _c.same, _c.us_same = _c.same + 1, _c.us_same + us
            if quick_update then _c.same_quick = _c.same_quick + 1 else _c.same_full = _c.same_full + 1 end
         end
      end)
      return unpack(res)
   end
end

function V945._wrap_prune(orig)
   return function(self, thought_summary_data, ...)
      if MPGate.latched() then return orig(self, thought_summary_data, ...) end
      local keys, absent = 0, 0
      pcall(function()
         local summary = thought_summary_data.thought_summary
         for key in pairs(thought_summary_data.keys_to_remove) do
            keys = keys + 1
            if not summary:contains(key) then absent = absent + 1 end
         end
      end)
      local t0 = Clock.now_us()
      local res = { orig(self, thought_summary_data, ...) }
      local t1 = Clock.now_us()
      pcall(function()
         _c.prunes = _c.prunes + 1
         _c.prune_keys, _c.prune_absent = _c.prune_keys + keys, _c.prune_absent + absent
         _c.prune_removed = _c.prune_removed + (keys - absent)
         _summary_changes = _summary_changes + (keys - absent)
         if keys == absent then _c.prunes_noop = _c.prunes_noop + 1 end
         if t0 and t1 then _c.us_prune = _c.us_prune + (t1 - t0) end
      end)
      return unpack(res)
   end
end

function V945._wrap_add(orig)
   return function(self, thought_data, thought_summary_data, key, ...)
      if MPGate.latched() then return orig(self, thought_data, thought_summary_data, key, ...) end
      local before
      pcall(function()
         local summary = thought_summary_data.thought_summary
         before = summary:contains(key) and summary:get(key) or false
      end)
      local res = { orig(self, thought_data, thought_summary_data, key, ...) }
      pcall(function()
         local summary = thought_summary_data.thought_summary
         local after = summary:contains(key) and summary:get(key) or false
         _c.adds = _c.adds + 1
         -- the fields stock itself compares (:1110-1113), so a returned copy never reads as a change
         local same = before and after and before.data == after.data and before.stacks == after.stacks and
                      before.tooltip_args == after.tooltip_args and before.end_time == after.end_time
         if not same and (before or after) then
            _c.adds_changed = _c.adds_changed + 1
            _summary_changes = _summary_changes + 1
         end
      end)
      return unpack(res)
   end
end

local function _counter(field, orig)
   return function(...)
      if not MPGate.latched() then _c[field] = _c[field] + 1 end
      return orig(...)
   end
end

local _last = { us = nil }
function V945._dump()
   local now = Clock.now_us()
   local span = (now and _last.us) and (now - _last.us) or nil
   _last.us = now
   local pm = _c.updates > 0 and math.floor(1000 * _c.same / _c.updates) or -1
   local apm = _c.prune_keys > 0 and math.floor(1000 * _c.prune_absent / _c.prune_keys) or -1
   log:always('V945SUM span_us=%s updates=%d quick=%d full=%d same=%d same_quick=%d same_full=%d same_permille=%d mood_changes=%d update_us=%d same_us=%d compile_normal=%d compile_avg=%d prunes=%d prunes_noop=%d prune_keys=%d prune_absent=%d prune_removed=%d absent_permille=%d prune_us=%d adds=%d adds_changed=%d untimed=%d',
      tostring(span), _c.updates, _c.quick, _c.full, _c.same, _c.same_quick, _c.same_full, pm, _c.mood_changes, _c.us_update,
      _c.us_same, _c.compile_normal, _c.compile_avg, _c.prunes, _c.prunes_noop, _c.prune_keys, _c.prune_absent,
      _c.prune_removed, apm, _c.us_prune, _c.adds, _c.adds_changed, _c.untimed)
end

function V945.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v945_census', false) ~= true then return end
   local ok, err = pcall(function()
      local HC = require 'stonehearth.components.happiness.happiness_component'
      assert(type(HC) == 'table', 'HappinessComponent missing')
      assert(rawget(HC, '_aoc_v945') == nil, 'already installed')
      local names = { '_update', '_prune_thought_summary', '_add_to_thought_summary', '_compile_normal_thoughts', '_compile_time_average_thoughts' }
      for _, n in ipairs(names) do assert(type(HC[n]) == 'function', n .. ' missing') end
      assert(Clock.certify(), 'host clock unavailable: ' .. tostring(Clock.reason and Clock.reason()))
      rawset(HC, '_aoc_v945', true)
      HC._update = V945._wrap_update(HC._update)
      HC._prune_thought_summary = V945._wrap_prune(HC._prune_thought_summary)
      HC._add_to_thought_summary = V945._wrap_add(HC._add_to_thought_summary)
      HC._compile_normal_thoughts = _counter('compile_normal', HC._compile_normal_thoughts)
      HC._compile_time_average_thoughts = _counter('compile_avg', HC._compile_time_average_thoughts)
      _last.us = Clock.now_us()
      radiant.set_realtime_interval('aoc v945 census dump', V945.INTERVAL_MS, function() pcall(V945._dump) end)
   end)
   log:always('PATCH v945_census %s', ok and 'INSTALLED (happiness updates that change nothing remoted, absent prune keys; V945SUM every 60 s)' or ('SKIPPED (fault: ' .. tostring(err) .. ')'))
end

return V945
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file abb9c01b
