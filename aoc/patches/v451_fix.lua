--[[
   V451FIX (gate v451_fix, DEFAULT ON -- G-675 p1 DEFAULT-GO after the
   full G-664 matrix: M1 lifecycle observer all-zero, M2 destroy/fault,
   M3 save/load with ID-bound resume, M4 Ottoman A/A/B/B with zero
   regression beyond noise; explicit v451_fix=false still disables) --
   FabricateChunk's exhaustion retry poll (V-451). Stock destroys the
   native finder on exhaustion and re-creates it on a 2500 ms realtime
   timer, forever, even when nothing changed (~62-78 % of starts are
   retries; 'Finding chunk' churn is 1:1 launches/destroys; Ottoman:
   ~500 retained exhaustions per 10 min instead of retry churn).

   Minimal keep-alive form (bound by the R157-R176 cell matrix):
   the exhausted finder is KEPT -- no destroy, no retry timer, no new
   subscription. The cell proved the retained handle wakes on new
   entities (leg2), lease release (leg3) and topology change (leg6),
   stays silent when nothing changes (leg6b), and never re-exhausts
   (leg4). The found_cb is stock's own closure: its single accept
   consumes it (cell finding 3), the action proceeds, and normal
   teardown (stop_thinking/destroy) destroys the handle exactly as
   stock does. No multi-cycle rearm.

   Seam: full replica of FabricateChunk:_start_item_finder (ACE body,
   frozen span 37-100) with ONE change -- exhausted_cb keeps the
   finder. Everything else (found dedupe, failsafe timer,
   set_think_output payload, finder options) is copied verbatim.
   Unknown shape falls back to stock untouched. Exclusive against
   v451_census (one owner per seam).

   V-1138 (gate v1138_fix, default on; kill switch mods.aoc.v1138_fix=false): one think output per think. The
   action publishes its chunk with ai:set_think_output and may do so once: a second call while the first output is
   out is an engine CHECK (compound_action.cpp:151 "Compound action called set_think_output() multiple times"),
   followed by a failed placeholder and "Trying to abort while already aborting" in the same frame
   (cells_control_20261114_174240, cells_fix_20261111_151726). The search behind the action can come back after the
   chunk was published: its exhausted callback stays registered, and the item search is shared by the entity's
   actions with the same filter and place, so it runs on while another of them has not accepted. V-921 and V-910
   then start the search again from that exhaustion (their "look again" timers), the cleared _found_chunks lets the
   new search find a chunk, and found_cb publishes a second output. A V-921 restart armed before a kept finder woke
   and published does the same. The shipped retry (:39-55) restarts in the same way. Now the action remembers
   that its output is out (until the failsafe clears it or a new think starts): an exhaustion after it changes
   nothing, a pending restart does not run, and a find is taken without publishing again.
]]

local V451FIX = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v451f'))
local _installed = false

local _c = { starts = 0, exhaust_keepalive = 0, post_exhaust_wakes = 0,
             second_finds = 0, exhausted_after_output = 0, restarts_skipped = 0, v1138_delivered = 0 }
V451FIX.counters = _c   -- read by the activation cell's oracle
V451FIX.failsafe_ms = 5000   -- V-915 (see FAILSAFE_TIMEOUT below)
V451FIX.one_output = true    -- V-1138 (v1138_fix), read at install
V451FIX._cell_active = false

-- G-667 p4/G-668 p4: per-building wake attribution runs only inside an
-- explicit bounded capture window owned by the activation cell. The
-- 'benchmark' gate alone never arms it, and outside the window the map
-- does not exist -- an unbounded per-building-id table must never ride
-- along in product form. Both calls are idempotent.
local _capture = false

function V451FIX.begin_wake_capture()
   _capture = true
   _c.wake_buildings = {}
end

function V451FIX.end_wake_capture()
   _capture = false
   _c.wake_buildings = nil
end

local SHAPE = { src = 'fabricate_chunk_action', from = 37, to = 100 }

-- The live body's constant (ACE and stock fabricate_chunk_action.lua:12): FAILSAFE_TIMEOUT = 5000 ms. V-915: this
-- replica carried 15000 until 0.95 (a builder whose chunk could not go ahead, e.g. its material not yet banked,
-- waited 15 s of real time before trying another); mods.aoc.v915_fix=false keeps that old value.
local FAILSAFE_TIMEOUT = 5000
local FAILSAFE_TIMEOUT_V451 = 15000

local function _shape_ok(fn)
   -- R196 lesson: stock and ACE ship files with the SAME name and the
   -- SAME span; the live body is ACE's (think_output carries
   -- `building`, which the compound placeholder __call.building
   -- requires). Bind the MOD PATH, not just the filename substring.
   local ok, d = pcall(debug.getinfo, fn, 'S')
   return ok and d and type(d.source) == 'string'
      and d.source:find('stonehearth_ace', 1, true) ~= nil
      and d.source:find(SHAPE.src, 1, true) ~= nil
      and d.linedefined == SHAPE.from
      and d.lastlinedefined == SHAPE.to
