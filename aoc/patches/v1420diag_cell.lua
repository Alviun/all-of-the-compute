--[[
   HARNESS ONLY (tools/cells/v1420diag.ps1, installed by aoc:drive_v1447 'v1420diag' during a cell; never registered in
   aoc_server.lua): the parked V-1420 (research/v1420_parked_20261129) with a per-task event trace, to find the
   start/stop sequence that left a taken-again bedtime alarm alive after its task stopped thinking (fix legs
   cells_fix_20261129_133519 and _135408). Each task keeps its last 16 events (start/stop with the alarm ids in its
   fields, alarms made and taken again); a start while ACE's _bedtime_start is set (no stop since the last start)
   and a stop while it is clear are counted; the first three stray calls log the task's trace.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1420'))
local _installed = false
local _c = { starts = 0, reused = 0, created = 0, refused = 0, stashed = 0, mp = 0, delivered = 0, stray = 0, stray_rows = 0,
             start_while_thinking = 0, stop_while_idle = 0, double_rows = 0 }
V.counters = _c
V._cell_active = false

local ACE_SLEEP = 'stonehearth_ace/ai/actions/sleeping/goto_sleep_action.lua'
local CAL = 'stonehearth/services/server/calendar/calendar_service.lua'
local ALARM = 'stonehearth/services/server/calendar/calendar_alarm.lua'
V.PINS = {   -- ACE 0.9.6.22b and the stock release-949 calendar
   start_thinking = { ACE_SLEEP, 16, 44, '0c20490b:1745' },
   stop_thinking = { ACE_SLEEP, 46, 67, '10e6169b:570' },
   set_alarm = { CAL, 412, 414, '1e7aadbf:184' },
   create_and_set = { CAL, 420, 426, 'b4fc107b:522' },
   queue_alarm = { CAL, 428, 435, '4364b42a:458' },
   fire_alarms = { CAL, 445, 461, '51ad799c:875' },
   reset_all = { CAL, 463, 472, '2d2f462d:599' },
   destroy = { ALARM, 58, 63, 'e89605f5:143' },
   is_dead = { ALARM, 65, 67, '88b22024:172' },
   bind = { ALARM, 40, 42, '18996c84:126' },
   fire = { ALARM, 69, 82, '64e796f9:650' },
}

