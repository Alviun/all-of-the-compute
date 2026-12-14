--[[
   V-383 (gate v383_fix, default ON since 2026-09-05, SP-only via lib.mp_gate;
   kill switch mods.aoc.v383_fix=false; cell gate v383_cell):
   MarketStall's set_merchant starts a new effect and 1500-ms timer
   WITHOUT stopping the previous generation and overwrites both single
   handle fields (market_stall_component.lua:74-115); an old callback
   then runs _finish_setting_up, destroying the NEW timer and nulling
   the NEW effect field (:117-124). destroy only kills the latest
   timer (:48-61). Rapid setup->reset therefore leaves stale
   cues/effects and cross-cancels the new generation.

   Contracted fix: central generation-owned cancel -- stop the
   previous effect and destroy the previous timer BEFORE stock arms a
   new generation, and let destroy tear the effect too. The stock
   bodies run untouched after the pre-cancel.

   G-796 STOPP 2 (generation binding + failed-release ownership):
   a stopped effect can still run its finished callback AFTER the
   cancel returned, so a flag that is only set during the cancel does
   not protect the new generation. Every callback stock registers in
   set_merchant (the effect's finished_cb, :99; the setup timer, :102)
   is therefore bound to the generation it was armed under, and
   rejected as stale when the stall has moved to a later generation or
   was destroyed -- even after return. A carrier whose stop/destroy
   threw is kept in a separate failed-release list (its active field is
   still freed for the next generation) and retried at every later
   cancel/destroy until it releases.

   G-873 binding point: both callbacks are bound WHILE stock registers
   them, inside the synchronous set_merchant call -- the timer through
   the calendar's set_timer, the effect through the set_finished_cb of
   the object radiant.effects.run_effect returns -- so a stock throw
   after the effect started but before the normal return can no longer
   leave an unbound callback that later reaches the next generation. An
   effect object without set_finished_cb (not a table, foreign shape) is
   counted as an unbound carrier and reported once.

   G-1077 effect journal: stock's 1500-ms state timer runs
   _finish_setting_up, which clears the public _effect field (:119) while
   the cue still plays (tier 1-3 setup 3200 ms, teardown 2500 ms), so a
   reversal after the state timer found no handle to stop. Every effect
   stock starts in set_merchant is also held in a transient per-stall
   journal from the moment run_effect returns until its stop, or its own
   natural end, is confirmed. The journal registers its own finished
   callback (stock registers none on the numeric-delay branch) and runs
   stock's generation-bound callback under it. EffectTracks runs its
   cleanup before that callback (effect_tracks.lua:165-187), so a natural
   release is confirmed there; it clears the public field only when that
   still holds exactly this handle. A cancel (reversal or destroy) stops
   every journal entry before the public field. Only a handle whose class
   is the pinned EffectTracks, or an AOC wrapper on it, is journaled; any
   other shape keeps the public-field cancel. An effect without a stop
   method is a failed release, never a release. A retained carrier is one
   record per handle, retried at most MAX_RETRY times and owned after
   that. Nothing is saved and a healthy cue is never shortened.

   V-544 (gate v544_fix, default ON; kill switch mods.aoc.v544_fix=false;
   MP runs stock): stock changes _sv._merchant at :82 and, when the stall
   plays a setup or teardown effect, returns at :108 before its own
   stonehearth.ai:reconsider_entity at :113. WorkAtStall's stall predicate
   reads get_merchant() (work_at_stall_action.lua:19-23), so a waiting
   merchant is not told that a stall became free and a searching one is
   not told that it was taken. A second wrapper on set_merchant sends the
   reconsider stock sends on its other branch, once, right after a call
   that changed the merchant and returned through the effect branch.
   Effects, delays, the return value and V-383's generation are untouched.
]]

local MPG = require 'lib.mp_gate'
local BodyDump = require 'lib.body_dump'

local V383 = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v383'))
local _installed = false
local _wrapped383, _wrapped544 = false, false
local _c = { set_merchants = 0, pre_stopped_effects = 0,
             pre_destroyed_timers = 0, blocked_stale = 0,
             destroy_stopped_effects = 0, bound_effect_cbs = 0, bound_timer_cbs = 0,
             unbound_carriers = 0, failed_retained = 0, retry_ok = 0, retry_failed = 0,
             effect_stop_failed = 0, timer_destroy_failed = 0, delivered = 0, cell_stops = 0, err = 0,
             journal_added = 0, journal_stops = 0, natural_released = 0, natural_unconfirmed = 0,
             cell_natural = 0, missing_stop = 0, retry_exhausted = 0, uncertified = 0 }
V383.counters = _c
local _c544 = { reconsiders = 0, cell_reconsiders = 0, delivered = 0, err = 0 }
V383.counters544 = _c544
-- Cell provenance (G-849): cancels driven by the cell are booked in cell_stops
-- and never consume the product receipt. A cell marks its own stall component
-- with _sperf_v383_cell; the in-VM cell raises the module flag.
V383._in_cell = false

local TIMER_REASON = 'market stall setup delay'   -- stock :102, the only timer set_merchant arms
local NO_STOP = 'effect without stop'
local MAX_RETRY = 8
V383.MAX_RETRY = MAX_RETRY

local ACE_STALL = 'stonehearth_ace/components/market_stall/market_stall_component.lua'
local ETF = 'modules/effects/effect_tracks.lua'
-- { file suffix, linedefined, lastlinedefined, compiled-body hash }
V383.PINS = {
   set_merchant = { ACE_STALL, 74, 115, '0a845ea5:1802' },
   _finish_setting_up = { ACE_STALL, 117, 124, '52918c90:414' },
   destroy = { ACE_STALL, 48, 61, '66ac4423:666' },
}
-- What the journal relies on: the finish closure (cleanup before the callback), the callback slot, stop and cleanup.
V383.ET_PINS = {
   __init = { ETF, 16, 191, '4e248abf:5397' },
   set_finished_cb = { ETF, 211, 214, '245dc6b9:122' },
   stop = { ETF, 216, 220, '8a23937d:107' },
   _cleanup = { ETF, 226, 250, '1afb0157:786' },
}

local function _body_hash(fn)
   if type(fn) ~= 'function' then return nil end
   local ok, d = pcall(BodyDump.dump, fn)
   if not ok or type(d) ~= 'string' or #d < 21 then return nil end
   local sizet = d:byte(9)
   if sizet ~= 4 and sizet ~= 8 then return nil end
   local len = 0
   for k = sizet, 1, -1 do len = len * 256 + d:byte(12 + k) end
   local body = d:sub(12 + sizet + len + 1)
   if #body == 0 then return nil end
   local h = 5381
   for k = 1, #body do h = (h * 33 + body:byte(k)) % 4294967296 end
   return string.format('%08x:%d', h, #body)
end
V383.body_hash = _body_hash

local function _src(fn)
   local d = debug.getinfo(fn, 'S')
   return tostring(d.source or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower(), d
end

local function _pinned(fn, pin)
   if type(fn) ~= 'function' then return false, 'missing' end
   local src, d = _src(fn)
   local h = _body_hash(fn)
   if src:sub(-#pin[1]) == pin[1] and d.linedefined == pin[2] and d.lastlinedefined == pin[3] and h == pin[4] then return true end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(h)
end
V383._pinned = _pinned

local function _aoc_owned(fn)
   return type(fn) == 'function' and _src(fn):find('aoc/patches/', 1, true) ~= nil
end

local function _cell(self)
   return V383._in_cell or self._sperf_v383_cell == true
end

-- Generation of the stall: bumped on every real merchant change; `dead`
-- once destroy ran. Exposed for the cell.
local function _gen(self) return self._sperf_v383_gen or 0 end
V383._gen = _gen

-- Wrap a callback so it only runs for the generation it was armed under
-- and never after destroy. Exposed for the cell.
function V383._bind(self, gen, cb)
   return function(...)
      if self._sperf_v383_dead or _gen(self) ~= gen then
         _c.blocked_stale = _c.blocked_stale + 1
         return
      end
      return cb(...)
   end
end

-- Failed-release list: carriers whose stop/destroy threw. Their active
-- fields were freed for the next generation; the carriers themselves stay
-- owned STRONGLY by this module (G-799: a stall whose last destroy threw has
-- no later set_merchant/destroy of its own) until a retry succeeds. The
-- per-stall list mirrors the same entries for the cell's readback. One record
-- per handle: a carrier that is already retained gets no second record.
local _failed_all = {}   -- array of { kind, obj, stall, tries }

local function _retain_failed(self, kind, obj)
   for _, f in ipairs(_failed_all) do
      if rawequal(f.obj, obj) then return f end
   end
   local list = self._sperf_v383_failed
   if not list then list = {}; self._sperf_v383_failed = list end
   local entry = { kind = kind, obj = obj, stall = self, tries = 0 }
   list[#list + 1] = entry
   _failed_all[#_failed_all + 1] = entry
   _c.failed_retained = _c.failed_retained + 1
   return entry
end

-- An effect that cannot be stopped is still playing: a failure, never a release.
local function _release(kind, obj)
   if kind == 'effect' then
      return pcall(function()
         local stop = obj.stop
         if type(stop) ~= 'function' then error(NO_STOP, 0) end
         stop(obj)
      end)
   end
   return pcall(function() obj:destroy() end)
end

-- Retry every retained carrier of every stall (any cancel/destroy on any stall
-- and V383.retry_pending() reach here); released entries leave both lists. A
-- carrier that failed MAX_RETRY retries is no longer tried and stays owned.
function V383.retry_pending()
   if #_failed_all == 0 then return 0, 0 end
   local ok_n, still = 0, 0
   local keep = {}
   for _, f in ipairs(_failed_all) do
      local released = false
      if f.tries < MAX_RETRY then
         f.tries = f.tries + 1
         released = _release(f.kind, f.obj)
         if released then
            _c.retry_ok = _c.retry_ok + 1
         else
            _c.retry_failed = _c.retry_failed + 1
            if f.tries == MAX_RETRY then
               _c.retry_exhausted = _c.retry_exhausted + 1
               if _c.retry_exhausted == 1 then
                  log:always('V383 a market stall %s could not be released in %d retries; it stays owned and is not tried again', f.kind, MAX_RETRY)
               end
            end
         end
      end
      if released then
         ok_n = ok_n + 1
         local stall = f.stall
         local list = stall and stall._sperf_v383_failed
         if list then
            local rest = {}
            for _, g in ipairs(list) do if g ~= f then rest[#rest + 1] = g end end
            stall._sperf_v383_failed = (#rest > 0) and rest or nil
         end
      else
         still = still + 1
         keep[#keep + 1] = f
      end
   end
   _failed_all = keep
   return ok_n, still
end

function V383.pending_count()
   return #_failed_all
end

local function _retry_failed(self)
   V383.retry_pending()
end
V383._retry_failed = _retry_failed

-- Effect journal: array of { eff, gen, stall, user_cb, done } on the component instance (never in _sv).
function V383._journal_add(self, gen, eff)
   local list = self._sperf_v383_journal
   if not list then list = {}; self._sperf_v383_journal = list end
   for _, e in ipairs(list) do
      if rawequal(e.eff, eff) then return e end
   end
   local entry = { eff = eff, gen = gen, stall = self }
   list[#list + 1] = entry
   _c.journal_added = _c.journal_added + 1
   return entry
end

function V383.journal_count(self)
   local list = self._sperf_v383_journal
   return list and #list or 0
end

-- The effect's own finish: release the journal entry only when EffectTracks' cleanup is confirmed (the handle has
-- left its manager and was not told to skip the cleanup). An unconfirmed entry stays for the next cancel to stop.
function V383._natural_finish(entry)
   if entry.done then return false end
   local self, eff = entry.stall, entry.eff
   local confirmed = false
   pcall(function()
      local mgr = rawget(eff, '_mgr')
      confirmed = rawget(eff, '_cleanup_on_finish') == true and rawget(eff, '_running') == false
         and type(mgr) == 'table' and type(mgr._effects) == 'table' and mgr._effects[eff] == nil
   end)
   if not confirmed then
      _c.natural_unconfirmed = _c.natural_unconfirmed + 1
      return false
   end
   entry.done = true
   local list = self._sperf_v383_journal
   if list then
      for i = #list, 1, -1 do
         if list[i] == entry then table.remove(list, i) end
      end
      if #list == 0 then self._sperf_v383_journal = nil end
   end
   -- Only this exact handle: a later generation's effect in the public field is not this callback's to clear.
   if rawequal(self._effect, eff) then self._effect = nil end
   if _cell(self) then
      _c.cell_natural = _c.cell_natural + 1
   else
      _c.natural_released = _c.natural_released + 1
   end
   return true
end

local function _stop_effect(self, eff, counter)
   local ok, why = _release('effect', eff)
   if ok then
      _c[counter] = _c[counter] + 1
      -- One bounded receipt per VM at the first real delivery: stock would
      -- have left this generation's effect running under the next one.
      if _cell(self) then
         _c.cell_stops = _c.cell_stops + 1
      elseif _c.delivered == 0 then
         _c.delivered = 1
         log:always('V383 DELIVERED #1 previous setup generation stopped before the next one armed')
      end
      return true
   end
   _c.err = _c.err + 1; _c.effect_stop_failed = _c.effect_stop_failed + 1
   if why == NO_STOP then _c.missing_stop = _c.missing_stop + 1 end
   _retain_failed(self, 'effect', eff)
   return false
end

-- Cancel the current generation's carriers: effect stop and timer destroy
-- are INDEPENDENT protected blocks (G-726), each field is freed even when
-- its cleanup throws, and a throwing carrier is retained for retry. The
-- journal goes first: it still holds an effect whose public field stock
-- cleared at the state timer.
local function _cancel_carriers(self, counter_effect, counter_timer)
   _retry_failed(self)
   local list = self._sperf_v383_journal
   if list then
      self._sperf_v383_journal = nil
      for _, entry in ipairs(list) do
         entry.done = true
         local eff = entry.eff
         if rawequal(self._effect, eff) then self._effect = nil end
         if _stop_effect(self, eff, counter_effect) then
            _c.journal_stops = _c.journal_stops + 1
         end
      end
   end
   local eff = self._effect
   if eff then
      self._effect = nil
      _stop_effect(self, eff, counter_effect)
   end
   local tmr = self._setup_delay_timer
   if tmr then
      self._setup_delay_timer = nil
      if _release('timer', tmr) then
         _c[counter_timer] = _c[counter_timer] + 1
      else
         _c.err = _c.err + 1; _c.timer_destroy_failed = _c.timer_destroy_failed + 1
         _retain_failed(self, 'timer', tmr)
      end
   end
end

-- The handle's class is certified once: the pinned EffectTracks bodies, or AOC wrappers on them.
local _et_cert = setmetatable({}, { __mode = 'k' })

local function _certified(eff)
   local C = getmetatable(eff)
   if type(C) ~= 'table' then return false end
   local v = _et_cert[C]
   if v == nil then
      local why = nil
      v = rawequal(rawget(C, '__index'), C)
      if not v then why = 'class not reachable through the handle' end
      if v then
         for name, pin in pairs(V383.ET_PINS) do
            local fn = rawget(C, name)
            local ok, read = _pinned(fn, pin)
            if not ok and not _aoc_owned(fn) then
               v = false
               why = name .. ' ' .. tostring(read)
               break
            end
         end
      end
      _et_cert[C] = v
      if not v then
         _c.uncertified = _c.uncertified + 1
         if _c.uncertified == 1 then
            log:always('V383 effect class not certified (%s): its effects keep the public-field cancel, no journal', tostring(why))
         end
      end
   end
   return v
end
V383._certified = _certified

-- Binds the effect object stock creates through radiant.effects.run_effect
-- (:97) the moment it is returned: a certified handle enters the journal and
-- gets the journal's finished callback; the returned object's set_finished_cb
-- wraps stock's callback with the generation guard.
-- Exposed for the cell. Returns the effect object.
function V383._bind_effect(self, gen, eff)
   if type(eff) ~= 'table' then
      _c.unbound_carriers = _c.unbound_carriers + 1
      if _c.unbound_carriers == 1 then
         log:always('V383 unbound carrier: run_effect returned a %s, finished callback cannot be generation-bound', type(eff))
      end
      return eff
   end
   local real_set = eff.set_finished_cb
   if type(real_set) ~= 'function' then
      _c.unbound_carriers = _c.unbound_carriers + 1
      if _c.unbound_carriers == 1 then
         log:always('V383 unbound carrier: effect object without set_finished_cb')
      end
      return eff
   end
   local entry = _certified(eff) and V383._journal_add(self, gen, eff) or nil
   if entry and not entry.hooked then
      entry.hooked = true
      local okh = pcall(real_set, eff, function()
         V383._natural_finish(entry)
         local cb = entry.user_cb
         if cb then return cb() end
      end)
      if not okh then
         -- no callback slot after all: the entry is still stopped by the next cancel, never released naturally
         _c.err = _c.err + 1
      end
   end
   eff.set_finished_cb = function(e, cb, ...)
      if type(cb) == 'function' and rawget(e, '_sperf_v383_bound') == nil then
         cb = V383._bind(self, gen, cb)
         e._sperf_v383_bound = gen
         _c.bound_effect_cbs = _c.bound_effect_cbs + 1
      end
      if entry then
         entry.user_cb = (type(cb) == 'function') and cb or nil
         return e
      end
      return real_set(e, cb, ...)
   end
   return eff
end

local function _install()
   assert(rawget(_G, 'stonehearth_ace'), 'ACE not present')
   local MS = radiant.mods.require('stonehearth_ace.components.market_stall.market_stall_component')
   assert(type(MS) == 'table', 'MarketStallComponent missing')
   assert(rawget(MS, '_sperf_v383') == nil, 'already patched')

   local function lock(name, fn)
      local ok, why = _pinned(fn, V383.PINS[name])
      assert(ok, name .. ' is not the pinned ACE body: ' .. tostring(why))
      return fn
   end
   local old_set = lock('set_merchant', MS.set_merchant)
   local old_finish = lock('_finish_setting_up', MS._finish_setting_up)
   -- destroy may be renamed by unclasslib (M9); take whichever exists.
   local dname = type(rawget(MS, 'destroy')) == 'function' and 'destroy'
      or type(rawget(MS, '__user_destroy')) == 'function' and '__user_destroy'
      or nil
   assert(dname, 'destroy missing (both name forms)')
   local old_destroy = lock('destroy', MS[dname])
   MS._sperf_v383 = true

   MS.set_merchant = function(self, merchant, ...)
      if MPG.latched() then return old_set(self, merchant, ...) end   -- SP-only
      _c.set_merchants = _c.set_merchants + 1
      -- Only a REAL generation change arms new carriers (stock's
      -- merchant ~= current guard); mirror it for the cancel and the bump.
      local changed = merchant ~= self._sv._merchant
      if changed then
         -- Bump FIRST: a callback that fires synchronously from the cancel
         -- itself is already stale by the time the old carriers are stopped.
         self._sperf_v383_gen = _gen(self) + 1
         _cancel_carriers(self, 'pre_stopped_effects', 'pre_destroyed_timers')
      end
      local gen = _gen(self)
      -- Stock's timer is armed through the calendar and its effect through
      -- radiant.effects.run_effect during this synchronous call; only the
      -- stall's own reason string and the effect stock asked for are
      -- intercepted, and both callbacks are bound before they can fire.
      local cal = stonehearth.calendar
      local real_set_timer = cal and cal.set_timer
      local fx = radiant.effects
      local real_run_effect = fx and fx.run_effect
      if changed and type(real_set_timer) == 'function' then
         cal.set_timer = function(cself, reason, duration, fn, ...)
            if reason == TIMER_REASON and type(fn) == 'function' then
               _c.bound_timer_cbs = _c.bound_timer_cbs + 1
               fn = V383._bind(self, gen, fn)
            end
            return real_set_timer(cself, reason, duration, fn, ...)
         end
      end
      if changed and type(real_run_effect) == 'function' then
         fx.run_effect = function(entity, ...)
            local eff = real_run_effect(entity, ...)
            if entity == self._entity then
               eff = V383._bind_effect(self, gen, eff)
            end
            return eff
         end
      end
      local ok, r = pcall(old_set, self, merchant, ...)
      if changed and type(real_set_timer) == 'function' then cal.set_timer = real_set_timer end
      if changed and type(real_run_effect) == 'function' then fx.run_effect = real_run_effect end
      if not ok then error(r, 0) end
      return r
   end
   V383._set_wrapper = MS.set_merchant

   MS._finish_setting_up = function(self, ...)
      if MPG.latched() then return old_finish(self, ...) end   -- SP-only
      if self._sperf_v383_dead then
         -- A callback that survived destroy: stale by definition.
         _c.blocked_stale = _c.blocked_stale + 1
         return
      end
      return old_finish(self, ...)
   end

   MS[dname] = function(self, ...)
      if MPG.latched() then return old_destroy(self, ...) end   -- SP-only
      -- Detach and mark dead FIRST: any callback that fires later (or
      -- synchronously from the stop) is rejected by the generation guard
      -- and by _finish_setting_up's dead check; stock's own teardown then
      -- runs once on an already-released stall.
      self._sperf_v383_dead = true
      self._sperf_v383_gen = _gen(self) + 1
      _cancel_carriers(self, 'destroy_stopped_effects', 'pre_destroyed_timers')
      return old_destroy(self, ...)
   end
end

-- V-544: the reconsider stock sends at :113, for the branch that returns at :108 before it.
function V383._reconsider(self, merchant)
   local ok, err = pcall(function()
      stonehearth.ai:reconsider_entity(self._entity, 'active merchant changed')
   end)
   if not ok then
      _c544.err = _c544.err + 1
      if _c544.err == 1 then
         pcall(function() log:always('V544 reconsider failed: %s', tostring(err)) end)
      end
      return
   end
   if _cell(self) then
      _c544.cell_reconsiders = _c544.cell_reconsiders + 1
      return
   end
   _c544.reconsiders = _c544.reconsiders + 1
   if _c544.delivered == 0 then
      _c544.delivered = 1
      pcall(function()
         log:always('V544 DELIVERED #1 a market stall told the AI that its merchant %s when its %s effect started (stock stays silent on that branch)',
            merchant and 'arrived' or 'left', merchant and 'setup' or 'teardown')
      end)
   end
end

function V383.wrap_544(inner)
   return function(self, merchant, ...)
      if MPG.latched() then return inner(self, merchant, ...) end   -- stock in MP
      local changed = merchant ~= self._sv._merchant
      local r = inner(self, merchant, ...)
      -- true is stock's effect-branch return (:108); its other branch reconsiders itself and returns nothing
      if changed and r == true then
         V383._reconsider(self, merchant)
      end
      return r
   end
end

-- Outside the pinned ACE body or outside V-383's own wrapper on it; anything else keeps what is there.
local function _install_544()
   assert(rawget(_G, 'stonehearth_ace'), 'ACE not present')
   local MS = radiant.mods.require('stonehearth_ace.components.market_stall.market_stall_component')
   assert(type(MS) == 'table', 'MarketStallComponent missing')
   assert(rawget(MS, '_aoc_v544') == nil, 'already patched')
   local inner = MS.set_merchant
   local ok, why = _pinned(inner, V383.PINS.set_merchant)
   local under = ok and 'the pinned ACE body' or nil
   if not under and V383._set_wrapper ~= nil and rawequal(inner, V383._set_wrapper) then
      under = 'the V-383 wrapper'
   end
   assert(under, 'set_merchant is neither the pinned ACE body nor the V-383 wrapper: ' .. tostring(why))
   MS._aoc_v544 = true
   MS.set_merchant = V383.wrap_544(inner)
   return under
end

function V383.state()
   local out = { v383_installed = _wrapped383 and 1 or 0, v544_installed = _wrapped544 and 1 or 0,
                 failed_pending = #_failed_all }
   for k, v in pairs(_c) do out['c_' .. k] = v end
   for k, v in pairs(_c544) do out['c544_' .. k] = v end
   return out
end

-- Offline tests only.
function V383._reset()
   _installed, _wrapped383, _wrapped544 = false, false, false
   for k in pairs(_c) do _c[k] = 0 end
   for k in pairs(_c544) do _c544[k] = 0 end
   _failed_all = {}
   V383._set_wrapper = nil
   V383._in_cell = false
end

local function _run_cell()
   local fails = {}
   local function check(cond, name)
      if not cond then fails[#fails + 1] = name end
   end
   local MS = radiant.mods.require('stonehearth_ace.components.market_stall.market_stall_component')
   if rawget(MS, '_sperf_v383') == nil then
      log:always('V383CELL FAIL fails=[fix not installed (v383_fix=true required)]')
      return
   end
   local saved_run = radiant.effects.run_effect
   local saved_gwl = radiant.entities.get_world_grid_location
   local saved_recon = stonehearth.ai.reconsider_entity
   local saved_set_timer = stonehearth.calendar.set_timer
   local saved_r2g = stonehearth.calendar.realtime_to_game_seconds
   local ok, err = pcall(function()
      local Point3 = _radiant.csg.Point3
      local stopped = {}
      -- Fake effects mirror EffectTracks: set_finished_cb stores _finished_cb.
      local created = {}
      local mk_effect = function(tag)
         local e = { tag = tag }
         e.stop = function() stopped[#stopped + 1] = tag end
         e.set_finished_cb = function(self_, cb) self_._finished_cb = cb; return self_ end
         created[#created + 1] = e
         return e
      end
      local n = 0
      local throw_after_start = false
      radiant.effects.run_effect = function()
         n = n + 1
         local e = mk_effect('fx' .. n)
         if throw_after_start then
            -- Stock registers the callback and then throws before returning.
            local real = e.set_finished_cb
            e.set_finished_cb = function(self_, cb) real(self_, cb); error('injected throw after effect start', 0) end
         end
         return e
      end
      radiant.entities.get_world_grid_location = function() return Point3(0, 0, 0) end
      stonehearth.ai.reconsider_entity = function() end
      -- Fake calendar timers: the stall's reason string, callback kept for the cell.
      local timers = {}
      stonehearth.calendar.realtime_to_game_seconds = function() return 1 end
      stonehearth.calendar.set_timer = function(_, reason, duration, fn)
         local t = { reason = reason, fn = fn, destroyed = 0 }
         t.destroy = function(self_) self_.destroyed = self_.destroyed + 1 end
         timers[#timers + 1] = t
         return t
      end

      local entity = { is_valid = function() return true end }
      local fake = setmetatable({
         _sv = {},
         _entity = entity,
         _setup_effect = 'setup', _teardown_effect = 'teardown',
         _setup_delay = true, _teardown_delay = true,
         _set_stall_model = function() end,
         _update_commands = function() end,
      }, { __index = MS })
      local m1 = { is_valid = function() return true end,
                   get_component = function() return nil end }

      -- Arm 1: first set arms gen 1 without any pre-cancel work; its finished
      -- callback is generation-bound at registration time.
      local ps0, pt0 = _c.pre_stopped_effects, _c.pre_destroyed_timers
      local be0 = _c.bound_effect_cbs
      fake:set_merchant(m1)
      local fx1 = fake._effect
      check(fx1 ~= nil and fx1.tag == 'fx1' and _c.pre_stopped_effects == ps0
         and fx1._sperf_v383_bound == 1 and _c.bound_effect_cbs == be0 + 1,
         'arm1: first generation arms without a cancel, callback bound to gen 1')

      -- Arm 2: rapid reversal -> old effect stopped BEFORE new armed.
      fake:set_merchant(nil)
      local fx2 = fake._effect
      check(stopped[1] == 'fx1' and fx2 ~= nil and fx2.tag == 'fx2'
         and _c.pre_stopped_effects == ps0 + 1 and fx2._sperf_v383_bound == 2,
         'arm2: reversal stops the old effect before the new generation')

      -- Arm 3 (G-796): the OLD generation's callback fires AFTER the cancel
      -- returned -> rejected; the new generation is untouched.
      local b0 = _c.blocked_stale
      fx1._finished_cb()
      check(_c.blocked_stale == b0 + 1 and fake._effect == fx2 and fake._sv._is_setting_up == true,
         'arm3: stale callback after the cancel returned is rejected, new generation untouched')

      -- Arm 4: the CURRENT generation's callback commits exactly as stock.
      fake._sv._merchant = m1
      fx2._finished_cb()
      check(fake._effect == nil and fake._sv._active == true and fake._sv._is_setting_up == nil,
         'arm4: the current generation finish runs the stock body')

      -- Arm 4b: the timer path is bound the same way (delay as a number).
      fake._setup_delay, fake._teardown_delay = 2, 2
      fake:set_merchant(nil)
      local t1 = timers[#timers]
      check(t1 ~= nil and t1.reason == TIMER_REASON and fake._setup_delay_timer == t1
         and _c.bound_timer_cbs >= 1 and stonehearth.calendar.set_timer ~= nil,
         'arm4b: the stock setup timer gets a generation-bound callback')
      fake:set_merchant(m1)   -- new generation: t1 destroyed by the pre-cancel
      local b4 = _c.blocked_stale
      t1.fn()                 -- a stale timer callback that survived anyway
      check(t1.destroyed == 1 and _c.blocked_stale == b4 + 1 and fake._sv._is_setting_up == true,
         'arm4c: stale timer callback rejected, new generation still in setup')
      fake._setup_delay, fake._teardown_delay = true, true
      local t2 = timers[#timers]
      t2.fn()                 -- the live generation's timer commits
      check(fake._sv._is_setting_up == nil and fake._sv._active == true,
         'arm4d: the current timer callback commits')

      -- Arm 4e (G-873): stock throws AFTER the effect started but BEFORE the
      -- normal return; the callback is bound anyway and a later fire under
      -- the next generation is rejected. The seams are restored after the throw.
      throw_after_start = true
      local okT = pcall(function() fake:set_merchant(nil) end)
      throw_after_start = false
      -- Stock threw before assigning self._effect: the carrier is the last
      -- object the effect seam created.
      local fxT = created[#created]
      check(not okT and fxT ~= nil and fxT._sperf_v383_bound ~= nil and radiant.effects.run_effect ~= nil
         and stonehearth.calendar.set_timer ~= nil and type(fxT._finished_cb) == 'function',
         'arm4e: throw after effect start leaves a BOUND callback and restored seams')
      local genT = fxT._sperf_v383_bound
      fake._sv._merchant = nil
      fake:set_merchant(m1)   -- next generation
      local bT = _c.blocked_stale
      fxT._finished_cb()
      check(_c.blocked_stale == bT + 1 and _gen(fake) == genT + 1,
         'arm4f: the callback armed before the throw is stale under the next generation')
      -- Arm 4g (G-873): a foreign effect shape (no set_finished_cb) is counted
      -- as an unbound carrier, never silently accepted.
      local ub0 = _c.unbound_carriers
      radiant.effects.run_effect = function() n = n + 1; return { tag = 'plain' .. n, stop = function() end } end
      fake._sv._merchant = m1
      pcall(function() fake:set_merchant(nil) end)
      check(_c.unbound_carriers == ub0 + 1, 'arm4g: effect without set_finished_cb counted as unbound')
      radiant.effects.run_effect = function() n = n + 1; return mk_effect('fx' .. n) end
      fake._sv._merchant = nil
      fake:set_merchant(m1)

      -- Arm 5: destroy tears a live effect too and marks the stall dead; a
      -- late callback after destroy is rejected.
      fake:set_merchant(nil)
      local fxD = fake._effect
      fake._parent_trace = nil
      local ds0 = _c.destroy_stopped_effects
      pcall(function() fake:destroy() end)
      pcall(function() if fake.__user_destroy then fake:__user_destroy() end end)
      local b5 = _c.blocked_stale
      fxD._finished_cb()
      check(_c.destroy_stopped_effects >= ds0 + 1 and fake._sperf_v383_dead == true
         and _c.blocked_stale == b5 + 1,
         'arm5: destroy stops the effect, marks dead; a late callback is rejected')
      fake._sperf_v383_dead = nil   -- reuse the fake for the fault arms

      -- Arm 6 (G-726 fault arm): a THROWING effect stop must not skip the
      -- timer destroy; both fields are freed and the carrier is RETAINED.
      local t_destroyed = 0
      local fxThrow = { tag = 'fxThrow', stop = function() error('injected effect stop failure') end }
      fake._effect = fxThrow
      fake._setup_delay_timer = { destroy = function() t_destroyed = t_destroyed + 1 end }
      fake._sv._merchant = m1
      local ef0 = _c.effect_stop_failed
      local fr0 = _c.failed_retained
      fake:set_merchant(nil)
      check(_c.effect_stop_failed == ef0 + 1 and t_destroyed == 1
         and fake._setup_delay_timer == nil and fake._effect ~= fxThrow
         and _c.failed_retained == fr0 + 1 and fake._sperf_v383_failed ~= nil and fake._sperf_v383_failed[1].obj == fxThrow,
         'arm6: a throwing effect stop does not skip the timer cleanup; the carrier is retained for retry')

      -- Arm 6b (G-796): the retained carrier is retried at the next cancel;
      -- once its stop succeeds it leaves the failed list.
      local rf0, ro0 = _c.retry_failed, _c.retry_ok
      fake:set_merchant(m1)   -- still throwing: retry fails, stays retained
      check(_c.retry_failed == rf0 + 1 and fake._sperf_v383_failed ~= nil and #fake._sperf_v383_failed == 1,
         'arm6b: a failed retry keeps the carrier')
      fxThrow.stop = function() stopped[#stopped + 1] = 'fxThrow' end
      fake:set_merchant(nil)  -- retry succeeds, list emptied
      check(_c.retry_ok == ro0 + 1 and fake._sperf_v383_failed == nil,
         'arm6c: a successful retry releases the carrier')

      -- Arm 7 (G-726 fault arm): a THROWING timer destroy must not skip or
      -- undo the effect stop; the timer is retained.
      local stopped7 = 0
      fake._effect = { tag = 'fx7', stop = function() stopped7 = stopped7 + 1 end }
      local tThrow = { destroy = function() error('injected timer destroy failure') end }
      fake._setup_delay_timer = tThrow
      fake._sv._merchant = nil
      local tf0 = _c.timer_destroy_failed
      fake:set_merchant(m1)
      check(_c.timer_destroy_failed == tf0 + 1 and stopped7 == 1
         and fake._setup_delay_timer ~= tThrow and fake._sperf_v383_failed ~= nil and fake._sperf_v383_failed[1].obj == tThrow,
         'arm7: a throwing timer destroy does not skip the effect stop; the timer is retained')
      tThrow.destroy = function() end
      fake:set_merchant(nil)
      check(fake._sperf_v383_failed == nil, 'arm7b: the timer is released at the next retry')

      -- Arm 8 (G-727 destroy arm): a stop that THROWS during destroy leaves
      -- no reachable active effect, retains it, and stock destroy still runs.
      local fxD8 = { tag = 'fxD8', stop = function() error('injected destroy stop failure') end }
      fake._effect = fxD8
      fake._setup_delay_timer = { destroy = function() end }
      fake._parent_trace = nil
      local ef8 = _c.effect_stop_failed
      local ok8 = pcall(function() fake:destroy() end)
      pcall(function() if fake.__user_destroy then fake:__user_destroy() end end)
      check(ok8 and fake._effect == nil and fake._setup_delay_timer == nil
         and _c.effect_stop_failed == ef8 + 1 and fake._sperf_v383_failed ~= nil and fake._sperf_v383_failed[1].obj == fxD8,
         'arm8: a throwing stop during destroy leaves no active effect but retains the carrier')
      -- Arm 8b (G-799): the stall's LAST destroy threw, so no later call of its
      -- own comes; the module-level owner still retries it -- here through a
      -- DIFFERENT stall's cancel -- and releases it once the stop succeeds.
      local pend8 = V383.pending_count()
      local other = setmetatable({ _sv = {}, _entity = { is_valid = function() return true end },
         _setup_effect = 'setup', _teardown_effect = 'teardown', _setup_delay = true, _teardown_delay = true,
         _set_stall_model = function() end, _update_commands = function() end }, { __index = MS })
      other:set_merchant(m1)          -- retry runs (still throwing): retained
      local still8 = V383.pending_count()
      fxD8.stop = function() end
      other:set_merchant(nil)         -- retry succeeds: released from both lists
      check(pend8 >= 1 and still8 == pend8 and V383.pending_count() == pend8 - 1 and fake._sperf_v383_failed == nil,
         "arm8b: the last destroy's throwing carrier is owned by the module and released via another stall's cancel")
      pcall(function() other:destroy() end)
      fake._sperf_v383_dead = nil; fake._sperf_v383_failed = nil

      -- Arm 9 (G-727 destroy arm): a stop that SYNCHRONOUSLY finishes is
      -- rejected (dead), stock finish never runs.
      local b9 = _c.blocked_stale
      fake._sv._active = nil
      fake._effect = { tag = 'fxD9', stop = function() fake:_finish_setting_up() end }
      fake._setup_delay_timer = nil
      pcall(function() fake:destroy() end)
      pcall(function() if fake.__user_destroy then fake:__user_destroy() end end)
      check(_c.blocked_stale == b9 + 1 and fake._sv._active == nil and fake._effect == nil,
         'arm9: a synchronously finishing stop during destroy is rejected as stale')
   end)
   radiant.effects.run_effect = saved_run
   radiant.entities.get_world_grid_location = saved_gwl
   stonehearth.ai.reconsider_entity = saved_recon
   stonehearth.calendar.set_timer = saved_set_timer
   stonehearth.calendar.realtime_to_game_seconds = saved_r2g
   if not ok then
      log:always('V383CELL FAIL err=%s', tostring(err))
      return
   end
   log:always('V383CELL %s arms=19 (generation-bound callbacks at registration + stale after return/destroy + throw after effect start + stock parity + failed-release retry with module owner)%s',
      #fails == 0 and 'PASS' or 'FAIL',
      #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
end

function V383.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   local want_fix = radiant.util.get_config('v383_fix', true) == true
   local want_cell = radiant.util.get_config('v383_cell', false) == true
   local want_544 = radiant.util.get_config('v544_fix', true) ~= false
   if not want_fix and not want_cell then
      log:always('PATCH v383_fix SKIPPED (kill switch mods.aoc.v383_fix=false)')
   elseif want_fix then
      local ok, err = pcall(_install)
      _wrapped383 = ok
      log:always('PATCH v383_fix %s%s',
         ok and 'INSTALLED (generation-bound cancel on MarketStall setup; callbacks bound at registration; failed-release retry)' or 'SKIPPED',
         ok and '' or (' err=' .. tostring(err)))
      if ok then
         pcall(function()
            require('lib.perf_counters').register('v383', _c)
         end)
      end
   end
   -- V-544 goes on whatever set_merchant is live now: the pinned ACE body or the V-383 wrapper.
   if not want_544 then
      log:always('PATCH v544_fix SKIPPED (kill switch mods.aoc.v544_fix=false)')
   else
      local ok, under = pcall(_install_544)
      _wrapped544 = ok
      if ok then
         log:always('PATCH v544_fix INSTALLED (a market stall whose merchant changed is reconsidered on the effect branch too; outside %s; MP runs stock)', tostring(under))
         pcall(function()
            require('lib.perf_counters').register('v544', _c544)
         end)
      else
         log:always('PATCH v544_fix SKIPPED err=%s', tostring(under))
      end
   end
   if want_cell then
      radiant.set_realtime_timer('sperf v383 cell', 33000, function()
         V383._in_cell = true
         local ok, err = pcall(_run_cell)
         V383._in_cell = false
         if not ok then
            log:always('V383CELL FAIL err=%s', tostring(err))
         end
      end)
   end
end

return V383
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 5d36234c
