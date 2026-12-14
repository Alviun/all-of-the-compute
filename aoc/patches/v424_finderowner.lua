--[[
   V-424 (CPU #19; default ON since 2026-10-09 by Alviun's choice on the changed later RNG draws and timers (see
   "Changed" below); kill switch mods.aoc.v424_fix=false; SP only via lib.mp_gate).

   ACE FoodAvailableObserver:_wakeup (stonehearth_ace/monkey_patches/ace_food_available_observer.lua:52-102) assigns
   two fresh item-finder subscription handles to self._ground_if (:73) and self._storage_if (:93). Stock releases them
   only in _reset_timer (stonehearth/ai/observers/food_available_observer.lua:83-100; found callbacks and stop) and in
   V-145's destroy wrapper. Both-exhausted does not re-arm (ACE :36-50), so a looking_for_food event without a stop
   (ACE eat_action.lua:13-40 start_thinking, :83-87 reconsider -> :108-118) arms a new timer (stock :67-75) and the next
   _wakeup overwrites the live pair without destroying it. The superseded subscriptions stay registered for the life of
   the entity's item finder component: when the entity has moved, their ItemSearch and native finder stay live (two
   per overwrite); at the same location the shared search keeps both callback sets. A later found on a superseded
   subscription runs _reset_timer again (one more default-RNG draw and timer per stale callback, and it tears down the
   current pair), and a later exhaustion of a superseded search counts toward the current failure set.

   Fix: the original body runs unchanged. While it runs, each retained real handle sits in its field behind an
   exactly-once forwarder, so the body's own _reset_timer (a found replayed synchronously by add_found_cb) releases it
   exactly where stock does. After the body returns, every retained handle the body did not release is released once:
   its callbacks leave the search and, when no other subscriber remains, the search and its native finder are
   destroyed. The new subscriptions exist before the release, so a same-key search is reused exactly as in stock (no
   extra native start, the same synchronous exhausted/found replays). A release that throws is never booked: the
   handle stays owned in a pending list that the next wrapped wakeup retries. A throwing body propagates unchanged (no
   pcall); a forwarder left in a field forwards the next stock destroy once.

   Unchanged: the body's calls and their order, its RNG draws, timers, notifications and synchronous callbacks.
   Changed, by design: superseded callbacks no longer fire later (no stale-location found -> _reset_timer, no stale
   exhaustion -> _set_failure, no second _reset_timer from a shared search). Those later RNG draws, timers and
   notification ticks are the default-on decision.

   MP delegates to the original body. Handles whose destroy closure is not the pinned real-subscription closure (the
   nil-location dummy, foreign finders) are left untouched. Install refuses unless _wakeup, _reset_timer,
   _on_started_looking, ItemSearch destroy/empty and find_reachable_entity_type (stock, or AOC V-130 k6a over the pinned
   stock body) match their pinned spans and body hashes; a census or ledger wrapper on these slots makes it SKIP.

   Receipt: one bounded `V424 DELIVERED #1` the first time, outside a cell, a superseded handle is released that stock
   would have left subscribed. Observers whose entity id is in V424._cell_ids, or wakeups while V424._in_cell is set,
   book cell_* counters and never consume it.
]]

local MPGate = require 'lib.mp_gate'
local TXN = require 'lib.txn_install'

local V424 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v424'))
local _installed = false
local _c = { wakeups = 0, retained = 0, released = 0, stock_released = 0, kept_in_field = 0, foreign_handle = 0,
             release_err = 0, pending = 0, retried_ok = 0, delegated_mp = 0,
             cell_wakeups = 0, cell_retained = 0, cell_released = 0, cell_stock_released = 0,
             delivered = 0, receipt_err = 0 }
V424.counters = _c
V424._in_cell = false
V424._cell_ids = {}
V424.orig = nil
V424.find_owner = nil

