--[[
   V-288 (Flyt/hitchar #1; G-1135: watchdog-only implementation; default ON by Alviun's decision 2026-10-20 after the
   G-1172 source GO and its native fix/control cells; kill switch mods.aoc.v288_fix=false; SP only via lib.mp_gate).

   Carrier. ACE's restock-director factory (ace_inventory.lua:169-201, AceInventory:_create_restock_directors, run by
   Inventory:post_activate for every player inventory) creates each director's 'restock director watchdog' inline with
   stonehearth.calendar:set_interval(reason, '30m', fn). Every inventory activates in the same load, so all watchdogs
   (34 on the Ottoman save, cells_fix 125449/143505: load_time=34, phases=1) share one phase and fire as one cohort
   every 30 game minutes; a cohort that reboots stuck directors is one long frame (worst 186891 us).

   Fix. Only during the factory, and only for its exact call (reason 'restock director watchdog', duration '30m', a Lua
   function), the calendar service's set_interval hands ACE an owned proxy instead of a native interval; every other
   call passes straight through. The factory itself runs unchanged: each director is created at once and ACE stores the
   proxy in _restock_director_watchdogs[type]. When the factory has returned, a proxy's owner key is the inventory's
   player id and the director type it was stored under, and its offset is a stable djb2 of that key over 324 steps of
   the 30-minute period (one calendar bucket each; no RNG). The proxy then starts a one-shot native timer at
   now + 30m + offset. When that fires, the proxy starts ACE's own 30m interval with ACE's own function -- period and
   recovery rule unchanged -- and runs the function once. A stuck director is detected up to one period later than
   stock, never earlier (G-1135). A proxy not found under any type is scheduled exactly like stock (a 30m interval).
   Ownership: Inventory:destroy and reset_for_tests_only call destroy() on every stored watchdog; the proxy destroys
   whichever native timer it currently owns (keeping it owned until that destroy returns, so a throwing release is
   retried) and never starts anything afterwards. No existing native timer is read, rebound or handed over.
   Failures (G-1136): a proxy that cannot start dephased gets exactly stock's interval instead, and the factory raises
   only when that also fails; an interval that cannot be created at the bootstrap is retried by a new one-shot one
   period later while the check still runs, so no watchdog stops silently.
   Generations (G-1165): every native timer the proxy creates -- bootstrap one-shot, ACE's interval, the unmatched and
   the stock-fallback interval -- belongs to one arm generation, and its callback runs ACE's function only while the
   proxy is alive and that generation is still current. destroy() invalidates the generation before any release, so a
   native timer whose release threw can never run the watchdog again. A handle returned by the calendar is adopted
   only when its generation still owns the proxy; a stale return (destroyed meanwhile, or a newer handle published
   reentrantly) is released instead, and a stale release that throws stays owned and is retried by destroy().
   Admission (fail-closed, stock kept): ACE 0.9.6.22; the live factory, CalendarService.set_interval and set_timer at
   their pinned spans and body hashes. Per call, stock runs in MP (first branch), when an instance override of
   set_interval is already present, or when a factory is already in progress.
   Receipt: one bounded `V288 DELIVERED #1` the first time, outside a cell, a dephased watchdog fires.
]]

local MPGate = require 'lib.mp_gate'
local TXN = require 'lib.txn_install'

local V288F = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v288fix'))
local _installed = false
local _c = { factories = 0, proxies = 0, dephased = 0, unmatched = 0, boot_fired = 0, intervals = 0, destroyed = 0,
             destroyed_before_boot = 0, stock_mp = 0, stock_override = 0, stock_nested = 0, slot_collisions = 0, err = 0,
             fallback_stock = 0, fallback_err = 0, interval_err = 0, cell_fired = 0, delivered = 0, receipt_err = 0,
             suppressed = 0, stale_released = 0, stale_release_err = 0 }
V288F.counters = _c
V288F._in_cell = false

-- Harness observation only (aoc/patches/v1288_cell.lua sets _observe): each watchdog reboot's new director and its
-- exact creation time (G-1174/G-1175). ACE's check always runs unchanged.
local _reboots = setmetatable({}, { __mode = 'k' })   -- director -> { created = <game time> }
V288F._reboots = _reboots

