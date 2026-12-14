--[[
   V452FIX (gate v452_fix, DEFAULT ON -- R-452/FIX per G-680; explicit
   false disables). FindPathToEntity's
   solved/exhausted terminals belong to a specific _start_pathfinder
   ATTEMPT, but stock guards only `self._thinking`: a terminal from a
   superseded attempt (position-restart or think-cycle churn) can still
   clear/replace the CURRENT attempt's output, destroy its handles via
   _cleanup, or bump the shared backoff counter. This gate gives every
   attempt a monotonic token bound to the exact AI object; stale
   terminals return WITHOUT touching the current handle, destination,
   backoff or output. Fresh terminals run the stock body verbatim.

   Seam: full replica of stock _start_pathfinder (:59-114; no ACE
   override exists for this action; V-130/K6 own the pathfinder
   COMPONENT seam, not this action). Unknown shape falls back to stock.
]]

local V452 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v452'))
local _installed = false

local _c = { starts = 0, stale_success = 0, stale_exhausted = 0,
             stopped_success = 0, stopped_exhausted = 0, dual_terminal = 0,
             texts_built = 0, texts_skipped = 0 }
V452.counters = _c

-- V-1141 (gate v1141_fix, default on; kill switch false): stock builds the text "found solution: from(<start>) to
-- (<the whole path>) (count:N)" for every search that finds a path (:68-73): a string.format and two tostring, a
-- spam log row and ai:set_debug_progress. Only the AI inspector and a spam-level log read it; in four server-thread
-- captures the function was 1.3-2.5 % of the thread's work, half of that in the Lua VM (2026-11-14). The text is
-- built when it has a reader: the action was asked for its debug info (stock get_debug_info :116-120 sets
-- _debugging_enabled) or its logger writes spam rows. Without one the short text goes to set_debug_progress and no
-- log row is written. V-784's remembered-path terminal (_fpe_solved) asks the same question.
V452.lean_text = true
local SPAM = radiant.log.SPAM or 9   -- radiant/modules/log.lua:8
function V452.text_wanted(self)
   if not V452.lean_text then return true end
   if self._debugging_enabled then return true end
   local l = self._log
   if l ~= nil and l.is_enabled ~= nil and l:is_enabled(SPAM) then return true end
   return false
end
V452.SHORT_TEXT = 'found solution'

local SHAPE = { src = 'find_path_to_entity', from = 59, to = 114 }

local function _shape_ok(fn)
   local ok, d = pcall(debug.getinfo, fn, 'S')
   return ok and d and type(d.source) == 'string'
      and d.source:find(SHAPE.src, 1, true) ~= nil
      and d.source:find('stonehearth_ace', 1, true) == nil
      and d.linedefined == SHAPE.from
      and d.lastlinedefined == SHAPE.to
end

