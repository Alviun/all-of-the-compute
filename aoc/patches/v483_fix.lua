--[[
   V-483 (gate mods.aoc.v483_fix, default ON since R-483/FIX).

   Stock Inventory:initialize() creates self._sv._container_for = {} and
   Inventory:_pre_activate() (inventory.lua:92-113) aliases that saved
   field into self._container_for and locks it -- without rebuilding it.
   A save in which no item sits in any container serializes the empty
   table as absent, so after load the alias is nil and the first restore-
   time consumer (ACE AceShepherdPastureComponent:restore() ->
   Inventory:remove_item(), inventory.lua:625) indexes nil. Repro save:
   benchmarks/save_backups/aoc_headstart_r304_pasture_repro.

   Lifecycle (R313, G-741): InventoryService:initialize() exposes the restored
   controller objects before those controllers run Inventory:restore(). AOC
   installs in that window, and ACE pasture restore can consume the runtime
   alias before Inventory:_pre_activate() assigns and locks it. Form:
     1. preflight: resolve class, live shape (stock body 92-113 directly,
        or ACE's 13-17 wrapper over the stock body), the service's saved
        inventory list and the SvTable lock API -- nothing is mutated
        before every dependency is validated;
     2. one bounded install-time sweep over the service-owned controllers:
        heal only when saved field and runtime alias are both nil; otherwise,
        when saved is a table and the alias is nil, bind only the runtime
        alias after exact service-identity validation. Saved-nil/runtime-
        nonnil and nonnil alias mismatch remain untouched; every unlock used
        by the dual-nil heal is relocked even when set/dirty throws;
     3. only then the class mutation: sentinel + wrapper for controllers
        created or restored after install (same nil-only heal, exactly
        one delegation, stock errors propagate unchanged).
   A preflight failure leaves class, sentinel and inventories untouched
   and logs SKIPPED; once the class is mutated the terminal row is
   INSTALLED with the truthful sweep counts, never SKIPPED. No timer, poll
   or ACE-only workaround. Telemetry-quiet apart from the bounded receipts.
]]

local M = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v483'))
local _c = { heals = 0, passthrough = 0, mismatch = 0, alias_rebound = 0, alias_prebound = 0, fail_closed = 0, sweep_failed = 0, err = 0 }
M.counters = _c
M.SPAN = { from = 92, to = 113 }
M.ACE_SPAN = { from = 13, to = 17 }   -- AceInventory:_pre_activate thin wrapper (ace_inventory.lua)
M.FIELD = '_container_for'

local _installed = false

local function _span_of(fn)
   local d = debug.getinfo(fn, 'S')
   if type(d) ~= 'table' then return nil end
   return tostring(d.source or ''):gsub('\\', '/'), d.linedefined, d.lastlinedefined
end

local function _is_stock_body(fn)
   local src, a, b = _span_of(fn)
   if not src then return false, 'no debug info' end
   if not src:find('/inventory/inventory.lua', 1, true) or src:find('ace_', 1, true) then
      return false, 'stock _pre_activate foreign: ' .. src
   end
   if a ~= M.SPAN.from or b ~= M.SPAN.to then
      return false, string.format('stock _pre_activate moved: %s@%d-%d', src, a, b)
   end
   return true
end

-- Accepted live shapes: (A) the pinned stock body itself, or (B) ACE's
-- 13-17 wrapper whose _ace_old__pre_activate is the pinned stock body.
local function _lock_shape(Inv, live)
   local okA, whyA = _is_stock_body(live)
   if okA then return true, 'stock' end
   local src, a, b = _span_of(live)
   if src and src:find('ace_inventory.lua', 1, true) and a == M.ACE_SPAN.from and b == M.ACE_SPAN.to then
      local old = rawget(Inv, '_ace_old__pre_activate')
      if type(old) ~= 'function' then return false, 'ACE wrapper without _ace_old__pre_activate' end
      local okB, whyB = _is_stock_body(old)
      if okB then return true, 'ace' end
      return false, whyB
   end
   return false, whyA .. string.format(' (live %s@%s-%s)', tostring(src), tostring(a), tostring(b))
end
M._lock_shape = _lock_shape

-- The wrapper body for controllers that create/restore after install.
function M.wrap(orig)
   return function(self, ...)
      local sv = rawget(self, '_sv')
      if type(sv) == 'table' and sv[M.FIELD] == nil and rawget(self, M.FIELD) == nil then
         -- Nil-only heal before the stock alias/lock, so the runtime alias
         -- IS the saved table, as on a fresh create.
         sv[M.FIELD] = {}
         _c.heals = _c.heals + 1
         log:always('V483FIX HEAL container_for nil -> {} player=%s heals=%d', tostring(sv.player_id), _c.heals)
         local svars = rawget(self, '__saved_variables')
         if svars and type(svars.mark_changed) == 'function' then
            pcall(function() svars:mark_changed() end)
         end
      else
         _c.passthrough = _c.passthrough + 1
      end
      -- Exactly one delegation; a stock error propagates unchanged.
      return orig(self, ...)
   end
end

-- Heal one already-restored inventory. Returns 'healed' | 'rebound' | 'ok'
-- | 'mismatch' | 'fail_closed' | 'failed'. The field is relocked on every
-- path that unlocked it, including a throwing set or dirty step.
--
-- R313/G-741: the decisive carrier is a saved table beside a nil runtime
-- alias before the controller runs _pre_activate. This arm binds only that
-- runtime alias after exact service-identity validation. A post-activation
-- instance of the same split uses the identical assignment and is counted
-- separately. Neither form mutates saved state, lock state, or dirty state.
local function _sweep_one(key, inv, SvTable, resolver)
   local sv = rawget(inv, '_sv')
   if type(sv) ~= 'table' then
      if M.diag then log:always('V483FIX SWEEP inv key=%s: no _sv (skipped)', tostring(key)) end
      return 'ok'
   end
   local saved = sv[M.FIELD]
   local alias = rawget(inv, M.FIELD)
   local pre_activated = rawget(inv, '_desires') ~= nil
   if M.diag then
      log:always('V483FIX SWEEP inv key=%s player=%s saved=%s raw=%s alias=%s pre_activated=%s', tostring(key),
         tostring(sv.player_id), type(saved), type(rawget(sv, M.FIELD)), type(alias), tostring(pre_activated))
   end
   if saved ~= nil and alias == nil then
      if type(saved) ~= 'table' then
         _c.fail_closed = _c.fail_closed + 1
         log:always('V483FIX SWEEP FAIL-CLOSED saved is %s (not a table) player=%s (untouched)', type(saved), tostring(sv.player_id))
         return 'fail_closed'
      end
      -- G-741 (R313): the loaded controllers are still pre-restore when AOC
      -- sweeps them (saved table present, nil alias, _desires=nil) and ACE's
      -- pasture restore consumes the alias 87-89 ms later, before
      -- Inventory:restore()->_pre_activate() (inventory.lua:85-87, :94) can set
      -- it. Requiring a completed _pre_activate was therefore impossible in the
      -- only window that matters. The arm is now an exact identity-checked
      -- PREBIND: runtime alias = the existing saved table, nothing else
      -- (stock's later _pre_activate sets the same alias again and locks the
      -- field, so the prebind is idempotent). Reported separately from the
      -- post-activation rebind so both carriers stay countable.
      -- G-734: the service identity check is mandatory for this arm; no
      -- resolver means no proof the consumer sees this controller.
      if resolver == nil then
         _c.fail_closed = _c.fail_closed + 1
         log:always('V483FIX SWEEP FAIL-CLOSED no service resolver player=%s (untouched)', tostring(sv.player_id))
         return 'fail_closed'
      end
      local okr, cached = pcall(resolver, sv.player_id)
      if not okr or cached ~= inv then
         _c.fail_closed = _c.fail_closed + 1
         log:always('V483FIX SWEEP FAIL-CLOSED service identity disagrees player=%s (untouched)', tostring(sv.player_id))
         return 'fail_closed'
      end
      -- Alias-only (pre)bind: the exact stock cache invariant, identity kept.
      inv[M.FIELD] = saved
      local detail = ''
      if M.diag then
         local c = 0; for _ in pairs(saved) do c = c + 1 end
         detail = string.format(' (%d entries)', c)
      end
      if not pre_activated then
         _c.alias_prebound = _c.alias_prebound + 1
         log:always('V483FIX ALIAS PREBOUND container_for runtime nil -> saved table%s before _pre_activate player=%s prebound=%d', detail, tostring(sv.player_id), _c.alias_prebound)
         return 'prebound'
      end
      _c.alias_rebound = _c.alias_rebound + 1
      log:always('V483FIX ALIAS REBOUND container_for runtime nil -> saved table%s player=%s rebound=%d', detail, tostring(sv.player_id), _c.alias_rebound)
      return 'rebound'
   end
   if saved == nil and alias == nil then
      local unlocked = false
      local ok, err = pcall(function()
         SvTable.unlock_field(sv, M.FIELD)
         unlocked = true
         sv[M.FIELD] = {}
         inv[M.FIELD] = sv[M.FIELD]
         local svars = rawget(inv, '__saved_variables')
         if svars and type(svars.mark_changed) == 'function' then
            svars:mark_changed()
         end
      end)
      if unlocked then
         -- Relock unconditionally: stock leaves this field locked.
         pcall(SvTable.lock_field, sv, M.FIELD)
      end
      if ok then
         _c.heals = _c.heals + 1
         log:always('V483FIX HEAL container_for nil -> {} (sweep) player=%s heals=%d', tostring(sv.player_id), _c.heals)
         return 'healed'
      end
      _c.sweep_failed = _c.sweep_failed + 1
      log:always('V483FIX SWEEP FAILED player=%s relocked=%s err=%s', tostring(sv.player_id), tostring(unlocked), tostring(err))
      return 'failed'
   end
   if saved == nil and alias ~= nil then
      _c.mismatch = _c.mismatch + 1
      log:always('V483FIX SWEEP MISMATCH saved=nil runtime=%s player=%s (untouched)', type(alias), tostring(sv.player_id))
      return 'mismatch'
   end
   if alias ~= nil and alias ~= saved then
      _c.mismatch = _c.mismatch + 1
      log:always('V483FIX SWEEP MISMATCH saved~=runtime (%s vs %s) player=%s (untouched)', tostring(saved), tostring(alias), tostring(sv.player_id))
      return 'mismatch'
   end
   return 'ok'
end

-- Bounded one-shot sweep. Returns counts; never throws for one bad entry.
-- resolver(player_id) -> the controller the service would hand a consumer.
-- A missing resolver fail-closes every saved-table/nil-alias arm; the
-- independent dual-nil heal does not need a pre-existing saved identity.
function M.sweep(inventories, SvTable, resolver)
   local n, healed, mismatch, failed, rebound, closed, prebound = 0, 0, 0, 0, 0, 0, 0
   for key, inv in pairs(inventories or {}) do
      if type(inv) == 'table' then
         n = n + 1
         local ok, res = pcall(_sweep_one, key, inv, SvTable, resolver)
         if not ok then
            failed = failed + 1
            _c.sweep_failed = _c.sweep_failed + 1
            log:always('V483FIX SWEEP FAILED key=%s err=%s', tostring(key), tostring(res))
         elseif res == 'healed' then healed = healed + 1
         elseif res == 'rebound' then rebound = rebound + 1
         elseif res == 'prebound' then prebound = prebound + 1
         elseif res == 'mismatch' then mismatch = mismatch + 1
         elseif res == 'fail_closed' then closed = closed + 1
         elseif res == 'failed' then failed = failed + 1
         end
      end
   end
   log:always('V483FIX SWEEP inventories=%d healed=%d rebound=%d mismatch=%d fail_closed=%d failed=%d prebound=%d', n, healed, rebound, mismatch, closed, failed, prebound)
   return n, healed, mismatch, failed, rebound, closed, prebound
end

-- Resolve and validate every dependency without mutating anything.
function M.preflight()
   local Inv = radiant.mods.require('stonehearth.services.server.inventory.inventory')
   assert(type(Inv) == 'table', 'Inventory class missing')
   assert(rawget(Inv, '_sperf_v483') == nil, 'already installed')
   local orig = rawget(Inv, '_pre_activate')
   assert(type(orig) == 'function', '_pre_activate missing')
   local okf, shape = M._lock_shape(Inv, orig)
   assert(okf, shape)
   local SvTable = require 'radiant.lib.sv_table'
   assert(type(SvTable) == 'table' and type(SvTable.lock_field) == 'function' and type(SvTable.unlock_field) == 'function',
      'SvTable lock API missing')
   local svc = rawget(stonehearth, 'inventory')
   local list = nil
   if svc ~= nil then
      local ssv = rawget(svc, '_sv')
      assert(type(ssv) == 'table', 'inventory service without _sv')
      list = ssv.inventories
      assert(list == nil or type(list) == 'table', 'inventory service list has unexpected type ' .. type(list))
   end
   local resolver = nil
   if svc ~= nil and type(svc.get_inventory) == 'function' then
      resolver = function(pid) return svc:get_inventory(pid) end
   end
   return { Inv = Inv, orig = orig, shape = shape, SvTable = SvTable, list = list or {}, resolver = resolver }
end

function M.install()
   if _installed then return end
   _installed = true
   -- Default ON since R-483/FIX (G-744): R313 delivered 16 exact identity-checked
   -- prebinds in each of three loaded VMs, zero _container_for errors and two
   -- identity-preserving save/load cycles. Explicit v483_fix=false = kill switch.
   if radiant.util.get_config('v483_fix', true) ~= true then
      log:always('PATCH v483_fix SKIPPED (gate off)')
      return
   end
   -- 1. preflight (no mutation)
   local okp, pre = pcall(M.preflight)
   if not okp then
      _c.err = _c.err + 1
      log:always('PATCH v483_fix SKIPPED err=%s', tostring(pre))
      return
   end
   -- 2. sweep the already-restored inventories (per-entry fault isolation)
   M.diag = radiant.util.get_config('v483_diag', false) == true   -- per-inventory rows, temporary diagnostics
   local n, healed, mismatch, failed, rebound, closed, prebound = M.sweep(pre.list, pre.SvTable, pre.resolver)
   -- 3. class mutation last; from here on the terminal row is INSTALLED
   pre.Inv._sperf_v483 = true
   pre.Inv._pre_activate = M.wrap(pre.orig)
   M.shape = pre.shape
   log:always('PATCH v483_fix INSTALLED (nil-only _container_for heal before %s _pre_activate; stock %d-%d%s; sweep inventories=%d healed=%d rebound=%d mismatch=%d fail_closed=%d failed=%d prebound=%d)',
      tostring(pre.shape), M.SPAN.from, M.SPAN.to,
      pre.shape == 'ace' and string.format(', ACE wrapper %d-%d', M.ACE_SPAN.from, M.ACE_SPAN.to) or '',
      n, healed, rebound, mismatch, closed, failed, prebound)
   pcall(function() require('lib.perf_counters').register('v483', _c) end)
end

function M.report()
   log:always('V483FIX counters heals=%d alias_rebound=%d alias_prebound=%d passthrough=%d mismatch=%d fail_closed=%d sweep_failed=%d err=%d',
      _c.heals, _c.alias_rebound, _c.alias_prebound, _c.passthrough, _c.mismatch, _c.fail_closed, _c.sweep_failed, _c.err)
end

return M
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file b1240fe1