local ACE_VERSION_LOCK = '0.9.6.22/0.9.6.22b'   -- lib/ace_version.lua decides
local INVENTORY = 'stonehearth.services.server.inventory.inventory'
local CALENDAR = 'stonehearth.services.server.calendar.calendar_service'
local REASON = 'restock director watchdog'
local PERIOD = '30m'
local SLOTS = 324
local PINS = {
   factory = { 'stonehearth_ace/monkey_patches/ace_inventory.lua', 169, 201, '1015f2c9:2699' }, factory_23b = { 'stonehearth_ace/monkey_patches/ace_inventory.lua', 169, 201, '845dab3f:2594' },  -- ACE 0.9.6.23b: watchdog asks get_idle_time(); the set_interval call is the same
   set_interval = { 'stonehearth/services/server/calendar/calendar_service.lua', 284, 286, 'a5334d97:219' },
   set_timer = { 'stonehearth/services/server/calendar/calendar_service.lua', 276, 278, '5eae31bf:219' },
}
V288F.PINS = PINS

-- Same digest as V-408/V-617: the compiled body after the dump header and source name.
function V288F.body_hash(fn)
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

local function _ends_with_path(src, suffix)
   if src == suffix then return true end
   local n = #suffix
   return #src > n and src:sub(-n) == suffix and src:sub(-n - 1, -n - 1) == '/'
end

function V288F._matches(fn, p)
   if type(fn) ~= 'function' then return false, 'not a function' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or d.short_src or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   if not (_ends_with_path(src, p[1]) and d.linedefined == p[2] and d.lastlinedefined == p[3]) then
      return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined)
   end
   local h, why = V288F.body_hash(fn)
   if h ~= p[4] then return false, 'body ' .. tostring(h or why) .. ' pinned ' .. p[4] end
   return true
end

-- Stable slot of an owner key: djb2 over its bytes, modulo SLOTS.
function V288F.slot(key)
   local h = 5381
   for k = 1, #key do h = (h * 33 + key:byte(k)) % 4294967296 end
   return h % SLOTS
end

local _slots_used = {}

-- The proxy ACE stores as a watchdog. It owns at most one current native timer, plus stale returns whose release
-- has not succeeded yet.
local Proxy = {}
Proxy.__index = Proxy

local function _next_gen(p)
   p._gen = (p._gen or 0) + 1
   return p._gen
end

-- ACE's watchdog check, unchanged.
local function _run_check(p, ...)
   if V288F._observe and p._inv ~= nil and p._type ~= nil then
      -- observation only (a harness cell sets _observe): ACE's check runs unchanged; a reboot's new director and its
      -- exact creation time are recorded
      local dirs0 = rawget(p._inv, '_restock_directors')
      local d0 = dirs0 and dirs0[p._type]
      local r = p._fn(...)
      pcall(function()
         local d2 = rawget(p._inv, '_restock_directors')[p._type]
         if d2 ~= nil and not rawequal(d2, d0) then _reboots[d2] = { created = d2:get_last_success_time() } end
      end)
      return r
   end
   return p._fn(...)
end
V288F._run_check = _run_check

-- ACE's function, run only while the proxy is alive and generation g is current.
local function _guard(p, g)
   return function(...)
      if p._dead or p._gen ~= g then
         _c.suppressed = _c.suppressed + 1
         return
      end
      return _run_check(p, ...)
   end
end

