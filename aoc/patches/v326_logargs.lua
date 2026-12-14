--[[
   V-326 (G-323, D): AStarSearch evaluates three unconditional tostring
   calls per add/remove before its info loggers (stock astar_search.lua
   :40 two in add_destination, :69 one in remove_destination). When info
   logging is active, Log.format performs the exact same conversion for
   a %s slot; when info is off the logger is a no-op but the arguments
   were still evaluated -- tostring on an entity userdata builds its
   full "id name uri" string every call on a hot pathfinder path.

   Fix contract: pass the raw destination/callback to the same %s slots,
   same positions and order. Ownership per G-327 D-3: the ACTIVE
   add_destination body is V-187's replica when v187_fix is on -- its
   raw-args branch lives in v187_astar.lua behind this same v326_fix
   gate. This module owns remove_destination (version-locked full stock
   replica of :68-88 with the raw callback) and, ONLY when V-187 is off
   or absent, a version-locked stock replica of add_destination :39-61.
   Body drift, double-wrap or any error keeps stock (fail-open).

   Error-order note (fixture-relevant): with a throwing __tostring and
   info ACTIVE, both forms throw from the same info() statement (stock
   during argument evaluation, raw inside Log.format). With info OFF the
   raw form no longer evaluates tostring at all -- that is the win.
]]

local V326 = {}

local _installed = false
local _c = { adds = 0, removes = 0, add_owned_by_v187 = 0, err = 0 }
V326.counters = _c

-- Locks are seam-injectable (G-407 fault-matrix): production uses the
-- stock astar_search line locks; the cell passes locks matching its
-- mock bodies' real debug info so the atomicity FAIL paths can be
-- driven mechanically.
local PROD_LOCKS = {
   remove = { src = 'astar_search', from = 68, to = 88 },
   add = { src = 'astar_search', from = 39, to = 61 },
}

