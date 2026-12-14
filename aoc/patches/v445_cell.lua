--[[
   V-445 pure source cell (gate v445_cell, default OFF; G-589's
   closure matrix, the no-world arms). Runs at client required_loaded
   on synthetic instances -- no weather, no terrain, no effects.

   Install order law: this module installs BEFORE v445_midnight and
   captures every class's RAW _update_time, so the red stock control
   (unreachable deadline over midnight) is proven against the
   original body while the candidate arms run the wrapped one.

   Per class it drives a synthetic instance (metatable lookup into
   the live class; instance-level stubs shadow the spawn bodies) and
   asserts exact old-body call counts, deadline placement inside the
   RNG interval, retry resumption over the wrap, offset bookkeeping
   for two successive wraps, and the four negative time arms. Meteor
   additionally asserts that destroy/spawn receive the MONOTONIC
   value (anchor expirations stay comparable over midnight) and that
   its deadline always advances.
]]

local V445Cell = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v445cell'))
local _installed = false

local _raw = {}   -- name -> raw _update_time captured pre-fix
local _foreign_mode = false

local _TARGETS = {
   { path = 'stonehearth.data.weather.windy.windy_renderer', name = 'windy', stub = '_try_spawn_gust', imin = 4, imax = 8 },
   { path = 'stonehearth_ace.data.weather.windy_chilly.windy_chilly_renderer', name = 'windy_chilly', stub = '_try_spawn_gust', imin = 3, imax = 6 },
   { path = 'stonehearth_ace.data.weather.windy_springtime.windy_springtime_renderer', name = 'windy_springtime', stub = '_try_spawn_gust', imin = 3, imax = 6 },
   { path = 'stonehearth_ace.data.weather.under_siege.under_siege_renderer', name = 'under_siege', stub = '_try_spawn_gust', imin = 3, imax = 6 },
   { path = 'stonehearth_ace.data.weather.sandy_drifts.sandy_drifts_renderer', name = 'sandy_drifts', stub = '_try_spawn_drift', imin = 1, imax = 3 },
   { path = 'stonehearth_ace.data.weather.snow.snow_drifts_renderer', name = 'snow_drifts', stub = '_try_spawn_drift', imin = 1, imax = 3 },
   { path = 'stonehearth_ace.data.weather.event_meteor_shower.event_meteor_shower_renderer', name = 'meteor_shower', stub = nil, imin = 1, imax = 10 },
}

local SPD = 86400
local SPH = 3600
local SPM = 60

local function _sha()
   return tostring(radiant.util.get_config('v445_sha', 'nosha'))
end

