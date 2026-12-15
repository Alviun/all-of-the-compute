--[[
   V-933 Builders give up a stuck plan sooner (gate v933_fix; kill switch mods.aoc.v933_fix=false; SP only via
   lib.mp_gate).

   Defect (build world census part 5, 2026-11-01): a builder's chunk search (ACE fabricate_chunk_action.lua:67-71, in
   V-451's replica as V451FIX.failsafe_ms) and its fixture placement (ACE build_item_type_on_structure.lua:159-164)
   arm a 5 s REALTIME failsafe when they hand an offer to the rest of their plan; if the plan has not started by then,
   the offer is rejected and the next one tried. In a leg every successful chunk start came within 250 ms of its offer
   (2 370 of 2 370) and 137 of 138 fixture starts within 2 s; the 38 + 61 failsafes were plans that would never
   start (an item no one can reach, a path that is never found). Each held its builder 5 s of real time, which at game
   speed 4 is about 37 game minutes (at speed 1 about 9).

   Fix: the chunk failsafe becomes 1000 ms and the fixture failsafe 2000 ms. Chunks: V451FIX.failsafe_ms (the replica's
   own timer). Fixtures: a pass-through on ACE's BuildItemTypeOnStructure._try_next_entry that, for the duration of that
   call only, gives radiant.set_realtime_timer a 2000 ms delay for exactly the timer named 'place_item_type_2 failsafe'
   with ACE's 5000; every other timer, and the body itself, is untouched. The method it wraps is ACE's body or V-450's
   post-call wrapper around it (v450_fix.lua:121-150, sentinel _sperf_v450; it arms no timer of its own), which is the
   default composition. MP and any other shape keep ACE's 5 s.
]]

local MPGate = require 'lib.mp_gate'

local V933 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v933'))
local _installed = false
local _active = false
local _c = { fix_calls = 0, fix_shortened = 0, mp = 0 }
V933.counters = _c
V933.CHUNK_MS = 1000
V933.FIXTURE_MS = 2000
local FIX_REASON, FIX_ACE_MS = 'place_item_type_2 failsafe', 5000
local FILE = 'stonehearth_ace/ai/actions/build_item_type_on_structure'
local V450_FILE = 'patches/v450_fix'

-- 'ace' for ACE's body (117-181), 'v450' for V-450's wrapper around it (121-150 with its sentinel), else nil
function V933._shape(A, fn)
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source):gsub('\\', '/')
   if src:find(FILE, 1, true) and d.linedefined == 117 and (d.lastlinedefined == 181 or d.lastlinedefined == 179) then return 'ace' end   -- 179: ACE 0.9.6.23b
   if rawget(A, '_sperf_v450') == true and src:find(V450_FILE, 1, true) and d.linedefined == 121 and d.lastlinedefined == 150 then
      return 'v450'
   end
   return nil, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined)
end

function V933._wrap_fixture(old)
   return function(self, ai, entity, ...)
      if not _active or MPGate.latched() then
         if MPGate.latched() then _c.mp = _c.mp + 1 end
         return old(self, ai, entity, ...)
      end
      _c.fix_calls = _c.fix_calls + 1
      local real = radiant.set_realtime_timer
      radiant.set_realtime_timer = function(reason, ms, fn, ...)
         if reason == FIX_REASON and ms == FIX_ACE_MS then
            _c.fix_shortened = _c.fix_shortened + 1
            ms = V933.FIXTURE_MS
         end
         return real(reason, ms, fn, ...)
      end
      local ok, r = pcall(old, self, ai, entity, ...)
      radiant.set_realtime_timer = real
      if not ok then error(r, 0) end
      return r
   end
end

local function _install()
   local factory = radiant.mods.require('stonehearth_ace.ai.actions.build_item_type_on_structure')
   local A = type(factory) == 'table' and (factory._base_action or factory)
   assert(type(A) == 'table', 'BuildItemTypeOnStructure missing')
   assert(rawget(A, '_aoc_v933') == nil, 'already patched')
   local old = A._try_next_entry
   assert(type(old) == 'function', '_try_next_entry missing')
   local shape, where = V933._shape(A, old)
   assert(shape, '_try_next_entry is neither ACE nor V-450 over ACE: ' .. tostring(where))
   V933.over = shape
   local F = require('patches.v451_fix')
   assert(type(F.failsafe_ms) == 'number' and F.v921_hook_ready == true, 'v451_fix replica not installed')
   rawset(A, '_aoc_v933', true)
   rawset(A, '_try_next_entry', V933._wrap_fixture(old))
   V933._chunk_before = F.failsafe_ms
   F.failsafe_ms = V933.CHUNK_MS
end

function V933.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v933_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   -- default off (c18 2026-11-01): a dead plan is offered again at once, so a shorter failsafe only repeats it faster
   -- (537 chunk failsafes in 1 s against 43 in 5 s per leg) and the batch was not finished sooner (47.0/47.5 h vs 47.5)
   if radiant.util.get_config('v933_fix', false) ~= true then
      log:always('PATCH v933_fix SKIPPED (default off: refuted in the build world; mods.aoc.v933_fix=true turns it on)')
      return
   end
   if MPGate.latched() then
      log:always('PATCH v933_fix SKIPPED (multiplayer session: ACE failsafes)')
      return
   end
   local ok, err = pcall(_install)
   if ok then _active = true end
   log:always('PATCH v933_fix %s', ok and ('INSTALLED (chunk failsafe %d ms, fixture failsafe %d ms instead of 5000 realtime; over %s; MP keeps ACE)'):format(V933.CHUNK_MS, V933.FIXTURE_MS, tostring(V933.over))
      or ('SKIPPED err=' .. tostring(err)))
   if ok then
      pcall(function() require('lib.perf_counters').register('v933', _c) end)
      -- MP opened mid-session: ACE's chunk failsafe again (the fixture wrapper checks per call)
      pcall(function() MPGate.subscribe('v933', function() require('patches.v451_fix').failsafe_ms = V933._chunk_before or 5000 end) end)
   end
end

V933._set_active = function(on) _active = on == true end

return V933
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file e1607f76
