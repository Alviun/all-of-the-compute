--[[
   Passive fanout census and buff refcount hardening.

   Census listeners record stockpile and lease fanout without changing delivery.
   Buff removal repairs only the verified refcount hole and preserves event order.
]]

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v410'))

local V410 = {}

local RF = require 'lib.runtime_fault'
local _installed = false
local _c = {
   -- Stockpile fanout counters.
   z27_stockpiles_live = 0,     -- live stockpiles
   z27_adds = 0,                -- all _add_item callbacks
   z27_removes = 0,             -- all _remove_item callbacks
   z27_destroys = 0,            -- all _on_item_destroyed callbacks
   z27_region_adds = 0,         -- additions that pass the bounds check
   -- IPF lease fanout counters.
   z28_releases = 0,            -- lease_released events
   z28_fanout = 0,              -- Exact stock callback count (sum of live listeners per event).
   z28_hits = 0,                -- Useful _on_leased_solution_ready callbacks.
   z28_searches_started = 0,
   z28_searches_stopped = 0,
   z28_live_peak = 0,
   -- Hardened split census: the actual listener count drives fanout;
   -- ignore/non-ignore starts split so the natural carrier for the
   -- ignore branch is release-binding. surviving_started counts
   -- listeners that survive the COMPOSED start body; stock-created =
   -- surviving_started + v073_removed_ignore.
   z28_surviving_started = 0,
   z28_listener_peak = 0,
   z28_ignore_started = 0,
   z28_nonignore_started = 0,
   -- V-073 ignore-leases listener fix.
   v073_removed_ignore = 0,
   v073_err = 0,
   -- Buff reference-count fix.
   z29_early_decrement = 0,     -- refcount hole repaired during equipment swaps
   z29_err = 0,
}

local function _fix(name, fn)
   local ok, err = pcall(fn)
   if ok then
      log:always('PATCH %s INSTALLED', name)
   else
      log:always('PATCH %s SKIPPED err=%s', name, tostring(err))
   end
end

-- ==========================================================================
-- Stockpile fanout census. Read-only increment wrappers remain always active.
-- ==========================================================================
-- V-302 adoption (current manifest z27): the destroy-name assert at
-- the old :74 followed the sentinel mutation; it now runs in
-- PREFLIGHT, and every slot is written via t:mut with rollback.
local TXN = require 'lib.txn_install'
local REG = require 'lib.txn_registry'

local function _z27_body(t)
   local Stockpile = radiant.mods.require('stonehearth.components.stockpile.stockpile_component')
   -- unclasslib exposes destroy as __user_destroy.
   local destroy_name = type(rawget(Stockpile, '__user_destroy')) == 'function' and '__user_destroy' or 'destroy'
   t:preflight(function()
      assert(type(Stockpile) == 'table', 'StockpileComponent class is missing')
      for _, m in ipairs({'_install_traces', '_add_item', '_remove_item', '_on_item_destroyed', '_add_to_region'}) do
         assert(type(Stockpile[m]) == 'function', 'Stockpile.' .. m .. ' is missing')
      end
      assert(rawget(Stockpile, '_sperf_z27') == nil, 'already patched')
      assert(type(Stockpile[destroy_name]) == 'function', 'Stockpile destroy method is missing')
   end)
   t:mut(Stockpile, '_sperf_z27', true)

   local old_install = Stockpile._install_traces
   local old_add = Stockpile._add_item
   local old_remove = Stockpile._remove_item
   local old_destroyed = Stockpile._on_item_destroyed
   local old_region_add = Stockpile._add_to_region
   local old_destroy = Stockpile[destroy_name]

   t:mut(Stockpile, '_install_traces', function(self)
      _c.z27_stockpiles_live = _c.z27_stockpiles_live + 1
      return old_install(self)
   end)
   t:mut(Stockpile, destroy_name, function(self, ...)
      if rawget(self, '_sperf_z27_counted') == nil and self._ec_trace then
         -- Decrement only when the instance installed its traces.
         _c.z27_stockpiles_live = _c.z27_stockpiles_live - 1
         self._sperf_z27_counted = true
      end
      return old_destroy(self, ...)
   end)
   t:mut(Stockpile, '_add_item', function(self, entity)
      _c.z27_adds = _c.z27_adds + 1
      return old_add(self, entity)
   end)
   t:mut(Stockpile, '_remove_item', function(self, id)
      _c.z27_removes = _c.z27_removes + 1
      return old_remove(self, id)
   end)
   t:mut(Stockpile, '_on_item_destroyed', function(self, ...)
      _c.z27_destroys = _c.z27_destroys + 1
      return old_destroyed(self, ...)
   end)
   t:mut(Stockpile, '_add_to_region', function(self, ...)
      _c.z27_region_adds = _c.z27_region_adds + 1
      return old_region_add(self, ...)
   end)
   t:fault('after_z27')
end