local function _check_lock(fn, lock, label)
   local d = debug.getinfo(fn, 'S')
   assert(d.short_src:find(lock.src, 1, true)
      and d.linedefined == lock.from and d.lastlinedefined == lock.to,
      label .. ' moved/wrapped: ' .. tostring(d.short_src)
      .. '@' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
end

-- Wrapper builders shared by the manual install path and the txn body
-- (G-412 READY: commit-fault coverage rides txn_registry/V302MATRIX).
local function _mk_remove_wrap()
   -- Exact stock body :68-88; the only change is the raw callback in
   -- the same %s slot.
   return function(self, id, solved_cb, exhausted_cb)
      _c.removes = _c.removes + 1
      self._log:info("removing entity %d from search (solved_cb:%s)", id, solved_cb)
      local dst_info = self._destinations[id]
      if dst_info then
         dst_info.solved_cbs[solved_cb] = nil
         if exhausted_cb then
            dst_info.exhausted_cbs[exhausted_cb] = nil
         end
         if not next(dst_info.solved_cbs) then
            self._log:detail('that was the last one. removing destination.')
            self._pathfinder:remove_destination(dst_info.pathfinder_dst_id)
            self._destinations[id] = nil
         else
            self._log:detail('still %d pending solved cbs for this destination', radiant.size(dst_info.solved_cbs))
         end
      end
      if not next(self._destinations) then
         self._log:detail('that was the last destination.  stopping pathfinder.')
         self:_stop_pathfinder()
      end
   end
end

local function _mk_add_wrap()
   -- Exact stock body :39-61 with raw args in the same %s slots.
   return function(self, dst, solved_cb, exhausted_cb)
      _c.adds = _c.adds + 1
      self._log:info("adding %s to search (solved_cb:%s)", dst, solved_cb)
      local id = dst:get_id()
      local dst_info = self._destinations[id]
      if not dst_info then
         dst_info = {
            solved_cbs = {},
            exhausted_cbs = {},
         }
         self._destinations[id] = dst_info
      end

      dst_info.solved_cbs[solved_cb] = true
      if exhausted_cb then
         dst_info.exhausted_cbs[exhausted_cb] = true
      end

      dst_info.pathfinder_dst_id = self:_start_pathfinder(dst)
   end
end

function V326._install_on(AS, locks)
   locks = locks or PROD_LOCKS
   assert(type(AS) == 'table', 'AStarSearch saknas')
   assert(rawget(AS, '_sperf_v326') == nil, 'already patched')

   -- ATOMIC PREFLIGHT (G-391): BOTH slots are verified before ANY
   -- mutation -- a drifted/3P add body must not leave remove already
   -- replaced without a sentinel.
   local rm = AS.remove_destination
   assert(type(rm) == 'function', 'remove_destination saknas')
   _check_lock(rm, locks.remove, 'remove_destination')
   local own_add = rawget(AS, '_sperf_v187') ~= true
   local ad = nil
   if own_add then
      ad = AS.add_destination
      assert(type(ad) == 'function', 'add_destination saknas')
      _check_lock(ad, locks.add, 'add_destination')
   end

   -- COMMIT: assignments only from here on.
   V326._stock_remove = rm

   AS.remove_destination = _mk_remove_wrap()

   -- add_destination: V-187's replica owns the active body when armed
   -- (its raw-args branch is gated on this same config). Only when
   -- V-187 is off/absent do we own a stock replica here; the body was
   -- fully preflighted above, before any mutation.
   if not own_add then
      _c.add_owned_by_v187 = 1
   else
      V326._stock_add = ad
      AS.add_destination = _mk_add_wrap()
   end
   AS._sperf_v326 = true
end

-- G-412 READY-grind: transactional install body -- commit-fault
-- rollback coverage rides txn_registry, so V302MATRIX drives every
-- fault point and must restore the exact stock/composed bodies.
function V326.txn_body(t)
   local AS, rm, ad, own_add
   t:preflight(function()
      AS = radiant.mods.require('stonehearth.components.pathfinder.astar_search')
      assert(type(AS) == 'table', 'AStarSearch saknas')
      assert(rawget(AS, '_sperf_v326') == nil, 'already patched')
      rm = AS.remove_destination
      assert(type(rm) == 'function', 'remove_destination saknas')
      _check_lock(rm, PROD_LOCKS.remove, 'remove_destination')
      own_add = rawget(AS, '_sperf_v187') ~= true
      if own_add then
         ad = AS.add_destination
         assert(type(ad) == 'function', 'add_destination saknas')
         _check_lock(ad, PROD_LOCKS.add, 'add_destination')
      end
   end)
   t:sentinel(AS, '_sperf_v326', true)
   t:fault('after_sentinel')
   t:mut(V326, '_stock_remove', rm)
   t:mut(AS, 'remove_destination', _mk_remove_wrap())
   t:fault('after_remove')
   if own_add then
      t:mut(V326, '_stock_add', ad)
      t:mut(AS, 'add_destination', _mk_add_wrap())
   else
      _c.add_owned_by_v187 = 1
   end
   t:commit()
end

pcall(function()
   require('lib.txn_registry').add{
      name = 'v326_fix',
      body = V326.txn_body,
      faults = { 'after_sentinel', 'after_remove' },
      is_stock = function()
         local AS = radiant.mods.require('stonehearth.components.pathfinder.astar_search')
         return rawget(AS, '_sperf_v326') == nil
            and debug.getinfo(AS.remove_destination, 'S').linedefined == PROD_LOCKS.remove.from
      end,
      is_installed = function()
         local AS = radiant.mods.require('stonehearth.components.pathfinder.astar_search')
         return rawget(AS, '_sperf_v326') == true
            and debug.getinfo(AS.remove_destination, 'S').short_src:find('aoc/patches/', 1, true) ~= nil
      end,
   }
end)

local function _install(log)
   local TXN = require 'lib.txn_install'
   local ok, err = TXN.run('v326_fix', V326.txn_body)
   if not ok then
      error(err, 0)
   end
end

--[[
   V326CELL (gate v326_cell, default OFF): drives the live owned bodies
   with fake searches against the captured stock bodies as oracle.
   Legs per G-323: counting __tostring with info off (raw form performs
   ZERO evaluations, stock oracle performs its unconditional ones --
   the stock leg doubles as the control mutant), identical logger text
   when the sink formats, new/shared add/remove with identical
   callback-table, native-remove and path/stop order, throwing
   __tostring documented via the raw form's no-throw with a silent sink.
]]
local function _run_cell(k, log)
   local AS = radiant.mods.require('stonehearth.components.pathfinder.astar_search')
   assert(rawget(AS, '_sperf_v326') == true, 'v326 ej installerad')
   local stock_remove = V326._stock_remove

   local tostrings = 0
   local dstmeta = { __tostring = function() tostrings = tostrings + 1 return 'DST' end }
   local function mk_dst(id)
      return setmetatable({ get_id = function() return id end }, dstmeta)
   end

   -- Silent sink = info logging off (radiant loggers no-op below level,
   -- and never format): the raw form must not evaluate tostring at all.
   local sink = { lines = {} }
   local fake_log = {
      info = function(_, fmt, a, b) sink.lines[#sink.lines + 1] = { fmt = fmt, a = a, b = b } end,
      detail = function() end,
   }
   local silent_log = { info = function() end, detail = function() end }

   local native_removed = {}
   local function mk_search(lg)
      return {
         _log = lg,
         _destinations = {},
         _pathfinder = { remove_destination = function(_, pid) native_removed[#native_removed + 1] = pid end },
         _start_pathfinder = function() return 4711 end,
         _stop_pathfinder = function(self) self._stopped = (self._stopped or 0) + 1 end,
         add_destination = AS.add_destination,
         remove_destination = AS.remove_destination,
      }
   end

   -- LEG 1: silent sink -> raw remove performs zero tostring; the stock
   -- oracle body performs one (control: the defect is observable).
   local cb = function() end
   local s1 = mk_search(silent_log)
   s1._destinations[7] = { solved_cbs = { [cb] = true }, exhausted_cbs = {}, pathfinder_dst_id = 99 }
   local cbmeta_calls = 0
   local cbt = setmetatable({}, { __tostring = function() cbmeta_calls = cbmeta_calls + 1 return 'CB' end,
                                  __call = function() end })
   s1._destinations[8] = { solved_cbs = { [cbt] = true }, exhausted_cbs = {}, pathfinder_dst_id = 98 }
   s1:remove_destination(8, cbt)
   local raw_evals = cbmeta_calls
   local s1b = mk_search(silent_log)
   s1b._destinations[8] = { solved_cbs = { [cbt] = true }, exhausted_cbs = {}, pathfinder_dst_id = 98 }
   stock_remove(s1b, 8, cbt)
   k.silent_zero_evals = (raw_evals == 0) and 1 or 0
   k.mutant_units = 1
   k.control_seen = (cbmeta_calls > raw_evals) and 1 or 0   -- stock oracle DID evaluate

   -- LEG 2: formatting sink -> identical rendered text raw vs stock.
   local s2 = mk_search(fake_log)
   s2._destinations[9] = { solved_cbs = { [cbt] = true }, exhausted_cbs = {}, pathfinder_dst_id = 97 }
   s2:remove_destination(9, cbt)
   local raw_line = sink.lines[#sink.lines]
   local raw_text = string.format(raw_line.fmt, raw_line.a, tostring(raw_line.b))
   local stock_text = string.format("removing entity %d from search (solved_cb:%s)", 9, tostring(cbt))
   k.text_identical = (raw_text == stock_text) and 1 or 0

   -- LEG 3: native-remove + stop order identical to stock on last cb.
   native_removed = {}
   local s3 = mk_search(silent_log)
   s3._destinations[5] = { solved_cbs = { [cb] = true }, exhausted_cbs = {}, pathfinder_dst_id = 55 }
   s3:remove_destination(5, cb)
   k.native_order = (native_removed[1] == 55 and s3._destinations[5] == nil
      and s3._stopped == 1) and 1 or 0

   -- LEG 4: shared destination keeps the entry and skips native remove.
   native_removed = {}
   local cb2 = function() end
   local s4 = mk_search(silent_log)
   s4._destinations[6] = { solved_cbs = { [cb] = true, [cb2] = true }, exhausted_cbs = {}, pathfinder_dst_id = 66 }
   s4._destinations[99] = { solved_cbs = { [cb] = true }, exhausted_cbs = {}, pathfinder_dst_id = 1 }
   s4:remove_destination(6, cb)
   k.shared_kept = (#native_removed == 0 and s4._destinations[6] ~= nil
      and s4._destinations[6].solved_cbs[cb2] == true
      and s4._stopped == nil) and 1 or 0

   -- LEG 7 (G-412 errorparitet): with a FORMATTING sink and a throwing
   -- __tostring, BOTH forms throw from the same info statement -- the
   -- stock body during its explicit tostring argument evaluation, the
   -- raw form inside the sink's own %s formatting.
   local boomMeta = { __tostring = function() error('tostr-kast', 0) end,
                      __call = function() end }
   local cbBoom = setmetatable({}, boomMeta)
   local fmt_log = { info = function(_, fmt, a, b) return string.format(fmt, a, tostring(b)) end,
                     detail = function() end }
   local s7p = mk_search(fmt_log)
   s7p._destinations[11] = { solved_cbs = { [cbBoom] = true }, exhausted_cbs = {}, pathfinder_dst_id = 1 }
   local okRaw = pcall(function() s7p:remove_destination(11, cbBoom) end)
   local s7q = mk_search(fmt_log)
   s7q._destinations[11] = { solved_cbs = { [cbBoom] = true }, exhausted_cbs = {}, pathfinder_dst_id = 1 }
   local okStock = pcall(function() stock_remove(s7q, 11, cbBoom) end)
   k.error_parity = (okRaw == false and okStock == false) and 1 or 0

   -- LEG 5 (G-407 fault-matrix, atomicity): mock bodies defined here
   -- have real debug info; the injected locks let remove PASS its
   -- preflight while add is deliberately mismatched -- the install
   -- must throw WITHOUT touching either slot or the sentinel (the
   -- exact half-patch the Verified residual describes).
   local savedR, savedA = V326._stock_remove, V326._stock_add
   local mockRemove = function() end
   local mockAdd = function() end
   local di = debug.getinfo(mockRemove, 'S')
   local goodLockR = { src = di.short_src, from = di.linedefined, to = di.lastlinedefined }
   local badLockA = { src = di.short_src, from = -1, to = -2 }
   local mAS = { remove_destination = mockRemove, add_destination = mockAdd }
   local okAt = pcall(V326._install_on, mAS, { remove = goodLockR, add = badLockA })
   k.atomic_add_drift = (not okAt and mAS.remove_destination == mockRemove
      and mAS.add_destination == mockAdd
      and rawget(mAS, '_sperf_v326') == nil) and 1 or 0

   -- LEG 6 (V-187 ownership): with V-187's sentinel set, add is never
   -- preflighted or touched -- the install succeeds owning only remove.
   local mockRemove2 = function() end
   local di2 = debug.getinfo(mockRemove2, 'S')
   local addOwned = function() end
   local mAS2 = { remove_destination = mockRemove2, add_destination = addOwned,
                  _sperf_v187 = true }
   local okOwn = pcall(V326._install_on, mAS2, {
      remove = { src = di2.short_src, from = di2.linedefined, to = di2.lastlinedefined },
      add = badLockA })
   k.v187_ownership = (okOwn and mAS2.add_destination == addOwned
      and rawget(mAS2, '_sperf_v326') == true
      and mAS2.remove_destination ~= mockRemove2) and 1 or 0
   V326._stock_remove, V326._stock_add = savedR, savedA

   -- Netto arm (G-323 leg): live remove_destination vs the captured
   -- stock body on a stable no-op removal (a cb never in the set) --
   -- the difference is stock's unconditional tostring per call. The
   -- add-side netto runs only when this module owns add_destination
   -- (V-187 off); with V-187 on its replica owns that body.
   local clock = require('lib.sub_profiler').pick_clock(2000, 0.0001)
   local nlog = require('lib.quiet_log').wrap(radiant.log.create_logger('v326'))
   if clock and type(V326._stock_remove) == 'function' then
      local AS = radiant.mods.require('stonehearth.components.pathfinder.astar_search')
      local live_rm = AS.remove_destination
      local cbA, cbB, cbX = function() end, function() end, function() end
      local sN = {
         _log = require('lib.quiet_log').wrap(radiant.log.create_logger('v326netto')),
         _destinations = { [42] = { solved_cbs = { [cbA] = true, [cbB] = true },
                                    exhausted_cbs = {} } },
         _pathfinder = nil,
      }
      local N = 20000
      local t0 = clock()
      for i = 1, N do live_rm(sN, 42, cbX) end
      local t1 = clock()
      for i = 1, N do V326._stock_remove(sN, 42, cbX) end
      local t2 = clock()
      nlog:always('V326NETTO remove fast=%.1fms stock=%.1fms (N=%d)',
         (t1 - t0) * 1000, (t2 - t1) * 1000, N)
   else
      nlog:always('V326NETTO SKIPPED (%s)',
         clock and 'stock_remove saknas' or 'ingen finkornig klocka')
   end
end

function V326.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v326'))

   -- Default ON via the 2026-08-21 campaign flip; the V-326 post stays
   -- open in canon (G-323 net legs).
   if radiant.util.get_config('v326_fix', true) ~= true then
      log:always('PATCH v326_fix SKIPPED (kill switch mods.aoc.v326_fix=false; G-323 net legs remain)')
      return
   end
   local ok, err = pcall(_install, log)
   log:always('PATCH v326_fix %s%s',
      ok and ('INSTALLED (raw log args in AStar add/remove'
         .. (_c.add_owned_by_v187 == 1 and '; add owned by V-187' or '') .. ')')
         or 'SKIPPED',
      ok and '' or (' err=' .. tostring(err)))
   if not ok then
      return
   end
   pcall(function()
      local PC = require 'lib.perf_counters'
      PC.register('v326', _c)
   end)

   if radiant.util.get_config('v326_cell', false) == true then
      local k = { silent_zero_evals = -1, text_identical = -1, native_order = -1,
                  shared_kept = -1, mutant_units = -1, control_seen = -1,
                  atomic_add_drift = -1, v187_ownership = -1, error_parity = -1 }
      local okc, errc = pcall(_run_cell, k, log)
      log:always('V326CELL %s silent_zero_evals=%d text_identical=%d native_order=%d shared_kept=%d mutant_units=%d control_seen=%d atomic_add_drift=%d v187_ownership=%d error_parity=%d%s',
         (okc and k.silent_zero_evals == 1 and k.text_identical == 1
            and k.native_order == 1 and k.shared_kept == 1 and k.control_seen == 1
            and k.atomic_add_drift == 1 and k.v187_ownership == 1
            and k.error_parity == 1)
            and 'PASS' or 'FAIL',
         k.silent_zero_evals, k.text_identical, k.native_order, k.shared_kept,
         k.mutant_units, k.control_seen, k.atomic_add_drift, k.v187_ownership,
         k.error_parity,
         okc and '' or (' err=' .. tostring(errc)))
   end
end

return V326
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 1873edf2