local ACE_VERSION_LOCK = '0.9.6.22/0.9.6.22b'   -- lib/ace_version.lua decides
local OBS_SRC = 'ai/observers/food_available_observer.lua'
local ACE_SRC = 'monkey_patches/ace_food_available_observer.lua'
local IF_SRC = 'components/item_finder/item_finder.lua'
local IS_SRC = 'components/item_finder/item_search.lua'
local V130_SRC = 'patches/v130_wins.lua'
local PINS = {
   wakeup = { ACE_SRC, 52, 102, '1b2d62a8:2082' },
   reset_timer = { OBS_SRC, 83, 100, '9d6713f2:363' },
   started = { OBS_SRC, 67, 75, '2a4d7f22:545' },
   find = { IF_SRC, 11, 66, 'fd604373:2515' },
   find_v130 = { V130_SRC, 439, 534, 'e1c87c23:3332' },   -- 2026-11-21: moved 14 lines by A2's filter generation (G-1333); body unchanged
   search_destroy = { IS_SRC, 33, 46, '355c0a0f:578' },
   search_empty = { IS_SRC, 48, 52, '8433fb30:292' },
}
V424.PINS = PINS
-- Destroy closures of real subscription handles, nested in the pinned find bodies (their bytecode is part of those
-- hashes). The nil-location dummies (item_finder.lua:13, v130_wins.lua:441) release nothing and are not proxied.
local HANDLE_SPANS = {
   { IF_SRC, 50, 64 },
   { V130_SRC, 518, 532 },
}

-- Retained handles' forwarders (weak: a forwarder lives as long as a field or the pending list holds it).
local _mine = setmetatable({}, { __mode = 'k' })
-- Superseded forwarders whose release threw: { p = forwarder, cell = bool, tries = n, owner = observer }; strong,
-- owned until released.
local _pending = {}
V424._pending = _pending
local RETRY_PER_WAKEUP = 4

