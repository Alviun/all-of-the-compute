--[[
   V-945 (gate v945_fix, default on; kill switch mods.aoc.v945_fix=false; SP/MP via lib.mp_gate): happiness is the
   largest Lua source of changed-object streaming (169 marks/s in MP on Ottoman, CR-226). Stock HappinessComponent:_update
   (happiness_component.lua:827-873) always ends in mark_changed, and a full update also marks once per compiled thought
   category and once in the summary prune; in Ottoman 25 % of the updates left every field the client sees unchanged
   (V-945 census, CR-231: current/target_happiness, current_pressure, mood, current_mood_buff, no summary entry added,
   changed or removed).
   Fix: during one _update the component's saved variables are a stand-in whose mark_changed only takes note (every other
   call goes to the real datastore); afterwards the real datastore is marked once if any of those fields changed or a
   summary entry was added, changed or removed, and not at all otherwise. The update's private timestamps are written as
   before: a datastore is saved from its live data, not from its last mark (save/load cell). A raise in the original
   restores the datastore, keeps the marks it took and re-raises with its own traceback. Marks outside _update are
   untouched. Census owner (v945_census on): SKIPPED.
]]

local MPGate = require 'lib.mp_gate'

local V945F = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v945fix'))
local _installed = false
local _c = { updates = 0, skipped = 0, marked = 0, no_mark = 0, faults = 0, mp = 0, delivered = 0 }
V945F.counters = _c
V945F.last = setmetatable({}, { __mode = 'k' })   -- component -> 'skip' / 'mark' for its last _update (save cell)
V945F.PIN = { 'components/happiness/happiness_component.lua', 827, 873 }
local _summary_changes = 0   -- summary entries added, changed or removed inside the current call tree
local _busy = setmetatable({}, { __mode = 'k' })

local function _stand_in(real, state)
   return setmetatable({ mark_changed = function() state.marks = state.marks + 1 end }, { __index = function(_, k)
      local v = real[k]
      if type(v) == 'function' then
         return function(_, ...) return v(real, ...) end
      end
      return v
   end })
end
V945F._stand_in = _stand_in

local function _snap(sv)
   return sv.current_happiness, sv.target_happiness, sv.current_pressure, sv.mood, sv.current_mood_buff
end

function V945F._wrap_update(orig)
   return function(self, quick_update, ...)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return orig(self, quick_update, ...)
      end
      local real = rawget(self, '__saved_variables')
      if real == nil or _busy[self] then
         return orig(self, quick_update, ...)
      end
      local sv = self._sv
      local h0, t0, p0, m0, b0 = _snap(sv)
      local s0 = _summary_changes
      local state = { marks = 0 }
      local args = { n = select('#', ...), ... }
      rawset(self, '__saved_variables', _stand_in(real, state))
      _busy[self] = true
      local res = { xpcall(function() return orig(self, quick_update, unpack(args, 1, args.n)) end,
                           function(e) return debug.traceback(tostring(e), 2) end) }
      _busy[self] = nil
      rawset(self, '__saved_variables', real)
      if not res[1] then
         _c.faults = _c.faults + 1
         if state.marks > 0 then real:mark_changed() end
         error(res[2], 0)
      end
      _c.updates = _c.updates + 1
      if state.marks > 0 then
         local h1, t1, p1, m1, b1 = _snap(sv)
         if h1 == h0 and t1 == t0 and p1 == p0 and m1 == m0 and b1 == b0 and _summary_changes == s0 then
            _c.skipped = _c.skipped + 1
            V945F.last[self] = 'skip'
            if _c.delivered == 0 then
               _c.delivered = 1
               log:always('V945 DELIVERED #1 a happiness update that changed nothing the client sees was not streamed')
            end
         else
            real:mark_changed()
            _c.marked = _c.marked + 1
            V945F.last[self] = 'mark'
         end
      else
         _c.no_mark = _c.no_mark + 1
      end
      return unpack(res, 2, table.maxn(res))
   end
end

