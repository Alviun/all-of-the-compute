--[[
   V-1420 Sleep tasks share one calendar alarm per bedtime instead of making two new alarms at every thinking start
   (gate v1420_fix, default on; kill switch mods.aoc.v1420_fix=false; server; MPGate first).

   ACE's GoToSleep (ai/actions/sleeping/goto_sleep_action.lua) sets two calendar alarms in every start_thinking (bedtime
   start and end, :30 and :36) and destroys both in stop_thinking (:54-61). CalendarAlarm:destroy (calendar_alarm.lua
   :58-63) only marks an alarm dead; its controller and datastore stay in the calendar until its time passes or the next
   midnight. Thinking restarts often, so a 105-citizen town held 8 725 dead alarms five minutes after a load (server,
   client copy and save), and the controller creation shows on the server thread.

   Fix: start_thinking is ACE's body with its two calendar:set_alarm calls replaced by a subscription. Per calendar and
   bedtime (a number of seconds since midnight) one shared alarm is made once with the calendar's own set_alarm and
   lives for the session; like every live alarm it goes off once a day. When it goes off, every task subscribed at that
   moment is called in subscription order, each in its own radiant.xpcall as the calendar fires each alarm; a task
   whose bedtime is already behind the clock when it subscribes is first called tomorrow, as a new alarm queued in the
   past list is (_queue_alarm), also when a late pass fires the shared one later that same second. The handle a
   task keeps in _bedtime_start_alarm / _bedtime_end_alarm has destroy(), which ACE's own stop_thinking calls: the task
   leaves at once and is never called after that. The one case a shared alarm cannot give: a task that starts thinking
   in the calendar second its bedtime alarm goes off (during that pass or after it) gets its own alarm that very pass in
   stock (the future heap with expire == now, popped by the running or the next pass); that task gets its own alarm
   from the calendar as before, so nobody joins a shared alarm while it is going off. Calls at the same
   second keep ACE's set and each task's own times; their order among tasks due in the same second was the calendar
   heap's (not stable for equal keys) and is now subscription order.

   The parked form of 2026-11-29 took a task's dead alarm again and failed three game legs; this form never touches an
   alarm's lifecycle. Pins: ACE's start/stop_thinking and the calendar bodies whose daily and same-pass behaviour this
   reproduces (span and body hash); any other body keeps ACE's. Installs after V-837, which checks start_thinking.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1420'))
local _installed = false
local _c = { starts = 0, subscribed = 0, shared_made = 0, own = 0, not_number = 0, called = 0, left = 0, mp = 0, delivered = 0 }
V.counters = _c
V._cell_active = false