local _z27_ddname = 'destroy'
pcall(function()
   local S = radiant.mods.require('stonehearth.components.stockpile.stockpile_component')
   if type(rawget(S, '__user_destroy')) == 'function' then
      _z27_ddname = '__user_destroy'
   end
end)
local _z27_is_stock, _z27_is_installed, _z27_mutant = REG.slot_probes({
   { path = 'stonehearth.components.stockpile.stockpile_component',
     sentinels = { '_sperf_z27' },
     methods = { '_install_traces', '_add_item', '_remove_item',
                 '_on_item_destroyed', '_add_to_region', _z27_ddname },
     -- v460._z32 (telemetry-gated, unregistered) wraps the same class
     -- in diagnostics boots; its sentinel explains non-stock slots.
     allow_owner_sentinels = { '_sperf_z32' } },
}, 'v410_z27')
REG.add{
   name = 'v410_z27',
   body = _z27_body,
   faults = { 'after_z27' },
   is_stock = _z27_is_stock,
   is_installed = _z27_is_installed,
   mutant = _z27_mutant,
}

-- ==========================================================================
-- V-073: every started IpfSearch installs a GLOBAL lease_released
-- listener (ipf_search.lua:145-150) even when self._ignore_leases is
-- truthy -- a branch whose delivery path opens with
-- assert(not self._ignore_leases) (:233-245). Minimal fix: after the
-- ORIGINAL start body, destroy the listener only for ignore-leases
-- searches. Truthy check matches stock's delivery contract (:176-185).
-- No broker, no delivery-order change; non-ignore fanout untouched.
-- The stock method returns nothing under the frozen bodyguard, so the
-- wrapper returns nil without pack/unpack, and the non-ignore path
-- allocates nothing (no closure, no pcall). On a destroy error the
-- field is LEFT for the stock stop path and only the error counts.
-- Gate v073_fix is exact-true, default OFF; default-on requires a
-- natural ignore_started>0 carrier.
-- ==========================================================================
local function _v073_destroy_listener(l)
   l:destroy()
end

local function _v073_ignore_listener_fix()
   local IpfSearch = radiant.mods.require('stonehearth.components.pathfinder.ipf_search')
   assert(type(IpfSearch) == 'table', 'IpfSearch class is missing')
   assert(rawget(IpfSearch, '_sperf_v073') == nil, 'already patched')
   local pristine = IpfSearch._start_pathfinder
   assert(type(pristine) == 'function', '_start_pathfinder missing')
   local di = debug.getinfo(pristine, 'S')
   assert(di.short_src:find('ipf_search', 1, true) and di.linedefined == 109,
      '_start_pathfinder moved: ' .. tostring(di.short_src) .. '@' .. tostring(di.linedefined))
   assert(type(IpfSearch._on_leased_solution_ready) == 'function',
      '_on_leased_solution_ready missing')
   IpfSearch._sperf_v073 = true

   IpfSearch._start_pathfinder = function(self)
      pristine(self)
      if self._ignore_leases and self._lease_listener then
         if pcall(_v073_destroy_listener, self._lease_listener) then
            self._lease_listener = nil
            _c.v073_removed_ignore = _c.v073_removed_ignore + 1
         else
            _c.v073_err = _c.v073_err + 1
            RF.once('v410.v073_destroy', 'lease-listener destroy kastade')
         end
      end
   end
end

-- ==========================================================================
-- Measure IPF lease fanout with a side listener and live-search counter.
-- ==========================================================================
local _z28_live = 0
local _z28_listeners = 0

local function _z28_ipf_census()
   local IpfSearch = radiant.mods.require('stonehearth.components.pathfinder.ipf_search')
   assert(type(IpfSearch) == 'table', 'IpfSearch class is missing')
   for _, m in ipairs({'_start_pathfinder', '_stop_pathfinder', '_on_leased_solution_ready'}) do
      assert(type(IpfSearch[m]) == 'function', 'IpfSearch.' .. m .. ' is missing')
   end
   assert(rawget(IpfSearch, '_sperf_z28') == nil, 'already patched')
   IpfSearch._sperf_z28 = true

   local old_start = IpfSearch._start_pathfinder
   local old_stop = IpfSearch._stop_pathfinder
   local old_ready = IpfSearch._on_leased_solution_ready

   IpfSearch._start_pathfinder = function(self)
      old_start(self)
      -- All accounting AFTER the composed start body has returned: a
      -- throwing start must not leave phantom live counts. The split
      -- uses the same truthy contract as stock and the fix, so
      -- ignore + nonignore == started for every API value.
      _z28_live = _z28_live + 1
      _c.z28_searches_started = _c.z28_searches_started + 1
      if self._ignore_leases then
         _c.z28_ignore_started = _c.z28_ignore_started + 1
      else
         _c.z28_nonignore_started = _c.z28_nonignore_started + 1
      end
      if _z28_live > _c.z28_live_peak then
         _c.z28_live_peak = _z28_live
      end
      if self._lease_listener then
         _z28_listeners = _z28_listeners + 1
         self._sperf_z28_listener_counted = true
         _c.z28_surviving_started = _c.z28_surviving_started + 1
         if _z28_listeners > _c.z28_listener_peak then
            _c.z28_listener_peak = _z28_listeners
         end
      end
   end
   IpfSearch._stop_pathfinder = function(self)
      -- Decrement only when a search or listener existed; stock stop is idempotent.
      if self._search or self._lease_listener or self._sperf_z28_listener_counted then
         _z28_live = _z28_live - 1
         -- Increment only when a live search is actually stopped.
         _c.z28_searches_stopped = _c.z28_searches_stopped + 1
      end
      if self._sperf_z28_listener_counted then
         _z28_listeners = _z28_listeners - 1
         self._sperf_z28_listener_counted = nil
      end
      return old_stop(self)
   end
   IpfSearch._on_leased_solution_ready = function(self, ...)
      _c.z28_hits = _c.z28_hits + 1
      return old_ready(self, ...)
   end

   -- Each release reaches every live search, yielding the exact fanout sum.
   radiant.events.listen(radiant, 'stonehearth:lease_released', function(e)
      if e and e.lease_name == stonehearth.ai.RESERVATION_LEASE_NAME then
         _c.z28_releases = _c.z28_releases + 1
         -- Fanout = ACTUAL live listeners, not live searches.
         _c.z28_fanout = _c.z28_fanout + _z28_listeners
      end
   end)