end

-- V-921 lives in this replica's found_cb (one owner per seam); its module decides, this body only asks
local _v921_mod = false
local function _v921()
   if _v921_mod == false then
      local ok, m = pcall(function()
         local mm = require 'patches.v921_teardownfirst'   -- not a tail call: env.lua resolves the requiring module from this frame
         return mm
      end)
      _v921_mod = ok and m or nil
   end
   return _v921_mod
end

-- V-910's far-run rule lives here too (its own gate v910_far_fix): its module decides, this body only asks
local _v910_mod = false
local function _v910()
   if _v910_mod == false then
      local ok, m = pcall(function()
         local mm = require 'patches.v910_homehouse'   -- not a tail call: env.lua resolves the requiring module from this frame
         return mm
      end)
      _v910_mod = ok and m or nil
   end
   return _v910_mod
end

local function _install()
   local factory = radiant.mods.require('stonehearth.ai.actions.fabrication.fabricate_chunk_action')
   assert(type(factory) == 'table', 'FabricateChunk saknas')
   local A = factory._base_action or factory
   assert(type(A) == 'table', 'FabricateChunk basklass saknas')
   assert(rawget(A, '_sperf_v451') == nil,
      'v451_census aktiv -- fix och census ar exklusiva')
   assert(rawget(A, '_sperf_v451f') == nil, 'already wrapped')
   local old = A._start_item_finder
   assert(type(old) == 'function', '_start_item_finder saknas')
   assert(_shape_ok(old), '_start_item_finder matchar inte fryst shape 37-100')
   -- The replica reads the same constant the stock closure captures;
   -- verify it still exists as a number where we expect its effect.
   A._sperf_v451f = true

   -- ACE fabricate_chunk_action.lua:37-100 verbatim, except the
   -- exhausted_cb: stock's destroy + RETRY_TIMEOUT re-poll is replaced
   -- by keeping the exhausted finder alive (event-driven wake).
   A._start_item_finder = function(self, ai, entity, args)
      _c.starts = _c.starts + 1
      -- V-921 (its own gate v921_fix): a search that may pass nearer chunks to reach a starved scaffolding teardown
      local v921 = _v921() and _v921().begin_search(self) or nil
      local v910 = _v910()
      if v910 then v910.begin_search(self) end
      -- G-664 p6: post-exhaust attribution must be per FINDER
      -- GENERATION, not a global flag -- otherwise ordinary finds on
      -- OTHER action instances count as keep-alive wakes. The closure-
      -- local flag belongs to exactly this start's finder and dies
      -- with it; only the FIRST find after ITS OWN exhaustion counts.
      local this_exhausted = false

      -- V-1138: a start from start_thinking is a new think; a restart of the same think keeps what it published
      local again = rawget(self, '_aoc_v1138_restart') == true
      self._aoc_v1138_restart = nil
      if not again then self._aoc_v1138_out = nil end
      -- the "look again" of V-921 and V-910: not while this think's chunk is published
      local function restart()
         if V451FIX.one_output and rawget(self, '_aoc_v1138_out') then
            _c.restarts_skipped = _c.restarts_skipped + 1
            return
         end
         self._aoc_v1138_restart = true
         self:_start_item_finder(ai, entity, args)
      end

      local exhausted_cb = function()
         if self._chunk_if == nil then
            return
         end
         if V451FIX.one_output and rawget(self, '_aoc_v1138_out') then
            -- V-1138: the published chunk stands; the search ran dry for another of the entity's actions
            _c.exhausted_after_output = _c.exhausted_after_output + 1
            return
         end
         -- KEEP-ALIVE (the one change): the native finder stays
         -- subscribed; new chunks, lease releases and topology
         -- changes wake it (proven R157/R165/R172). No timer.
         -- Stock's retry cleared _found_chunks so a previously seen
         -- chunk can be reconsidered after a failsafe reject; keep
         -- that reconsideration semantic on the exhaust boundary.
         self._found_chunks = {}
         this_exhausted = true
         _c.exhaust_keepalive = _c.exhaust_keepalive + 1
         if v921 then _v921().exhausted(v921, self, restart) end
         -- V-910: a search that passed a chunk in another building looks again later (not when V-921 already restarts it)
         if v910 and not (v921 and v921.skips > 0) then
            v910.exhausted(self, restart)
         end
      end

      local found_cb = function(chunk)
         if V451FIX.one_output and rawget(self, '_aoc_v1138_out') then
            -- V-1138: this think already published a chunk; the find is taken (nothing more is asked of the
            -- search) and nothing is published a second time
            _c.second_finds = _c.second_finds + 1
            if _c.v1138_delivered == 0 and not V451FIX._cell_active then
               _c.v1138_delivered = 1
               pcall(function() log:always('V1138 DELIVERED #1 a chunk search came back to a build action that had already published its chunk; no second think output was set') end)
            end
            return true
         end
         if self._found_chunks[chunk:get_id()] then
            return false
         end
         if v921 and _v921().skip(v921, chunk) then
            return false   -- V-921: the search goes on towards the starved teardown
         end
         if v910 and v910.skip_far(self, entity, chunk) then
            return false   -- V-910: a chunk in another building that the builder would reach too late, or need not go to
         end
         if this_exhausted then
            this_exhausted = false   -- count only the first wake
            _c.post_exhaust_wakes = _c.post_exhaust_wakes + 1
            -- G-666 p4/G-668 p4: per-building attribution (R202: a
            -- single 'latest id' slot is overwritten by ambient
            -- activity) only inside the cell-owned capture window;
            -- outside it the map never exists.
            if _capture then
               pcall(function()
                  local bld = chunk
                     :get_component('stonehearth:build2:chunk')
                     :get_owning_building():get_id()
                  _c.wake_buildings = _c.wake_buildings or {}
                  _c.wake_buildings[bld] = (_c.wake_buildings[bld] or 0) + 1
               end)
            end
         end
         self._found_chunks[chunk:get_id()] = true

         self._failsafe_timer = radiant.set_realtime_timer('fabricate chunk failsafe', V451FIX.failsafe_ms, function()
               self._aoc_v1138_out = nil
               ai:clear_think_output()
               ai:reject('fail safe timeout hit')
            end)

         -- ACE body (:73-82): the owning building rides in
         -- think_output; the compound's __call.building reads it.
         local building = chunk:get_component('stonehearth:build2:chunk'):get_owning_building()

         -- V-1138: marked before the call, so a think that stops and starts again inside it leaves its own state
         self._aoc_v1138_out = true
         ai:set_think_output({
            filter_fn = self._filter_fn,
            owner_player_id = self._work_player_id,
            description = 'fabricate chunks',
            action = self,
            chunk = chunk,
            building = building,
         })

         return true
      end

      if self._chunk_if then
         self._chunk_if:destroy()
      end
      self._chunk_if = entity:add_component('stonehearth:item_finder'):find_reachable_entity_type(
            self._location,
            self._filter_fn,
            found_cb,
            {
               description = 'Finding chunk',
               owner_player_id = args.owner_player_id,
               exhausted_cb = exhausted_cb,
            })
   end
