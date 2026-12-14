--[[
   V-439 retirement handoff v3 (gates v439_handoff + v439_handoff_cell,
   default OFF). G-567's three defects repaired over v2:

     1. TERMINAL RELEASE: seeded coverage is released exact-once when
        the OLD errand finishes or fails -- class wraps on
        finish_errand/_on_errand_failed release the successor's
        _covered_items entry and reconsider the item exactly once, so
        no item can be blocked permanently.
     2. KEY = inventory + director type + generation. The type is
        derived from the constructor's own allow_stored argument
        (RESTOCK=false, INPUT_BIN=true in _create_restock_directors),
        so the two directors on one inventory can never cross-consume,
        and only the LATEST generation is consumable.
     3. The TTL comment now matches the code: the one-shot loop timer
        clears only unconsumed records (full teardown paths construct
        no successor in the same loop), and a publisher marker is
        dropped once its last started item has been released.

   R14b ordering lesson: stock __init ASSIGNS self._covered_items = {}
   (restock_director.lua:60), so a pre-init seed is clobbered. v3
   therefore installs a pre-init INSTANCE shadow on _on_item_added
   that blocks handoff items during the constructor's own bootstrap
   walk, seeds _covered_items AFTER the original init returns, and
   then removes the shadow -- coverage owns the blocking from there.

   Fail-open everywhere: any fault releases handoff state and leaves
   stock behavior untouched.
]]

local V439H = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v439handoff'))
local _installed = false

local _c = { published = 0, consumed = 0, expired = 0, seeded_items = 0,
             released = 0, release_miss = 0, blocked_pre_init = 0, suppressed = 0,
             destroy_calls = 0, init_calls = 0, err = 0,
             retired_fullness = 0, retired_errands = 0, kept_started = 0, retirements = 0,
             retire_failed = 0, retire_retried = 0, watch_created = 0, watch_released = 0, watch_fails = 0,
             watch_release_failed = 0, watch_listen_failed = 0, watch_held_old = 0 }
V439H.counters = _c

-- G-589: every swallowed fault is attributed to a numbered source so
-- a nonzero err in FINAL2 names its origin instead of being anonymous.
local _err_src = {}
local function _err(tag)
   _c.err = _c.err + 1
   _err_src[tag] = (_err_src[tag] or 0) + 1
end

-- inventory (weak) -> { [dtype] = { gen, items = {id -> entity}, n } }
local _handoff = setmetatable({}, { __mode = 'k' })
-- inventory (weak) -> { [dtype] = latest generation number }
local _gens = setmetatable({}, { __mode = 'k' })
-- inventory (weak) -> { [dtype] = successor instance (weak values) }
local _seed_owner = setmetatable({}, { __mode = 'k' })
V439H._handoff = _handoff

local function _dtype_of(allow_stored)
   return allow_stored and 'IB' or 'RS'
end

local function _started_items(director)
   local items = {}
   local n = 0
   local function add(it)
      local ok, id = pcall(function() return it:get_id() end)
      if ok and id ~= nil and items[id] == nil then
         items[id] = it
         n = n + 1
      end
   end
   for _, errand in pairs(director._errands or {}) do
      if errand.executor ~= nil and errand.lease_expiry == nil then
         if errand.main_item ~= nil then add(errand.main_item) end
         for _, it in ipairs(errand.extra_items or {}) do
            if it ~= nil then add(it) end
         end
      end
   end
   -- G-572 rest 1: coverage this director INHERITED (and has not yet
   -- had released) rides along, so the chain A started -> B consumes
   -- -> B destroys before A's terminal -> C inherits the same
   -- coverage and A's finish/fail still releases C exactly once.
   for id, entity in pairs(director._sperf_v439h_seeded or {}) do
      if items[id] == nil and entity ~= nil then
         items[id] = entity
         n = n + 1
      end
   end
   return items, n
end

-- G-577 rest 1: only the watchdog's direct destroy->constructor may
-- publish/consume. reset_for_tests_only destroys AND recreates
-- directors synchronously (inventory.lua:218-227), and a full
-- Inventory:destroy must leave zero handoff state -- both run inside
-- this finally-safe per-inventory suppression.
local _suppress = setmetatable({}, { __mode = 'k' })

-- G-577 rest 2+3: exact-once release of one seeded id, preserving the
-- terminal kind and the main/extra role (ACE fail puts MAIN in the
-- failed queue and requeues only extras, restock_director.lua:909-932),
-- and purging the id from any PENDING handoff record so a terminated
-- item can never be re-seeded by a later consume (the stable token).
local function _release_id(inv, dtype, id, entity, kind, role)
   -- Token purge in the pending record, regardless of owner state.
   local h = _handoff[inv]
   local pending = h and h[dtype] or nil
   if pending ~= nil and pending.items[id] ~= nil then
      pending.items[id] = nil
      pending.n = pending.n - 1
   end
   local owners = _seed_owner[inv]
   local succ = owners and owners[dtype] or nil
   if succ == nil or succ._sperf_v439h_seeded == nil
         or succ._sperf_v439h_seeded[id] == nil then
      _c.release_miss = _c.release_miss + 1
      return false
   end
   succ._sperf_v439h_seeded[id] = nil
   if succ._covered_items ~= nil
         and succ._covered_items[id] == 'v439_handoff' then
      succ._covered_items[id] = nil
   end
   _c.released = _c.released + 1
   if entity ~= nil then
      if kind == 'fail' and role == 'main' then
         -- ACE fail semantics for the main item (:921-926): it goes to the
         -- successor's _failed_items only (the requeue timer picks it up), never
         -- an immediate reconsider. There is no failed-item queue on the class.
         local okf = pcall(function()
            succ._failed_items[id] = entity
         end)
         if not okf then _err('E1_failed_items') end
      elseif kind == 'finish' and role == 'main' then
         -- Stock finish only uncovers the main item; no requeue.
      else
         -- Extras reconsider exactly once on both terminal kinds.
         pcall(function() succ:_on_item_added(entity) end)
      end
   end
   return true
