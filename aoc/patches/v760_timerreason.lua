--[[
   V-760: stonehearth's persistent TimerController (radiant/controllers/timer_controller.lua) has no get_reason, but the
   opt-in timer stats (mods.stonehearth.timer_stats_interval -> TimeTracker:start_collecting_stats) call
   timer:get_reason() for every active timer in set_now (time_tracker_controller.lua:85-86). The first persistent timer
   therefore throws inside the calendar tracker's set_now before it fires or requeues anything; the half-done pass
   leaves _next_timers set and the next set_now asserts (:56). With the stats off get_reason is never called.

   Fix (kill switch mods.aoc.v760_fix=false, default on; diagnostic-only path): give the live TimerController class one
   accessor, get_reason, answering an honest shared label (the class stores no reason) in the form of the native
   NonPersistentTimer's own answer. Installed only when the class has no get_reason of its own and its is_active /
   get_expire_time / fire bodies are the pinned stock ones. No _sv field, timer state, fire, requeue or set_now is
   touched. MPGate latched -> the stock missing-method error.
   Receipt: one bounded `V760 DELIVERED #1` the first time a real persistent timer is asked for its reason.
   Binding row at radiant:game_loaded: one live persistent timer from the calendar tracker must resolve the accessor
   through its own class (the patched table is the class the instances use); a mismatch is logged, never forced.
]]

local MPGate = require 'lib.mp_gate'

local V760 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v760'))

V760.LABEL = 'radiant:controllers:timer (persistent; reason not stored)'
V760.PINS = {
   is_active = { 'radiant/controllers/timer_controller.lua', 37, 39, 'c547cb14:148' },
   get_expire_time = { 'radiant/controllers/timer_controller.lua', 41, 43, 'f0df6226:124' },
   fire = { 'radiant/controllers/timer_controller.lua', 58, 83, '836537fb:793' },
}
local CLASS_PATH = 'radiant.controllers.timer_controller'

local _installed = false
local _c = { calls = 0, delegated_mp = 0, cell_calls = 0, delivered = 0 }
V760.counters = _c
V760._cell_active = false
V760.class = nil

function V760.body_hash(fn)
   if type(fn) ~= 'function' or type(string.dump) ~= 'function' then return nil end
   local ok, d = pcall(require('lib.body_dump').dump, fn)
   if not ok or type(d) ~= 'string' or #d < 21 then return nil end
   local sizet = d:byte(9)
   if sizet ~= 4 and sizet ~= 8 then return nil end
   local len = 0
   for k = sizet, 1, -1 do len = len * 256 + d:byte(12 + k) end
   local body = d:sub(12 + sizet + len + 1)
   if #body == 0 then return nil end
   local h = 5381
   for k = 1, #body do h = (h * 33 + body:byte(k)) % 4294967296 end
   return string.format('%08x:%d', h, #body)
end

local function _matches(fn, pin)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   local h = V760.body_hash(fn)
   if src:sub(-#pin[1]) == pin[1] and d.linedefined == pin[2] and d.lastlinedefined == pin[3] and h == pin[4] then return true end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(h)
end
V760._matches = _matches

function V760.get_reason(self)
   if MPGate.latched_for('v760_fix') then
      _c.delegated_mp = _c.delegated_mp + 1
      error("attempt to call method 'get_reason' (a nil value)", 2)   -- stock: the class has no such method
   end
   if V760._cell_active then
      _c.cell_calls = _c.cell_calls + 1
   else
      _c.calls = _c.calls + 1
      if _c.delivered == 0 then
         _c.delivered = 1   -- one bounded receipt: the first real persistent timer asked for its reason
         pcall(function() log:always('V760 DELIVERED #1 a persistent timer was asked for its reason by the timer stats and answered %q (stock has no get_reason and throws)', V760.LABEL) end)
      end
   end
   return V760.LABEL
end

-- Admission on one class table: no get_reason of its own, pinned stock bodies, then the single assignment.
function V760.install_on(C)
   assert(type(C) == 'table', 'TimerController missing')
   assert(rawget(C, 'get_reason') == nil, 'TimerController already has get_reason')
   -- An inherited getter (class metatable) must survive too; a throwing lookup refuses without mutation.
   local okr, inherited = pcall(function() return C.get_reason end)
   assert(okr and inherited == nil, 'TimerController already resolves get_reason: ' .. tostring(inherited))
   for name, pin in pairs(V760.PINS) do
      local okp, why = _matches(rawget(C, name), pin)
      assert(okp, 'TimerController.' .. name .. ' is not the pinned stock body: ' .. tostring(why))
   end
   C.get_reason = V760.get_reason
   V760.class = C
   return C
end

-- One live persistent timer from the calendar tracker resolves the accessor through its own class.
function V760.bind_live()
   local ok, res = pcall(function()
      local tt = stonehearth and stonehearth.calendar and stonehearth.calendar._sv and stonehearth.calendar._sv._time_tracker
      local buckets = tt and tt._sv and tt._sv._buckets
      if type(buckets) ~= 'table' then return 'no calendar tracker' end
      for _, bucket in pairs(buckets) do
         for _, timer in ipairs(bucket or {}) do
            if type(timer) == 'table' then
               local mt = getmetatable(timer)
               local resolved = timer.get_reason == V760.get_reason
               return string.format('live persistent timer resolves the accessor=%s, its class is the patched table=%s',
                  tostring(resolved), tostring(mt == V760.class or (type(mt) == 'table' and rawget(mt, '__index') == V760.class)))
            end
         end
      end
      return 'no live persistent timer in the calendar tracker'
   end)
   log:always('V760 BIND %s', ok and tostring(res) or ('err ' .. tostring(res)))
end

function V760.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v760_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v760_fix', true) == false then
      log:always('PATCH v760_fix SKIPPED (kill switch mods.aoc.v760_fix=false)')
      return
   end
   local ok, err = pcall(function() V760.install_on(radiant.mods.require(CLASS_PATH)) end)
   log:always('PATCH v760_fix %s', ok and 'INSTALLED (persistent TimerController answers an honest get_reason label for the opt-in timer stats; MP keeps stock)'
      or ('SKIPPED err=' .. tostring(err)))
   if ok then
      pcall(function() require('lib.perf_counters').register('v760', _c) end)
      radiant.events.listen_once(radiant, 'radiant:game_loaded', function() V760.bind_live() end)
   end
end

function V760._reset_for_test()
   _installed = false
   for k in pairs(_c) do _c[k] = 0 end
   V760._cell_active = false
   V760.class = nil
end

return V760
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file c66770ba