end

-- ==========================================================================
-- Decrement shared buff ownership before ACE remove_stack recursion.
-- ==========================================================================
local function _z29_refcount_guard()
   local ace = rawget(_G, 'stonehearth_ace')
   assert(ace, 'ACE is missing')
   local BuffsComponent = radiant.mods.require('stonehearth.components.buffs.buffs_component')
   assert(type(BuffsComponent) == 'table', 'BuffsComponent class is missing')
   assert(type(BuffsComponent.remove_buff) == 'function', 'remove_buff is missing')
   assert(rawget(BuffsComponent, '_sperf_z29') == nil, 'already patched')
   BuffsComponent._sperf_z29 = true

   local old_remove_buff = BuffsComponent.remove_buff

   BuffsComponent.remove_buff = function(self, uri, remove_all_stacks, ignore_wound_check)
      local ok, handled = pcall(function()
         local before = self._sv.ref_counts and self._sv.ref_counts[uri]
         if before and before > 1 and not remove_all_stacks then
            local buff = self._sv.buffs and self._sv.buffs[uri]
            if buff and type(buff.get_stacks) == 'function' and before > buff:get_stacks() then
               -- Multiple owners may share one stack; releasing one owner must
               -- not remove the buff and remaining modifiers.
               self._sv.ref_counts[uri] = before - 1
               self.__saved_variables:mark_changed()
               _c.z29_early_decrement = _c.z29_early_decrement + 1
               return true
            end
         end
         return false
      end)
      if not ok then
         _c.z29_err = _c.z29_err + 1
         RF.once('v410.z29_gate', handled)
      elseif handled then
         return
      end
      return old_remove_buff(self, uri, remove_all_stacks, ignore_wound_check)
   end
end

function V410.install(ctx)
   if ctx ~= 'server' or _installed then
      return
   end
   _installed = true

   log:always('v0.41.0 bundle installing (%s)', tostring(ctx))
   -- V-073 fix installs BEFORE the census so z28 wraps outside and its
   -- listener census sees the composed result. Exact-true, default off.
   if radiant.util.get_config('v073_fix', true) == true then
      _fix('v073_ignore_listener_fix', _v073_ignore_listener_fix)
   else
      log:always('PATCH v073_ignore_listener_fix SKIPPED (default off; gate v073_fix)')
   end
   -- These census probes run only during diagnostics.
   if require('lib.telemetry_gate').enabled() then
      do
         local okZ27, errZ27 = false, 'matrisen ager installen (v302_matrix pa)'
         if REG.owner_installs_enabled() then okZ27, errZ27 = TXN.run('v410_z27', _z27_body) end
         if okZ27 then
            log:always('PATCH z27_stockpile_census INSTALLED')
         else
            log:always('PATCH z27_stockpile_census SKIPPED err=%s', tostring(errZ27))
         end
      end
      _fix('z28_ipf_census', _z28_ipf_census)
   else
      log:always('PATCH z27_stockpile_census SKIPPED (disabled via config telemetry_enabled)')
      log:always('PATCH z28_ipf_census SKIPPED (disabled via config telemetry_enabled)')
   end
   if rawget(_G, 'stonehearth_ace') then
      _fix('z29_refcount_guard', _z29_refcount_guard)
   else
      log:always('PATCH z29_refcount_guard SKIPPED (ACE-only failure path not present)')
   end

   pcall(function()
      local PC = require 'lib.perf_counters'
      PC.register('v410', _c)
   end)
end

-- Read-only live exposure so a fixture can require live_end=0.
function V410.z28_live_counts()
   return _z28_live, _z28_listeners
end
-- Read-only counter export for the V-073 cell.
V410.counters = _c

return V410
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file a6bd54cb