end

local function _errand_started(errand)
   return errand.executor ~= nil and errand.lease_expiry == nil
end

-- Generation retirement (G-805). ACE's destroy (restock_director.lua:113-135)
-- tears the storage listeners, finder, search and timers but leaves alive on
-- the dead generation: every per-storage fullness listener (:472, closure over
-- the old self) and, for errands nobody has started, the storage lease and the
-- ACE should_restock item listeners (:249; :288/:918 release them only on the
-- terminal paths). Started errands are the handoff's: their items are seeded
-- into the successor and their terminal on this director releases them, so
-- they are kept as they are (no blanket fail). Runs after the stock body.
-- G-806: every release is confirmed or kept. A resource whose destroy throws
-- stays exactly where it was (still reachable through the director's own
-- tables) and is recorded under a strong retry owner; only confirmed releases
-- are counted or delivered.
local _retry = {}   -- rd (strong key) -> { attempts, timer, fullness = {{ls,id,l}}, errands = {eid} }
V439H._retry = _retry
local RETRY_MS, RETRY_MAX = 5000, 6
-- A released lease is replaced by an inert stand-in, never nil: ACE's terminal
-- paths (:288/:918) call storage_space_lease:destroy() unconditionally.
local INERT_LEASE = { destroy = function() end }

local function _release_fullness(ls, id, l)
   local ok = pcall(function() l:destroy() end)
   if ok then ls[id] = nil end
   return ok
end

-- Pending errand: item trackers, then the lease. It leaves _errands only when
-- both are confirmed, so a failed resource stays reachable through it.
local function _release_pending(rd, eid, errand)
   local ok1 = true
   if errand.should_restock_listeners ~= nil then
      if type(rd._destroy_should_restock_status_trackers) == 'function' then
         ok1 = pcall(rd._destroy_should_restock_status_trackers, rd, errand)
      else
         ok1 = pcall(function()
            for k, l in pairs(errand.should_restock_listeners) do
               l:destroy()
               errand.should_restock_listeners[k] = nil
            end
         end)
      end
      if ok1 then errand.should_restock_listeners = nil end
   end
   local ok2 = true
   if errand.storage_space_lease ~= nil and errand.storage_space_lease ~= INERT_LEASE then
      ok2 = pcall(function() errand.storage_space_lease:destroy() end)
      if ok2 then errand.storage_space_lease = INERT_LEASE end
   end
   if ok1 and ok2 then
      rd._errands[eid] = nil
      if rd._errand_last_validated then rd._errand_last_validated[eid] = nil end
      return true
   end
   return false
end

local _arm_retry, _release_watch, _watch_one, _release_old_for
local function _new_rec()
   return { attempts = 0, timer = nil, fullness = {}, errands = {}, watch_arm = {}, watch_release = false }
end
local function _rec_done(rec)
   return #rec.fullness == 0 and #rec.errands == 0 and next(rec.watch_arm) == nil and not rec.watch_release
end

local function _attempt(rd, rec)
   local f_ok, e_ok = 0, 0
   for i = #rec.fullness, 1, -1 do
      local r = rec.fullness[i]
      if r.ls[r.id] == nil then
         table.remove(rec.fullness, i)          -- released elsewhere: not ours to count
      elseif _release_fullness(r.ls, r.id, r.l) then
         table.remove(rec.fullness, i)
         f_ok = f_ok + 1
      end
   end
   for i = #rec.errands, 1, -1 do
      local eid = rec.errands[i]
      local errand = rd._errands and rd._errands[eid]
      if errand == nil then
         table.remove(rec.errands, i)           -- terminated elsewhere
      elseif _release_pending(rd, eid, errand) then
         table.remove(rec.errands, i)
         e_ok = e_ok + 1
      end
   end
   -- Watches whose listen failed: arm now, then release the old coverage that
   -- was held for them (new-before-old, G-807).
   for storage in pairs(rec.watch_arm) do
      if next(rd._errands or {}) == nil then
         rec.watch_arm[storage] = nil            -- nothing left to cover: old listener joins the normal release
         f_ok = f_ok + _release_old_for(rd, storage, rec)
      elseif _watch_one(rd, storage) then
         rec.watch_arm[storage] = nil
         f_ok = f_ok + _release_old_for(rd, storage, rec)
      end
   end
   -- Watch handles whose destroy failed at the last terminal.
   if rec.watch_release then
      if rd._sperf_v439h_watch == nil then
         rec.watch_release = false
      else
         local _, kept = _release_watch(rd, true)
         if kept == 0 then rec.watch_release = false end
      end
   end
   return f_ok, e_ok
end

