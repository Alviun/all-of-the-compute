--[[
   Maintain a transient reverse index of periodic-interaction entities by
   effective user. ACE's Town registry has no first-party producers, so the
   component's ownership, lifecycle and completion methods update the index.
   Values are sets because multiple entities can share one user.

   Membership begins only after startup reaches a valid world location and
   ends on shutdown or destroy. Refresh revalidates the entity and its
   location, while a separate known set counts unique entities. Nothing is
   saved; startup rebuilds the index after load.

   Gates (C-323 separation: fix-only must NOT install the shadow's
   divergence reporter):
     v113_shadow  - index + divergence check + full census reporter
     v113_fix     - index (registry only) + BOTH action fixes
     v113_cell    - cells driven through the INSTALLED wrappers

   The wrapped ACE component bodies were verified 2026-08-16; the two
   action surfaces below on 2026-08-21 (C-323 correction: the headline
   current-user action has its OWN body at
   periodic_interaction_current_action.lua:32-60 -- the earlier fix
   only covered the generic unused action at :41-70).
]]

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v113'))

local V113 = {}

local _installed = false
local _c = {
   fix_empty_skips = 0, fix_wakeups = 0, fix_stock_pass = 0,
   fix_late_stops = 0, fix_latched_clears = 0,
   fix2_empty_skips = 0, fix2_wakeups = 0, fix2_stock_pass = 0,
   fix2_late_stops = 0, fix2_latched_clears = 0, wake_errors = 0,
   indexed = 0, removed = 0, user_changes = 0,
   startups = 0, shutdowns = 0, divergence = 0, err = 0,
   -- G928/G-967: MP latch or registry uncertainty drains every waiter once and closes parking for good
   stock_all = 0, drained = 0, producer_faults = 0, mp_delegated = 0, delivered = 0, cell_skips = 0, stale_skips = 0, seeded = 0,
}

-- Server VM only (lib.mp_gate reads the session server), bound at install.
local _mpg = nil
-- Once true, every thinker runs the captured stock body and nothing parks again (MP latch, producer fault).
local _stock_all = false
-- G-970/G-971: EMPTY parking stays off until one complete census at a proven activation boundary has published the
-- index -- radiant:game_loaded for a load, stonehearth's radiant:new_game for a new world (the pair ACE's mechanical
-- service initialises on). The root child count never proves a complete world; a world firing neither stays stock.
local _ready = false
-- Cell provenance: skips driven by the cell never book the product receipt.
V113._in_cell = false

local function _mp_latched()
   if V113._test_mp_latched ~= nil then
      return V113._test_mp_latched
   end
   return _mpg ~= nil and _mpg.latched() == true
end

-- entity_id -> user_id and user_id -> { [entity_id] = true }
local _by_entity = {}
local _by_user = {}
local _gen = 0
-- Presence lifecycle and unique-entity census.
local _present = {}   -- entity_id -> true, only between valid startup and shutdown/destroy
local _known = {}     -- entity_id -> true, ever seen (indexed counts firsts here)

-- G-969: a missing user is nil; a user whose id cannot be read raises, so the caller's index pcall reaches the
-- stock/drain fallback instead of mapping the entity to nobody.
local function _effective_user(comp)
   local sv = comp._sv or {}
   local u = sv.current_user or sv.current_owner
   if u and u.get_id then
      return u:get_id()
   end
   return nil
end

local function _set(entity_id, user_id)
   local prev = _by_entity[entity_id]
   if prev == user_id then
      return
   end
   if prev ~= nil and _by_user[prev] then
      _by_user[prev][entity_id] = nil
      if next(_by_user[prev]) == nil then
         _by_user[prev] = nil
      end
   end
   _by_entity[entity_id] = user_id
   if user_id ~= nil then
      local set = _by_user[user_id]
      local first_for_user = false
      if not set then
         set = {}
         _by_user[user_id] = set
         first_for_user = true
      end
      set[entity_id] = true
      _c.user_changes = _c.user_changes + 1
      -- V-113 fix 2: the user's FIRST mapped entity wakes any
      -- current-user thinker parked for that id.
      if first_for_user and type(V113._maybe_wake_user) == 'function' then
         V113._maybe_wake_user(user_id)
      end
   end
   _gen = _gen + 1
end

-- Same rule for the component's own entity: absent is nil, an unreadable id raises into the caller's index pcall.
local function _entity_id(comp)
   local entity = comp._entity
   if not entity or not entity.get_id then
      return nil
   end
   return entity:get_id()
end

-- G-968: an index read or update that fails leaves the index unproven, so every thinker goes to stock for good
-- (the same fallback as a producer throw); the error stays counted.
local function _index_fault(what, err)
   _c.err = _c.err + 1
   if type(V113._drain_all) == 'function' then
      V113._drain_all('index ' .. what .. ': ' .. tostring(err))
   end
end

local function _drop(comp)
   local ok, err = pcall(function()
      local id = _entity_id(comp)
      if id then
         if _by_entity[id] ~= nil then
            _c.removed = _c.removed + 1
         end
         _set(id, nil)
         _by_entity[id] = nil
         _present[id] = nil
      end
   end)
   if not ok then
      _index_fault('drop', err)
   end
end

local function _refresh(comp)
   local ok, err = pcall(function()
      local id = _entity_id(comp)
      if not id then
         return
      end
      -- Retain membership only for present entities that remain valid and in
      -- the world. Drop every other entry.
      local entity = comp._entity
      if not _present[id]
            or not (entity.is_valid and entity:is_valid())
            or not radiant.entities.get_world_grid_location(entity) then
         _drop(comp)
         return
      end
      if not _known[id] then
         _known[id] = true
         _c.indexed = _c.indexed + 1
      end
      _set(id, _effective_user(comp))
   end)
   if not ok then
      _index_fault('refresh', err)
   end
end

-- Runs a wrapped producer body. A throw may have left the component's _sv partly mutated, so the index can no longer
-- prove an empty set: every thinker goes to stock for good (the waiters drained once), and the same error is raised
-- again without running the producer a second time.
local function _producer(name, old, self, ...)
   local r = { pcall(old, self, ...) }
   if not r[1] then
      _c.producer_faults = _c.producer_faults + 1
      if type(V113._drain_all) == 'function' then
         V113._drain_all('producer ' .. name)
      end
      error(r[2], 0)
   end
   return r
end

local function _results(r)
   return unpack(r, 2, table.maxn(r))
end

-- Every published replacement is recorded so a failed installation can put all of them back (G-967: rollback on a
-- late publication failure, not only a passing preflight).
local _published = {}