local ACE_SLEEP = 'stonehearth_ace/ai/actions/sleeping/goto_sleep_action.lua'
local CAL = 'stonehearth/services/server/calendar/calendar_service.lua'
local ALARM = 'stonehearth/services/server/calendar/calendar_alarm.lua'
V.PINS = {   -- ACE 0.9.6.22b/22c (the file is the same in both) and the stock release-949 calendar
   start_thinking = { ACE_SLEEP, 16, 44, '0c20490b:1745' },
   stop_thinking = { ACE_SLEEP, 46, 67, '10e6169b:570' },
   set_alarm = { CAL, 412, 414, '1e7aadbf:184' },
   create_and_set = { CAL, 420, 426, 'b4fc107b:522' },
   queue_alarm = { CAL, 428, 435, '4364b42a:458' },
   fire_alarms = { CAL, 445, 461, '51ad799c:875' },
   reset_all = { CAL, 463, 472, '2d2f462d:599' },
   is_dead = { ALARM, 65, 67, '88b22024:172' },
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

local DAY = 86400
-- per calendar (weak): bedtime -> { alarm, subs = { {fn} ... }, holes, fired_sod, fired_day }
local SHARED = setmetatable({}, { __mode = 'k' })
V._shared = SHARED
local _stock_set_alarm   -- the calendar's own set_alarm, captured at install

local function _day(cal)
   return math.floor((cal:get_elapsed_time() - cal._sv.seconds_today) / DAY + 0.5)
end

local function _receipt(time)
   if V._cell_active or _c.delivered ~= 0 then return end
   _c.delivered = 1
   pcall(function() log:always('V1420 DELIVERED #1 a sleep task joined the shared bedtime alarm for %s instead of making its own', tostring(time)) end)
end

local function _compact(sh)
   local subs, j = sh.subs, 0
   for i = 1, #subs do
      local s = subs[i]
      if s.fn then j = j + 1; subs[j] = s end
   end
   for i = #subs, j + 1, -1 do subs[i] = nil end
   sh.holes = 0
end

local function _dispatcher(cal, sh)
   return function()
      sh.fired_sod, sh.fired_day = cal._sv.seconds_today, _day(cal)
      sh.firing = true
      local subs, day = sh.subs, sh.fired_day
      local i = 1
      while i <= #subs do   -- a task subscribing in this pass gets its own alarm (V.subscribe), so the list does not grow here
         local s = subs[i]
         local fn = s.fn
         if fn and s.late_day ~= day then
            _c.called = _c.called + 1
            radiant.xpcall(fn)
         end
         i = i + 1
      end
      sh.firing = false
      if sh.holes > 0 then _compact(sh) end
   end
end

local Handle = {}
Handle.__index = Handle
function Handle:destroy()
   local s = self._s
   if s and s.fn then
      s.fn = nil
      local sh = s.sh
      sh.holes = sh.holes + 1
      _c.left = _c.left + 1
      if not sh.firing and sh.holes > 32 and sh.holes * 2 > #sh.subs then _compact(sh) end
   end
   self._s = nil
end
function Handle:is_dead() return self._s == nil end
V._Handle = Handle

-- the alarm a sleep task asks for: a place in the shared alarm for its time, or (number-less time, or the same
-- calendar second its time already went off) its own alarm from the calendar as ACE makes it
function V.subscribe(cal, time, fn)
   if type(time) ~= 'number' then
      _c.not_number = _c.not_number + 1
      return _stock_set_alarm(cal, time, fn)
   end
   local per = SHARED[cal]
   if not per then per = {}; SHARED[cal] = per end
   local sh = per[time]
   if sh and sh.fired_sod == time and cal._sv.seconds_today == time and sh.fired_day == _day(cal) then
      -- went off this second: a new alarm due now still fires in this pass or the next (stock); a shared place would wait
      -- a day, so this task gets its own
      _c.own = _c.own + 1
      return _stock_set_alarm(cal, time, fn)
   end
   if not sh then
      sh = { subs = {}, holes = 0, firing = false }
      sh.alarm = _stock_set_alarm(cal, time, _dispatcher(cal, sh))
      per[time] = sh
      _c.shared_made = _c.shared_made + 1
   end
   local s = { fn = fn, sh = sh }
   if time < cal._sv.seconds_today then
      -- the bedtime is behind the clock: the calendar queues a new alarm in the past list (_queue_alarm), so it first goes
      -- off tomorrow, also when the shared alarm is still due in a late pass today; this place skips today's call
      s.late_day = _day(cal)
   end
   sh.subs[#sh.subs + 1] = s
   _c.subscribed = _c.subscribed + 1
   _receipt(time)
   return setmetatable({ _s = s }, Handle)
end

-- ACE's GoToSleep:start_thinking (goto_sleep_action.lua:16-44, pinned) with stonehearth.calendar:set_alarm(t, fn) read as
-- V.subscribe(stonehearth.calendar, t, fn); every other line is ACE's
local function _start_thinking(self, ai, entity, args)
   if radiant.entities.get_resource(entity, 'sleepiness') == nil then
      ai:set_debug_progress('dead: have no sleepiness resource')
      return
   end

   self._ai = ai
   self._entity = entity
   self._bedtime_start = V._sleeping_lib.get_bedtime(entity, false)
   self._bedtime_end = V._sleeping_lib.get_bedtime(entity, true)
   self._ready = false
   self._sleepiness_listener = radiant.events.listen(entity, 'stonehearth:expendable_resource_changed:sleepiness', self, self._rethink)
   self._bedtime_start_alarm = V.subscribe(stonehearth.calendar, self._bedtime_start, function()
         self._bedtime_timer = stonehearth.calendar:set_interval("bedtime timer", '10m', function()
            self:_rethink()
         end)
         self:_rethink()
      end)
   self._bedtime_end_alarm = V.subscribe(stonehearth.calendar, self._bedtime_end, function()
         if self._bedtime_timer then
            self._bedtime_timer:destroy()
            self._bedtime_timer = nil
         end
         self:_rethink()
      end)
   self:_rethink()  -- Safe to do sync since it can't call both clear_think_output and set_think_output.
end
V._start_thinking = _start_thinking

-- exposed for the offline test: GS = ACE's GoToSleep class, CS/CA = the calendar service and alarm classes, SL = ACE's
-- sleeping_lib (the module start_thinking reads bedtimes from)
function V._install(GS, CS, CA, SL)
   assert(type(GS) == 'table' and type(CS) == 'table' and type(CA) == 'table' and type(SL) == 'table', 'classes missing')
   assert(type(SL.get_bedtime) == 'function', 'sleeping_lib.get_bedtime missing')
   assert(rawget(GS, '_aoc_v1420_installed') == nil, 'already patched')
   local where = { start_thinking = GS, stop_thinking = GS, set_alarm = CS, create_and_set = CS, queue_alarm = CS,
                   fire_alarms = CS, reset_all = CS, is_dead = CA, fire = CA }
   local names = { start_thinking = 'start_thinking', stop_thinking = 'stop_thinking', set_alarm = 'set_alarm',
                   create_and_set = '_create_and_set_alarm', queue_alarm = '_queue_alarm', fire_alarms = '_fire_alarms',
                   reset_all = '_reset_all_alarms', is_dead = 'is_dead', fire = 'fire' }
   for id, p in pairs(V.PINS) do
      local ok, why = _matches(rawget(where[id], names[id]), p)
      assert(ok, names[id] .. ' is not the pinned body: ' .. tostring(why))
   end
   V._sleeping_lib = SL
   _stock_set_alarm = CS.set_alarm
   local orig = GS.start_thinking
   V._original = orig
   rawset(GS, '_aoc_v1420_installed', true)
   GS.start_thinking = function(self, ai, entity, args)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return orig(self, ai, entity, args)
      end
      _c.starts = _c.starts + 1
      return _start_thinking(self, ai, entity, args)
   end
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1420_fix', true) == false then
      log:always('PATCH v1420_fix SKIPPED (kill switch mods.aoc.v1420_fix=false)')
      return
   end
   local ok, err = pcall(function()
      local f = radiant.mods.load_script('stonehearth:actions:goto_sleep')
      local GS = type(f) == 'table' and rawget(f, '_base_action')
      local CS = radiant.mods.require('stonehearth.services.server.calendar.calendar_service')
      local CA = radiant.mods.require('stonehearth.services.server.calendar.calendar_alarm')
      local SL = radiant.mods.require('stonehearth_ace.ai.lib.sleeping_lib')
      V._install(GS, CS, CA, SL)
   end)
   if ok then pcall(function() require('lib.perf_counters').register('v1420', _c) end) end
   log:always('PATCH v1420_fix %s', ok and 'INSTALLED (sleep tasks share one calendar alarm per bedtime instead of two new alarms per thinking start)'
      or ('SKIPPED err=' .. tostring(err)))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 2020121e