function V439H._retry_now(rd)
   local rec = _retry[rd]
   if rec == nil then return 0, 0 end
   -- A direct retry supersedes a pending timer (owner-exact, idempotent).
   if rec.timer ~= nil then
      pcall(function() rec.timer:destroy() end)
      rec.timer = nil
   end
   rec.attempts = rec.attempts + 1
   _c.retire_retried = _c.retire_retried + 1
   local f_ok, e_ok = _attempt(rd, rec)
   _c.retired_fullness = _c.retired_fullness + f_ok
   _c.retired_errands = _c.retired_errands + e_ok
   if _rec_done(rec) then
      _retry[rd] = nil
   elseif rec.attempts < RETRY_MAX then
      _arm_retry(rd)
   elseif not rec.reported then
      -- The record stays (strong key): the resources remain reachable and named.
      rec.reported = true
      local wa = 0
      for _ in pairs(rec.watch_arm) do wa = wa + 1 end
      log:always('V439 RETIRE FAILED after %d attempts: fullness=%d pending_errands=%d watch_arm=%d watch_release=%s still held',
         rec.attempts, #rec.fullness, #rec.errands, wa, tostring(rec.watch_release))
   end
   return f_ok, e_ok
end

_arm_retry = function(rd)
   local rec = _retry[rd]
   if rec == nil or rec.timer ~= nil then return end
   local ok = pcall(function()
      rec.timer = radiant.set_realtime_timer('aoc v439 retire retry', RETRY_MS, function()
         rec.timer = nil
         V439H._retry_now(rd)
      end)
   end)
   if not ok then _err('E7_retry_timer') end
end

local function _rec_for(rd)
   local rec = _retry[rd]
   if rec == nil then rec = _new_rec(); _retry[rd] = rec end
   return rec
end

-- Started errands keep their storage-full cancel (G-806/G-807): ACE's
-- fullness callback (:472-481) fails EVERY errand to a storage that fills,
-- started ones included. One generation-owned listener per storage with kept
-- errands mirrors it for this director's remaining errands -- armed BEFORE the
-- old coverage is torn (a storage whose watch could not be armed keeps its
-- old listener until the retry arms one) -- and is released with the last of
-- them. A watch handle whose destroy throws stays owned and is retried; the
-- callback lets _on_errand_failed's error propagate exactly as ACE's does.
_release_watch = function(rd, from_retry)
   local watch = rd._sperf_v439h_watch
   if watch == nil then return 0, 0 end
   local released, kept = 0, 0
   for storage, h in pairs(watch) do
      if pcall(function() h:destroy() end) then
         watch[storage] = nil
         released = released + 1
      else
         kept = kept + 1
      end
   end
   _c.watch_released = _c.watch_released + released
   if kept == 0 then
      rd._sperf_v439h_watch = nil
   elseif not from_retry then
      _c.watch_release_failed = _c.watch_release_failed + kept
      local rec = _rec_for(rd)
      rec.watch_release = true
      _arm_retry(rd)
   end
   return released, kept
end
local function _release_watch_if_done(rd)
   if rd._sperf_v439h_watch ~= nil and next(rd._errands or {}) == nil then _release_watch(rd) end
end
V439H._release_watch_if_done = _release_watch_if_done

_watch_one = function(rd, storage)
   local watch = rd._sperf_v439h_watch or {}
   if watch[storage] ~= nil then return true end
   local okl, h = pcall(radiant.events.listen, storage, 'stonehearth:storage:fullness_changed', function(is_full)
      if is_full then
         -- Exact ACE :473-479 semantics for this generation's remaining errands;
         -- an error in _on_errand_failed propagates as ACE's would.
         for eid, e in pairs(rd._errands or {}) do
            if e.storage == storage then
               _c.watch_fails = _c.watch_fails + 1
               rd:_on_errand_failed(eid)
            end
         end
         _release_watch_if_done(rd)
      end
   end)
   if okl and h ~= nil then
      watch[storage] = h
      rd._sperf_v439h_watch = watch
      _c.watch_created = _c.watch_created + 1
      return true
   end
   _c.watch_listen_failed = _c.watch_listen_failed + 1
   _err('E9_watch_listen')
   return false
end

local function _storage_id(storage)
   local ok, id = pcall(function() return storage:get_id() end)
   if ok then return id end
   return nil
end

-- Release the old fullness listener of one storage (held while its watch was
-- missing); a failed destroy joins the fullness retry list. Returns confirmed count.
_release_old_for = function(rd, storage, rec)
   local sid = _storage_id(storage)
   if sid == nil then return 0 end
   local n = 0
   for _, entry in pairs(rd._storages_by_filter or {}) do
      local ls = entry.fullness_listeners
      local l = type(ls) == 'table' and ls[sid] or nil
      if l ~= nil then
         if _release_fullness(ls, sid, l) then
            n = n + 1
         else
            rec.fullness[#rec.fullness + 1] = { ls = ls, id = sid, l = l }
         end
      end
   end
   return n
end

local function _retire_generation(rd)
   local fullness, errands, kept, failed, held = 0, 0, 0, 0, 0
   local rec = _new_rec()
   -- 1. Kept started errands and their storages; new watch before old coverage goes.
   local kept_storages = {}
   for _, errand in pairs(rd._errands or {}) do
      if _errand_started(errand) then
         kept = kept + 1
         if errand.storage ~= nil then kept_storages[errand.storage] = true end
      end
   end
   local hold_ids = {}
   for storage in pairs(kept_storages) do
      if not _watch_one(rd, storage) then
         rec.watch_arm[storage] = true
         local sid = _storage_id(storage)
         if sid ~= nil then hold_ids[sid] = true end
      end
   end
   -- 2. Old fullness listeners: released, except where the replacement is still missing.
   for _, entry in pairs(rd._storages_by_filter or {}) do
      local ls = entry.fullness_listeners
      if type(ls) == 'table' then
         for id, l in pairs(ls) do
            if hold_ids[id] then
               held = held + 1
            elseif _release_fullness(ls, id, l) then
               fullness = fullness + 1
            else
               failed = failed + 1
               rec.fullness[#rec.fullness + 1] = { ls = ls, id = id, l = l }
            end
         end
      end
   end
   -- 3. Pending errands.
   for eid, errand in pairs(rd._errands or {}) do
      if _errand_started(errand) then
         -- kept (counted above)
      elseif _release_pending(rd, eid, errand) then
         errands = errands + 1
      else
         failed = failed + 1
         rec.errands[#rec.errands + 1] = eid
      end
   end
   _c.retired_fullness = _c.retired_fullness + fullness
   _c.retired_errands = _c.retired_errands + errands
   _c.kept_started = _c.kept_started + kept
   _c.watch_held_old = _c.watch_held_old + held
   if failed > 0 then _c.retire_failed = _c.retire_failed + failed end
   if not _rec_done(rec) then
      local existing = _retry[rd]
      if existing ~= nil then
         for _, r in ipairs(rec.fullness) do existing.fullness[#existing.fullness + 1] = r end
         for _, e in ipairs(rec.errands) do existing.errands[#existing.errands + 1] = e end
         for s in pairs(rec.watch_arm) do existing.watch_arm[s] = true end
         rec = existing
      else
         _retry[rd] = rec
      end
      _arm_retry(rd)
   end
   if (fullness + errands) > 0 and not V439H._in_cell then
      _c.retirements = _c.retirements + 1
      -- One bounded receipt per VM at the first real delivery; confirmed releases only.
      if _c.retirements == 1 then
         log:always('V439 DELIVERED #2 retired director generation: %d fullness listeners, %d pending errands released, %d started errands kept for the handoff, %d releases pending retry (ACE left them all alive)',
            fullness, errands, kept, failed)
      end
   end
   return fullness, errands, kept, failed
end
V439H._retire_generation = _retire_generation

local function _install()
   local RD = radiant.mods.require('stonehearth.services.server.inventory.restock_director')
   assert(type(RD) == 'table', 'RestockDirector saknas')
   assert(rawget(RD, '_sperf_v439h') == nil, 'already patched')
   assert(type(rawget(RD, '__init')) == 'function', '__init saknas')
   assert(type(RD.finish_errand) == 'function'
      and type(RD._on_errand_failed) == 'function'
      and type(RD._on_item_added) == 'function', 'errandytor saknas')
   RD._sperf_v439h = true

   local destroy_key = (type(rawget(RD, '__user_destroy')) == 'function')
      and '__user_destroy' or 'destroy'
   local old_destroy = RD[destroy_key]
   assert(type(old_destroy) == 'function', 'destroy saknas')
   local dd = debug.getinfo(old_destroy, 'S')
   log:always('V439HANDOFF FORM destroy_key=%s ager=%s:%d',
      destroy_key, tostring(dd.short_src), dd.linedefined or -1)

   local class_on_item_added = RD._on_item_added
   local MPG = require 'lib.mp_gate'   -- SP-only: latched MP publishes/consumes nothing

   RD[destroy_key] = function(self, ...)
      if MPG.latched() then return old_destroy(self, ...) end
      _c.destroy_calls = _c.destroy_calls + 1
      local ok = pcall(function()
         local inv = self._inventory
         if inv == nil then return end
         if _suppress[inv] then
            _c.suppressed = (_c.suppressed or 0) + 1
            return   -- reset/full teardown: no publish (G-577)
         end
         local dtype = self._sperf_v439h_dtype or 'RS'
         local items, n = _started_items(self)
         if n > 0 then
            local gens = _gens[inv]
            if not gens then gens = {}; _gens[inv] = gens end
            gens[dtype] = (gens[dtype] or 0) + 1
            local rec = { gen = gens[dtype], items = items, n = n }
            local h = _handoff[inv]
            if not h then h = {}; _handoff[inv] = h end
            h[dtype] = rec
            self._sperf_v439h_pub = { inv = inv, dtype = dtype,
                                      gen = rec.gen, remaining = n }
            _c.published = _c.published + 1
            -- TTL: a same-loop successor construction consumes the
            -- record; otherwise (full teardown -- Inventory:destroy /
            -- reset_for_tests_only construct nothing) this one-shot
            -- sweep clears it so zero handoff state survives.
            radiant.on_game_loop_once('aoc v439 handoff ttl', function()
               local hh = _handoff[inv]
               if hh ~= nil and hh[dtype] == rec then
                  hh[dtype] = nil
                  _c.expired = _c.expired + 1
               end
            end)
         end
      end)
      if not ok then _err('E2_release') end
      -- Stock body exactly once (its error propagates unchanged and retires
      -- nothing), then this generation's leftovers.
      local rets = { pcall(old_destroy, self, ...) }
      if not rets[1] then error(rets[2], 0) end
      local okr = pcall(_retire_generation, self)
      if not okr then _err('E6_retire') end
      return unpack(rets, 2)
   end

   local old_init = RD.__init
   RD.__init = function(self, inventory, allow_stored, ...)
      if MPG.latched() then return old_init(self, inventory, allow_stored, ...) end
      _c.init_calls = _c.init_calls + 1
      local dtype = _dtype_of(allow_stored)
      self._sperf_v439h_dtype = dtype
      local rec = nil
      pcall(function()
         if inventory ~= nil and _suppress[inventory] then
            return   -- reset-recreated director: never consumes (G-577)
         end
         local h = inventory ~= nil and _handoff[inventory] or nil
         local cand = h and h[dtype] or nil
         if cand ~= nil then
            -- Claim exact-once, latest generation by construction
            -- (publish always overwrites the dtype slot).
            h[dtype] = nil
            rec = cand
            -- Pre-init shadow: the constructor's own storage/item
            -- bootstrap must never select a handoff item; coverage
            -- takes over after the seed below.
            -- Every further argument goes through: ACE's _ensure_started passes is_first_time
            -- (restock_director.lua:355), which :404 and :990 read (CR-900, Codex G-1443 #3).
            self._on_item_added = function(s, item, ...)
               local okid, id = pcall(function() return item:get_id() end)
               if okid and id ~= nil and rec.items[id] ~= nil then
                  _c.blocked_pre_init = _c.blocked_pre_init + 1
                  return
               end
               return class_on_item_added(s, item, ...)
            end
         end
      end)
      local ok, err = pcall(old_init, self, inventory, allow_stored, ...)
      if not ok then
         -- Fail-open: drop the claim entirely (the TTL record is
         -- already consumed; started errands fall back to today's
         -- stock behavior) and rethrow verbatim.
         if rec ~= nil then
            pcall(function() self._on_item_added = nil end)
            _err('E3_terminal_guard')
         end
         error(err, 0)
      end
      if rec ~= nil then
         local oks = pcall(function()
            self._covered_items = self._covered_items or {}
            self._sperf_v439h_seeded = {}
            -- The seed keeps the ENTITY so an inherited republish
            -- (G-572 rest 1) and the terminal reconsider both have it.
            for id, entity in pairs(rec.items) do
               self._covered_items[id] = 'v439_handoff'
               self._sperf_v439h_seeded[id] = entity
               _c.seeded_items = _c.seeded_items + 1
            end
            self._on_item_added = nil   -- coverage owns blocking now
            local owners = _seed_owner[inventory]
            if not owners then owners = setmetatable({}, { __mode = 'v' }); _seed_owner[inventory] = owners end
            owners[dtype] = self
            _c.consumed = _c.consumed + 1
            -- One bounded receipt per VM at the first real delivery: the
            -- successor director took over errands stock would have dropped.
            if _c.consumed == 1 and not V439H._in_cell then log:always('V439 DELIVERED #1 restock director handoff consumed by its successor (%d items)', rec.n or 0) end
         end)
         if not oks then _err('E4_owner_reg') end
      end
   end

   -- Terminal release: the OLD errand's finish/fail on the retired
   -- publisher releases the successor's coverage exact-once and
   -- reconsiders each id exactly once.
   -- R15 lesson: finish_errand(entity, errand_id) carries the id as
   -- ARGUMENT 2, _on_errand_failed(errand_id) as argument 1 -- the
   -- fail route released correctly while finish silently missed.
   -- G-577 rest 2: the snapshot preserves the main/extra ROLE and the
   -- wrap its terminal KIND, so the release can mirror stock's exact
   -- semantics per item.
   local function wrap_terminal(name, id_pos, kind)
      local old = RD[name]
      RD[name] = function(self, a1, a2, ...)
         local errand_id = (id_pos == 2) and a2 or a1
         local snapshot = nil
         local pub = self._sperf_v439h_pub
         if pub ~= nil then
            pcall(function()
               local errand = self._errands and self._errands[errand_id]
               if errand ~= nil then
                  snapshot = { main = nil, extras = {} }
                  local function idof(it)
                     local okid, id = pcall(function() return it:get_id() end)
                     return okid and id or nil
                  end
                  if errand.main_item ~= nil then
                     local id = idof(errand.main_item)
                     if id ~= nil then
                        snapshot.main = { id = id, entity = errand.main_item }
                     end
                  end
                  for _, it in ipairs(errand.extra_items or {}) do
                     if it ~= nil then
                        local id = idof(it)
                        if id ~= nil then snapshot.extras[id] = it end
                     end
                  end
               end
            end)
         end
         -- G-572 rest 2: finally-form -- the release runs even when
         -- stock finish/fail throws, and the original error is then
         -- rethrown verbatim.
         local rets = { pcall(old, self, a1, a2, ...) }
         if snapshot ~= nil and pub ~= nil then
            pcall(function()
               if snapshot.main ~= nil then
                  if _release_id(pub.inv, pub.dtype, snapshot.main.id,
                        snapshot.main.entity, kind, 'main') then
                     pub.remaining = pub.remaining - 1
                  end
               end
               for id, entity in pairs(snapshot.extras) do
                  if _release_id(pub.inv, pub.dtype, id, entity, kind, 'extra') then
                     pub.remaining = pub.remaining - 1
                  end
               end
               if pub.remaining <= 0 then
                  self._sperf_v439h_pub = nil
               end
            end)
         end
         -- A retired generation drops its storage-full watch with its last errand.
         if self._sperf_v439h_watch ~= nil then pcall(_release_watch_if_done, self) end
         if not rets[1] then
            error(rets[2], 0)
         end
         return unpack(rets, 2)
      end
   end
   wrap_terminal('finish_errand', 2, 'finish')
   wrap_terminal('_on_errand_failed', 1, 'fail')

   -- G-577 rest 1: suppression wraps on the two full-teardown paths.
   local ok_inv = pcall(function()
      local Inv = radiant.mods.require('stonehearth.services.server.inventory.inventory')
      assert(type(Inv) == 'table', 'Inventory saknas')
      for _, mname in ipairs({ 'reset_for_tests_only', 'destroy' }) do
         local oldm = Inv[mname]
         if type(oldm) == 'function' and rawget(Inv, '_sperf_v439h_' .. mname) == nil then
            Inv['_sperf_v439h_' .. mname] = true
            Inv[mname] = function(inv_self, ...)
               _suppress[inv_self] = (_suppress[inv_self] or 0) + 1
               local rets = { pcall(oldm, inv_self, ...) }
               local depth = (_suppress[inv_self] or 1) - 1
               if depth <= 0 then _suppress[inv_self] = nil
               else _suppress[inv_self] = depth end
               if not rets[1] then
                  error(rets[2], 0)
               end
               return unpack(rets, 2)
            end
         end
      end
   end)
   if not ok_inv then _err('E5_inventory_hook') end

   log:always('PATCH v439_handoff INSTALLED (v3: typ+generationsnyckel, pre-init-shadow + post-init-seed, exact-once terminal release)')
   radiant.events.listen_once(radiant, 'aoc:benchmark:complete', function()
      -- The cell runs 300 ms after completion, so this second row is
      -- the one that carries its counters.
      radiant.set_realtime_timer('aoc v439h final2', 6000, function()
         local by = {}
         for k, v in pairs(_err_src) do by[#by + 1] = k .. ':' .. v end
         table.sort(by)
         log:always('V439HANDOFF FINAL2 published=%d consumed=%d expired=%d seeded_items=%d released=%d release_miss=%d blocked_pre_init=%d suppressed=%d retired_fullness=%d retired_errands=%d kept_started=%d retire_failed=%d retire_retried=%d watch_created=%d watch_released=%d watch_fails=%d watch_release_failed=%d watch_listen_failed=%d watch_held_old=%d err=%d err_by_src=%s',
            _c.published, _c.consumed, _c.expired, _c.seeded_items,
            _c.released, _c.release_miss, _c.blocked_pre_init, (_c.suppressed or 0),
            _c.retired_fullness, _c.retired_errands, _c.kept_started,
            _c.retire_failed, _c.retire_retried, _c.watch_created, _c.watch_released, _c.watch_fails,
            _c.watch_release_failed, _c.watch_listen_failed, _c.watch_held_old, _c.err,
            #by > 0 and table.concat(by, ',') or 'none')
      end)
      log:always('V439HANDOFF FINAL published=%d consumed=%d expired=%d seeded_items=%d released=%d release_miss=%d blocked_pre_init=%d destroy_calls=%d init_calls=%d err=%d',
         _c.published, _c.consumed, _c.expired, _c.seeded_items,
         _c.released, _c.release_miss, _c.blocked_pre_init,
         _c.destroy_calls, _c.init_calls, _c.err)
   end)
end

--------------------------------------------------------------------
-- Cell (gate v439_handoff_cell): the four-state replacement on the
-- REAL chain, outside any dispatch, now with the terminal-release and
-- dtype-separation arms.
--------------------------------------------------------------------
local function _run_cell()
   local fails = {}
   local function check(cond, name)
      if not cond then
         fails[#fails + 1] = name
         log:always('V439HCELL LEG FAIL %s', name)
      end
   end

   local inv = stonehearth.inventory:get_inventory('player_1')
   assert(inv, 'player_1 inventory saknas')
   local storage_entity, chosen_sc = nil, nil
   for _, s in pairs(inv:get_all_public_storage()) do
      local sc = s:get('stonehearth:storage')
      if sc then
         local trial = {}
         for i = 1, 3 do
            trial[i] = sc:reserve_space(nil, 'restock errand')
            if not trial[i] then break end
         end
         local got = #trial
         for i = 1, got do pcall(function() trial[i]:destroy() end) end
         if got == 3 then storage_entity, chosen_sc = s, sc; break end
      end
   end
   assert(storage_entity, 'ingen storage med 3 lediga leases')

   local RDC = radiant.mods.require('stonehearth.services.server.inventory.restock_director')
   local item = nil
   for _, it in pairs(inv:get_all_items()) do
      if it and it:is_valid() then item = it; break end
   end
   assert(item, 'inga items')
   local item_id = item:get_id()

   local function mk_director(allow_stored)
      return RDC(inv, allow_stored or false,
         function(sc) return sc == chosen_sc end)
   end
   local function fab_started(rd, eid)
      local only_entry = nil
      for _, e in pairs(rd._storages_by_filter) do only_entry = e end
      assert(only_entry, 'ingen filterentry')
      local dir_storage = nil
      for _, s in pairs(only_entry.storages) do dir_storage = s end
      local fkey = nil
      for _, key in pairs(rd._storage_filters) do fkey = key end
      local lease = chosen_sc:reserve_space(nil, 'restock errand')
      assert(lease, 'ingen lease')
      rd._errands[eid] = {
         filter_fn = only_entry.filter_fn, filter_key = fkey,
         main_item = item,
         item_location = radiant.entities.get_world_grid_location(item)
            or _radiant.csg.Point3(0, 0, 0),
         extra_items = {}, storage = dir_storage,
         storage_space_lease = lease, score = 0,
         executor = item,   -- started: executor set, no lease_expiry
      }
   end
   local function teardown(rd)
      for eid, er in pairs(rd._errands) do
         pcall(function() er.storage_space_lease:destroy() end)
         rd._errands[eid] = nil
      end
      for _, entry in pairs(rd._storages_by_filter) do
         for id, l in pairs(entry.fullness_listeners) do
            pcall(function() l:destroy() end)
            entry.fullness_listeners[id] = nil
         end
      end
      pcall(function()
         if rd._generate_on_next_frame_timer then
            rd._generate_on_next_frame_timer:destroy()
            rd._generate_on_next_frame_timer = nil
         end
      end)
   end

   -- P1-P4: publish -> consume -> coverage -> no-dup.
   local A = mk_director(false)
   fab_started(A, 920001)
   local pub0 = V439H.counters.published
   A:destroy()
   check(V439H.counters.published == pub0 + 1, 'P1: handoff publicerad')
   local B = mk_director(false)
   check(B._covered_items ~= nil and B._covered_items[item_id] == 'v439_handoff',
      'P2: coverage seedad EFTER konstruktorn (klobbras inte)')
   -- v3.2 stores the ENTITY in the release table (inheritance needs
   -- it), so the arm checks presence, not the old boolean.
   check(B._sperf_v439h_seeded ~= nil and B._sperf_v439h_seeded[item_id] ~= nil,
      'P3: releasetabellen armerad')
   local q0 = B._restockable_items_queue:get_size()
   B:_on_item_added(item)
   check(B._restockable_items_queue:get_size() == q0,
      'P4: tackt id koas inte (noll cross-generation-duplicates)')

   -- P6 (G-577 roles): FINISH of a MAIN item releases coverage
   -- exact-once but does NOT reconsider -- stock finish only uncovers
   -- the main item.
   local rel0 = V439H.counters.released
   A:finish_errand(item, 920001)
   check(V439H.counters.released == rel0 + 1
         and B._covered_items[item_id] == nil
         and B._sperf_v439h_seeded[item_id] == nil,
      'P6: terminal release exakt en gang + coverage slappt')
   local q1 = B._restockable_items_queue:get_size()
   check(q1 == q0, 'P6b: finish-main reconsiderar INTE (stocksemantik)')

   -- P8: a second finish is a no-op on the release path.
   local miss0 = V439H.counters.release_miss
   A:finish_errand(item, 920001)
   check(V439H.counters.released == rel0 + 1
         and V439H.counters.release_miss >= miss0,
      'P8: dubbel finish slapper inte tva ganger')
   teardown(A)

   -- P7 (G-577 roles): FAIL of a MAIN item releases coverage AND puts
   -- the item on the successor's failed queue -- never an immediate
   -- reconsider (ACE :909-932 semantics).
   local C = mk_director(false)
   fab_started(C, 920002)
   C:destroy()
   local D = mk_director(false)
   local relF = V439H.counters.released
   check(D._covered_items[item_id] == 'v439_handoff', 'P7a: seed pa plats')
   local qd0 = D._restockable_items_queue:get_size()
   C:_on_errand_failed(920002)
   check(V439H.counters.released == relF + 1
         and D._covered_items[item_id] == nil,
      'P7: fail-vagen slapper ocksa exakt en gang')
   check(D._failed_items[item_id] ~= nil
         and D._restockable_items_queue:get_size() == qd0,
      'P7b: fail-main gar till failed-kon, inte reconsider')
   teardown(C)
   B:destroy(); teardown(B)
   D:destroy(); teardown(D)

   -- P9: dtype separation -- an IB publisher's handoff is invisible to
   -- an RS successor.
   local E = mk_director(true)    -- IB
   fab_started(E, 920003)
   E:destroy()
   local F = mk_director(false)   -- RS successor: must NOT consume IB
   check(F._covered_items == nil or F._covered_items[item_id] == nil
         or F._covered_items[item_id] ~= 'v439_handoff',
      'P9a: RS-successor konsumerar inte IB-handoff')
   local G = mk_director(true)    -- IB successor consumes it
   check(G._covered_items[item_id] == 'v439_handoff',
      'P9b: IB-successor konsumerar IB-handoff')
   E:finish_errand(item, 920003)
   teardown(E)
   F:destroy(); teardown(F)
   G:destroy(); teardown(G)

   -- P10-P12 (G-805): generation retirement on destroy. A started errand is
   -- kept for the handoff; a pending one loses its lease and item trackers;
   -- every fullness listener of the dead generation is gone.
   local function count_fullness(rd)
      local n = 0
      for _, entry in pairs(rd._storages_by_filter) do
         for _ in pairs(entry.fullness_listeners) do n = n + 1 end
      end
      return n
   end
   local H = mk_director(false)
   fab_started(H, 920004)
   local pending_lease = { destroyed = 0 }
   function pending_lease:destroy() self.destroyed = self.destroyed + 1 end
   local trackers = { destroyed = 0 }
   function trackers:destroy() self.destroyed = self.destroyed + 1 end
   H._errands[920005] = {
      filter_fn = H._errands[920004].filter_fn, filter_key = H._errands[920004].filter_key,
      main_item = item, item_location = H._errands[920004].item_location,
      extra_items = {}, storage = H._errands[920004].storage,
      storage_space_lease = pending_lease, score = 0,
      executor = nil,   -- pending: nobody started it
      should_restock_listeners = { [item_id] = trackers },
   }
   local fl0 = count_fullness(H)
   local rf0, re0, ks0 = V439H.counters.retired_fullness, V439H.counters.retired_errands, V439H.counters.kept_started
   H:destroy()
   check(fl0 >= 1 and count_fullness(H) == 0 and V439H.counters.retired_fullness == rf0 + fl0,
      'P10: alla fullness-lyssnare i den doda generationen rivs vid destroy')
   check(H._errands[920005] == nil and pending_lease.destroyed == 1 and trackers.destroyed == 1
         and V439H.counters.retired_errands == re0 + 1,
      'P11: ej startad errand slapper lease och item-lyssnare och lamnar tabellen')
   check(H._errands[920004] ~= nil and V439H.counters.kept_started == ks0 + 1,
      'P11b: startad errand behalls (ingen blanket-fail)')
   local I = mk_director(false)   -- consumes H's handoff of the started errand
   check(I._covered_items[item_id] == 'v439_handoff', 'P12a: handoff av den startade erranden konsumeras efter retirement')
   local relH = V439H.counters.released
   H:finish_errand(item, 920004)
   check(H._errands[920004] == nil and V439H.counters.released == relH + 1 and I._covered_items[item_id] == nil,
      'P12: den behallna erranden terminerar normalt och slapper efterträdarens coverage')
   teardown(H)
   I:destroy(); teardown(I)

   -- P13-P15 (G-806): each of the three release paths throws once -> the
   -- resource stays where it was, nothing is counted, the retry owner holds
   -- it, and the retry releases it exactly once.
   local function mk_pending(rd, eid, lease, tr)
      rd._errands[eid] = {
         filter_fn = nil, filter_key = nil, main_item = item,
         item_location = radiant.entities.get_world_grid_location(item) or _radiant.csg.Point3(0, 0, 0),
         extra_items = {}, storage = storage_entity,
         storage_space_lease = lease, score = 0, executor = nil,
         should_restock_listeners = tr,
      }
   end
   local function fake_res(fail_times)
      local r = { destroyed = 0, left = fail_times or 0 }
      function r:destroy()
         if self.left > 0 then self.left = self.left - 1; error('injected destroy failure', 0) end
         self.destroyed = self.destroyed + 1
      end
      return r
   end
   -- P13: fullness destroy throws.
   local J = mk_director(false)
   local jentry = nil
   for _, e in pairs(J._storages_by_filter) do jentry = e end
   local jid, jreal = next(jentry.fullness_listeners)
   local jfake = fake_res(1)
   local jreal_destroyed = 0
   jentry.fullness_listeners[jid] = { destroy = function() jfake:destroy(); jreal:destroy(); jreal_destroyed = jreal_destroyed + 1 end }
   local rf13, ff13 = V439H.counters.retired_fullness, V439H.counters.retire_failed
   J:destroy()
   check(jentry.fullness_listeners[jid] ~= nil and V439H.counters.retired_fullness == rf13
         and V439H.counters.retire_failed == ff13 + 1 and V439H._retry[J] ~= nil,
      'P13: kastande fullness-destroy: slot kvar, ingen rakning, retryagare armerad')
   local f13 = V439H._retry_now(J)
   check(f13 == 1 and jentry.fullness_listeners[jid] == nil and jreal_destroyed == 1
         and V439H.counters.retired_fullness == rf13 + 1 and V439H._retry[J] == nil,
      'P13b: retry slapper handlet exakt en gang och stanger agaren')
   teardown(J)
   -- P14: lease destroy throws (trackers already released once).
   local K = mk_director(false)
   local klease, ktr = fake_res(1), fake_res(0)
   mk_pending(K, 920006, klease, { [item_id] = ktr })
   local re14 = V439H.counters.retired_errands
   K:destroy()
   check(K._errands[920006] ~= nil and ktr.destroyed == 1 and klease.destroyed == 0
         and V439H.counters.retired_errands == re14 and V439H._retry[K] ~= nil,
      'P14: kastande lease-destroy: erranden stannar nabar, trackers rivna en gang, ingen rakning')
   local _, e14 = V439H._retry_now(K)
   check(e14 == 1 and K._errands[920006] == nil and klease.destroyed == 1 and ktr.destroyed == 1
         and V439H.counters.retired_errands == re14 + 1 and V439H._retry[K] == nil,
      'P14b: retry slapper leasen; forst da lamnar erranden tabellen')
   teardown(K)
   -- P15: tracker cleanup throws (lease released once, then inert).
   local L = mk_director(false)
   local llease, ltr = fake_res(0), fake_res(1)
   mk_pending(L, 920007, llease, { [item_id] = ltr })
   L:destroy()
   check(L._errands[920007] ~= nil and ltr.destroyed == 0 and llease.destroyed == 1 and V439H._retry[L] ~= nil,
      'P15: kastande tracker-cleanup: erranden kvar, leasen slappt en gang')
   local _, e15 = V439H._retry_now(L)
   check(e15 == 1 and L._errands[920007] == nil and ltr.destroyed == 1 and llease.destroyed == 1,
      'P15b: retry river trackern, leasen rors inte igen')
   teardown(L)

   -- P16-P17 (G-806): the kept started errand keeps a storage-full cancel
   -- through a generation-owned watch on its storage (a fake sender so the
   -- live directors' listeners never see the trigger); the watch is released
   -- with the last kept errand.
   local M = mk_director(false)
   fab_started(M, 920008)
   local fake_storage = { id = 'aoc_v439_fake_storage_1' }
   M._errands[920008].storage = fake_storage
   local wc0 = V439H.counters.watch_created
   M:destroy()
   check(M._errands[920008] ~= nil and M._sperf_v439h_watch ~= nil and M._sperf_v439h_watch[fake_storage] ~= nil
         and V439H.counters.watch_created == wc0 + 1,
      'P16: startad errand far en generationsagd storage-full-vakt')
   local N = mk_director(false)
   check(N._covered_items[item_id] == 'v439_handoff', 'P16b: handoffen konsumerad efter retirement')
   local wf0 = V439H.counters.watch_fails
   radiant.events.trigger(fake_storage, 'stonehearth:storage:fullness_changed', true)
   check(M._errands[920008] == nil and V439H.counters.watch_fails == wf0 + 1 and N._covered_items[item_id] == nil
         and N._failed_items[item_id] ~= nil and M._sperf_v439h_watch == nil,
      'P16c: full storage failar den startade erranden som ACE, slapper eftertradarens coverage, river vakten')
   teardown(M); N:destroy(); teardown(N)
   local O = mk_director(false)
   fab_started(O, 920009)
   O._errands[920009].storage = { id = 'aoc_v439_fake_storage_2' }
   O:destroy()
   local P = mk_director(false)
   local wr0 = V439H.counters.watch_released
   O:finish_errand(item, 920009)
   check(O._sperf_v439h_watch == nil and V439H.counters.watch_released == wr0 + 1 and O._errands[920009] == nil
         and P._covered_items[item_id] == nil,
      'P17: sista behallna erranden terminerar normalt -> vakten slapps')
   teardown(O); P:destroy(); teardown(P)

   log:always('V439HCELL %s sha=%s schema=4 arms=27 (P5/TTL doms via expired i FINAL)%s',
      #fails == 0 and 'PASS' or 'FAIL',
      tostring(radiant.util.get_config('v439_sha', 'na')),
      #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
end

function V439H.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v439_handoff', true) ~= true then
      log:always('PATCH v439_handoff SKIPPED (kill switch mods.aoc.v439_handoff=false)')
      return
   end
   local ok, err = pcall(_install)
   if not ok then
      log:always('PATCH v439_handoff SKIPPED err=' .. tostring(err))
      return
   end
   if radiant.util.get_config('v439_handoff_cell', false) == true then
      radiant.events.listen_once(radiant, 'aoc:benchmark:complete', function()
         radiant.set_realtime_timer('aoc v439h cell', 300, function()
            V439H._in_cell = true   -- provenance: no DELIVERED from synthetic directors
            local okc, errc = pcall(_run_cell)
            V439H._in_cell = false
            if not okc then
               log:always('V439HCELL FAIL korfel=' .. tostring(errc))
            end
         end)
      end)
   end
end

return V439H
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 96aef217