local function _matches(fn, p)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or d.short_src or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   local h = require('patches.thought_icon_guard').body_hash(fn)
   if src:sub(-#p[1]) == p[1] and d.linedefined == p[2] and d.lastlinedefined == p[3] and h == p[4] then return true end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(h)
end
V._matches = _matches

-- where the calendar queued each alarm this module made or took again: { future, sod, el } (weak keys)
local META = setmetatable({}, { __mode = 'k' })
V._meta = META
local STASH = '_aoc_v1420_stash'
local DAY = 86400

local function _now(cal)
   return cal._sv.seconds_today, cal:get_elapsed_time()
end

-- the calendar still holds this dead alarm of the task and it is for the same time
function V._can_take(cal, a, time)
   local m = META[a]
   local sv = m and type(a) == 'table' and rawget(a, '_sv')
   if not sv or sv.is_dead ~= true or sv._is_persistent or sv.time ~= time then return false end
   local sod, el = _now(cal)
   if type(sod) ~= 'number' or type(el) ~= 'number' or sod < m.sod or el - m.el >= DAY then return false end   -- a midnight passed
   if m.future and not (type(sv.expire_time) == 'number' and sv.expire_time > sod) then return false end   -- reached: dropped
   return true
end

local NEXT_ID = 0
local function _id(a) local m = a and META[a]; return m and ('#' .. m.id) or (a and '#?' or '-') end
local function _tr(self, ev)
   local t = rawget(self, '_aoc_v1420_tr')
   if not t then t = {}; rawset(self, '_aoc_v1420_tr', t) end
   local cal = stonehearth.calendar
   t[#t + 1] = string.format('%s@%s', ev, tostring(cal._sv.seconds_today))
   if #t > 16 then table.remove(t, 1) end
end
local function _record(cal, a)
   local sod, el = _now(cal)
   local ex = a:get_expire_time()
   NEXT_ID = NEXT_ID + 1
   META[a] = { future = type(ex) == 'number' and ex >= sod, sod = sod, el = el, id = NEXT_ID }
end

local function _receipt(time)
   if V._cell_active or _c.delivered ~= 0 then return end
   _c.delivered = 1
   pcall(function() log:always('V1420 DELIVERED #1 a sleep task took its own dead alarm for %s again instead of a new one', tostring(time)) end)
end

function V._wrap_stop(old)
   return function(self, ai, entity, args)
      local a1, a2 = self._bedtime_start_alarm, self._bedtime_end_alarm
      if rawget(self, '_bedtime_start') == nil then _c.stop_while_idle = _c.stop_while_idle + 1 end
      _tr(self, 'stop[' .. _id(a1) .. ',' .. _id(a2) .. ']')
      old(self, ai, entity, args)
      if MPGate.latched() then return end
      local st
      for _, a in ipairs({ a1, a2 }) do
         if a and META[a] then
            st = st or setmetatable({}, { __mode = 'v' })
            st[#st + 1] = a
            _c.stashed = _c.stashed + 1
         end
      end
      rawset(self, STASH, st)
   end
end

-- every alarm function handed out runs only while its task is thinking: ACE's start_thinking sets _bedtime_start before
-- its alarms and stop_thinking clears it. ACE's own alarms never fire after stop_thinking (it destroys them), so this
-- changes no real bedtime call; the first boot (cells_fix_20261129_133519) showed calls on tasks that had stopped, and
-- the row says which alarm made them
local function _guard(self, fn, kind, box)
   return function(...)
      if rawget(self, '_bedtime_start') == nil then
         _c.stray = _c.stray + 1
         if _c.stray_rows < 3 then
            _c.stray_rows = _c.stray_rows + 1
            pcall(function()
               local cal = stonehearth.calendar
               local a = box.a
               local m = a and META[a]
               local sv = a and rawget(a, '_sv')
               log:always('V1420DIAG STRAY %s fields [%s,%s] trace %s', _id(a), _id(self._bedtime_start_alarm), _id(self._bedtime_end_alarm),
                  table.concat(rawget(self, '_aoc_v1420_tr') or {}, ' '))
               log:always('V1420 STRAY an alarm (%s, time %s) fired for a task that is not thinking: sod %s el %s; queued %s sod %s el %s; dead %s',
                  kind, tostring(sv and sv.time), tostring(cal._sv.seconds_today), tostring(cal:get_elapsed_time()),
                  m and (m.future and 'future' or 'past') or '?', tostring(m and m.sod), tostring(m and m.el), tostring(sv and sv.is_dead))
            end)
         end
         return
      end
      return fn(...)
   end
end

function V._wrap_start(old)
   return function(self, ai, entity, args)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return old(self, ai, entity, args)
      end
      _c.starts = _c.starts + 1
      if rawget(self, '_bedtime_start') ~= nil then
         _c.start_while_thinking = _c.start_while_thinking + 1
         if _c.double_rows < 3 then
            _c.double_rows = _c.double_rows + 1
            pcall(function() log:always('V1420DIAG start while thinking: fields [%s,%s] trace %s', _id(self._bedtime_start_alarm), _id(self._bedtime_end_alarm),
               table.concat(rawget(self, '_aoc_v1420_tr') or {}, ' ')) end)
         end
      end
      local st = rawget(self, STASH)
      rawset(self, STASH, nil)
      local cal = stonehearth.calendar
      local had = rawget(cal, 'set_alarm')
      local prev = cal.set_alarm
      local left = 2   -- ACE's start_thinking sets exactly two alarms
      rawset(cal, 'set_alarm', function(c, time, fn)
         if left <= 0 then return prev(c, time, fn) end
         left = left - 1
         if st then
            for i = 1, 2 do
               local a = st[i]
               if a and V._can_take(c, a, time) then
                  st[i] = nil
                  _tr(self, 'take' .. _id(a))
                  rawget(a, '_sv').is_dead = false
                  a:bind(_guard(self, fn, 'taken again', { a = a }))
                  a.__saved_variables:mark_changed()
                  _c.reused = _c.reused + 1
                  _receipt(time)
                  return a
               elseif a then
                  _c.refused = _c.refused + 1
               end
            end
         end
         local box = {}
         local n = prev(c, time, _guard(self, fn, 'new', box))
         if type(n) == 'table' then _record(c, n); _tr(self, 'make' .. _id(n)) end
         box.a = n
         _c.created = _c.created + 1
         return n
      end)
      local ok, err = pcall(old, self, ai, entity, args)
      rawset(cal, 'set_alarm', had)
      _tr(self, 'start[' .. _id(self._bedtime_start_alarm) .. ',' .. _id(self._bedtime_end_alarm) .. ']')
      if not ok then error(err, 0) end
   end
end

-- exposed for the offline test
function V._install(GS, CS, CA)
   assert(type(GS) == 'table' and type(CS) == 'table' and type(CA) == 'table', 'classes missing')
   assert(rawget(GS, '_aoc_v1420_installed') == nil, 'already patched')
   local where = { start_thinking = GS, stop_thinking = GS, set_alarm = CS, create_and_set = CS, queue_alarm = CS,
                   fire_alarms = CS, reset_all = CS, destroy = CA, is_dead = CA, bind = CA, fire = CA }
   local names = { start_thinking = 'start_thinking', stop_thinking = 'stop_thinking', set_alarm = 'set_alarm',
                   create_and_set = '_create_and_set_alarm', queue_alarm = '_queue_alarm', fire_alarms = '_fire_alarms',
                   reset_all = '_reset_all_alarms', destroy = '__user_destroy', is_dead = 'is_dead', bind = 'bind', fire = 'fire' }
   for id, p in pairs(V.PINS) do
      local C = where[id]
      local f = rawget(C, names[id])
      if id == 'destroy' and type(f) ~= 'function' then f = rawget(C, 'destroy') end
      local ok, why = _matches(f, p)
      assert(ok, names[id] .. ' is not the pinned body: ' .. tostring(why))
   end
   rawset(GS, '_aoc_v1420_installed', true)
   V._original = { start = GS.start_thinking, stop = GS.stop_thinking }
   GS.stop_thinking = V._wrap_stop(GS.stop_thinking)
   GS.start_thinking = V._wrap_start(GS.start_thinking)
end

function V.install_now()
   if _installed then return { installed = 1, again = 1 } end
   _installed = true
   local ok, err = pcall(function()
      local f = radiant.mods.load_script('stonehearth:actions:goto_sleep')
      local GS = type(f) == 'table' and rawget(f, '_base_action')
      local CS = radiant.mods.require('stonehearth.services.server.calendar.calendar_service')
      local CA = radiant.mods.require('stonehearth.services.server.calendar.calendar_alarm')
      V._install(GS, CS, CA)
   end)
   log:always('V1420DIAG %s', ok and 'INSTALLED (cell)' or ('SKIPPED err=' .. tostring(err)))
   return { installed = ok and 1 or 0, err = ok and '' or tostring(err) }
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file e51b4645