end

local function _row(tag)
   log:always('V451FIX %s starts=%d exhaust_keepalive=%d post_exhaust_wakes=%d',
      tag, _c.starts, _c.exhaust_keepalive, _c.post_exhaust_wakes)
end

function V451FIX.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   -- G-675 p2: default ON; an explicit false still disables (kill
   -- switch preserved).
   if radiant.util.get_config('v451_fix', true) == false then
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v451_fix %s',
      ok and 'INSTALLED (keep-alive exhausted finder; ingen retrytimer)'
         or ('SKIPPED err=' .. tostring(err)))
   if not ok then
      return
   end
   V451FIX.v921_hook_ready = true
   -- V-915: the failsafe of the live body (5 s), not the replica's old 15 s
   if radiant.util.get_config('v915_fix', true) == false then
      V451FIX.failsafe_ms = FAILSAFE_TIMEOUT_V451
      log:always('PATCH v915_fix SKIPPED (kill switch mods.aoc.v915_fix=false; fabricate chunk failsafe %d ms)', FAILSAFE_TIMEOUT_V451)
   else
      log:always('PATCH v915_fix INSTALLED (fabricate chunk failsafe %d ms as ACE and stock, not %d)', FAILSAFE_TIMEOUT, FAILSAFE_TIMEOUT_V451)
   end
   -- V-1138: one think output per think
   V451FIX.one_output = radiant.util.get_config('v1138_fix', true) ~= false
   log:always('PATCH v1138_fix %s', V451FIX.one_output
      and 'INSTALLED (inside v451: a chunk search that comes back after the build action published its chunk does not publish a second one; a pending look-again does not run while the chunk is published)'
      or 'SKIPPED (kill switch mods.aoc.v1138_fix=false)')
   _row('SUMMARY')
   if radiant.util.get_config('benchmark', false) == true then
      radiant.events.listen_once(radiant, 'aoc:benchmark:complete', function()
         pcall(function() _row('FINAL') end)
      end)
   end
end

return V451FIX
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 24a49440