-- A handle the proxy does not adopt: released now, or kept owned for destroy() to retry.
local function _release_stale(p, h)
   if h == nil then return end
   local ok = pcall(function() h:destroy() end)
   if ok then
      _c.stale_released = _c.stale_released + 1
   else
      _c.stale_release_err = _c.stale_release_err + 1
      p._stale = p._stale or {}
      p._stale[#p._stale + 1] = h
   end
end

-- Adopts h only when generation g still owns the proxy; never overwrites a newer handle.
local function _adopt(p, g, h)
   if not p._dead and p._gen == g then
      p._native = h
      return true
   end
   _release_stale(p, h)
   return false
end

-- Dead and a new generation first, so nothing runs or starts afterwards; the native handle stays owned until its
-- destroy has returned, so a throwing release is retried by the next destroy (G-1136 1); stale returns likewise.
function Proxy:destroy()
   _next_gen(self)
   if not self._dead then
      self._dead = true
      _c.destroyed = _c.destroyed + 1
      if not self._booted then _c.destroyed_before_boot = _c.destroyed_before_boot + 1 end
   end
   local t = self._native
   if t then
      t:destroy()
      if rawequal(self._native, t) then self._native = nil end
   end
   local stale = self._stale
   if stale then
      local keep, first_err = {}, nil
      for _, h in ipairs(stale) do
         local ok, err = pcall(function() h:destroy() end)
         if not ok then
            keep[#keep + 1] = h
            first_err = first_err or err
         end
      end
      self._stale = (#keep > 0) and keep or nil
      if first_err ~= nil then error(first_err, 0) end
   end
end

function Proxy:is_active()
   return not self._dead and self._native ~= nil and self._native:is_active()
end

function Proxy:get_expire_time()
   return self._native and self._native:get_expire_time() or nil
end

function Proxy:get_duration()
   return self._native and self._native:get_duration() or nil
end

function Proxy:get_reason()
   return REASON
end

local function _receipt(p)
   if V288F._in_cell then
      _c.cell_fired = _c.cell_fired + 1
      return
   end
   if _c.delivered == 0 then
      _c.delivered = 1
      if not pcall(function()
         log:always('V288 DELIVERED #1 restock director watchdog %s fired on its own phase (offset %.3f s, slot %d) instead of the shared load-time cohort',
            tostring(p._key), p._offset or 0, p._slot or -1)
      end) then _c.receipt_err = _c.receipt_err + 1 end
   end
end

-- The one-shot that starts ACE's own interval. When the interval cannot be created, the spent one-shot is not left
-- as the owner: the check still runs now and another one-shot retries one period later, so the checks never stop
-- silently; a destroyed proxy is never re-armed (G-1136 3).
local function _arm_boot(cal, set_interval, set_timer, p, delay)
   local g = _next_gen(p)
   local h = set_timer(cal, REASON, delay, function()
      if p._dead or p._gen ~= g then
         _c.suppressed = _c.suppressed + 1
         return
      end
      p._booted = true
      _c.boot_fired = _c.boot_fired + 1
      -- ACE's own interval first, so a throwing check still leaves the watchdog running (as stock's interval does)
      local gi = _next_gen(p)
      local okI, hi = pcall(set_interval, cal, REASON, PERIOD, _guard(p, gi))
      if okI then
         if _adopt(p, gi, hi) then _c.intervals = _c.intervals + 1 end
      else
         _c.interval_err = _c.interval_err + 1
         log:always('V288FIX interval for %s not created (%s); retrying in one period', tostring(p._key), tostring(hi))
         _arm_boot(cal, set_interval, set_timer, p, cal:parse_duration(PERIOD))
      end
      _receipt(p)
      if not p._dead then _run_check(p) end
   end)
   _adopt(p, g, h)
end

-- Starts the proxy: dephased when its owner key is known, otherwise exactly like stock.
local function _start(cal, set_interval, set_timer, p)
   if p._dead then return end
   if not p._key then
      _c.unmatched = _c.unmatched + 1
      p._booted = true
      local g = _next_gen(p)
      _adopt(p, g, set_interval(cal, REASON, PERIOD, _guard(p, g)))
      return
   end
   local period = cal:parse_duration(PERIOD)
   p._slot = V288F.slot(p._key)
   p._offset = p._slot * period / SLOTS
   if _slots_used[p._slot] then _c.slot_collisions = _c.slot_collisions + 1 end
   _slots_used[p._slot] = true
   _c.dephased = _c.dephased + 1
   _arm_boot(cal, set_interval, set_timer, p, period + p._offset)
end

local _depth = 0

local function _make_factory(orig, set_interval, set_timer)
   return function(self, ...)
      if MPGate.latched() then
         _c.stock_mp = _c.stock_mp + 1
         return orig(self, ...)
      end
      local cal = stonehearth.calendar
      if _depth > 0 then
         _c.stock_nested = _c.stock_nested + 1
         return orig(self, ...)
      end
      if cal == nil or rawget(cal, 'set_interval') ~= nil then
         _c.stock_override = _c.stock_override + 1
         return orig(self, ...)
      end
      _c.factories = _c.factories + 1
      local proxies = {}
      rawset(cal, 'set_interval', function(svc, reason, duration, fn)
         if rawequal(svc, cal) and reason == REASON and duration == PERIOD and type(fn) == 'function' then
            local p = setmetatable({ _fn = fn }, Proxy)
            proxies[#proxies + 1] = p
            _c.proxies = _c.proxies + 1
            return p
         end
         return set_interval(svc, reason, duration, fn)
      end)
      _depth = _depth + 1
      local ok, r1, r2 = pcall(orig, self, ...)
      _depth = _depth - 1
      rawset(cal, 'set_interval', nil)
      -- owner keys: the inventory's player and the type ACE stored each proxy under
      local player = nil
      pcall(function() player = self._sv.player_id end)
      local stored = rawget(self, '_restock_director_watchdogs') or {}
      for type_id, w in pairs(stored) do
         for _, p in ipairs(proxies) do
            if rawequal(w, p) then p._key, p._inv, p._type = tostring(player) .. '|' .. tostring(type_id), self, type_id end
         end
      end
      -- G-1136 2: a proxy that cannot start dephased falls back to exactly stock's watchdog (owned); only when that
      -- also fails does the factory raise, after every other proxy has been started
      local start_err = nil
      for _, p in ipairs(proxies) do
         local okS, errS = pcall(_start, cal, set_interval, set_timer, p)
         if not okS and not p._dead then
            _c.err = _c.err + 1
            -- a handle the failed start did create belongs to its own (now old) generation: released, not leaked
            local old = p._native
            p._native = nil
            local g = _next_gen(p)
            _release_stale(p, old)
            local okF, h = pcall(set_interval, cal, REASON, PERIOD, _guard(p, g))
            if okF then
               _adopt(p, g, h)
               p._booted = true
               _c.fallback_stock = _c.fallback_stock + 1
               log:always('V288FIX start failed for %s (%s); stock watchdog interval kept', tostring(p._key), tostring(errS))
            else
               _c.fallback_err = _c.fallback_err + 1
               start_err = start_err or ('V288FIX watchdog for ' .. tostring(p._key) .. ' not started: ' .. tostring(errS) .. ' / ' .. tostring(h))
            end
         end
      end
      if not ok then error(r1, 0) end
      if start_err then error(start_err, 0) end
      return r1, r2
   end
end

-- deps = { inventory_class, calendar_class, version, fault_arm }
function V288F.arm(deps)
   return TXN.run('v288_fix', function(t)
      local INV, CAL = deps.inventory_class, deps.calendar_class
      local orig, si, st
      t:preflight(function()
         assert(require('lib.ace_version').known(deps.version, 'v288_dephase'), 'ACE ' .. tostring(deps.version) .. ' != locked ' .. ACE_VERSION_LOCK)
         assert(type(INV) == 'table' and type(CAL) == 'table', 'Inventory or CalendarService class missing')
         assert(rawget(INV, '_aoc_v288') == nil, 'already patched')
         orig, si, st = rawget(INV, '_create_restock_directors'), rawget(CAL, 'set_interval'), rawget(CAL, 'set_timer')
         for name, fn in pairs({ factory = orig, set_interval = si, set_timer = st }) do
            local okM, why = V288F._matches(fn, PINS[name]); if not okM and PINS[name .. '_23b'] then okM, why = V288F._matches(fn, PINS[name .. '_23b']) end
            assert(okM, name .. ' not at its pin: ' .. tostring(why))
         end
      end)
      t:mut(INV, '_create_restock_directors', _make_factory(orig, si, st))
      t:sentinel(INV, '_aoc_v288', true)
      t:commit()
   end, deps.fault_arm)
end

V288F._make_factory, V288F._Proxy = _make_factory, Proxy

function V288F.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v288_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v288_fix', true) == false then
      log:always('PATCH v288_fix SKIPPED (kill switch mods.aoc.v288_fix=false)')
      return
   end
   local ok, err = pcall(function()
      assert(rawget(_G, 'stonehearth_ace'), 'ACE not present (vanilla mode)')
      local info = radiant.resources.load_json('/stonehearth_ace/version.json')
      local okA, errA = V288F.arm({
         inventory_class = radiant.mods.require(INVENTORY),
         calendar_class = radiant.mods.require(CALENDAR),
         version = info and tostring(info.version),
      })
      assert(okA, errA)
   end)
   log:always('PATCH v288_fix %s', ok and 'INSTALLED (restock director watchdogs start on a per-owner phase: first check at 30m + a stable offset, then ACE\'s own 30m interval; MP delegates to stock)' or ('SKIPPED err=' .. tostring(err)))
   if ok then
      pcall(function() require('lib.perf_counters').register('v288fix', _c) end)
   end
end

return V288F
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file c350a56f
