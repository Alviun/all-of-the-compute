--[[
   V-878 (gate v878_fix, default on; kill switch mods.aoc.v878_fix=false; SP only via lib.mp_gate; Codex G-1223 SP02-H1,
   Alviun 2026-10-30 "gör idna du kan göra ifrån codex"). GetNearbyItems (stonehearth/ai/actions/get_nearby_items_action
   .lua; ACE's fill_input_bin calls it with range 16) assigns its ground and storage subscription handles only after
   find_reachable_entity_type returns (:53-66, :74-87), but ItemSearch replays cached results and an exhausted state
   during the registration (item_search.lua:58-88). With 16 cached results and an already exhausted shared search the
   16th result runs _done_searching and _cleanup inside the replay, the replayed exhausted callback then reaches
   _exhausted_ground_item_finder with _results nil (a script error), and the handle is never returned, so its callbacks
   stay on the shared search. Without the exhausted replay the finished handle is published afterwards (released by a
   later stop), and an ordinary completion returns true after its own cleanup removed the callback, so ItemSearch writes
   its _already_found marker back (:214-216) and keeps the closure until the search retires.

   Fix: start_thinking (:31-66) and _exhausted_ground_item_finder (:68-88) become replicas (spans and body hashes pinned,
   with _add_result, _done_searching, stop_thinking and _cleanup) whose subscriptions belong to a private generation:
   a callback of a retired generation (or after the action's cleanup) does nothing and returns false, a result that
   completes the search returns false when that completion retired its own subscription, the exhausted callbacks run
   only for their live generation, and a handle whose search finished during its own registration is released at once
   instead of being published. A release whose destroy throws is kept and retried at the next _cleanup, never booked as
   released. The 16-result cap, order, rating, filters, lease checks (ItemSearch's) and the storage stage are stock.
   One bounded `V878 DELIVERED #1` the first time a natural search finished inside its own registration.
]]

local MPGate = require 'lib.mp_gate'

local V878 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v878'))
local nlog = require('lib.quiet_log').wrap(radiant.log.create_logger('get_nearby_items'))   -- the stock body's logger
local _installed = false
local _c = { starts = 0, released_at_registration = 0, retired_calls = 0, exhausted_skipped = 0, marker_kept_out = 0,
             release_err = 0, retried = 0, cell_released = 0, mp = 0, delivered = 0 }
V878.counters = _c
V878._cell_active = false

local CLASS = 'stonehearth.ai.actions.get_nearby_items_action'
local SRC = 'ai/actions/get_nearby_items_action.lua'
-- stonehearth release-949: span and string.dump body hash (V-630's body_hash form)
local PINS = {
   start_thinking = { 31, 66, '8ffec6ba:1743' },
   _exhausted_ground_item_finder = { 68, 88, '63566b43:1300' },
   _add_result = { 90, 104, '9c09f336:694' },
   _done_searching = { 121, 129, '07e72b0e:678' },
   stop_thinking = { 131, 133, 'af258585:162' },
   _cleanup = { 135, 150, 'd0c61a48:405' },
}
local MAX_FILTERED_ITEMS = 16   -- :24

local function is_nonempty_public_storage(entity)   -- :26-29
   local storage = entity:get_component('stonehearth:storage')
   return storage and storage:is_public() and not storage:is_empty()
end

local function _pin(fn, name)
   local p = PINS[name]
   assert(type(fn) == 'function', name .. ' missing')
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source):gsub('\\', '/')
   assert(src:sub(-#SRC) == SRC and d.linedefined == p[1] and d.lastlinedefined == p[2],
      name .. ' drifted: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   local h, why = require('patches.v630_legacylist').body_hash(fn)
   assert(h == p[3], name .. ' body differs: read ' .. tostring(h or why) .. ' pinned ' .. p[3])
end

-- the action's own unreleased handles (a destroy that threw), retried at its next _cleanup
local function _release(self, handle)
   if handle == nil then return end
   local ok, err = pcall(function() handle:destroy() end)
   if ok then return end
   _c.release_err = _c.release_err + 1
   local debt = rawget(self, '_aoc_v878_debt')
   if not debt then
      debt = {}
      rawset(self, '_aoc_v878_debt', debt)
   end
   debt[#debt + 1] = handle
   if _c.release_err == 1 then
      log:always('V878 release of a finished nearby-items subscription failed: %s; the handle is kept for a retry', tostring(err))
   end
end

local function _live(self, gen)
   return rawget(self, '_aoc_v878_gen') == gen and self._ai ~= nil
end

-- a search that finished inside its own registration: release instead of publishing
local function _finished_at_registration(self, handle)
   _release(self, handle)
   if V878._cell_active then
      _c.cell_released = _c.cell_released + 1
      return
   end
   _c.released_at_registration = _c.released_at_registration + 1
   if _c.delivered == 0 then
      _c.delivered = 1
      log:always('V878 DELIVERED #1 a nearby-items search finished inside its own registration; its subscription was released at once (stock left it on the shared search)')
   end
end

-- found callback for generation gen: fn(item) is the stock body's call
local function _found(self, gen, fn)
   return function(item)
      if not _live(self, gen) then
         _c.retired_calls = _c.retired_calls + 1
         return false
      end
      local done = fn(item)
      if done and not _live(self, gen) then
         -- this result completed the search and its cleanup removed this callback: no marker for a removed callback
         _c.marker_kept_out = _c.marker_kept_out + 1
         return false
      end
      return done
   end
end

function V878._make(orig)
   local R = {}

   -- the replica of :31-66
   function R.start_thinking(self, ai, entity, args)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return orig.start_thinking(self, ai, entity, args)
      end
      _c.starts = _c.starts + 1
      self._entity = entity
      self._ai = ai
      self._location = args.location
      self._filter_fn = args.filter_fn
      self._range = args.range
      self._results = {}
      self._ready = false

      -- Select a rating function.
      if args.rating_fn then
         self._rating_fn = function(item, entity, location)
               return args.rating_fn(item, entity, args.location, location)
            end
      else
         self._rating_fn = function(item, entity, location)
               return -args.location:distance_to_squared(location)
            end
      end

      local gen = {}
      rawset(self, '_aoc_v878_gen', gen)
      -- Start looking around us on the ground by default.
      self._ai:set_debug_progress('Looking for items on the ground...')
      local handle = self._entity:add_component('stonehearth:item_finder'):find_reachable_entity_type(
            self._location,
            args.filter_fn,
            _found(self, gen, function(item)
               return self:_add_result(item)
            end),
            {
               description = 'searching items on the ground nearby',
               max_distance = self._range,
               exhausted_cb = function()
                     if not _live(self, gen) or self._ready then
                        _c.exhausted_skipped = _c.exhausted_skipped + 1
                        return
                     end
                     self:_exhausted_ground_item_finder()
                  end,
            })
      if _live(self, gen) and not self._ready then
         self._ground_item_finder = handle
      else
         _finished_at_registration(self, handle)
      end
   end

   -- the replica of :68-88
   function R._exhausted_ground_item_finder(self)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return orig._exhausted_ground_item_finder(self)
      end
      nlog:debug('_exhausted_ground_item_finder')
      if #self._results >= MAX_FILTERED_ITEMS then
         self:_done_searching()
      else
         local gen = rawget(self, '_aoc_v878_gen')
         self._ai:set_debug_progress('Looking for items in containers...')
         local handle = self._entity:add_component('stonehearth:item_finder'):find_reachable_entity_type(
               self._location,
               stonehearth.ai:filter_from_key('is_nonempty_public_storage', '', is_nonempty_public_storage),
               _found(self, gen, function(item)
                  return self:_consider_storage(item)
               end),
               {
                  description = 'searching for storage containers nearby',
                  max_distance = self._range,
                  exhausted_cb = function()
                     if not _live(self, gen) or self._ready then
                        _c.exhausted_skipped = _c.exhausted_skipped + 1
                        return
                     end
                     self:_done_searching()
                  end,
               })
         if _live(self, gen) and not self._ready then
            self._storage_item_finder = handle
         else
            _finished_at_registration(self, handle)
         end
      end
   end

   -- pass-through on :135-150: the stock cleanup, then a retry of this action's unreleased handles
   function R._cleanup(self, ...)
      local r = orig._cleanup(self, ...)
      local debt = rawget(self, '_aoc_v878_debt')
      if debt and #debt > 0 then
         rawset(self, '_aoc_v878_debt', nil)
         for _, h in ipairs(debt) do
            _c.retried = _c.retried + 1
            _release(self, h)
         end
      end
      return r
   end

   return R
end

function V878._wrap(C)
   assert(type(C) == 'table', 'GetNearbyItems missing')
   assert(rawget(C, '_aoc_v878') == nil, 'already patched')
   local orig = {}
   for name in pairs(PINS) do
      local fn = rawget(C, name)
      _pin(fn, name)
      orig[name] = fn
   end
   local R = V878._make(orig)
   rawset(C, '_aoc_v878', true)
   rawset(C, 'start_thinking', R.start_thinking)
   rawset(C, '_exhausted_ground_item_finder', R._exhausted_ground_item_finder)
   rawset(C, '_cleanup', R._cleanup)
   V878.orig = orig
end

function V878.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v878_fix', true) == false then
      log:always('PATCH v878_fix SKIPPED (kill switch mods.aoc.v878_fix=false)')
      return
   end
   local ok, err = pcall(function() V878._wrap(radiant.mods.require(CLASS)) end)
   if not ok then
      log:always('PATCH v878_fix SKIPPED (fault: %s)', tostring(err))
      return
   end
   pcall(function() require('lib.perf_counters').register('v878', _c) end)
   log:always('PATCH v878_fix INSTALLED (nearby-items searches own their subscriptions: a search finished inside its registration is released, a retired callback adds no marker; MP keeps stock)')
end

return V878
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 5a8e3acd
