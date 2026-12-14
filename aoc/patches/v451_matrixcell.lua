--[[
   V451MATRIXCELL (gate v451_matrixcell, default OFF -- G-664 p7
   lifecycle/output-parity observer, design in
   research/V451_G664_MATRIX_PLAN.md). Observer-only: wraps the four
   teardown/parity surfaces of the live ACE FabricateChunk body and
   counts invariant violations; it never changes behavior.

   Invariants under v451_fix (all counters must end at 0):
   - retry_seen: a `_retry_timer` observed before stop_thinking's
     teardown -- the fix never creates one, so any hit means a foreign
     retry path is alive.
   - st_leaks / stop_leaks: a finder handle, timer, or permit listener
     that survived stock's own teardown (ACE :120-133 / :135-160).
   - permit_args_bad: remember_permit called with a malformed
     chunk/path/location tuple (output parity for the permit/path
     fields; chunk/building/worker are bound by R203).

   Requires v451_fix installed first (ordered install list); meaningless
   without it, so a missing fix sentinel is a loud SKIP.
]]

local V451MTX = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v451mtx'))
local _installed = false

local _m = { st_calls = 0, st_leaks = 0, retry_seen = 0,
             stop_calls = 0, stop_leaks = 0,
             permits = 0, permit_args_bad = 0,
             starts = 0, start_no_listener = 0 }
V451MTX.counters = _m

-- Frozen ACE spans (fabricate_chunk_action.lua). R196 lesson: stock
-- ships the same filename -- bind the MOD PATH, never just the name.
local SPANS = {
   stop_thinking = { from = 120, to = 133 },
   stop = { from = 135, to = 160 },
   start = { from = 108, to = 118 },
   remember_permit = { from = 102, to = 106 },
}

local function _shape_ok(fn, span)
   local ok, d = pcall(debug.getinfo, fn, 'S')
   return ok and d and type(d.source) == 'string'
      and d.source:find('stonehearth_ace', 1, true) ~= nil
      and d.source:find('fabricate_chunk_action', 1, true) ~= nil
      and d.linedefined == span.from
      and d.lastlinedefined == span.to
end

local function _install()
   local factory = radiant.mods.require('stonehearth.ai.actions.fabrication.fabricate_chunk_action')
   assert(type(factory) == 'table', 'FabricateChunk saknas')
   local A = factory._base_action or factory
   assert(type(A) == 'table', 'FabricateChunk basklass saknas')
   assert(rawget(A, '_sperf_v451f') == true,
      'v451_fix ej installerad -- observern kraver fixens seam')
   assert(rawget(A, '_sperf_v451mtx') == nil, 'already wrapped')
   for name, span in pairs(SPANS) do
      local fn = A[name]
      assert(type(fn) == 'function', name .. ' saknas')
      assert(_shape_ok(fn, span),
         name .. ' matchar inte fryst ACE-shape ' .. span.from .. '-' .. span.to)
   end
   A._sperf_v451mtx = true

   local old_st = A.stop_thinking
   A.stop_thinking = function(self, ai, entity, args)
      _m.st_calls = _m.st_calls + 1
      if self._retry_timer ~= nil then
         _m.retry_seen = _m.retry_seen + 1
      end
      old_st(self, ai, entity, args)
      if self._chunk_if ~= nil or self._retry_timer ~= nil
         or self._failsafe_timer ~= nil then
         _m.st_leaks = _m.st_leaks + 1
      end
   end

   local old_stop = A.stop
   A.stop = function(self, ai, entity, args)
      _m.stop_calls = _m.stop_calls + 1
      old_stop(self, ai, entity, args)
      if self._revoked_permit ~= nil or self._retry_timer ~= nil
         or self._failsafe_timer ~= nil then
         _m.stop_leaks = _m.stop_leaks + 1
      end
   end

   local old_rp = A.remember_permit
   A.remember_permit = function(self, chunk, chunk_path_length, item_path_length, location)
      _m.permits = _m.permits + 1
      local okA = pcall(function()
         assert(chunk ~= nil and chunk:is_valid())
         assert(type(chunk_path_length) == 'number')
         assert(type(item_path_length) == 'number')
         assert(location ~= nil and type(location.x) == 'number')
      end)
      if not okA then
         _m.permit_args_bad = _m.permit_args_bad + 1
      end
      return old_rp(self, chunk, chunk_path_length, item_path_length, location)
   end

   local old_start = A.start
   A.start = function(self, ai, entity, args)
      _m.starts = _m.starts + 1
      -- ai:abort() unwinds on a failed permit; the listener check below
      -- then never runs, which is correct -- an aborted start owns no
      -- listener.
      old_start(self, ai, entity, args)
      if self._revoked_permit == nil then
         _m.start_no_listener = _m.start_no_listener + 1
      end
   end
end

local function _row(tag)
   log:always('V451MTX %s st_calls=%d retry_seen=%d st_leaks=%d stop_calls=%d stop_leaks=%d permits=%d permit_args_bad=%d starts=%d start_no_listener=%d',
      tag, _m.st_calls, _m.retry_seen, _m.st_leaks, _m.stop_calls,
      _m.stop_leaks, _m.permits, _m.permit_args_bad, _m.starts,
      _m.start_no_listener)
end

function V451MTX.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v451_matrixcell', false) ~= true then
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v451_matrixcell %s',
      ok and 'INSTALLED (lifecycle/parity-observer pa FabricateChunk)'
         or ('SKIPPED err=' .. tostring(err)))
   if not ok then
      return
   end
   _row('SUMMARY')
   if radiant.util.get_config('benchmark', false) == true then
      radiant.events.listen_once(radiant, 'aoc:benchmark:complete', function()
         pcall(function() _row('FINAL') end)
      end)
   end
end

return V451MTX
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 2b43b0a6
