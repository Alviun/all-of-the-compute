--[[
   V-599 (G913 design, G983 offline BUILD-GO for the ACE default composition, G984 corrections; default on, kill switch
   mods.aoc.v599_fix=false). FindBestReachableEntityByType's delayed start (ACE
   monkey_patches/ace_find_best_reachable_entity_by_type.lua:90-101) assigns self._if only AFTER
   ItemFinderComponent:find_reachable_entity_type returns, but R130's registration (patches/v130_wins.lua) adds the
   found/exhausted callbacks first, and ItemSearch replays a cached or exhausted search synchronously inside
   add_found_cb/add_exhausted_cb (item_search.lua:58-85). The replayed result reaches ACE _set_result (:144) while
   self._if is still nil and is dropped: the action accepts the cached item but never publishes think output.

   Fix (G913 ownership, ACE form; R350 is not loaded in this composition and is not a prerequisite):
     - every start_thinking opens a private generation; stop_thinking retires it BEFORE the shipped stop_thinking
     - the delayed callback registers through a private capability instead of assigning the returned handle: R130's
       seam (V130._v599.take) hands this module the search, and the real subscription handle is built and bound to
       the SAME live generation before any callback is registered, so a synchronous replay already sees self._if
     - a retired generation never binds (its handle is destroyed at once), its consider/exhausted callbacks are no-ops
       and later exhausted/reappraise subscriptions are skipped once the handle closed
     - a registration retired DURING its own consider callback (its output stopped the action) answers false, so
       ItemSearch does not re-add the _already_found marker of a callback the handle already removed (G-984)
     - a completed stop releases the generation's registry entry (Lua 5.1 weak keys are not ephemerons: the entry
       pinned the action through its own closures); a start re-entering during the stop keeps its new generation,
       and a failed cleanup keeps its entry as owned debt (G-984)
     - _set_result is the ACE body with three guards (retired generation on entry, after clear_think_output, after
       set_think_output), so a synchronous stop/start cannot publish old progress or utility into the new generation
     - the handle removes exactly its own callbacks; a registration throw cleans up and rethrows the original error;
       a failed native cleanup is kept as owned debt and a second destroy never re-runs the failed teardown
   Candidate order, rating, cap, leases, reservations and the one-game-loop deferral are the shipped ones; no global
   callback deferral, no new timer.

   Guard: MPGate.latched() first in every new wrapper (delegates to the captured shipped method); own switch; the ACE
   start_thinking and _set_result bodies, the stock stop_thinking body and the stock ItemSearch methods whose replay
   order and callback/marker tables this relies on pinned by file + span + body hash; R130's installed body certified
   (owner file, span, the V-599 seam table); every hook published together or none.

   Receipt: the first natural owned registration whose synchronous replay published think output (a result the
   shipped order would have dropped) logs `V599 DELIVERED #1`; replays of cell-driven action instances count as cell_replays.
]]

local MPGate = require 'lib.mp_gate'

local V599 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v599'))
local ace_log = require('lib.quiet_log').wrap(radiant.log.create_logger('find_best_reachable_entity_by_type'))
local _installed = false
local _c = { starts = 0, delegated_mp = 0, registrations = 0, bound = 0, bound_retired = 0, unowned_return = 0,
   replays = 0, cell_replays = 0, stale_consider = 0, stale_exhausted = 0, stale_start = 0, guarded_results = 0,
   retired = 0, released = 0, retired_in_callback = 0, reg_errors = 0, cleanup_debt = 0, delivered = 0, v1050_pairs = 0,
   lean_regs = 0 }
V599.counters = _c
V599._cell_active = false
-- V-1050 (kill switch mods.aoc.v1050_fix=false): a better candidate after exhaustion updates the best item together
-- with its rating in the replica below; read once at install
V599._v1050 = false
-- harness: action instances a cell drives; their replays count as cell provenance, every other replay is natural
V599._cell_actions = setmetatable({}, { __mode = 'k' })