-- V-991: the pinned stock helpers run in place inside an update, counting their own decisions
local function _hash(fn)
   if type(fn) ~= 'function' or type(string.dump) ~= 'function' then return nil end
   local ok, d = pcall(require('lib.body_dump').dump, fn)
   if not ok or type(d) ~= 'string' or #d < 21 then return nil end
   local sizet = d:byte(9)
   if sizet ~= 4 and sizet ~= 8 then return nil end
   local len = 0
   for k = sizet, 1, -1 do len = len * 256 + d:byte(12 + k) end
   local body = d:sub(12 + sizet + len + 1)
   local h = 5381
   for k = 1, #body do h = (h * 33 + body:byte(k)) % 4294967296 end
   return string.format('%08x:%d', h, #body)
end
local function _is_stock(fn, lo, hi, want)
   local d = type(fn) == 'function' and debug.getinfo(fn, 'S')
   return d and tostring(d.source):gsub('\\', '/'):find('components/happiness/happiness_component.lua', 1, true) ~= nil
      and d.linedefined == lo and d.lastlinedefined == hi and _hash(fn) == want
end

-- the summary bookkeeping the decision needs (the same comparisons as the V-945 census, CR-231)
function V945F._wrap_prune(orig)
   local inline = _is_stock(orig, 953, 964, 'c892939b:574')
   return function(self, thought_summary_data, ...)
      if inline and _busy[self] then
         -- stock :954-963, counting the removals it makes
         local keys_to_remove = thought_summary_data.keys_to_remove
         local thought_summary = thought_summary_data.thought_summary
         for key in pairs(keys_to_remove) do
            if thought_summary:contains(key) then
               thought_summary:remove(key)
               _summary_changes = _summary_changes + 1
            end
         end
         self.__saved_variables:mark_changed()
         return
      end
      local removed = 0
      if _busy[self] then
         pcall(function()
            local summary = thought_summary_data.thought_summary
            for key in pairs(thought_summary_data.keys_to_remove) do
               if summary:contains(key) then removed = removed + 1 end
            end
         end)
      end
      local res = { orig(self, thought_summary_data, ...) }
      _summary_changes = _summary_changes + removed
      return unpack(res, 1, table.maxn(res))
   end
end

function V945F._wrap_add(orig)
   local inline = _is_stock(orig, 1102, 1130, '60918b37:899')
   return function(self, thought_data, thought_summary_data, key, ...)
      if not _busy[self] then
         return orig(self, thought_data, thought_summary_data, key, ...)
      end
      if inline then
         -- stock :1103-1129; its own `changed` decision is the summary change
         local options = ...
         local keys_to_remove = thought_summary_data.keys_to_remove
         local thought_summary = thought_summary_data.thought_summary
         options = options or {}
         if not thought_data.hide then
            local changed = true
            local entry = thought_summary:contains(key) and thought_summary:get(key)
            if entry and entry.data == thought_data then
               if entry.stacks == options.stacks and
                  entry.tooltip_args == options.tooltip_args and
                  entry.end_time == options.end_time then
                  changed = false
               end
            end
            if changed then
               entry = {
                  key = key,
                  data = thought_data,
                  stacks = options.stacks,
                  end_time = options.end_time,
                  tooltip_args = options.tooltip_args
               }
               thought_summary:add(key, entry)
               _summary_changes = _summary_changes + 1
            end
         end
         keys_to_remove[key] = nil
         return
      end
      local before
      local okB = pcall(function()
         local summary = thought_summary_data.thought_summary
         before = summary:contains(key) and summary:get(key) or false
      end)
      local res = { orig(self, thought_data, thought_summary_data, key, ...) }
      local okA, same = pcall(function()
         local summary = thought_summary_data.thought_summary
         local after = summary:contains(key) and summary:get(key) or false
         -- the fields stock itself compares (:1110-1113), so a returned copy never reads as a change
         return (before == false and after == false) or (before and after and before.data == after.data and
            before.stacks == after.stacks and before.tooltip_args == after.tooltip_args and before.end_time == after.end_time)
      end)
      if not (okB and okA and same) then
         _summary_changes = _summary_changes + 1   -- unknown counts as a change
      end
      return unpack(res, 1, table.maxn(res))
   end
end

local function _pin(fn, p)
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or d.short_src):gsub('\\', '/')
   assert(src:find(p[1], 1, true) and d.linedefined == p[2] and d.lastlinedefined == p[3],
      '_update moved: ' .. src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
end

function V945F.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v945_fix', true) == false then
      log:always('PATCH v945_fix SKIPPED (kill switch mods.aoc.v945_fix=false)')
      return
   end
   if radiant.util.get_config('v945_census', false) == true then
      log:always('PATCH v945_fix SKIPPED (v945_census owns the happiness seams)')
      return
   end
   local ok, err = pcall(function()
      local HC = radiant.mods.require('stonehearth.components.happiness.happiness_component')
      assert(type(HC) == 'table', 'HappinessComponent missing')
      assert(rawget(HC, '_aoc_v945f') == nil, 'already installed')
      for _, n in ipairs({ '_update', '_prune_thought_summary', '_add_to_thought_summary' }) do
         assert(type(HC[n]) == 'function', n .. ' missing')
      end
      _pin(HC._update, V945F.PIN)
      rawset(HC, '_aoc_v945f', true)
      HC._update = V945F._wrap_update(HC._update)
      HC._prune_thought_summary = V945F._wrap_prune(HC._prune_thought_summary)
      HC._add_to_thought_summary = V945F._wrap_add(HC._add_to_thought_summary)
   end)
   if not ok then
      log:always('PATCH v945_fix SKIPPED err=%s', tostring(err))
      return
   end
   pcall(function() require('lib.perf_counters').register('v945fix', _c) end)
   log:always('PATCH v945_fix INSTALLED (a happiness update marks its datastore once, and only when something the client sees changed)')
end

return V945F
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 90ee939c