-- Synthetic instance whose stubs record calls and answer per script.
local function _mk(cls, t)
   local inst = setmetatable({}, { __index = cls })
   inst:initialize()
   local rec = { calls = 0, results = {}, destroy_nows = {}, spawn_nows = {} }
   if t.stub then
      inst[t.stub] = function(self)
         rec.calls = rec.calls + 1
         local r = rec.results[rec.calls]
         if r == nil then r = true end
         return r
      end
   else
      inst._destroy_anchors = function(self, now)
         rec.destroy_nows[#rec.destroy_nows + 1] = now
      end
      inst._try_spawn_shooting_star = function(self, now)
         rec.calls = rec.calls + 1
         rec.spawn_nows[#rec.spawn_nows + 1] = now
      end
   end
   return inst, rec
end

local function _assert_deadline(inst, base, t, ctx)
   local lo = base + t.imin * SPM
   local hi = base + t.imax * SPM
   assert(inst._next_spawn_time >= lo and inst._next_spawn_time <= hi,
      string.format('%s: deadline %s utanfor [%d,%d]', ctx,
         tostring(inst._next_spawn_time), lo, hi))
end

local function _run_class(cls, t, fix_on)
   -- ARM R (red, raw body): deadline crossing midnight is unreachable.
   local raw = _raw[t.name]
   assert(type(raw) == 'function', 'ra kropp saknas')
   do
      local inst, rec = _mk(cls, t)
      inst._next_spawn_time = 86000
      raw(inst, 86390)                  -- due at 23:59:50, success
      assert(rec.calls == 1, 'rod: kropp ej kallad')
      _assert_deadline(inst, 86390, t, 'rod')
      local d = inst._next_spawn_time
      assert(d > SPD, 'rod: deadline korsar inte midnatt')
      raw(inst, 5)                      -- 00:00:05: stock resets now
      raw(inst, 100)
      raw(inst, 3599)
      assert(rec.calls == 1, 'rod: kroppen kallades trots wrappad klocka')
      assert(inst._next_spawn_time == d, 'rod: deadline rord')
   end
   -- ARM R2 (red, raw): due failed placement at 23:59 stops over wrap.
   if t.stub then
      local inst, rec = _mk(cls, t)
      inst._next_spawn_time = 86000
      rec.results[1] = false
      raw(inst, 86340)                  -- due, placement fails
      assert(rec.calls == 1 and inst._next_spawn_time == 86000,
         'rod2: fail-gren fel')
      raw(inst, 10)                     -- after wrap: 10 < 86000
      assert(rec.calls == 1, 'rod2: retry overlevde wrappen i stock')
   end

   if not fix_on then return 2 end      -- only red arms provable

   local wrapped = cls._update_time
   -- ARM C1: candidate resumes the exact deadline over the wrap.
   do
      local inst, rec = _mk(cls, t)
      inst._next_spawn_time = 86000
      wrapped(inst, 86390)
      assert(rec.calls == 1, 'C1: kropp ej kallad')
      local d = inst._next_spawn_time
      assert(d > SPD, 'C1: deadline korsar inte midnatt')
      wrapped(inst, 5)                  -- midnight wrap
      assert(inst._aoc_v445_offset == SPD, 'C1: offset ej en dag')
      if 5 + SPD < d then
         assert(rec.calls == 1, 'C1: for tidig due')
      end
      -- Drive forward 10 s at a time; the body must fire at the
      -- FIRST tick whose monotonic value reaches d, never before.
      local fired_at = nil
      for now = 10, 3600, 10 do
         wrapped(inst, now)
         if rec.calls == 2 then fired_at = now break end
         assert(now + SPD < d, string.format('C1: missad due vid %d (deadline %s)', now, tostring(d)))
      end
      assert(fired_at ~= nil, 'C1: aldrig due efter wrap')
      assert(fired_at + SPD >= d and (fired_at - 10) + SPD < d,
         'C1: due vid fel tick')
   end
   -- ARM C2: candidate resumes failed-placement retry over the wrap.
   if t.stub then
      local inst, rec = _mk(cls, t)
      inst._next_spawn_time = 86000
      rec.results[1] = false
      wrapped(inst, 86340)
      assert(rec.calls == 1 and inst._next_spawn_time == 86000, 'C2: fail-gren fel')
      wrapped(inst, 10)                 -- wrap: monotonic 86410 >= 86000
      assert(rec.calls == 2, 'C2: retry ateruppstod inte over wrappen')
   end
   -- ARM C3: two successive wraps accumulate exactly two days.
   do
      local inst = (_mk(cls, t))
      inst._next_spawn_time = math.huge  -- never due; pure clockkeeping
      wrapped(inst, 86000); wrapped(inst, 100)
      assert(inst._aoc_v445_offset == SPD, 'C3: forsta wrappen fel')
      wrapped(inst, 86300); wrapped(inst, 50)
      assert(inst._aoc_v445_offset == 2 * SPD, 'C3: andra wrappen fel')
   end
   -- ARM N: negative time arms -- never invent a day.
   do
      local inst = (_mk(cls, t))
      inst._next_spawn_time = math.huge
      wrapped(inst, 5000); wrapped(inst, 5000)    -- equal timestamp
      assert(inst._aoc_v445_offset == 0, 'N: dag pa lika tid')
      wrapped(inst, 6000)                          -- ordinary forward
      assert(inst._aoc_v445_offset == 0, 'N: dag pa framat')
      wrapped(inst, 200)                           -- non-midnight backward
      assert(inst._aoc_v445_offset == 0, 'N: dag pa debughopp')
      local inst2 = (_mk(cls, t))
      inst2._next_spawn_time = math.huge
      wrapped(inst2, 100)                          -- initialize after midnight
      assert(inst2._aoc_v445_offset == 0, 'N: dag pa sen init')
   end
   -- ARM N2 (G-593 point 1): a real midnight FIRST, then an
   -- ordinary backward jump -- the offset must reset to a fresh
   -- epoch, and the NEXT legitimate wrap counts exactly one day
   -- from zero again.
   do
      local inst = (_mk(cls, t))
      inst._next_spawn_time = math.huge
      wrapped(inst, 86000); wrapped(inst, 100)      -- real midnight
      assert(inst._aoc_v445_offset == SPD, 'N2: forsta wrappen fel')
      wrapped(inst, 5000); wrapped(inst, 200)       -- debug backward
      assert(inst._aoc_v445_offset == 0,
         'N2: offset ej fri efter bakathopp (gammal epok kvar)')
      wrapped(inst, 86200); wrapped(inst, 50)       -- next legit wrap
      assert(inst._aoc_v445_offset == SPD, 'N2: nasta wrap ej en dag fran noll')
   end
   -- ARM M (meteor only): monotonic value reaches destroy/spawn.
   if not t.stub then
      local inst, rec = _mk(cls, t)
      inst._next_spawn_time = 86000
      wrapped(inst, 86390)
      assert(#rec.destroy_nows == 1 and rec.destroy_nows[1] == 86390, 'M: destroy fel arg')
      assert(#rec.spawn_nows == 1 and rec.spawn_nows[1] == 86390, 'M: spawn fel arg')
      local d = inst._next_spawn_time
      assert(d > SPD, 'M: deadline korsar inte midnatt')
      wrapped(inst, 5)
      local fired = false
      for now = 10, 4000, 10 do
         wrapped(inst, now)
         if #rec.spawn_nows == 2 then
            assert(rec.spawn_nows[2] == now + SPD, 'M: spawn ej monoton')
            assert(rec.destroy_nows[#rec.destroy_nows] == now + SPD, 'M: destroy ej monoton')
            fired = true
            break
         end
      end
      assert(fired, 'M: aldrig due efter wrap')
   end
   return t.stub and 7 or 7
end

function V445Cell.capture(ctx)
   -- Called from the entry BEFORE v445_midnight installs.
   if ctx ~= 'client' then return end
   if radiant.util.get_config('v445_cell', false) ~= true then return end
   _foreign_mode = radiant.util.get_config('v445_cell_foreign', false) == true
   for _, t in ipairs(_TARGETS) do
      pcall(function()
         local cls = radiant.mods.require(t.path)
         if type(cls) == 'table' and rawget(cls, '_sperf_v445') == nil then
            _raw[t.name] = cls._update_time
         end
      end)
   end
   if _foreign_mode then
      -- G-593 point 2 arm: a foreign body in a renderer-named file
      -- (this one) replaces windy's _update_time BEFORE the fix; the
      -- exact-suffix owner guard must SKIP that class.
      pcall(function()
         local cls = radiant.mods.require(_TARGETS[1].path)
         cls._update_time = function(self, now) end
         log:always('V445CELL foreign-kropp installerad pa windy (SKIP-armen)')
      end)
   end
end

function V445Cell.install(ctx)
   if _installed or ctx ~= 'client' then
      return
   end
   _installed = true
   if radiant.util.get_config('v445_cell', false) ~= true then
      return
   end
   local fix_on = radiant.util.get_config('v445_fix', true) == true   -- default on since R-445 (G-742)
   local ace_present = rawget(_G, 'stonehearth_ace') ~= nil
   local pass, fail, skip = 0, 0, 0
   if _foreign_mode then
      local okf, errf = pcall(function()
         local cls = radiant.mods.require(_TARGETS[1].path)
         assert(rawget(cls, '_sperf_v445') == nil,
            'fixen wrappade foreign windy-kropp')
      end)
      if okf then
         log:always('V445CELL CLASS PASS foreign_skip arms=1')
         log:always('V445CELL RESULT sha=%s schema=2 foreign=true pass=1 fail=0 skip=0', _sha())
      else
         log:always('V445CELL RESULT sha=%s schema=2 foreign=true pass=0 fail=1 err=%s', _sha(), tostring(errf))
      end
      return
   end
   for _, t in ipairs(_TARGETS) do
      if t.path:find('stonehearth_ace', 1, true) and not ace_present then
         skip = skip + 1
      else
         local ok, err = pcall(function()
            local cls = radiant.mods.require(t.path)
            local arms = _run_class(cls, t, fix_on)
            log:always('V445CELL CLASS PASS %s arms=%d', t.name, arms)
         end)
         if ok then pass = pass + 1
         else
            fail = fail + 1
            log:always('V445CELL CLASS FAIL %s err=%s', t.name, tostring(err))
         end
      end
   end
   log:always('V445CELL RESULT sha=%s schema=2 fix_on=%s pass=%d fail=%d skip=%d',
      _sha(), tostring(fix_on), pass, fail, skip)
end

return V445Cell
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 62f613e8
