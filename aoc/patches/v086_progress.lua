--[[
   V086PROGRESS (gate v086_census, default OFF): classified pathfinder
   teardown census for V-086. The blind F53 `exhausted` counter cannot
   tell natural unreachability from a max_steps cap stop (the native
   callback carries no reason, astar_search.lua:105-107,144-155). The
   engine progress string CAN: captured live by our V311 census
   (savepair_v311_save1_patched.log), format
     jid: N priority:X steps:N astar entity:(...) eta:.. src:(..)
     #dst:1  open:M  closed:K  idle:"no. still work to do!" )

   Classes per teardown (precedence order):
     unparsed  - progress string did not carry steps+open (ALARM class)
     natural   - open == 0: reachable graph fully swept, genuine
                 unreachable verdict
     cap       - cap > 0 and steps >= cap and open > 0: truncated with
                 candidates left (only possible when f53_max_steps is on)
     work_left - open > 0 below cap: teardown with work remaining
                 (C-234: the callback fires at dismantling even after
                 success)
   Run-1 lesson (20 517/20 517 idle): at teardown the engine reports a
   non-active idle text for EVERY search, so idle text carries no
   discriminative value there. It is now a diagnostic counter
   (idle_text), never a class, and the first two raw strings are logged
   as V086SAMPLE for ground truth.
   Run-2 lesson (21 214/21 214 natural, samples '#dst:0 open:0'):
   destination-less teardowns are the C-234 dismantling family, not a
   genuine unreachable verdict. '#dst:0' now classifies as `drained`;
   `natural` requires open==0 WITH destinations remaining.

   Self-test at install feeds five synthetic strings, one per class,
   including the must-alarm malformed arm (54-regeln: an instrument is
   proven against input where it MUST alarm).
]]

local V086 = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v086'))

local _installed = false
local _c = {
   teardowns = 0, natural = 0, cap = 0, work_left = 0, drained = 0,
   idle_text = 0, unparsed = 0, probe_err = 0,
}
V086.counters = _c
local _samples = {}

local ACTIVE_IDLE_TEXT = 'no. still work to do!'

function V086.parse(s)
   if type(s) ~= 'string' then
      return nil
   end
   local p = {
      steps = tonumber(string.match(s, 'steps:%s*(%d+)')),
      open = tonumber(string.match(s, 'open:%s*(%d+)')),
      closed = tonumber(string.match(s, 'closed:%s*(%d+)')),
      dst = tonumber(string.match(s, '#dst:%s*(%d+)')),
      idle = string.match(s, 'idle:%s*"([^"]*)"'),
   }
   if p.steps == nil or p.open == nil then
      return nil
   end
   return p
end

function V086.classify(s, cap)
   local p = V086.parse(s)
   if p == nil then
      return 'unparsed', false
   end
   local idle_flag = p.idle ~= nil and p.idle ~= ACTIVE_IDLE_TEXT
   if p.dst == 0 then
      return 'drained', idle_flag
   end
   if p.open == 0 then
      return 'natural', idle_flag
   end
   if type(cap) == 'number' and cap > 0 and p.steps >= cap then
      return 'cap', idle_flag
   end
   return 'work_left', idle_flag
end