function V424.body_hash(fn)
   if type(fn) ~= 'function' or type(string.dump) ~= 'function' then return nil, 'no dump' end
   local ok, d = pcall(require('lib.body_dump').dump, fn)
   if not ok or type(d) ~= 'string' or #d < 21 then return nil, 'dump failed' end
   local sizet = d:byte(9)
   if sizet ~= 4 and sizet ~= 8 then return nil, 'unexpected size_t ' .. tostring(sizet) end
   local len = 0
   for k = sizet, 1, -1 do len = len * 256 + d:byte(12 + k) end
   local body = d:sub(12 + sizet + len + 1)
   if #body == 0 then return nil, 'empty body' end
   local h = 5381
   for k = 1, #body do
      h = (h * 33 + body:byte(k)) % 4294967296
   end
   return string.format('%08x:%d', h, #body)
end

local function _src(fn)
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or d.short_src or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   return src, d.linedefined, d.lastlinedefined
end

local function _ends_with_path(src, suffix)
   if src == suffix then return true end
   local n = #suffix
   return #src > n and src:sub(-n) == suffix and src:sub(-n - 1, -n - 1) == '/'
end

local function _matches(fn, p)
   if type(fn) ~= 'function' then return false, 'missing' end
   local src, first, last = _src(fn)
   if not (_ends_with_path(src, p[1]) and first == p[2] and last == p[3]) then
      return false, src .. ':' .. tostring(first) .. '-' .. tostring(last)
   end
   local h, why = V424.body_hash(fn)
   if h ~= p[4] then return false, 'body ' .. tostring(h or why) .. ' pinned ' .. p[4] end
   return true
end
V424._matches = _matches

local function _real_handle(h)
   if type(h) ~= 'table' then return false end
   local d = rawget(h, 'destroy')
   if type(d) ~= 'function' then return false end
   local src, first, last = _src(d)
   for _, s in ipairs(HANDLE_SPANS) do
      if first == s[2] and last == s[3] and _ends_with_path(src, s[1]) then return true end
   end
   return false
end
V424._real_handle = _real_handle

local function _is_cell(self)
   if V424._in_cell then return true end
   if next(V424._cell_ids) == nil then return false end
   local ok, id = pcall(function() return self._entity:get_id() end)
   return ok and V424._cell_ids[id] == true
end

-- The exactly-once forwarder. Stock calls field:destroy() (_reset_timer :84-92, V-145, V-413); the first successful
-- call reaches the real handle, later calls are no-ops. A throwing destroy propagates to that caller as stock's would
-- and leaves the handle held, so a later call forwards again.
local function _forwarder(h)
   local p = { released = false }
   p.destroy = function()
      if p.released then return end
      h:destroy()
      p.released = true
   end
   _mine[p] = true
   return p
end

-- The field's handle as a forwarder, or nil when there is nothing this module may release.
local function _retain(self, field)
   local h = self[field]
   if h == nil then return nil end
   if _mine[h] then
      if h.released then return nil end
      return h
   end
   if not _real_handle(h) then
      if type(h) == 'table' and type(rawget(h, 'destroy')) == 'function' then
         local src, first = _src(rawget(h, 'destroy'))
         -- the nil-location dummy is expected; anything else is counted
         if not ((first == 13 and _ends_with_path(src, IF_SRC)) or (first == 441 and _ends_with_path(src, V130_SRC))) then
            _c.foreign_handle = _c.foreign_handle + 1
         end
      else
         _c.foreign_handle = _c.foreign_handle + 1
      end
      return nil
   end
   local p = _forwarder(h)
   self[field] = p
   return p
end

local function _book_release(self, cell)
   if cell then
      _c.cell_released = _c.cell_released + 1
      return
   end
   _c.released = _c.released + 1
   if _c.delivered == 0 then
      _c.delivered = 1
      if not pcall(function()
         log:always('V424 DELIVERED #1 a FoodAvailable wakeup of %s released a superseded item-finder subscription that stock keeps registered',
            tostring(self and self._entity))
      end) then _c.receipt_err = _c.receipt_err + 1 end
   end
end

local function _release(self, p, cell)
   local ok, err = pcall(p.destroy, p)
   if ok then
      _book_release(self, cell)
      return true
   end
   _c.release_err = _c.release_err + 1
   _pending[#_pending + 1] = { p = p, cell = cell, tries = 1, owner = self }
   _c.pending = #_pending
   if _c.release_err <= 3 then
      pcall(function()
         log:always('V424 release of a superseded subscription failed (kept owned, retried at the next wakeup) #%d: %s', _c.release_err, tostring(err))
      end)
   end
   return false
end

-- Retries the oldest `limit` entries (those pending before the current wakeup), at most RETRY_PER_WAKEUP of them.
local function _retry(limit)
   local i, n = 1, 0
   limit = math.min(limit or #_pending, RETRY_PER_WAKEUP)
   while i <= #_pending and n < limit do
      local e = _pending[i]
      n = n + 1
      local ok = pcall(e.p.destroy, e.p)
      if ok and e.p.released then
         table.remove(_pending, i)
         _c.retried_ok = _c.retried_ok + 1
         _book_release(e.owner, e.cell)
      else
         e.tries = e.tries + 1
         _c.release_err = _c.release_err + 1
         i = i + 1
      end
   end
   _c.pending = #_pending
end
V424._retry = _retry

local function _settle(self, p, cell)
   if p == nil then return end
   if p.released then
      -- the body's own _reset_timer released it where stock does
      if cell then _c.cell_stock_released = _c.cell_stock_released + 1 else _c.stock_released = _c.stock_released + 1 end
      return
   end
   if rawequal(self._ground_if, p) or rawequal(self._storage_if, p) then
      -- still the observer's handle: it stays and forwards the next stock destroy once
      _c.kept_in_field = _c.kept_in_field + 1
      return
   end
   _release(self, p, cell)
end

-- ace_food_available_observer.lua:52-102, run unchanged between the retain and the release.
local function _wakeup(self, ...)
   if MPGate.latched() then
      _c.delegated_mp = _c.delegated_mp + 1
      V424.orig(self, ...)
      return
   end
   local pg = _retain(self, '_ground_if')
   local ps = _retain(self, '_storage_if')
   local cell = _is_cell(self)
   if cell then _c.cell_wakeups = _c.cell_wakeups + 1 else _c.wakeups = _c.wakeups + 1 end
   -- earlier failures are retried after the body, so the body still meets the registry stock would leave
   local before = #_pending
   if pg == nil and ps == nil then
      V424.orig(self, ...)
   else
      if cell then _c.cell_retained = _c.cell_retained + 1 else _c.retained = _c.retained + 1 end
      V424.orig(self, ...)
      _settle(self, pg, cell)
      _settle(self, ps, cell)
   end
   if before > 0 then _retry(before) end
end
V424.wakeup = _wakeup

local function _resolve()
   local FAO = radiant.mods.require('stonehearth.ai.observers.food_available_observer')
   assert(type(FAO) == 'table', 'FoodAvailableObserver missing')
   local IFC = radiant.mods.require('stonehearth.components.item_finder.item_finder')
   assert(type(IFC) == 'table', 'ItemFinderComponent missing')
   local IS = radiant.mods.require('stonehearth.components.item_finder.item_search')
   assert(type(IS) == 'table', 'ItemSearch missing')
   for _, ch in ipairs({
      { rawget(FAO, '_wakeup'), PINS.wakeup, 'FoodAvailableObserver._wakeup' },
      { rawget(FAO, '_reset_timer'), PINS.reset_timer, 'FoodAvailableObserver._reset_timer' },
      { rawget(FAO, '_on_started_looking'), PINS.started, 'FoodAvailableObserver._on_started_looking' },
      { rawget(IS, '__user_destroy') or rawget(IS, 'destroy'), PINS.search_destroy, 'ItemSearch destroy' },
      { rawget(IS, 'empty'), PINS.search_empty, 'ItemSearch.empty' },
   }) do
      local ok, why = _matches(ch[1], ch[2])
      assert(ok, ch[3] .. ' is not the pinned body: ' .. tostring(why))
   end
   local find = rawget(IFC, 'find_reachable_entity_type')
   local old = rawget(IFC, '_sperf_old_find_reachable_entity_type')
   local owner
   if old == nil then
      local ok, why = _matches(find, PINS.find)
      assert(ok, 'find_reachable_entity_type is not the pinned stock body: ' .. tostring(why))
      owner = 'stock'
   else
      local okO, whyO = _matches(old, PINS.find)
      assert(okO, 'V-130 k6a base is not the pinned stock body: ' .. tostring(whyO))
      local okN, whyN = _matches(find, PINS.find_v130)
      assert(okN, 'find_reachable_entity_type is not the pinned V-130 k6a body: ' .. tostring(whyN))
      owner = 'v130_k6a'
   end
   return FAO, owner
end
V424._resolve = _resolve

-- deps = { version = ACE version string, fault_arm = string|nil }
function V424.arm(deps)
   return TXN.run('v424_fix', function(t)
      local FAO, owner
      t:preflight(function()
         assert(require('lib.ace_version').known(deps.version, 'v424_finderowner'), 'ACE ' .. tostring(deps.version) .. ' != locked ' .. ACE_VERSION_LOCK)
         FAO, owner = _resolve()
         assert(rawget(FAO, '_aoc_v424') == nil, 'already patched')
      end)
      V424.orig = rawget(FAO, '_wakeup')
      V424.find_owner = owner
      t:mut(FAO, '_wakeup', _wakeup)
      t:fault('after_wakeup')
      t:sentinel(FAO, '_aoc_v424', true)
      t:commit()
   end, deps.fault_arm)
end

function V424.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v424_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   -- Default ON since 2026-10-09: Alviun approved closing the superseded finder subscriptions (their later reset
   -- timers, RNG draws and stale notifications go with them); C-720 fix 11/0 + control 11/0.
   local gate = radiant.util.get_config('v424_fix', true)
   if gate ~= true then
      log:always('PATCH v424_fix SKIPPED (kill switch mods.aoc.v424_fix=%s)', tostring(gate))
      return
   end
   local ok, err = pcall(function()
      assert(rawget(_G, 'stonehearth_ace'), 'ACE not present (vanilla mode)')
      local info = radiant.resources.load_json('/stonehearth_ace/version.json')
      local okA, errA = V424.arm({ version = info and tostring(info.version) })
      assert(okA, errA)
   end)
   log:always('PATCH v424_fix %s', ok and ('INSTALLED (ACE FoodAvailableObserver._wakeup runs unchanged; the superseded ground/storage subscriptions it overwrites are released once afterwards, finder owner '
      .. tostring(V424.find_owner) .. '; MP delegates to stock)') or ('SKIPPED err=' .. tostring(err)))
   if ok then
      pcall(function() require('lib.perf_counters').register('v424', _c) end)
   end
end

return V424
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 5664504a