local function _publish(tbl, key, value)
   _published[#_published + 1] = { tbl = tbl, key = key, old = rawget(tbl, key) }
   tbl[key] = value
   -- test seam: a throw inside the real publication after the n-th slot landed
   if V113._test_publish_fault ~= nil then
      V113._test_publish_fault = V113._test_publish_fault - 1
      if V113._test_publish_fault <= 0 then
         V113._test_publish_fault = nil
         error('injected publication fault after ' .. tostring(key), 0)
      end
   end
end

function V113._rollback()
   for i = #_published, 1, -1 do
      local p = _published[i]
      rawset(p.tbl, p.key, p.old)
   end
   _published = {}
end

-- Registry wraps. `extras` adds the shadow-only divergence check at the
-- completion point (C-323: fix-only installs the registry, never the
-- shadow diagnostics).
local function _registry(extras)
   local PI = require 'stonehearth_ace.components.periodic_interaction.periodic_interaction_component'
   assert(type(PI) == 'table', 'PeriodicInteraction missing')
   assert(rawget(PI, '_sperf_v113') == nil, 'already installed')

   local dname = '__user_destroy'
   if type(rawget(PI, '__user_destroy')) ~= 'function' then
      dname = 'destroy'
   end
   V113._pin_component(PI, dname)
   _publish(PI, '_sperf_v113', true)

   local function wrap_refresh(name)
      local old = PI[name]
      _publish(PI, name, function(self, ...)
         if _mp_latched() then
            return old(self, ...)
         end
         local r = _producer(name, old, self, ...)
         _refresh(self)
         return _results(r)
      end)
   end
   -- Grant presence only from _startup after the stock body reaches its
   -- install path. The early return for an invalid world location
   -- at :292-295 must not create members.
   local old_startup = PI._startup
   _publish(PI, '_startup', function(self, ...)
      if _mp_latched() then
         return old_startup(self, ...)
      end
      local r = _producer('_startup', old_startup, self, ...)
      _c.startups = _c.startups + 1
      local oki, erri = pcall(function()
         local id = _entity_id(self)
         if id then
            local entity = self._entity
            if entity.is_valid and entity:is_valid()
                  and radiant.entities.get_world_grid_location(entity) then
               _present[id] = true
               _refresh(self)
               -- V-113 fix 1: the FIRST present entity wakes thinkers
               -- parked on the empty-index fast path.
               if type(V113._maybe_wake) == 'function' then
                  V113._maybe_wake()
               end
            else
               _drop(self)
            end
         end
      end)
      if not oki then
         _index_fault('startup', erri)
      end
      return _results(r)
   end)

   wrap_refresh('set_owner')
   wrap_refresh('_reset')
   wrap_refresh('_cancel_usage')

   local old_complete = PI.set_current_interaction_completed
   _publish(PI, 'set_current_interaction_completed', function(self, user, ...)
      if _mp_latched() then
         return old_complete(self, user, ...)
      end
      if extras then
         -- Divergence self-check at the completion point: the index must
         -- agree with the component's own state BEFORE the mutation lands.
         pcall(function()
            local id = _entity_id(self)
            if id and _present[id] then
               local expected = _effective_user(self)
               if _by_entity[id] ~= expected then
                  _c.divergence = _c.divergence + 1
               end
            end
         end)
      end
      local r = _producer('set_current_interaction_completed', old_complete, self, user, ...)
      _refresh(self)
      return _results(r)
   end)

   -- Always drop membership during _shutdown. Stock clears current_user but
   -- retains current_owner, so refreshing here would keep off-world entities.
   local old_shutdown = PI._shutdown
   _publish(PI, '_shutdown', function(self, ...)
      if _mp_latched() then
         return old_shutdown(self, ...)
      end
      local r = _producer('_shutdown', old_shutdown, self, ...)
      _c.shutdowns = _c.shutdowns + 1
      _drop(self)
      return _results(r)
   end)

   local old_destroy = PI[dname]
   _publish(PI, dname, function(self, ...)
      if _mp_latched() then
         return old_destroy(self, ...)
      end
      local okd, errd = pcall(function()
         local id = _entity_id(self)
         if id then
            _known[id] = nil
         end
      end)
      if not okd then
         _index_fault('destroy', errd)
      end
      _drop(self)
      return old_destroy(self, ...)
   end)
end

-- Lua 5.1 dump layout: 12-byte header, then the top-level prototype whose first field is the source string (size_t
-- length + bytes). Skipping that string makes the checksum independent of the load path while still covering code,
-- constants, line info and nested closures (the V-489 form; pinned offline against references/stonehearth_ace).
function V113.body_hash(fn)
   if type(fn) ~= 'function' or type(string.dump) ~= 'function' then return nil end
   local ok, d = pcall(require('lib.body_dump').dump, fn)
   if not ok or type(d) ~= 'string' or #d < 21 then return nil end
   local sizet = d:byte(9)
   if sizet ~= 4 and sizet ~= 8 then return nil end
   local len = 0
   for i = sizet, 1, -1 do len = len * 256 + d:byte(12 + i) end
   local body = d:sub(12 + sizet + len + 1)
   if #body == 0 then return nil end
   local h = 5381
   for i = 1, #body do
      h = (h * 33 + body:byte(i)) % 4294967296
   end
   return string.format('%08x:%d', h, #body)
end

-- Full-body pins of every PeriodicInteractionComponent method the registry wraps or relies on, plus the unwrapped
-- current_owner writer in the job listener (:270-282) and the effective-user getter the action filters read
-- (:358-360): source file, first and last line, and the compiled-body checksum (G-968: spans alone are not a body
-- pin). Any drift keeps stock.
local PI_PINS = {
   _startup = { 291, 300, '6ba22735:438' }, _shutdown = { 302, 306, '2b0823d7:278' },
   set_owner = { 331, 339, '1711a2b7:431' }, _reset = { 376, 420, 'c10d29e9:1932' },
   _cancel_usage = { 422, 428, '5f9ca5e0:483' },
   set_current_interaction_completed = { 606, 640, '3ada75e8:1061' },
   _create_current_user_job_listener = { 270, 282, '70d9c333:751' },
   get_current_user = { 358, 360, '5f2e13e9:179' },
}
local DESTROY_PIN = { 225, 243, 'a8d9b69d:580' }
local START_PINS = { generic = { 41, 70, 'bd7cbe1f:1667' }, current = { 32, 60, '8722e2a0:1521' } }
V113.PI_PINS, V113.DESTROY_PIN, V113.START_PINS = PI_PINS, DESTROY_PIN, START_PINS

local function _pin_fn(fn, file, span, name)
   assert(type(fn) == 'function', name .. ' missing')
   local di = debug.getinfo(fn, 'S')
   assert(di.short_src:find(file, 1, true) and di.linedefined == span[1] and di.lastlinedefined == span[2],
      name .. ' moved: ' .. tostring(di.short_src) .. '@' .. tostring(di.linedefined) .. '-' .. tostring(di.lastlinedefined))
   local h = V113.body_hash(fn)
   assert(h ~= nil and h == span[3], name .. ' body changed: ' .. tostring(h) .. ' (pinned ' .. tostring(span[3]) .. ')')
end
V113._pin_fn = _pin_fn

function V113._pin_component(PI, dname)
   for name, span in pairs(PI_PINS) do
      _pin_fn(PI[name], 'periodic_interaction_component', span, name)
   end
   _pin_fn(PI[dname], 'periodic_interaction_component', DESTROY_PIN, dname)
end

--[[
   V-113 FIX 1 (generic unused action, ace periodic_interaction_action
   :41-70): every hearthling's start_thinking creates a permanent
   filter_from_key cache per player|job|level and launches a global
   find_best_reachable search even when ZERO usable PI entities exist.
   Park such thinkers; the registry's first present entity wakes them
   with the exact stock body.

   V-113 FIX 2 (C-323 correction -- the headline current-user body,
   periodic_interaction_current_action.lua:32-60): the per-user filter
   can only ever match items whose get_current_user() is THIS entity
   (:8-16), yet the think output launches a global search for every
   citizen. Park when the reverse index has no entity for this user id;
   the user's first mapped entity wakes exactly those thinkers.
   (The index and the filter share the same effective-user semantics:
   get_current_user at component :359 returns current_user or
   current_owner, exactly what _effective_user reads.)

   Wake errors are NEVER swallowed silently (C-323): every failed stock
   re-run logs V113FIX WAKE-FEL loudly and counts wake_errors.
]]
local _waiters = setmetatable({}, { __mode = 'k' })
local _stock_think = nil
local _waiters2 = setmetatable({}, { __mode = 'k' })
local _stock_think2 = nil
-- G-371 explicit failure contract: the first wake-throw latches THAT
-- instance to permanent stock (its future thinks never park), the
-- waiter is restored so the in-flight deferred think can still retry
-- (the engine already believes thinking is pending -- dropping it
-- would starve the action forever, which stock can never do), and the
-- error is rethrown ASYNCHRONOUSLY via a 0 ms timer: the timer context
-- produces a standard engine Script Error block, while a synchronous
-- rethrow would contaminate the stock mutation chain that triggered
-- the wake (set_current_user callers never see a throw in stock).
local _stock_latched = setmetatable({}, { __mode = 'k' })

function V113._defer_rethrow(err)
   radiant.set_realtime_timer('v113 wake-fel rethrow', 0, function()
      error(err, 0)
   end)
end

-- G-968 think epoch: every parked think is a record that stays live until it is consumed (woken or drained),
-- stopped, or superseded by a restart of the same instance. _rec maps an instance to its live record and is never
-- cleared by a drain, so a stop or restart during a drain or wake reaches the record the snapshot holds.
local _rec = setmetatable({}, { __mode = 'k' })
-- the record whose stock call is running, so a stop inside that call still marks it
local _inflight = setmetatable({}, { __mode = 'k' })

local function _supersede(inst)
   local w = _rec[inst]
   if w then
      w.live = false
      _rec[inst] = nil
      if _waiters[inst] == w then _waiters[inst] = nil end
      if _waiters2[inst] == w then _waiters2[inst] = nil end
   end
end

local function _park(tbl, inst, w)
   w.live = true
   tbl[inst] = w
   _rec[inst] = w
end

-- Takes a live record for a stock call; false when it was stopped or superseded meanwhile.
local function _consume(inst, w)
   if not w.live then
      _c.stale_skips = _c.stale_skips + 1
      return false
   end
   w.live = false
   if _rec[inst] == w then _rec[inst] = nil end
   _inflight[inst] = w
   return true
end

-- A failed wake restores the record for the in-flight think (G-371) unless the instance stopped or restarted.
local function _restore(tbl, inst, w)
   if not w.stopped and _rec[inst] == nil then
      _park(tbl, inst, w)
   end
end

local function _snapshot(tbl, pred)
   local s = {}
   for inst, w in pairs(tbl) do
      if pred == nil or pred(w) then s[#s + 1] = { inst = inst, w = w } end
   end
   for _, e in ipairs(s) do tbl[e.inst] = nil end
   return s
end

-- G928: an MP latch or registry uncertainty drains every parked thinker exactly once through its own captured stock
-- think and closes parking for good. The tables are cleared before any call (a re-entrant think cannot find itself
-- parked), a record stopped or superseded by an earlier callback is skipped (G-968), and a throwing stock think
-- latches that instance and is raised through the deferred rethrow as elsewhere.
function V113._drain_all(reason)
   if _stock_all then
      return
   end
   _stock_all = true
   _c.stock_all = _c.stock_all + 1
   local snap1, snap2 = _snapshot(_waiters), _snapshot(_waiters2)
   local first_err = nil
   local ran = 0
   local function run(think, e)
      if think == nil or not _consume(e.inst, e.w) then return end
      ran = ran + 1
      local ok, err = pcall(think, e.inst, e.w.ai, e.w.entity, e.w.args)
      if ok then
         _c.drained = _c.drained + 1
      else
         _stock_latched[e.inst] = true
         _c.wake_errors = _c.wake_errors + 1
         if first_err == nil then first_err = err end
      end
   end
   for _, e in ipairs(snap1) do run(_stock_think, e); _inflight[e.inst] = nil end
   for _, e in ipairs(snap2) do run(_stock_think2, e); _inflight[e.inst] = nil end
   log:always('V113 all thinkers on stock from now on (%s)%s: %d parked thinker(s) drained of %d', tostring(reason),
      V113._in_cell and ' [cell]' or '', ran, #snap1 + #snap2)
   if first_err ~= nil then
      V113._defer_rethrow(first_err)
   end
end
local function _any_present()
   if V113._test_present ~= nil then
      return V113._test_present
   end
   return next(_present) ~= nil
end

local function _user_present(user_id)
   if V113._test_user_present ~= nil then
      return V113._test_user_present
   end
   return _by_user[user_id] ~= nil
end

local function _wake(tbl, think, pred, counter, tag)
   local woken, first_err, failed = 0, nil, {}
   for _, e in ipairs(_snapshot(tbl, pred)) do
      if _consume(e.inst, e.w) then
         local okw, errw = pcall(think, e.inst, e.w.ai, e.w.entity, e.w.args)
         _inflight[e.inst] = nil
         if okw then
            woken = woken + 1
            _c[counter] = _c[counter] + 1
         else
            -- C-324/G-371: a failed stock re-run never strands the thinker un-parked: the record is restored after
            -- the loop for the in-flight think, the instance latches to permanent stock, and the first error is
            -- propagated through the deferred rethrow.
            failed[#failed + 1] = e
            _stock_latched[e.inst] = true
            _c.wake_errors = _c.wake_errors + 1
            if first_err == nil then first_err = errw end
            log:always('V113FIX WAKE-FEL (%s, waiter aterstalls + stocklatch) err=%s', tag, tostring(errw))
         end
      end
   end
   for _, e in ipairs(failed) do
      _restore(tbl, e.inst, e.w)
   end
   if first_err ~= nil then
      V113._defer_rethrow(first_err)
   end
   return woken
end

function V113._maybe_wake()
   if _stock_think == nil or not _any_present() then
      return
   end
   local woken = _wake(_waiters, _stock_think, nil, 'fix_wakeups', 'fix1')
   if woken > 0 then
      log:always('V113FIX woke=%d (first PI entity registered)', woken)
   end
end

function V113._maybe_wake_user(user_id)
   if _stock_think2 == nil then
      return
   end
   local woken = _wake(_waiters2, _stock_think2, function(w) return w.uid == user_id end, 'fix2_wakeups', 'fix2')
   if woken > 0 then
      log:always('V113FIX2 woke=%d user=%s', woken, tostring(user_id))
   end
end
local function _fix_generic()
   local CA = radiant.mods.require('stonehearth_ace.ai.actions.periodic_interaction.periodic_interaction_action')
   assert(type(CA) == 'table', 'compound action saknas')
   local PA = rawget(CA, '_base_action')
   assert(type(PA) == 'table', '_base_action saknas (kompoundform driftad)')
   assert(rawget(PA, '_sperf_v113fix') == nil, 'fix already installed')
   local st = PA.start_thinking
   _pin_fn(st, 'periodic_interaction_action', START_PINS.generic, 'start_thinking')
   assert(rawget(PA, 'stop_thinking') == nil,
      'stop_thinking existerar redan (kroppsdrift)')
   _publish(PA, '_sperf_v113fix', true)
   _stock_think = st
   V113._PA = PA

   _publish(PA, 'start_thinking', function(self, ai, entity, args)
      -- G-968: a (re)start supersedes this instance's earlier record before anything else runs, including a drain
      -- this call triggers; G-376: a latched instance's restart clears its parked in-flight think this way.
      if _rec[self] ~= nil and _stock_latched[self] ~= nil then
         _c.fix_latched_clears = _c.fix_latched_clears + 1
      end
      _supersede(self)
      if _stock_all or _mp_latched() then
         if not _stock_all then
            _c.mp_delegated = _c.mp_delegated + 1
            V113._drain_all('mp latched')
         end
         return _stock_think(self, ai, entity, args)
      end
      local gated = false
      local okG = pcall(function()
         -- G-371: an instance whose wake once threw is latched to
         -- permanent stock and never parks again.
         if _stock_latched[self] == nil and _ready and not _any_present() then
            _park(_waiters, self, { ai = ai, entity = entity, args = args })
            _c.fix_empty_skips = _c.fix_empty_skips + 1
            gated = true
         end
      end)
      if okG and gated then
         V113._receipt('generic')
         return
      end
      _c.fix_stock_pass = _c.fix_stock_pass + 1
      -- Route through the module slot so the cell's stub-stock swap
      -- covers the wrapper's direct path too.
      return _stock_think(self, ai, entity, args)
   end)

   -- Stock defines no stop_thinking; ours only clears the waiter so a
   -- stopped thinker can never receive a late wake.
   _publish(PA, 'stop_thinking', function(self, ai, entity, args)
      local w = _rec[self] or _inflight[self]
      if w then w.stopped = true end
      if _waiters[self] ~= nil then
         _c.fix_late_stops = _c.fix_late_stops + 1
      end
      _supersede(self)
   end)
end

-- One bounded receipt per VM at the first real empty-index skip (a periodic-interaction search that stock would
-- have launched with nothing to find); cell skips are counted apart.
function V113._receipt(kind)
   if V113._in_cell or V113._test_present ~= nil or V113._test_user_present ~= nil then
      _c.cell_skips = _c.cell_skips + 1
      return
   end
   if _c.delivered == 0 then
      _c.delivered = 1
      log:always('V113 DELIVERED #1 %s periodic-interaction search parked on an empty index (stock searched with nothing to find)', tostring(kind))
   end
end

local function _fix_current()
   local CA = radiant.mods.require('stonehearth_ace.ai.actions.periodic_interaction.periodic_interaction_current_action')
   assert(type(CA) == 'table', 'current-compound saknas')
   local PC = rawget(CA, '_base_action')
   assert(type(PC) == 'table', '_base_action saknas (current, kompoundform driftad)')
   assert(rawget(PC, '_sperf_v113fix2') == nil, 'fix2 already installed')
   local st = PC.start_thinking
   _pin_fn(st, 'periodic_interaction_current_action', START_PINS.current, 'current start_thinking')
   assert(rawget(PC, 'stop_thinking') == nil,
      'stop_thinking existerar redan (current, kroppsdrift)')
   _publish(PC, '_sperf_v113fix2', true)
   _stock_think2 = st
   V113._PC = PC

   _publish(PC, 'start_thinking', function(self, ai, entity, args)
      if _rec[self] ~= nil and _stock_latched[self] ~= nil then
         _c.fix2_latched_clears = _c.fix2_latched_clears + 1
      end
      _supersede(self)
      if _stock_all or _mp_latched() then
         if not _stock_all then
            _c.mp_delegated = _c.mp_delegated + 1
            V113._drain_all('mp latched')
         end
         return _stock_think2(self, ai, entity, args)
      end
      local gated = false
      local okG = pcall(function()
         local uid = entity:get_id()
         -- G-371: latched instances never park (see fix1). G-376:
         -- their restart also clears any parked in-flight think.
         if _stock_latched[self] == nil and _ready and not _user_present(uid) then
            _park(_waiters2, self, { ai = ai, entity = entity, args = args, uid = uid })
            _c.fix2_empty_skips = _c.fix2_empty_skips + 1
            gated = true
         end
      end)
      if okG and gated then
         V113._receipt('current-user')
         return
      end
      _c.fix2_stock_pass = _c.fix2_stock_pass + 1
      return _stock_think2(self, ai, entity, args)
   end)

   _publish(PC, 'stop_thinking', function(self, ai, entity, args)
      local w = _rec[self] or _inflight[self]
      if w then w.stopped = true end
      if _waiters2[self] ~= nil then
         _c.fix2_late_stops = _c.fix2_late_stops + 1
      end
      _supersede(self)
   end)
end

--[[
   V113CELL (gate v113_cell): C-323 correction -- every arm drives the
   INSTALLED wrappers on the live classes (V113._PA / V113._PC), never a
   private replica. The stock bodies are swapped for recording stubs
   during the cell (declared stub-stock arms; the real stock execution
   is carried by the live boot), presence is forced through the _test_*
   overrides, and both fix surfaces get park/wake/stop/double coverage.
]]
local function _run_cell()
   local fails = {}
   local function check(cond, name)
      if not cond then fails[#fails + 1] = name end
   end
   local PA, PC = V113._PA, V113._PC
   if not PA or not PC then
      log:always('V113CELL FAIL fails=[fixarna inte installerade (v113_fix=true kravs)]')
      return
   end
   local saved1, saved2 = _stock_think, _stock_think2
   local saved_rt = V113._defer_rethrow
   -- Thinkers the live game parked stay out of the cell: only synthetic instances ever meet the stub stock bodies,
   -- and the drain arms count exactly their own. Restored unchanged afterwards.
   local real1, real2 = {}, {}
   for k, w in pairs(_waiters) do real1[k] = w; _waiters[k] = nil end
   for k, w in pairs(_waiters2) do real2[k] = w; _waiters2[k] = nil end
   local saved_all = _stock_all
   _stock_all = false
   -- the cell's synthetic presence overrides test parking on a complete index
   local saved_ready = _ready
   _ready = true
   V113._in_cell = true
   local ok, err = pcall(function()
      local calls1, calls2 = {}, {}
      local rethrown = {}
      _stock_think = function(self) calls1[#calls1 + 1] = self end
      _stock_think2 = function(self) calls2[#calls2 + 1] = self end

      -- FIX 1 arms through the installed wrapper.
      V113._test_present = false
      local i1 = setmetatable({}, { __index = PA })
      i1:start_thinking({}, { get_id = function() return 9001 end }, {})
      check(calls1[1] == nil and _waiters[i1] ~= nil, 'f1 arm1: parkerad via wrapper')
      V113._test_present = true
      V113._maybe_wake()
      check(#calls1 == 1 and calls1[1] == i1 and _waiters[i1] == nil,
         'f1 arm2: exakt en vackning')
      V113._maybe_wake()
      check(#calls1 == 1, 'f1 arm2b: ingen dubbelvackning')
      V113._test_present = false
      local i2 = setmetatable({}, { __index = PA })
      i2:start_thinking({}, { get_id = function() return 9002 end }, {})
      i2:stop_thinking({}, {}, {})
      V113._test_present = true
      V113._maybe_wake()
      check(#calls1 == 1, 'f1 arm3: stoppad thinker vacks aldrig')
      local i3 = setmetatable({}, { __index = PA })
      i3:start_thinking({}, { get_id = function() return 9003 end }, {})
      check(#calls1 == 2 and calls1[2] == i3, 'f1 arm4: icke-tomt index gar stock direkt')

      -- FIX 2 arms through the installed wrapper.
      V113._test_user_present = false
      local u1 = setmetatable({}, { __index = PC })
      u1:start_thinking({}, { get_id = function() return 7101 end }, {})
      check(calls2[1] == nil and _waiters2[u1] ~= nil, 'f2 arm1: parkerad per user')
      V113._test_user_present = nil
      _set(555001, 7101)   -- registry add -> first entity for user 7101
      check(#calls2 == 1 and calls2[1] == u1 and _waiters2[u1] == nil,
         'f2 arm2: user-vackning via registret')
      V113._test_user_present = false
      local u2 = setmetatable({}, { __index = PC })
      u2:start_thinking({}, { get_id = function() return 7102 end }, {})
      u2:stop_thinking({}, {}, {})
      V113._test_user_present = nil
      _set(555002, 7102)
      check(#calls2 == 1, 'f2 arm3: stoppad user-thinker vacks aldrig')
      V113._test_user_present = true
      local u3 = setmetatable({}, { __index = PC })
      u3:start_thinking({}, { get_id = function() return 7103 end }, {})
      check(#calls2 == 2 and calls2[2] == u3, 'f2 arm4: narvarande user gar stock')

      -- THROW arms (G-371): a wake-throw must (a) restore the waiter so
      -- the in-flight think can retry, (b) latch the instance to
      -- permanent stock, (c) propagate the error via the deferred
      -- rethrow hook (stubbed here so the cell stays error-block-free).
      local we0 = _c.wake_errors
      V113._defer_rethrow = function(e) rethrown[#rethrown + 1] = e end
      _stock_think = function(self) error('cellkast1') end
      V113._test_present = false
      local i4 = setmetatable({}, { __index = PA })
      i4:start_thinking({}, { get_id = function() return 9004 end }, {})
      check(_waiters[i4] ~= nil, 'f1 arm5a: kastinstansen parkerad')
      V113._test_present = true
      V113._maybe_wake()
      check(_waiters[i4] ~= nil, 'f1 arm5b: waitern aterstalld efter kast')
      check(#rethrown == 1 and tostring(rethrown[1]):find('cellkast1', 1, true) ~= nil,
         'f1 arm5c: felet propagerat via defer_rethrow')
      V113._maybe_wake()
      check(_waiters[i4] ~= nil and #rethrown == 2,
         'f1 arm5d: exakt en retry per wake-event, fel propagerat igen')
      _stock_think = function(self) calls1[#calls1 + 1] = self end
      V113._maybe_wake()
      check(#calls1 == 3 and calls1[3] == i4 and _waiters[i4] == nil,
         'f1 arm5e: retryn lyckas nar stock ar frisk igen')
      V113._test_present = false
      i4:start_thinking({}, { get_id = function() return 9004 end }, {})
      check(#calls1 == 4 and calls1[4] == i4 and _waiters[i4] == nil,
         'f1 arm5f: latchad instans parkerar aldrig igen (stock direkt)')

      _stock_think2 = function(self) error('cellkast2') end
      V113._test_user_present = false
      local u4 = setmetatable({}, { __index = PC })
      u4:start_thinking({}, { get_id = function() return 7104 end }, {})
      check(_waiters2[u4] ~= nil, 'f2 arm5a: kastinstansen parkerad (user)')
      V113._test_user_present = nil
      _set(555003, 7104)
      check(_waiters2[u4] ~= nil and #rethrown == 3,
         'f2 arm5b: waiter aterstalld + fel propagerat (user)')
      _stock_think2 = function(self) calls2[#calls2 + 1] = self end
      V113._maybe_wake_user(7104)
      check(#calls2 == 3 and calls2[3] == u4 and _waiters2[u4] == nil,
         'f2 arm5c: retryn lyckas nar stock ar frisk (user)')
      V113._test_user_present = false
      u4:start_thinking({}, { get_id = function() return 7104 end }, {})
      check(#calls2 == 4 and calls2[4] == u4 and _waiters2[u4] == nil,
         'f2 arm5d: latchad user-instans gar stock direkt')

      -- Arm 6 (G-376): throw -> RESTART without stop. The latched
      -- instance's new start_thinking must clear the parked in-flight
      -- waiter and run exactly ONE stock think -- never double output.
      _stock_think = function(self) error('cellkast3') end
      V113._test_present = false
      local i5 = setmetatable({}, { __index = PA })
      i5:start_thinking({}, { get_id = function() return 9005 end }, {})
      V113._test_present = true
      V113._maybe_wake()
      check(_waiters[i5] ~= nil and #rethrown == 4,
         'arm6a: kast -> waiter kvar + latch + propagering')
      _stock_think = function(self) calls1[#calls1 + 1] = self end
      V113._test_present = false
      i5:start_thinking({}, { get_id = function() return 9005 end }, {})
      check(#calls1 == 5 and calls1[5] == i5, 'arm6b: restart utan stop = exakt EN stockthink')
      check(_waiters[i5] == nil, 'arm6c: ingen kvarvarande waiter efter restart')
      local n1 = #calls1
      V113._test_present = true
      V113._maybe_wake()
      check(#calls1 == n1, 'arm6d: gammal waiter kan aldrig dubbeltanka')

      -- Arm 7 (G-376): throw -> STOP -> restart (user body).
      _stock_think2 = function(self) error('cellkast4') end
      V113._test_user_present = false
      local u5 = setmetatable({}, { __index = PC })
      u5:start_thinking({}, { get_id = function() return 7105 end }, {})
      V113._test_user_present = nil
      _set(555004, 7105)
      check(_waiters2[u5] ~= nil and #rethrown == 5,
         'arm7a: kast (user) -> waiter kvar + propagering')
      u5:stop_thinking({}, {}, {})
      check(_waiters2[u5] == nil, 'arm7b: stop rensade waitern')
      _stock_think2 = function(self) calls2[#calls2 + 1] = self end
      V113._test_user_present = false
      u5:start_thinking({}, { get_id = function() return 7105 end }, {})
      check(#calls2 == 5 and calls2[5] == u5 and _waiters2[u5] == nil,
         'arm7c: restart efter stop = exakt en stockthink, ingen parkering')
      local n2 = #calls2
      V113._maybe_wake_user(7105)
      check(#calls2 == n2, 'arm7d: ingen dubbelthink efter stop-restart')

      check(_c.wake_errors == we0 + 5, 'throw: wake_errors raknade exakt 5 kast')

      -- Arm 8 (G-376, separate gate): exercises the REAL 0 ms timer
      -- path, producing exactly ONE genuine engine Script Error block
      -- carrying the marker text below. Dedicated diagnostic boots
      -- only; the standard cell stays error-free.
      if radiant.util.get_config('v113_cell_realthrow', false) == true then
         saved_rt('V113 CELLKAST-REAL (avsiktligt: verifierar riktiga 0ms-timerfelvagen)')
         log:always('V113CELL REALTHROW ARMED (exakt 1 attribuerat felblock forvantas)')
      end

      -- Arm 9 (G928): an MP latch drains every parked thinker exactly once and closes parking for good.
      _stock_think = function(self) calls1[#calls1 + 1] = self end
      _stock_think2 = function(self) calls2[#calls2 + 1] = self end
      V113._test_present = false
      V113._test_user_present = false
      local m1 = setmetatable({}, { __index = PA })
      m1:start_thinking({}, { get_id = function() return 9101 end }, {})
      local m2 = setmetatable({}, { __index = PC })
      m2:start_thinking({}, { get_id = function() return 7201 end }, {})
      check(_waiters[m1] ~= nil and _waiters2[m2] ~= nil, 'arm9a: both parked before the latch')
      local c1, c2, d0 = #calls1, #calls2, _c.drained
      V113._test_mp_latched = true
      local m3 = setmetatable({}, { __index = PA })
      m3:start_thinking({}, { get_id = function() return 9102 end }, {})
      check(_waiters[m1] == nil and _waiters2[m2] == nil and _c.drained == d0 + 2, 'arm9b: the latch drained both parked thinkers once')
      check(#calls1 == c1 + 2 and #calls2 == c2 + 1, 'arm9c: drained thinkers and the latched caller each ran stock exactly once')
      V113._test_mp_latched = nil
      local m4 = setmetatable({}, { __index = PA })
      m4:start_thinking({}, { get_id = function() return 9103 end }, {})
      check(_waiters[m4] == nil and #calls1 == c1 + 3, 'arm9d: parking stays closed after the drain')
      _stock_all = false   -- the cell's own reset; a real latch is never undone

      -- Arm 10 (G928): a producer throw after a partial mutation forces stock for good and raises the same error.
      V113._test_present = false
      local p1 = setmetatable({}, { __index = PA })
      p1:start_thinking({}, { get_id = function() return 9104 end }, {})
      local PI = require 'stonehearth_ace.components.periodic_interaction.periodic_interaction_component'
      local pf0 = _c.producer_faults
      -- a fake self: the real ACE set_owner writes current_owner, then mark_changed on a missing datastore throws
      local okp, errp = pcall(function() PI.set_owner({ _sv = {} }, {}) end)
      check(okp == false and errp ~= nil and _c.producer_faults == pf0 + 1, 'arm10a: the producer throw is counted and raised again')
      check(_stock_all == true and _waiters[p1] == nil, 'arm10b: stock for good, the parked thinker drained')
      _stock_all = false

      -- Arm 11 (G-967): a failure after a partial publication puts every published slot back.
      local saved_pub = _published
      _published = {}
      local T = { a = 1 }
      _publish(T, 'a', 2)
      _publish(T, 'b', 3)
      V113._rollback()
      check(T.a == 1 and rawget(T, 'b') == nil, 'arm11: the rollback restores every published slot')
      _published = saved_pub

      -- Cleanup the synthetic registry rows.
      _set(555001, nil); _by_entity[555001] = nil
      _set(555002, nil); _by_entity[555002] = nil
      _set(555003, nil); _by_entity[555003] = nil
      _set(555004, nil); _by_entity[555004] = nil
   end)
   _stock_think = saved1
   _stock_think2 = saved2
   V113._defer_rethrow = saved_rt
   V113._test_present = nil
   V113._test_user_present = nil
   V113._test_mp_latched = nil
   for k in pairs(_waiters) do _waiters[k] = nil end
   for k in pairs(_waiters2) do _waiters2[k] = nil end
   for k, w in pairs(real1) do _waiters[k] = w end
   for k, w in pairs(real2) do _waiters2[k] = w end
   _stock_all = saved_all
   _ready = saved_ready
   V113._in_cell = false
   if not ok then error(err) end
   log:always('V113CELL %s legs=32 (8 grund + 17 throw/latch/restart + 7 mp-drain/producer/rollback)%s',
      #fails == 0 and 'PASS' or 'FAIL',
      #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
end

-- Read-only view for the fixture cell (aoc:drive_v113): index sizes, counters, and for the given entity ids their
-- parked thinkers, mapped entities (as user) and mapped user (as entity). Never mutates.
function V113.cell_snapshot(ids)
   local out = { fix_installed = V113._PA ~= nil and V113._PC ~= nil, stock_all = _stock_all, ready = _ready,
      loaded_world = V113._loaded_world == true,
      present = 0, users = 0, known = 0, waiters1 = 0, waiters2 = 0, counters = {}, parked1 = {}, parked2 = {},
      as_user = {}, as_entity = {} }
   for _ in pairs(_present) do out.present = out.present + 1 end
   for _ in pairs(_by_user) do out.users = out.users + 1 end
   for _ in pairs(_known) do out.known = out.known + 1 end
   for k, v in pairs(_c) do out.counters[k] = v end
   local want = {}
   for _, id in ipairs(ids or {}) do want[id] = true end
   local function owner_id(w)
      local ok, id = pcall(function() return w.entity:get_id() end)
      return ok and id or nil
   end
   for _, w in pairs(_waiters) do
      out.waiters1 = out.waiters1 + 1
      local id = owner_id(w)
      if id and want[id] then out.parked1[tostring(id)] = (out.parked1[tostring(id)] or 0) + 1 end
   end
   for _, w in pairs(_waiters2) do
      out.waiters2 = out.waiters2 + 1
      local id = owner_id(w)
      if id and want[id] then out.parked2[tostring(id)] = (out.parked2[tostring(id)] or 0) + 1 end
   end
   for id in pairs(want) do
      local set, list = _by_user[id], {}
      if set then for eid in pairs(set) do list[#list + 1] = eid end end
      table.sort(list)
      out.as_user[tostring(id)] = table.concat(list, ',')
      out.as_entity[tostring(id)] = _by_entity[id] or 0
   end
   return out
end

local function _refill(dst, src)
   for k in pairs(dst) do dst[k] = nil end
   for k, v in pairs(src) do dst[k] = v end
end

-- G-970 restore census: one snapshot of every entity (the engine's own _radiant.sim.get_all_entities, as in the
-- debugtools entity tracker), seeding fresh tables from valid periodic-interaction components with a real world
-- location and their current_user or current_owner. Nothing is started, no timer is armed, no _sv is written. The
-- tables are published and parking enabled in one non-yielding step; a census or id fault leaves every thinker on
-- stock for good instead.
function V113._seed_from_census(boundary)
   if _ready or _stock_all then
      return
   end
   local seeded = 0
   local ok, err = pcall(function()
      local get_all = _radiant.sim.get_all_entities
      assert(type(get_all) == 'function', 'census API missing')
      local all = get_all()
      assert(type(all) == 'table', 'census is not a table')
      local by_entity, by_user, present, known = {}, {}, {}, {}
      for _, e in pairs(all) do
         local pi = e:get_component('stonehearth_ace:periodic_interaction')
         if pi then
            local eid = e:get_id()
            if e:is_valid() and radiant.entities.get_world_grid_location(e) then
               present[eid] = true
               known[eid] = true
               local uid = _effective_user(pi)
               by_entity[eid] = uid
               if uid ~= nil then
                  by_user[uid] = by_user[uid] or {}
                  by_user[uid][eid] = true
               end
               seeded = seeded + 1
            end
         end
      end
      _refill(_by_entity, by_entity)
      _refill(_by_user, by_user)
      _refill(_present, present)
      _refill(_known, known)
      _c.indexed = seeded
      _ready = true
   end)
   if not ok then
      _c.err = _c.err + 1
      V113._drain_all('restore census: ' .. tostring(err))
      return
   end
   _c.seeded = seeded
   log:always('V113 restore index seeded at %s: %d present periodic-interaction entities; empty-index parking on', tostring(boundary), seeded)
end

function V113.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   -- default ON (C-720; G-970 restore census for loaded worlds); mods.aoc.v113_fix=false is the kill switch
   local fix_on = radiant.util.get_config('v113_fix', true) ~= false
   local shadow_on = radiant.util.get_config('v113_shadow', false) == true
   if not shadow_on and not fix_on then
      log:always('PATCH v113_shadow SKIPPED (gate off)')
      return
   end

   -- G-377 install atomicity: verify EVERY body pin this gate
   -- combination will mutate BEFORE the first mutation, so a failed
   -- guard can never leave the registry or only one action fix live.
   -- The installers keep their own asserts as defense in depth.
   local okp, errp = pcall(function()
      local PI = require 'stonehearth_ace.components.periodic_interaction.periodic_interaction_component'
      assert(type(PI) == 'table', 'PeriodicInteraction missing')
      assert(rawget(PI, '_sperf_v113') == nil, 'already installed')
      local dname = type(rawget(PI, '__user_destroy')) == 'function'
         and '__user_destroy' or 'destroy'
      V113._pin_component(PI, dname)
      -- G-970: a fresh world root holds one non-interaction child at stonehearth_ace:server:required_loaded (batch281)
      -- and no periodic-interaction entity; any other world is a load whose entities were restored before this point,
      -- so its index comes from the restore census at radiant:game_loaded (the stock AI service's boundary too).
      local kids, pi_kids = 0, 0
      local okc, errc = pcall(function()
         local ec = radiant._root_entity:get_component('entity_container')
         for _, child in ec:each_child() do
            kids = kids + 1
            if child:get_component('stonehearth_ace:periodic_interaction') then
               pi_kids = pi_kids + 1
            end
         end
      end)
      assert(okc, 'root census failed: ' .. tostring(errc))
      -- G-968: the MP gate is part of the preflight; an import failure refuses the install instead of running as SP
      local mpg = require 'lib.mp_gate'
      assert(type(mpg) == 'table' and type(mpg.latched) == 'function' and type(mpg.subscribe) == 'function',
         'lib.mp_gate unusable')
      V113._mpg_candidate = mpg
      -- record only (G-971): a root count never decides readiness
      V113._loaded_world = kids > 1 or pi_kids > 0
      assert(type(_radiant.sim) == 'table' and type(_radiant.sim.get_all_entities) == 'function', 'census API missing')
      assert(type(stonehearth) == 'table', 'stonehearth mod object missing for radiant:new_game')
      if not fix_on then
         return
      end
      local CA = radiant.mods.require('stonehearth_ace.ai.actions.periodic_interaction.periodic_interaction_action')
      local PA = rawget(type(CA) == 'table' and CA or {}, '_base_action')
      assert(type(PA) == 'table', 'fix1 _base_action missing')
      assert(rawget(PA, '_sperf_v113fix') == nil, 'fix1 already installed')
      _pin_fn(PA.start_thinking, 'periodic_interaction_action', START_PINS.generic, 'fix1 start_thinking')
      assert(rawget(PA, 'stop_thinking') == nil, 'fix1 stop_thinking preexists')
      local CC = radiant.mods.require('stonehearth_ace.ai.actions.periodic_interaction.periodic_interaction_current_action')
      local PC = rawget(type(CC) == 'table' and CC or {}, '_base_action')
      assert(type(PC) == 'table', 'fix2 _base_action missing')
      assert(rawget(PC, '_sperf_v113fix2') == nil, 'fix2 already installed')
      _pin_fn(PC.start_thinking, 'periodic_interaction_current_action', START_PINS.current, 'fix2 start_thinking')
      assert(rawget(PC, 'stop_thinking') == nil, 'fix2 stop_thinking preexists')
   end)
   if not okp then
      log:always('PATCH v113_%s SKIPPED (preflight: %s)',
         shadow_on and 'shadow' or 'registry', tostring(errp))
      return
   end

   _mpg = V113._mpg_candidate
   V113._mpg_candidate = nil
   -- parking is off before the first wrapper lands, in every world, until the census

   -- One transaction (G-967): the registry (C-323: fix-only installs it without the shadow's divergence
   -- diagnostics) and both action fixes publish together, or every published slot is put back.
   local ok, err = pcall(function()
      _registry(shadow_on)
      if fix_on then
         _fix_generic()
         _fix_current()
      end
   end)
   if not ok then
      V113._rollback()
      _stock_think, _stock_think2, V113._PA, V113._PC = nil, nil, nil, nil
      log:always('PATCH v113_%s SKIPPED (installation rolled back: %s)', shadow_on and 'shadow' or 'registry', tostring(err))
      return
   end
   radiant.events.listen_once(radiant, 'radiant:game_loaded', function()
      V113._seed_from_census('radiant:game_loaded')
   end)
   radiant.events.listen_once(stonehearth, 'radiant:new_game', function()
      V113._seed_from_census('radiant:new_game')
   end)
   log:always('V113 %s world by root count (record only): empty-index parking waits for the one-time census at radiant:game_loaded or radiant:new_game', V113._loaded_world and 'loaded' or 'fresh')
   -- G-968: the latch drains every parked thinker at the moment it happens, not at a later start_thinking
   _mpg.subscribe('v113', function(reason)
      V113._drain_all('mp latched: ' .. tostring(reason))
   end)
   log:always('PATCH v113_%s INSTALLED (transient user->PI-entity index)', shadow_on and 'shadow' or 'registry')
   if fix_on then
      log:always('PATCH v113_fix INSTALLED (fix1: empty-index park, unused-kroppen)')
      log:always('PATCH v113_fix2 INSTALLED (fix2: per-user park, current-kroppen :32-60)')
   end
   if radiant.util.get_config('v113_cell', false) == true then
      local okc, errc = pcall(_run_cell)
      if not okc then
         log:always('V113CELL FAIL err=%s', tostring(errc))
      end
   end

   -- C-324 telemetry requirement: fix-only mode is COMPLETELY silent --
   -- no reporter, no timer. Only the shadow gate may start the interval.
   if not shadow_on then
      return
   end
   local ticks = 0
   local done = false
   local interval = nil
   interval = radiant.set_realtime_interval('sperf v113 summary', 5000, function()
      if done then
         return
      end
      ticks = ticks + 1
      local sp = rawget(_G, 'aoc')
      local finished = sp and sp.benchmark_done == true
      if finished or ticks == 1 or ticks % 12 == 0 then
         local tag = finished and 'FINAL' or 'SUMMARY'
         do
            local users = 0
            for _ in pairs(_by_user) do users = users + 1 end
            local entities = 0
            for _ in pairs(_by_entity) do entities = entities + 1 end
            local present = 0
            for _ in pairs(_present) do present = present + 1 end
            log:always('V113SHADOW %s indexed=%d removed=%d changes=%d startups=%d shutdowns=%d divergence=%d live=%d/%d present=%d gen=%d fix_skips=%d fix_wakeups=%d fix_stock=%d fix_stops=%d fix2_skips=%d fix2_wakeups=%d fix2_stock=%d fix2_stops=%d wake_err=%d err=%d stock_all=%d drained=%d producer_faults=%d mp_delegated=%d delivered=%d cell_skips=%d',
               tag, _c.indexed, _c.removed, _c.user_changes, _c.startups,
               _c.shutdowns, _c.divergence, entities, users, present, _gen,
               _c.fix_empty_skips, _c.fix_wakeups, _c.fix_stock_pass,
               _c.fix_late_stops, _c.fix2_empty_skips, _c.fix2_wakeups,
               _c.fix2_stock_pass, _c.fix2_late_stops, _c.wake_errors, _c.err, _c.stock_all, _c.drained,
               _c.producer_faults, _c.mp_delegated, _c.delivered, _c.cell_skips)
         end
      end
      if finished then
         done = true
         if interval then
            interval:destroy()
            interval = nil
         end
      end
   end)
end

return V113
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file cc8ae406