local function _selftest()
   local base = 'jid: 490 priority:8.5e-05 steps:%d astar entity:(1 X)'
      .. '       eta:  0.0 src:(0.00, 0.00, 0.00) #dst:1  open:%d'
      .. '    closed:%d    idle:"%s" )'
   local cases = {
      { string.format(base, 12, 3, 12, ACTIVE_IDLE_TEXT), 0, 'work_left', false },
      { string.format(base, 224, 0, 224, ACTIVE_IDLE_TEXT), 0, 'natural', false },
      { string.format(base, 224, 0, 224, 'yes.'), 0, 'natural', true },
      { string.format(base, 5, 2, 5, 'yes.'), 0, 'work_left', true },
      { string.format(base, 512, 80, 512, ACTIVE_IDLE_TEXT), 512, 'cap', false },
      { 'gibberish without fields', 0, 'unparsed', false },   -- must-alarm arm
      -- Drained teardown: destination-less (#dst:0) beats natural.
      { 'jid: 142 priority:0 steps:2 astar entity:(1 X)         eta:infinite src:(6.00, 10.00, -6.00) #dst:0  open:0    closed:0    idle:"yes. all destinations idle." )', 0, 'drained', true },
   }
   for i, case in ipairs(cases) do
      local got, idle_flag = V086.classify(case[1], case[2])
      assert(got == case[3] and idle_flag == case[4], string.format(
         'v086 selftest case %d: got %s/%s expected %s/%s', i,
         got, tostring(idle_flag), case[3], tostring(case[4])))
   end
   -- Cap boundary: one step below the cap must NOT classify as cap.
   assert(V086.classify(string.format(base, 511, 80, 511, ACTIVE_IDLE_TEXT), 512)
      == 'work_left', 'v086 selftest: cap boundary leaked')
end

local function _install()
   _selftest()

   local AS = radiant.mods.require('stonehearth.components.pathfinder.astar_search')
   assert(type(AS) == 'table', 'AStarSearch saknas')
   assert(type(AS._on_exhausted) == 'function', '_on_exhausted saknas')
   assert(rawget(AS, '_sperf_v086') == nil, 'already censused')
   local d = debug.getinfo(AS._on_exhausted, 'S')
   assert(d.short_src:find('aoc/patches/', 1, true)
      or (d.short_src:find('astar_search', 1, true)
          and d.linedefined == 144 and d.lastlinedefined == 155),
      '_on_exhausted okand agare: ' .. tostring(d.short_src))
   AS._sperf_v086 = true

   local cap = radiant.util.get_config('f53_max_steps', 0)
   if type(cap) ~= 'number' or cap <= 0 then
      cap = 0
   end

   local old = AS._on_exhausted
   AS._on_exhausted = function(self, ...)
      _c.teardowns = _c.teardowns + 1
      local okP = pcall(function()
         local pf = self._pathfinder
         if pf == nil then
            _c.unparsed = _c.unparsed + 1
            return
         end
         local raw = pf:get_progress()
         local cls, idle_flag = V086.classify(raw, cap)
         _c[cls] = _c[cls] + 1
         if idle_flag then
            _c.idle_text = _c.idle_text + 1
         end
         if #_samples < 2 and type(raw) == 'string' then
            _samples[#_samples + 1] = raw
         end
      end)
      if not okP then
         _c.probe_err = _c.probe_err + 1
      end
      return old(self, ...)
   end

   local ticks = 0
   local done = false
   local interval = nil
   interval = radiant.set_realtime_interval('sperf v086 census', 5000, function()
      if done then return end
      ticks = ticks + 1
      local sp = rawget(_G, 'aoc')
      local finished = sp and sp.benchmark_done == true
      if finished or ticks % 12 == 0 then
         log:always('V086CENSUS %s cap=%d teardowns=%d natural=%d cap_hits=%d work_left=%d drained=%d idle_text=%d unparsed=%d probe_err=%d',
            finished and 'FINAL' or 'SUMMARY', cap,
            _c.teardowns, _c.natural, _c.cap, _c.work_left, _c.drained,
            _c.idle_text, _c.unparsed, _c.probe_err)
         if finished then
            for i, s in ipairs(_samples) do
               log:always('V086SAMPLE %d %s', i, s)
            end
         end
      end
      if finished then
         done = true
         if interval then interval:destroy(); interval = nil end
      end
   end)
end

function V086.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v086_census', false) ~= true then
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v086_census %s%s',
      ok and 'INSTALLED (classified pathfinder teardowns, selftest 8/8)' or 'SKIPPED',
      ok and '' or (' err=' .. tostring(err)))
end

return V086
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 15cf302b