local FB_PATH = 'stonehearth.ai.actions.find_best_reachable_entity_by_type'
local IFC_PATH = 'stonehearth.components.item_finder.item_finder'
-- ACE 0.9.6.22 monkey_patches/ace_find_best_reachable_entity_by_type.lua A3102882FA098ED8E5EC664E931F7093F6C93AA4750B1DDB39441116FCC53749
-- release-949 ai/actions/find_best_reachable_entity_by_type.lua
local PINS = {
   start_thinking = { 'ace_find_best_reachable_entity_by_type.lua', 14, 102, '35e5b8a1:3759' },
   _set_result = { 'ace_find_best_reachable_entity_by_type.lua', 144, 167, '012b2c55:1098' },
   stop_thinking = { 'find_best_reachable_entity_by_type.lua', 118, 129, '0dbf6d8a:531' },
}
-- release-949 components/item_finder/item_search.lua: the replay order and the callback/marker tables this module
-- relies on (G913 certification; G-984)
local SEARCH_PINS = {
   empty = { 48, 52, '8433fb30:292' },
   add_found_cb = { 58, 78, '89dac5cd:773' },
   add_exhausted_cb = { 80, 88, '0e3ddc9a:295' },
   add_reappraise_cb = { 90, 95, 'ae03f8da:234' },
   remove_found_cb = { 97, 103, '9cb00639:262' },
   remove_exhausted_cb = { 105, 110, '3546096e:234' },
   remove_reappraise_cb = { 112, 117, 'c26e2bfa:237' },
   _call_found_cb = { 189, 201, '1ba6b476:701' },
   _call_found_cbs = { 204, 228, '4e4f9e93:822' },
}
for k, p in pairs(SEARCH_PINS) do PINS['ItemSearch.' .. k] = { 'item_search.lua', p[1], p[2], p[3] } end
-- refreshed 2026-10-02: V-541's transactional memo inside the s10b installer moved this body from 302-396; 2026-11-21:
-- A2's storage filter generation (G-1333) moved it from 425-520
local R130_SPAN = { 'v130_wins.lua', 439, 534 }

-- action instance -> its live generation. Lua 5.1 weak keys are not ephemerons: the value reaches its key through
-- g.own.bind's closure, so a successfully stopped generation removes its own entry (stop_thinking below).
local _gen = setmetatable({}, { __mode = 'k' })
V599._gen = _gen   -- offline arms only
local _pending = setmetatable({}, { __mode = 'k' })   -- options table -> owning record (the private capability)

