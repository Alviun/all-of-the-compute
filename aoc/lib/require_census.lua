--[[
   V-429 require census (gate v429_census, default OFF).

   The server entry runs 178 top-level requires before it can log
   anything, and a later config SKIP does not reclaim the parse and
   top-level work. The contract's first step is measurement: per-module
   begin/end plus a census of top-level side effects, so that ONLY
   provably side-effect-free gate-off modules may later be moved.

   SEAM. This wraps _host.require, never the global require.
   radiant/lib/env.lua:45-61 resolves relative module names through
   __get_current_module_name(3) -- a debug stack lookup hardcoded to
   level 3, with the source's own comment saying "level 3 is the caller
   of the caller". A wrapper around the global would insert a frame,
   make level 3 point at the wrapper, and resolve every relative path
   against the wrong mod. The host call happens AFTER that lookup
   (:58 then :60), so this seam cannot disturb it.

   WHAT THE NUMBERS MEAN.
   * package.loaded short-circuits cache hits before the host is
     reached (:49-52), so every host call measured here is genuine
     parse-and-execute work, never a hit.
   * env.lua may call the host up to three times for one name
     (relative, full path, radiant.lib fallback -- :60/:65/:70), so a
     failed attempt is a wasted resolution and is counted separately.
   * `self` time is the module's own cost with nested requires
     subtracted, so the tree sums correctly instead of double counting.

   SIDE-EFFECT CENSUS. During the window the census also wraps the
   surfaces a top-level body would use to leave something behind:
   event listeners, realtime timers/intervals, config reads and new
   globals. Each is attributed to the innermost module currently being
   loaded. A module with zero of all four is a candidate for lazy
   loading; anything else is not, and the row says which.

   This module itself is required before the wrap is installed, so its
   own load is deliberately NOT in the numbers.
]]

local RequireCensus = {}

local _started = false
local _mods = {}          -- name -> record
local _order = {}         -- load order
local _stack = {}         -- currently-loading records, innermost last
local _clock, _clock_name = nil, 'none'
-- G-538: `secs` is the SUM OF INCLUSIVE DURATIONS. When A requires B,
-- B is counted inside A's duration and again in its own, so this total
-- is a reproducible call sum -- NEVER elapsed time and never a booked
-- saving. Three separate numbers are reported instead of one:
--   callsum  = sum of inclusive durations (double counts by nesting)
--   selfsum  = sum of (inclusive - children), the true work, no double count
--   elapsed  = independent host timestamps around the whole window
local _totals = { host_calls = 0, resolved = 0, failed = 0, secs = 0 }
local _t_start, _t_end = nil, nil
local _restore = {}
local _selftest = 'not run'   -- positive control for the side-effect hooks
-- Captured at start(). Reporting #_restore would read ZERO, because
-- stop() empties it before the report runs -- a misleading zero of
-- exactly the kind this census exists to prevent.
local _hooks_installed = 0

-- One shape for every record, so a new side-effect class cannot be
-- added to the hooks and silently forgotten in the record.
local function _new_record(name)
   return { name = name, secs = 0, child_secs = 0, calls = 0, failed = 0,
            ev_listen = 0, timers = 0, cfg_reads = 0, globals = 0,
            classes = 0, loggers = 0, registrations = 0 }
end