local function _install()
   local A = radiant.mods.require('stonehearth.ai.actions.find_path_to_entity')
   assert(type(A) == 'table', 'FindPathToEntity saknas')
   A = A._base_action or A
   assert(rawget(A, '_sperf_v452') == nil, 'already wrapped')
   local old = A._start_pathfinder
   assert(type(old) == 'function', '_start_pathfinder saknas')
   assert(_shape_ok(old), '_start_pathfinder matchar inte fryst stock-shape 59-114')
   A._sperf_v452 = true

   -- Stock :59-114 verbatim except the token ownership in the two
   -- terminal closures.
   A._start_pathfinder = function(self, ai)
      assert(self._location)
      assert(self._destination)
      _c.starts = _c.starts + 1
      self._sperf_v452_gen = (self._sperf_v452_gen or 0) + 1
      local token = self._sperf_v452_gen

      -- G-679 p3: terminal-once means ONE terminal per attempt. Both
      -- closures must hold current token, exact AI, live thinking AND
      -- an unconsumed attempt before mutating anything (a queued
      -- exhausted after stop_thinking used to reach the backoff).
      local consumed = false
      local function _own()
         if self._sperf_v452_gen ~= token or not rawequal(ai, self._ai) then
            return false, 'stale'
         end
         if not self._thinking then
            return false, 'stopped'
         end
         if consumed then
            _c.dual_terminal = _c.dual_terminal + 1
            return false, 'consumed'
         end
         consumed = true
         return true
      end

      local on_success = function (path)
         local okOwn, why = _own()
         if not okOwn then
            if why == 'stale' then _c.stale_success = _c.stale_success + 1
            elseif why == 'stopped' then _c.stopped_success = _c.stopped_success + 1 end
            return
         end
         self._search_exhausted_count = 0
         if V452.text_wanted(self) then
            _c.texts_built = _c.texts_built + 1
            local msg = string.format('found solution: from(%s) to (%s) (count:%d)',
                                       tostring(path:get_start_point()),
                                       tostring(path),
                                       self._search_exhausted_count)
            self._log:spam(msg)
            ai:set_debug_progress(msg)
         else
            -- V-1141: nobody reads the long text
            _c.texts_skipped = _c.texts_skipped + 1
            ai:set_debug_progress(V452.SHORT_TEXT)
         end

         self._log:debug('calling cleanup from success fn')
         self:_cleanup()
         self._destination = nil

         if self._ready then
            ai:clear_think_output()
         end
         ai:set_think_output({ path = path })
      end

      local on_exhausted = function()
         local okOwn, why = _own()
         if not okOwn then
            if why == 'stale' then _c.stale_exhausted = _c.stale_exhausted + 1
            elseif why == 'stopped' then _c.stopped_exhausted = _c.stopped_exhausted + 1 end
            return
         end
         self._search_exhausted_count = self._search_exhausted_count + 1
         ai:set_debug_progress(string.format('search exhausted (count:%d)!', self._search_exhausted_count))
         ai:reject('search exhausted looking for entity!')
      end

      if not self._destination:is_valid() then
         on_exhausted()
         return
      end

      self._ai:set_debug_progress('starting pathfinder')

      self._log:detail('starting pathfinder to %s', self._destination)
      self._pathfinder = self._entity:add_component('stonehearth:pathfinder')
                                       :find_path_to_entity(self._location,
                                                            self._destination,
                                                            on_success,
                                                            on_exhausted)
      self:_start_debug_timer()

      if not self._is_future then
         self._position_trace = radiant.entities.trace_grid_location(self._entity, 'path restart')
                                                   :on_changed(function()
                                                      self:_on_position_changed(ai)
                                                   end)
      end
   end
end

local function _row(tag)
   log:always('V452FIX %s starts=%d stale_success=%d stale_exhausted=%d stopped_s=%d stopped_e=%d dual=%d texts_built=%d texts_skipped=%d',
      tag, _c.starts, _c.stale_success, _c.stale_exhausted,
      _c.stopped_success, _c.stopped_exhausted, _c.dual_terminal, _c.texts_built, _c.texts_skipped)
end

function V452.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   -- G-679 p3: default ON once the extended cell is green; explicit
   -- false still disables.
   if radiant.util.get_config('v452_fix', true) == false then
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v452_fix %s',
      ok and 'INSTALLED (terminal-once tokenagarskap for FindPathToEntity)'
         or ('SKIPPED err=' .. tostring(err)))
   if not ok then
      log:always('PATCH v1141_fix SKIPPED err=v452_fix is not installed')
      return
   end
   V452.lean_text = radiant.util.get_config('v1141_fix', true) ~= false
   log:always('PATCH v1141_fix %s', V452.lean_text
      and 'INSTALLED (inside v452: the "found solution" text of a path search is built only when the AI inspector or a spam-level log reads it)'
      or 'SKIPPED (kill switch mods.aoc.v1141_fix=false: the text is built for every found path)')
   _row('SUMMARY')
   if radiant.util.get_config('benchmark', false) == true then
      radiant.events.listen_once(radiant, 'aoc:benchmark:complete', function()
         pcall(function() _row('FINAL') end)
      end)
   end
end

return V452
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 21eec640