-- Lua 5.1 dump layout: 12-byte header, then the top-level prototype whose first field is the source string
-- (size_t length + bytes); nested protos carry an empty source. Skipping that string makes the checksum
-- independent of the load path while it still covers code, constants, line info, upvalue names and nested closures.
function V599.body_hash(fn)
   if type(fn) ~= 'function' or type(string.dump) ~= 'function' then return nil, 'no dump' end
   local ok, d = pcall(require('lib.body_dump').dump, fn)
   if not ok or type(d) ~= 'string' or #d < 21 then return nil, 'dump failed' end
   local sizet = d:byte(9)
   if sizet ~= 4 and sizet ~= 8 then return nil, 'unexpected size_t ' .. tostring(sizet) end
   local len = 0
   for i = sizet, 1, -1 do len = len * 256 + d:byte(12 + i) end
   local body = d:sub(12 + sizet + len + 1)
   if #body == 0 then return nil, 'empty body' end
   local h = 5381
   for i = 1, #body do
      h = (h * 33 + body:byte(i)) % 4294967296
   end
   return string.format('%08x:%d', h, #body)
end

local function _basename(short_src)
   local s = tostring(short_src):gsub('\\', '/')
   return s:match('([^/]+%.lua)$') or s
end

local function _pin(fn, name)
   local p = PINS[name]
   assert(type(fn) == 'function', name .. ' missing')
   local d = debug.getinfo(fn, 'S')
   assert(_basename(d.short_src) == p[1] and d.linedefined == p[2] and d.lastlinedefined == p[3],
      name .. ' is not the pinned body: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   local h, why = V599.body_hash(fn)
   assert(h == p[4], name .. ' body differs: read ' .. tostring(h or why) .. ' pinned ' .. p[4])
   return fn
end

local function _live(self, g)
   return g ~= nil and g.active and _gen[self] == g
end

-- R130's seam calls this right before it would register callbacks. Only an options table this module put into
-- _pending gets an owned registration; any other caller gets nil and runs R130's unchanged body.
function V599.take(options)
   local own = _pending[options]
   if own == nil then return nil end
   _pending[options] = nil
   own.consumed = true
   return function(search, found_cb, opts)
      local h = V599._register(own, search, found_cb, opts)
      return h
   end
end

-- V-1305 (gate v1305_fix, default on): the teardown and the three adds below as fixed functions with explicit
-- arguments instead of two closures per registration; the same calls in the same order, `closed` read between the
-- adds as before (a synchronous replay inside an add can destroy the handle).
V599.lean = false
local _lean_seen = false
local function _teardown(search, found_cb, exhausted_cb, reappraise_cb)
   search:remove_found_cb(found_cb)
   if exhausted_cb ~= nil then search:remove_exhausted_cb(exhausted_cb) end
   if reappraise_cb ~= nil then search:remove_reappraise_cb(reappraise_cb) end
   if search:empty() then search:destroy() end
end
local function _add_found(search, cb) search:add_found_cb(cb) end
local function _add_exhausted(search, cb) search:add_exhausted_cb(cb) end
local function _add_reappraise(search, cb) search:add_reappraise_cb(cb) end

-- The owned tail: R130's destroy semantics, with the real handle bound to the generation before registration.
function V599._register(own, search, found_cb, options)
   _c.registrations = _c.registrations + 1
   local exhausted_cb, reappraise_cb = options.exhausted_cb, options.reappraise_cb
   local closed, failed = false, nil
   local h
   h = { destroy = function()
      if closed then return end
      if failed ~= nil then error(failed, 0) end   -- never re-run a partially failed native teardown
      local ok, err
      if V599.lean then
         ok, err = pcall(_teardown, search, found_cb, exhausted_cb, reappraise_cb)
      else
         ok, err = pcall(function()
            search:remove_found_cb(found_cb)
            if exhausted_cb ~= nil then search:remove_exhausted_cb(exhausted_cb) end
            if reappraise_cb ~= nil then search:remove_reappraise_cb(reappraise_cb) end
            if search:empty() then search:destroy() end
         end)
      end
      if not ok then
         failed = err
         _c.cleanup_debt = _c.cleanup_debt + 1
         own.debt = h
         own.cleanup_error = err
         error(err, 0)
      end
      closed = true
   end }
   own.bind(h)
   if closed then return h end
   own.registering = true
   local ok, err
   if V599.lean then
      _c.lean_regs = _c.lean_regs + 1
      ok, err = pcall(_add_found, search, found_cb)
      if ok and not closed and exhausted_cb ~= nil then ok, err = pcall(_add_exhausted, search, exhausted_cb) end
      if ok and not closed and reappraise_cb ~= nil then ok, err = pcall(_add_reappraise, search, reappraise_cb) end
      if not _lean_seen and not V599._cell_active then
         _lean_seen = true
         pcall(log.always, log, 'V1305 DELIVERED #1 an item search subscription was registered through fixed functions, no closure made')
      end
   else
      ok, err = pcall(function()
         search:add_found_cb(found_cb)
         if not closed and exhausted_cb ~= nil then search:add_exhausted_cb(exhausted_cb) end
         if not closed and reappraise_cb ~= nil then search:add_reappraise_cb(reappraise_cb) end
      end)
   end
   own.registering = false
   if not ok then
      _c.reg_errors = _c.reg_errors + 1
      pcall(h.destroy)
      error(err, 0)
   end
   return h
end

-- The delayed callback's registration (replaces `self._if = ...:find_reachable_entity_type(...)`).
local function _owned_register(self, g, ifc, location, filter_fn, consider, opts)
   if not _live(self, g) then
      _c.stale_start = _c.stale_start + 1
      return
   end
   local own = { consumed = false, registering = false }
   own.bind = function(h)
      if not _live(self, g) then
         _c.bound_retired = _c.bound_retired + 1
         h:destroy()
         return
      end
      self._if = h
      _c.bound = _c.bound + 1
   end
   local raw_consider, raw_exhausted = consider, opts.exhausted_cb
   local owned_consider = function(...)
      if not _live(self, g) then
         _c.stale_consider = _c.stale_consider + 1
         return false
      end
      local accepted = raw_consider(...)
      -- retired DURING this callback (its published output stopped the action and the handle already removed this
      -- callback): an accepted answer would make ItemSearch re-add the _already_found marker for a callback it no
      -- longer holds (item_search.lua:71-72 synchronous replay, :214-215 later finds)
      if not _live(self, g) then
         _c.retired_in_callback = _c.retired_in_callback + 1
         return false
      end
      return accepted
   end
   opts.reappraise_cb = owned_consider
   opts.exhausted_cb = function(...)
      if _live(self, g) then return raw_exhausted(...) end
      _c.stale_exhausted = _c.stale_exhausted + 1
   end
   g.own = own
   _pending[opts] = own
   local ok, r = pcall(ifc.find_reachable_entity_type, ifc, location, filter_fn, owned_consider, opts)
   _pending[opts] = nil
   if not ok then error(r, 0) end
   if not own.consumed then
      -- R130 answered before its seam (no location: a no-op handle), exactly the shipped assignment
      _c.unowned_return = _c.unowned_return + 1
      if _live(self, g) then self._if = r elseif r ~= nil then pcall(r.destroy) end
   end
end

-- Literal replica of ACE start_thinking (:14-102); changes: the generation, and the delayed registration above.
function V599._start_thinking(self, ai, entity, args)
   assert(args.filter_fn)
   local g = { active = true }
   _gen[self] = g
   _c.starts = _c.starts + 1

   -- Constant state
   self._ai = ai
   self._description = args.description
   self._log = ace_log
   -- This is a hotspot, and creating loggers here is expensive, so only enable this for debugging.
   -- self._log = ai:get_log()

   -- Mutable state
   self._ready = false
   self._exhausted = false
   self._result = nil
   self._best_item = nil
   self._best_rating = 0
   self._location = ai.CURRENT.location
   self._items_examined = 0

   local exhausted = function()
      self._log:debug('exhausted item finder for %s @ %s', self._description, self._location)
      self._exhausted = true
      if self._best_item then
         self:_set_result(self._best_item, self._best_rating, args, entity)
      else
         ai:set_debug_progress('exhausted with no results')
      end
   end

   local consider = function(item)
      if not ai.CURRENT then
         self._log:debug('ai.CURRENT == %s', tostring(ai.CURRENT))
         return false
      end

      if ai.CURRENT.self_reserved[item:get_id()] then
         self._log:debug('already reserved')
         return false
      end

      -- an item that left the world while it was handed over cannot be reached; a rating function that measures the
      -- distance to it threw (graze_on_grass_action.lua:48; diagnostics 2026-11-28)
      if args.rating_fn and not radiant.entities.get_world_grid_location(item) then
         _c.offworld_skipped = (_c.offworld_skipped or 0) + 1
         return false
      end

      self._items_examined = self._items_examined + 1
      if self._items_examined > args.max_items_to_examine then
         exhausted()
         return true  -- We reached the limit of how many items we are willing to examine.
      end

      local rating = args.rating_fn and math.min(1.0, args.rating_fn(item, entity)) or 1  -- If no rating function, accept first item.
      self._log:spam('considering %s => %f for %s', item, rating, self._description)
      if self._exhausted then
         -- We exhausted previously, so we will definitely be ready after this.
         -- Perhaps we just found something better (or had exhausted with no results).
         if not self._result or rating > self._best_rating then
            self._best_rating = rating
            -- V-1050: ACE keeps the pre-exhaustion item here, so a later replay through the examine cap (exhausted()
            -- above) publishes the OLD item with this rating; the pair moves together. Without a pre-exhaustion item
            -- the cap replay publishes nothing, as shipped.
            if V599._v1050 and self._best_item ~= nil then
               self._best_item = item
               _c.v1050_pairs = _c.v1050_pairs + 1
            end
            self:_set_result(item, rating, args, entity)
            if rating == 1.0 then
               return true  -- We found the best thing ever!
            end
         end
         return false  -- We might still find something better.
      else
         -- Record this item if it's better than the best one we've found so far.
         if not self._best_item or rating > self._best_rating then
            self._best_item = item
            self._best_rating = rating
            if rating == 1.0 then
               self:_set_result(item, rating, args, entity)
               return true  -- We found the best thing ever!
            end
         end
         return false  -- Can't determine the best item until we've exhausted everything.
      end
   end

   -- Make sure any clear_think_outputs that might happen happen asynchronously.
   self._delay_start_timer = radiant.on_game_loop_once('FindBestReachableEntityByType start_thinking', function()
         -- V-599: the real subscription handle is bound to this generation before a synchronous replay can run
         _owned_register(self, g, entity:add_component('stonehearth:item_finder'), self._location, args.filter_fn, consider, {
                  description = self._description,     -- for those of us in meat space
                  ignore_leases = args.ignore_leases,
                  exhausted_cb = exhausted,
                  reappraise_cb = consider,
                  owner_player_id = args.owner_player_id,
                  should_sort = false                  -- we'll be sorting ourselves
               })
      end)
end

-- Literal replica of ACE _set_result (:144-167) with the three generation guards.
function V599._set_result(self, item, rating, args, entity)
   local own = _gen[self]
   if own ~= nil and not own.active then
      _c.guarded_results = _c.guarded_results + 1
      return
   end
   if self._started or not self._if then
      return  -- Too late now.
   end

   if self._ready then
      self._log:debug('found a better item; clearing previous choice for %s', item, self._description)
      self._ready = false
      self._ai:clear_think_output()

      if not self._if or (own ~= nil and not _live(self, own)) then
         return  -- Unreadying might cause other actions to start and kill us.
      end
   end

   self._log:debug('selecting %s (%s) for %s', item or 'NIL', rating or 'NIL', self._description)
   self._result = item
   self._ready = true
   self._ai:set_think_output({item = item, rating = rating})   -- Paul: changed to include rating
   if own ~= nil and not _live(self, own) then
      _c.guarded_results = _c.guarded_results + 1
      return
   end
   -- a result published while the owned registration is still inside its synchronous replay is exactly the result
   -- the shipped order dropped (self._if was still nil there)
   if own ~= nil and own.own ~= nil and own.own.registering then
      if V599._cell_active or V599._cell_actions[self] then
         _c.cell_replays = _c.cell_replays + 1
      else
         _c.replays = _c.replays + 1
         if _c.delivered == 0 then
            _c.delivered = 1
            log:always('V599 DELIVERED #1 a cached/exhausted item finder replay published think output %s (rating %s) for %s; the shipped order would have dropped it with the finder handle still unassigned',
               tostring(item), tostring(rating), tostring(self._description))
         end
      end
   end
   if args.rating_fn then
      self._ai:set_utility(rating)
   end
   self._ai:set_debug_progress('selected: ' .. tostring(item) .. ' rating=' .. tostring(rating))
end

-- Wraps the live classes (ACE's mixin has landed on FB); exposed for the offline test. All preflight before any write.
function V599._wrap(FB, IFC, V130, Search)
   assert(type(FB) == 'table', 'FindBestReachableEntityByType class missing')
   assert(rawget(FB, '_aoc_v599') == nil, 'already patched')
   local old_start = _pin(FB.start_thinking, 'start_thinking')
   local old_set = _pin(FB._set_result, '_set_result')
   local old_stop = _pin(FB.stop_thinking, 'stop_thinking')
   assert(type(Search) == 'table', 'ItemSearch class missing')
   for k in pairs(SEARCH_PINS) do _pin(Search[k], 'ItemSearch.' .. k) end
   assert(type(IFC) == 'table' and type(IFC.find_reachable_entity_type) == 'function', 'ItemFinderComponent missing')
   assert(rawget(IFC, '_sperf_old_find_reachable_entity_type') ~= nil, 'R130 item finder keys not installed')
   local d = debug.getinfo(IFC.find_reachable_entity_type, 'S')
   assert(_basename(d.short_src) == R130_SPAN[1] and d.linedefined == R130_SPAN[2] and d.lastlinedefined == R130_SPAN[3],
      'R130 find_reachable_entity_type is not the certified body: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   assert(type(V130) == 'table' and type(V130._v599) == 'table' and V130._v599.take == nil, 'R130 V-599 seam missing or taken')
   -- publication: all four or none
   FB._aoc_v599 = true
   FB.start_thinking = function(self, ai, entity, args)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return old_start(self, ai, entity, args)
      end
      return V599._start_thinking(self, ai, entity, args)
   end
   FB._set_result = function(self, item, rating, args, entity)
      if MPGate.latched() then return old_set(self, item, rating, args, entity) end
      return V599._set_result(self, item, rating, args, entity)
   end
   FB.stop_thinking = function(self, ai, entity, args)
      if MPGate.latched() then return old_stop(self, ai, entity, args) end
      local g = _gen[self]
      if g ~= nil and g.active then
         g.active = false
         _c.retired = _c.retired + 1
      end
      -- a throwing stop (a failed handle cleanup) propagates like the shipped one and keeps the entry: the debt
      -- stays owned through g.own
      old_stop(self, ai, entity, args)
      -- the stop completed: release the retired generation's registry entry, unless a start re-entered during the
      -- stop and installed a new generation (that one stays), or the cleanup is recorded as debt
      if g ~= nil and _gen[self] == g and (g.own == nil or g.own.debt == nil) then
         _gen[self] = nil
         _c.released = _c.released + 1
      end
   end
   V130._v599.take = V599.take
   return true
end

local SEARCH_PATH = 'stonehearth.components.item_finder.item_search'
local function _install()
   local FB = radiant.mods.require(FB_PATH)
   local IFC = radiant.mods.require(IFC_PATH)
   local Search = radiant.mods.require(SEARCH_PATH)
   local V130 = require 'patches.v130_wins'
   V599._wrap(FB, IFC, V130, Search)
end

function V599.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   -- default ON (C-720 path, G-984 corrections): cells_fix_20260927_164239 / cells_control_20260927_164700 6/6 + 6/6
   local v1050 = radiant.util.get_config('v1050_fix', true)
   local v1305 = radiant.util.get_config('v1305_fix', true)
   if radiant.util.get_config('v599_fix', true) == false then
      log:always('PATCH v599_fix SKIPPED (kill switch mods.aoc.v599_fix=false)')
      log:always('PATCH v1050_fix SKIPPED (kill switch mods.aoc.v599_fix=false: the correction lives in V-599\'s replica)')
      return
   end
   local ok, err = pcall(_install)
   if ok then
      log:always('PATCH v599_fix INSTALLED (ACE FindBest: the item finder subscription is bound to its start generation before a cached/exhausted replay; retired generations never bind or publish; MP delegates to stock)')
      pcall(function() require('lib.perf_counters').register('v599', _c) end)
      V599.lean = v1305 ~= false
      log:always('PATCH v1305_handoff %s', V599.lean and 'INSTALLED (the owned item search subscription registers and tears down through fixed functions, no closure each)'
         or 'SKIPPED (kill switch mods.aoc.v1305_fix=false)')
      if v1050 == false then
         log:always('PATCH v1050_fix SKIPPED (kill switch mods.aoc.v1050_fix=false)')
      else
         V599._v1050 = true
         log:always('PATCH v1050_fix INSTALLED (ACE FindBest: a better item found after exhaustion is also the one a later examine-cap replay publishes; MP delegates to stock)')
      end
   else
      log:always('PATCH v599_fix SKIPPED err=%s', tostring(err))
      log:always('PATCH v1050_fix SKIPPED err=v599_fix is not installed')
   end
end

return V599
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file b26d4665