local function _top()
   return _stack[#_stack]
end

-- Counts direct keys of _G. Cheap enough at this scale and the only
-- way to see a top-level global write without hooking __newindex,
-- which strict-globals already owns.
local function _global_count()
   local n = 0
   for _ in pairs(_G) do n = n + 1 end
   return n
end

local function _bump(field)
   local r = _top()
   if r ~= nil then r[field] = r[field] + 1 end
end

-- Wraps one function on a table and remembers how to put it back.
local function _hook(tbl, key, make)
   if type(tbl) ~= 'table' then return end
   local old = tbl[key]
   if type(old) ~= 'function' then return end
   tbl[key] = make(old)
   _restore[#_restore + 1] = function() tbl[key] = old end
end

function RequireCensus.start()
   if _started then return false, 'already started' end
   local ok, err = pcall(function()
      local host = rawget(_G, '_host')
      assert(host ~= nil and type(host.require) == 'function', '_host.require missing')

      pcall(function()
         local now, name = require('lib.sub_profiler').pick_clock()
         if now then _clock, _clock_name = now, name end
      end)

      -- Side-effect surfaces. Each is attributed to the innermost
      -- module currently loading, so a module that registers a
      -- listener at top level is visible by name.
      _hook(radiant.events, 'listen', function(old)
         return function(...) _bump('ev_listen'); return old(...) end
      end)
      _hook(radiant.events, 'listen_once', function(old)
         return function(...) _bump('ev_listen'); return old(...) end
      end)
      _hook(radiant, 'set_realtime_timer', function(old)
         return function(...) _bump('timers'); return old(...) end
      end)
      _hook(radiant, 'set_realtime_interval', function(old)
         return function(...) _bump('timers'); return old(...) end
      end)
      _hook(radiant.util, 'get_config', function(old)
         return function(...) _bump('cfg_reads'); return old(...) end
      end)
      -- G-538 named three top-level surfaces the first four classes
      -- could not see, all verified in source:
      --   radiant.class / radiant.mixin  (v130_wins.lua:293-294)
      --   logger creation                (several modules)
      --   lib.txn_registry.add           (v326_logargs.lua:171-184)
      -- A module touching any of these is NOT a lazy-loading candidate.
      _hook(radiant, 'class', function(old)
         return function(...) _bump('classes'); return old(...) end
      end)
      _hook(radiant, 'mixin', function(old)
         return function(...) _bump('classes'); return old(...) end
      end)
      _hook(radiant.log, 'create_logger', function(old)
         return function(...) _bump('loggers'); return old(...) end
      end)
      -- The registry is an AOC module, so it has to exist before it can
      -- be hooked. Requiring it here costs one extra load, which is
      -- counted like any other and noted rather than hidden.
      pcall(function()
         local TR = require 'lib.txn_registry'
         _hook(TR, 'add', function(old)
            return function(...) _bump('registrations'); return old(...) end
         end)
      end)

      -- POSITIVE CONTROL. A census that reports "no side effects" is
      -- indistinguishable from a census whose hooks never installed, so
      -- it proves it can detect one before it claims none. A synthetic
      -- record is pushed, each hooked surface is exercised once, and the
      -- counters must move. The record is discarded, so the probe never
      -- appears in the results.
      local probe = _new_record('#selftest')
      _stack[#_stack + 1] = probe
      pcall(function() radiant.util.get_config('v429_selftest_probe', false) end)
      local listener
      pcall(function()
         listener = radiant.events.listen_once(radiant, 'aoc:v429:selftest', function() end)
      end)
      pcall(function() radiant.class() end)
      _stack[#_stack] = nil
      pcall(function() if listener and listener.destroy then listener:destroy() end end)
      _selftest = (probe.cfg_reads >= 1 and probe.ev_listen >= 1 and probe.classes >= 1)
         and 'pass'
         or ('FAIL(cfg=' .. probe.cfg_reads .. ' ev=' .. probe.ev_listen
             .. ' cls=' .. probe.classes .. ')')

      -- Independent elapsed baseline, taken AFTER hooking so it brackets
      -- exactly the same window the wrap sees.
      _t_start = _clock and _clock() or nil

      local old_require = host.require
      _restore[#_restore + 1] = function() host.require = old_require end
      host.require = function(self, name)
         local rec = _mods[name]
         if rec == nil then
            rec = _new_record(name)
            _mods[name] = rec
            _order[#_order + 1] = rec
         end
         rec.calls = rec.calls + 1

         local g0 = _global_count()
         _stack[#_stack + 1] = rec
         local t0 = _clock and _clock() or nil
         local r = old_require(self, name)
         local d = (t0 ~= nil) and (_clock() - t0) or 0
         _stack[#_stack] = nil

         rec.secs = rec.secs + d
         rec.globals = rec.globals + (_global_count() - g0)
         -- Charge this module's total to its parent's child time, so
         -- the parent's self time excludes it.
         local parent = _top()
         if parent ~= nil then parent.child_secs = parent.child_secs + d end

         _totals.host_calls = _totals.host_calls + 1
         _totals.secs = _totals.secs + d
         if r then
            _totals.resolved = _totals.resolved + 1
         else
            _totals.failed = _totals.failed + 1
            rec.failed = rec.failed + 1
         end
         return r
      end
   end)
   if not ok then
      RequireCensus.stop()
      return false, tostring(err)
   end
   _hooks_installed = #_restore
   _started = true
   return true
end

-- Puts every wrapped surface back. Called before reporting so the
-- census can never outlive the load window it was built to measure.
function RequireCensus.stop()
   for i = #_restore, 1, -1 do
      pcall(_restore[i])
      _restore[i] = nil
   end
   _started = false
end

local function _us(s) return math.floor(s * 1000000 + 0.5) end

-- top_n = how many of the slowest modules to name individually; pass 0
-- for every module, which is what an auditable cold log needs.
function RequireCensus.report(log, top_n, tag)
   top_n = top_n or 15
   tag = tag or 'server'
   _t_end = _clock and _clock() or nil

   -- THREE numbers, never one (G-538).
   --   callsum : sum of inclusive durations; nesting DOUBLE COUNTS it
   --   selfsum : sum of (inclusive - children); true work, counted once
   --   elapsed : independent host timestamps bracketing the window
   -- Only `elapsed` is wall; none of them is a booked saving, because a
   -- default-on module still has to load before its installer runs.
   local selfsum = 0
   for _, r in ipairs(_order) do selfsum = selfsum + (r.secs - r.child_secs) end
   local elapsed = (_t_start and _t_end) and (_t_end - _t_start) or -1

   log:always('V429CENSUS window tag=%s host_calls=%d resolved=%d failed=%d modules=%d clock=%s elapsed_us=%d selfsum_us=%d callsum_us=%d hooks=%d selftest=%s',
      tag, _totals.host_calls, _totals.resolved, _totals.failed,
      #_order, _clock_name,
      (elapsed >= 0) and _us(elapsed) or -1,
      _us(selfsum), _us(_totals.secs), _hooks_installed, _selftest)

   -- G-538: "pure" was too strong a word. This counts SEVEN
   -- instrumented classes and nothing else -- a module with zero here
   -- is a lazy-loading CANDIDATE, not a proven side-effect-free module.
   -- Anything the census does not hook is still invisible to it.
   local clean, dirty = 0, 0
   local ev, tm, cfg, gl, cls, lg, reg = 0, 0, 0, 0, 0, 0, 0
   for _, r in ipairs(_order) do
      local n = r.ev_listen + r.timers + r.cfg_reads + r.globals
              + r.classes + r.loggers + r.registrations
      if n > 0 then dirty = dirty + 1 else clean = clean + 1 end
      ev = ev + r.ev_listen;  tm = tm + r.timers
      cfg = cfg + r.cfg_reads; gl = gl + r.globals
      cls = cls + r.classes;  lg = lg + r.loggers
      reg = reg + r.registrations
   end
   log:always('V429CENSUS instrumented tag=%s classes_checked=7 zero_in_all=%d nonzero_in_any=%d listeners=%d timers=%d config_reads=%d new_globals=%d classes=%d loggers=%d registrations=%d',
      tag, clean, dirty, ev, tm, cfg, gl, cls, lg, reg)

   local sorted = {}
   for i, r in ipairs(_order) do sorted[i] = r end
   table.sort(sorted, function(a, b)
      return (a.secs - a.child_secs) > (b.secs - b.child_secs)
   end)
   local n = (top_n > 0) and math.min(top_n, #sorted) or #sorted
   for i = 1, n do
      local r = sorted[i]
      log:always('V429CENSUS   %s #%d %s self_us=%d incl_us=%d calls=%d listeners=%d timers=%d config=%d globals=%d classes=%d loggers=%d registrations=%d',
         tag, i, r.name, _us(r.secs - r.child_secs), _us(r.secs), r.calls,
         r.ev_listen, r.timers, r.cfg_reads, r.globals,
         r.classes, r.loggers, r.registrations)
   end
end

return RequireCensus
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 66e73cc2
