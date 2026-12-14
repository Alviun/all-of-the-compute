--[[
   V-094 (gate v094_fix, DEFAULT OFF: G-931 gave a conditional BUILD/TEST-GO for the six-script contract, no
   default/R before Codex's verdict on the cells; kill switch mods.aoc.v094_fix; SP-only via lib.mp_gate).

   Buff:restore keeps the buff's absolute expiry, but post_activate -> _create_buff -> _create_script_controller
   (buff.lua:85-110, 303-312) rebuilds the script controller and runs on_buff_added AGAIN on every load. The six
   timer scripts -- periodic_health_modification (stock :5-20 + ACE :7-11/:13-75), periodic_attribute_modification
   (stock :5-22 + ACE's pulse :3-26 since 0.9.6.22), aura (stock :6-21 + ACE :5-8/:10-87) and the fast/vigil/poultry day scripts -- then create a NEW
   interval from the tuning expression (poultry re-draws its '15m+10m' RNG), replay their immediate pulse (-50 HP on
   major_on_fire, a hunger/sleep reset, a poyo spawn), and ACE's health script zeroes its incapacitation budget
   (ace_periodic_health_modification.lua:9).

   Fix: one wrapper on the captured V510/V369 chain of Buff._create_script_controller (MPGate.latched() first ->
   chain). Only the six pinned script aliases whose LIVE class bodies sit at their pinned spans and a certified
   live timer API are admitted; everything else goes down the captured chain exactly once. An admitted buff gets
   the stock creation sequence with a per-INSTANCE adapter (no class mutation) on on_buff_added, the pulse
   method and on_buff_removed:
     fresh or legacy: the original on_buff_added once (original set_interval expression, original immediate
       pulse); the instance pulse wrapper journals the live timer's duration and absolute deadline BEFORE that
       immediate pulse, or right after on_buff_added when the script has none.
     tracked restore (valid record on Buff._sv._aoc_v094): the pinned field init is replicated, ONE repeating
       interval is created at max(0, saved deadline - now) and re-timed with set_duration(saved duration). The
       native NonPersistentTimer keeps that first deadline, applies the new period from the next fire and
       advances its deadline BEFORE the callback (batch176 / batch186 cells), so no RNG is drawn, no immediate
       pulse replays and the saved incapacitation budget survives ACE's reset.
     every real pulse: the already-advanced next deadline is journaled before the original pulse and the
       incapacitation count after it (same generation only); exceptions are rethrown unchanged and the repeating
       timer stays scheduled as shipped.
     removal: the generation is invalidated first, the original on_buff_removed runs once (pulse_on_destroy
       stays the real removal pulse), the record is cleared. Stale generations are inert.
   Record { v = 1, script, uri, sig = the period expression, dur, exp, incap? } lives on Buff._sv and every
   write/clear calls mark_changed; a mark_changed or timer-read fault is counted and logged, never rolled back.
   The old Z39 _sperf_* fields are not imported. A record whose script/uri/period signature differs or whose
   numbers are not finite takes the legacy path once and is replaced after tracking begins.

   One bounded `V094 DELIVERED #1` receipt on the first real tracked restore; cell provenance goes to
   cell_restored.

   V-987 (mods.aoc.v987_fix, default on; kill switch false -> every journal writes, exactly as before). The
   incapacitation journal after a pulse usually finds the fields the journal before that pulse just wrote. It now
   returns without a new record and a second mark when this adapter's previous journal succeeded, the buff still
   holds exactly that record and every field a new record would get reads the same (timer period and deadline,
   incapacitation count, script, uri, period signature). A failed or foreign previous state, any different value, a
   read fault and a latched multiplayer session take the full write.
]]

local MPGate = require 'lib.mp_gate'

local V094 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v094'))
local _installed = false
local _c = {
   creations = 0, delegated_mp = 0, unadmitted = 0, foreign_class = 0, api_unproven = 0, admitted = 0,
   fresh = 0, legacy = 0, restored = 0, cell_restored = 0, invalid_record = 0, drift_legacy = 0, no_timer = 0,
   pulses = 0, journal_writes = 0, journal_err = 0, removed = 0, stale_callbacks = 0, stale_removals = 0, delivered = 0,
}
V094.counters = _c
local _k987 = { kept = 0 }   -- V-987: after-pulse journals that kept the record the pre-pulse journal wrote
V094.v987 = _k987
local _v987 = false          -- armed at install
V094._cell_active = false
-- Diagnostic, default OFF (mods.aoc.v094_trace=true): one row per tracked restore with the saved and the live
-- deadline/period, read by the persistence load cell; never on in normal play.
local _trace = false

local function _basename(short_src)
   local s = tostring(short_src):gsub('\\', '/')
   return s:match('([^/]+)%.lua$') or s
end

local function _pin(fn, name, src, lo, hi)
   assert(type(fn) == 'function', name .. ' missing')
   local d = debug.getinfo(fn, 'S')
   assert(_basename(d.short_src) == src and d.linedefined == lo and d.lastlinedefined == hi,
      name .. ' drifted: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   return fn
end

local function _pinned(fn, src, lo, hi)
   if type(fn) ~= 'function' then return false end
   -- V301-EXEMPT: an unreadable body is a refused pin; the buff then goes down the captured chain.
   local ok, d = pcall(debug.getinfo, fn, 'S')
   return ok and type(d) == 'table' and _basename(d.short_src) == src and d.linedefined == lo and d.lastlinedefined == hi
end

-- The six admitted script paths (manifest aliases) with the live bodies the adapter relies on. `timer` is the
-- instance field the pinned on_buff_added stores its interval in, `pulse` the method its callback invokes;
-- `need` the tuning key whose absence makes the pinned body return before creating a timer.
local GENERIC_REASON = function(buff) return 'Aura Buff ' .. tostring(buff:get_uri()) .. ' pulse' end
local SPECS = {
   ['stonehearth:buff_scripts:periodic_health_modification'] = {
      key = 'health', generic = true, timer = '_pulse_listener', pulse = '_on_pulse', need = 'health_change',
      ace_buff = true, incap = true,
      pins = {
         { 'on_buff_added', 'ace_periodic_health_modification', 7, 11 },
         { '_ace_old_on_buff_added', 'periodic_health_modification', 5, 20 },
         { '_on_pulse', 'ace_periodic_health_modification', 13, 75 },
         { 'on_buff_removed', 'periodic_health_modification', 47, 55 },
      },
   },
   ['stonehearth:buff_scripts:periodic_attribute_modification'] = {
      key = 'attribute', generic = true, timer = '_pulse_listener', pulse = '_on_pulse', need = 'value_change',
      assert_attr = true,
      pins = {
         { 'on_buff_added', 'periodic_attribute_modification', 5, 22 },
         -- ACE 0.9.6.22 owns the pulse (valid entity, live resources component); the adapter calls it as it is
         { '_on_pulse', 'ace_periodic_attribute_modification', 3, 26 },
         { 'on_buff_removed', 'periodic_attribute_modification', 49, 57 },
      },
   },
   ['stonehearth:buff_scripts:aura'] = {
      key = 'aura', generic = true, timer = '_pulse_listener', pulse = '_on_pulse', need = 'aura_buff',
      ace_buff = true,
      pins = {
         { 'on_buff_added', 'ace_aura_buff', 5, 8 },
         { '_ace_old_on_buff_added', 'aura_buff', 6, 21 },
         { '_on_pulse', 'ace_aura_buff', 10, 87 },
         { 'on_buff_removed', 'aura_buff', 84, 89 },
      },
   },
   ['stonehearth:buff_scripts:deity_town_bonus:fast_day'] = {
      key = 'fast', timer = '_hunger_reset_interval', pulse = '_reset_hunger', literal = '30m',
      reason = 'fast day hunger reset',
      pins = {
         { 'on_buff_added', 'fast_day_buff', 3, 9 },
         { '_reset_hunger', 'fast_day_buff', 11, 16 },
         { 'on_buff_removed', 'fast_day_buff', 18, 23 },
      },
   },
   ['stonehearth:buff_scripts:deity_town_bonus:vigil_day'] = {
      key = 'vigil', timer = '_sleepiness_reset_interval', pulse = '_reset_sleepiness', literal = '1h',
      reason = 'vigil day sleepiness reset',
      pins = {
         { 'on_buff_added', 'vigil_day_buff', 3, 9 },
         { '_reset_sleepiness', 'vigil_day_buff', 11, 16 },
         { 'on_buff_removed', 'vigil_day_buff', 18, 23 },
      },
   },
   ['stonehearth:buff_scripts:deity_town_bonus:poultry_day'] = {
      key = 'poultry', timer = '_poyo_spawn_interval', pulse = '_spawn_poyo', literal = '15m+10m',
      reason = 'poultry day poyo spawn',
      pins = {
         { 'on_buff_added', 'poultry_day_buff', 5, 11 },
         { '_spawn_poyo', 'poultry_day_buff', 13, 21 },
         { 'on_buff_removed', 'poultry_day_buff', 23, 28 },
      },
   },
}
V094.SPECS = SPECS

local function _finite(x)
   return type(x) == 'number' and x == x and x > -math.huge and x < math.huge
end

local function _sig_of(spec, buff)
   if spec.literal then return spec.literal end
   local json = buff:get_json()
   local tuning = json and json.script_info
   return tostring(tuning and tuning.pulse or '15m')
end

local function _valid_record(rec, script, uri, sig, spec)
   if type(rec) ~= 'table' or rec.v ~= 1 then return false end
   if rec.script ~= script or rec.uri ~= uri or rec.sig ~= sig then return false end
   if not _finite(rec.dur) or rec.dur <= 0 or not _finite(rec.exp) then return false end
   if spec.incap and not (_finite(rec.incap) and rec.incap >= 0) then return false end
   return true
end
V094._valid_record = _valid_record

-- Every live class body the adapter relies on must sit at its pinned span; a foreign or already-wrapped class
-- (the retired Z39 sentinel included) keeps the captured chain.
-- V-539/V-710: the aura class may carry V-539's _on_pulse replica, installed before this module; only its current
-- wrapper is admitted, pinned through the ACE body it captured.
local function _v539f()
   local ok, m = pcall(function() local x = require('patches.v539_aurafilter'); return x end)
   if ok and type(m) == 'table' then return m end
   return nil
end

local function _class_admitted(cls, spec)
   if type(cls) ~= 'table' or rawget(cls, '_sperf_z39') ~= nil then return false end
   local V539F = nil
   if rawget(cls, '_aoc_v539f') ~= nil then
      V539F = spec.key == 'aura' and _v539f() or nil
      if not (V539F and V539F.cls == cls) then return false end
   end
   for _, p in ipairs(spec.pins) do
      local fn = cls[p[1]]
      if V539F and V539F.fns[p[1]] ~= nil then
         if fn ~= V539F.fns[p[1]] then return false end
         fn = V539F.orig[p[1]]
      end
      if not _pinned(fn, p[2], p[3], p[4]) then return false end
   end
   return true
end
V094._class_admitted = _class_admitted

-- The live timer API, certified once on a throwaway interval: the object answers the four methods the restore
-- relies on and set_duration leaves the scheduled deadline where it is (batch176). Nothing is admitted before.
local _api = nil
V094._deps = {
   probe_interval = function() return stonehearth.calendar:set_interval('aoc v094 api probe', 1000000, function() end) end,
}
-- The probe interval is owned OUTSIDE the verdict pcall (G-933): a refused probe is destroyed too, and a probe whose
-- destroy fails stays owned (V094._probe_kept) and is reported, never dropped as live debt.
V094._probe_kept = nil
local function _api_admitted()
   if _api ~= nil then return _api end
   local t = nil
   -- V301-EXEMPT: the probe verdict IS the admission result; a failed probe keeps every script on the chain and is logged once.
   local ok, err = pcall(function()
      t = V094._deps.probe_interval()
      assert(type(t) == 'userdata' or type(t) == 'table', 'live timer is a ' .. type(t))
      for _, m in ipairs({ 'get_duration', 'get_expire_time', 'set_duration', 'destroy', 'is_active' }) do
         assert(type(t[m]) == 'function', 'live timer lacks ' .. m)
      end
      local e0 = t:get_expire_time()
      assert(_finite(e0) and _finite(t:get_duration()), 'live timer reports non-finite times')
      t:set_duration(2000000)
      assert(t:get_expire_time() == e0 and t:get_duration() == 2000000, 'set_duration moved the scheduled deadline')
   end)
   -- the probe leaves in every outcome; an uncertain release keeps the handle owned and says so (an object without a
   -- destroy method never became a live interval, nothing to release)
   local has_destroy = false
   pcall(function() has_destroy = t ~= nil and type(t.destroy) == 'function' end)
   if has_destroy then
      -- V301-EXEMPT: a failed destroy is reported below and the handle stays owned (V094._probe_kept); nothing is retried blindly.
      local okD, errD = pcall(function()
         t:destroy()
         assert(t:is_active() == false, 'destroy left the probe active')
      end)
      if not okD then
         V094._probe_kept = t
         log:always('V094 live timer probe destroy failed (%s); the probe handle stays owned, nothing admitted', tostring(errD))
         ok, err = false, err or errD
      end
   end
   _api = ok
   if not ok then
      log:always('V094 live timer API not admitted (%s); the six scripts keep their shipped semantics', tostring(err))
   end
   return ok
end
V094._reset_api = function() _api = nil end

-- Tracked restore: the pinned field init replicated (no original setup, no RNG draw, no immediate pulse), one
-- repeating interval at the saved deadline re-timed to the saved sampled period. Returns false when the pinned
-- body would have returned before creating a timer.
local function _restore_init(sc, entity, buff, spec, rec, st)
   if spec.generic then
      local json = buff:get_json()
      if spec.ace_buff then sc._buff = buff end                    -- ACE health :8 / ACE aura :6
      if spec.incap then sc._incapacitations = rec.incap end     -- ACE health :9 zeroes it; the saved budget instead
      sc._tuning = json and json.script_info                      -- stock :7
      if spec.assert_attr then assert(sc._tuning.attribute) end  -- attribute :8
      if not sc._tuning or not sc._tuning[spec.need] then return false end   -- the pinned early return
      sc._entity = entity
   else
      sc._player_id = radiant.entities.get_player_id(entity)     -- deity :4 / :6
   end
   local now = stonehearth.calendar:get_elapsed_time()
   local remaining = rec.exp - now
   if remaining < 0 then remaining = 0 end   -- overdue: once on the next game loop, like a late shipped fire
   local gen = st.gen
   local reason = spec.literal and spec.reason or GENERIC_REASON(buff)
   local t = stonehearth.calendar:set_interval(reason, remaining, function()
      if st.removed or st.gen ~= gen then
         _c.stale_callbacks = _c.stale_callbacks + 1
         return
      end
      sc[spec.pulse](sc)
   end)
   t:set_duration(rec.dur)
   sc[spec.timer] = t
   return true
end

-- V-987: true when the buff still holds exactly `rec` and a journal written now would carry the same fields.
local function _journal_same(buff, t, sc, spec, rec, script, uri, sig)
   if buff._sv._aoc_v094 ~= rec then return false end
   local incap = nil
   if spec.incap then
      incap = _finite(sc._incapacitations) and sc._incapacitations or 0
   end
   return t:get_duration() == rec.dur and t:get_expire_time() == rec.exp and incap == rec.incap
      and rec.v == 1 and rec.script == script and rec.uri == uri and rec.sig == sig
end

-- Per-instance adapter: the captured original bodies of THIS controller, a generation, and the journal on the
-- buff's saved variables. Nothing on the class changes.
local function _adapt(sc, buff, spec, script)
   local uri = buff:get_uri()
   local sig = _sig_of(spec, buff)
   local st = { gen = 1, removed = false, in_removed = false, adding = false, initial = false, tracked = false }
   local orig_added = sc.on_buff_added
   local orig_pulse = sc[spec.pulse]
   local orig_removed = sc.on_buff_removed
   assert(type(orig_added) == 'function' and type(orig_pulse) == 'function' and type(orig_removed) == 'function',
      'adapter: script bodies missing')

   -- A journal fault (timer read or mark_changed) is counted and logged, never rolled back or retried.
   local last_rec = nil   -- V-987: the record this adapter's last journal wrote and marked; nil after a fault
   local function journal(why)
      local t = sc[spec.timer]
      if t == nil then return false end
      if why == 'after_pulse' and last_rec ~= nil and _v987 and not MPGate.latched() then
         -- V301-EXEMPT: a read fault here decides nothing; the full write below runs and reports its own fault.
         local okS, same = pcall(_journal_same, buff, t, sc, spec, last_rec, script, uri, sig)
         if okS and same then
            _k987.kept = _k987.kept + 1
            return true
         end
      end
      local written = nil
      local ok, err = pcall(function()
         local dur, exp = t:get_duration(), t:get_expire_time()
         assert(_finite(dur) and dur > 0, 'duration not a finite positive number: ' .. tostring(dur))
         assert(_finite(exp), 'expire time not finite: ' .. tostring(exp))
         local rec = { v = 1, script = script, uri = uri, sig = sig, dur = dur, exp = exp }
         if spec.incap then
            rec.incap = _finite(sc._incapacitations) and sc._incapacitations or 0
         end
         buff._sv._aoc_v094 = rec
         buff.__saved_variables:mark_changed()
         written = rec
      end)
      last_rec = written
      if ok then
         _c.journal_writes = _c.journal_writes + 1
      else
         _c.journal_err = _c.journal_err + 1
         log:always('V094 journal fault (%s) on %s: %s', tostring(why), tostring(uri), tostring(err))
      end
      return ok
   end

   local function clear_record(why)
      local ok, err = pcall(function()
         if buff._sv._aoc_v094 ~= nil then
            buff._sv._aoc_v094 = nil
            buff.__saved_variables:mark_changed()
         end
      end)
      if not ok then
         _c.journal_err = _c.journal_err + 1
         log:always('V094 journal fault (%s) on %s: %s', tostring(why), tostring(uri), tostring(err))
      end
   end

   sc.on_buff_added = function(self_, entity, b)
      local sv = b._sv
      local rec = sv and sv._aoc_v094
      if b._is_restore and _valid_record(rec, script, uri, sig, spec) then
         st.tracked = true
         if _restore_init(self_, entity, b, spec, rec, st) then
            if V094._cell_active then
               _c.cell_restored = _c.cell_restored + 1
            else
               _c.restored = _c.restored + 1
               if _c.delivered == 0 then
                  _c.delivered = 1
                  log:always('V094 DELIVERED #1 restored %s kept its saved pulse deadline (%.0f game s ahead, period %.0f) instead of replaying the immediate pulse and re-arming a fresh interval',
                     tostring(uri), rec.exp - stonehearth.calendar:get_elapsed_time(), rec.dur)
               end
            end
            journal('restore')
            if _trace then
               local t = sc[spec.timer]
               log:always('V094 TRACE restore %s: saved deadline %.3f period %.3f -> live deadline %.3f period %.3f at %.3f',
                  tostring(uri), rec.exp, rec.dur, t:get_expire_time(), t:get_duration(), stonehearth.calendar:get_elapsed_time())
            end
         else
            _c.no_timer = _c.no_timer + 1
            clear_record('restore_no_timer')
         end
         return
      end
      if b._is_restore then
         if rec ~= nil then
            _c.invalid_record = _c.invalid_record + 1
            if type(rec) == 'table' and rec.script == script and rec.sig ~= sig then
               _c.drift_legacy = _c.drift_legacy + 1
            end
         end
         _c.legacy = _c.legacy + 1
      else
         _c.fresh = _c.fresh + 1
      end
      st.adding = true
      st.initial = false
      -- V301-EXEMPT: rethrown unchanged (original error polarity); the pcall only resets the adding phase.
      local ok, err = pcall(orig_added, self_, entity, b)
      st.adding = false
      if not ok then error(err, 0) end
      if sc[spec.timer] ~= nil then
         if not st.initial then journal('added') end
      else
         _c.no_timer = _c.no_timer + 1
         clear_record('added_no_timer')
      end
   end

   sc[spec.pulse] = function(self_, ...)
      if st.removed and not st.in_removed then
         _c.stale_callbacks = _c.stale_callbacks + 1
         return
      end
      if st.in_removed then
         return orig_pulse(self_, ...)   -- pulse_on_destroy: the original real removal pulse, no journal
      end
      local gen = st.gen
      if st.adding then
         -- the fresh immediate pulse: the initial record first (every pinned body created its timer before it)
         if not st.initial and sc[spec.timer] ~= nil then st.initial = journal('initial') end
      else
         _c.pulses = _c.pulses + 1
         journal('pulse')   -- the live timer already advanced its deadline (advance-before-callback)
      end
      -- V301-EXEMPT: rethrown unchanged after the same-generation incapacitation journal (the shipped timer keeps repeating).
      local ok, err = pcall(orig_pulse, self_, ...)
      if spec.incap and not st.removed and st.gen == gen and sc[spec.timer] ~= nil then
         journal('after_pulse')
      end
      if not ok then error(err, 0) end
   end

   sc.on_buff_removed = function(self_, entity, b)
      if st.removed then
         -- a second or reentrant removal is inert: the original ran exactly once (its pulse_on_destroy included), G-933
         _c.stale_removals = _c.stale_removals + 1
         return
      end
      st.removed = true
      st.gen = st.gen + 1
      st.in_removed = true
      -- V301-EXEMPT: rethrown unchanged once the record is cleared (the generation is already invalid).
      local ok, err = pcall(orig_removed, self_, entity, b)
      st.in_removed = false
      _c.removed = _c.removed + 1
      clear_record('removed')
      if not ok then error(err, 0) end
   end

   sc._aoc_v094_state = st
end

-- Wraps the captured chain on the live Buff class; exposed for the offline test. `chain` is the current
-- Buff._create_script_controller (V369 over V510, or V510 alone).
function V094._wrap(Buff)
   assert(type(Buff) == 'table', 'Buff missing')
   assert(rawget(Buff, '_aoc_v094') == nil, 'already patched')
   assert(rawget(Buff, '_aoc_v510') == true, 'V510 day-bonus replica not installed')
   _pin(rawget(Buff, '_aoc_v510_old'), 'stock _create_script_controller', 'buff', 303, 312)
   local chain = Buff._create_script_controller
   assert(type(chain) == 'function', '_create_script_controller missing')
   local owner = _basename(debug.getinfo(chain, 'S').short_src)
   if rawget(Buff, '_aoc_v369') == true then
      assert(owner == 'v369_sproutingowner', 'chain owner is not V369: ' .. owner)
      local old = rawget(Buff, '_aoc_v369_old')
      assert(type(old) == 'table' and _basename(debug.getinfo(old.create, 'S').short_src) == 'v510_daybonus_restore',
         'V369 captured chain is not the V510 replica')
      _pin(old.destroy_sc, '_destroy_script_controller', 'buff', 314, 321)
   else
      assert(owner == 'v510_daybonus_restore', 'chain owner is not V510: ' .. owner)
      _pin(Buff._destroy_script_controller, '_destroy_script_controller', 'buff', 314, 321)
   end
   -- the six live classes now (the same cached lookup stock performs) and the calendar bodies
   for script, spec in pairs(SPECS) do
      local cls = radiant.mods.load_script(script)
      assert(_class_admitted(cls, spec), spec.key .. ' script class drifted or already owned')
   end
   local Cal = radiant.mods.require('stonehearth.services.server.calendar.calendar_service')
   _pin(Cal.set_interval, 'set_interval', 'calendar_service', 284, 286)
   _pin(Cal._create_timer, '_create_timer', 'calendar_service', 379, 409)

   Buff._aoc_v094 = true
   Buff._aoc_v094_old = chain
   Buff._create_script_controller = function(self)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return chain(self)
      end
      _c.creations = _c.creations + 1
      local script = self._json and self._json.script
      local spec = script and SPECS[script]
      if not spec then
         _c.unadmitted = _c.unadmitted + 1
         return chain(self)
      end
      local cls = radiant.mods.load_script(script)
      if not _class_admitted(cls, spec) then
         _c.foreign_class = _c.foreign_class + 1
         return chain(self)
      end
      if not _api_admitted() then
         _c.api_unproven = _c.api_unproven + 1
         return chain(self)
      end
      _c.admitted = _c.admitted + 1
      -- stock :307-310 with the per-instance adapter placed before on_buff_added
      self._script_controller = cls()
      _adapt(self._script_controller, self, spec, script)
      if self._script_controller.on_buff_added then
         self._script_controller:on_buff_added(self._sv._entity, self)
      end
   end
end

local function _install()
   local Buff = radiant.mods.require('stonehearth.components.buffs.buff')
   V094._wrap(Buff)
end

-- V-987 is part of the adapter's journal: it is armed only when the adapter is installed.
function V094._arm_journal(adapter_installed)
   if radiant.util.get_config('v987_fix', true) == false then
      log:always('PATCH v987_fix SKIPPED (kill switch mods.aoc.v987_fix=false)')
      return
   end
   if not adapter_installed then
      log:always('PATCH v987_fix SKIPPED (it sits in the v094_fix journal, which is not installed)')
      return
   end
   _v987 = true
   pcall(function() require('lib.perf_counters').register('v987', _k987) end)
   log:always('PATCH v987_fix INSTALLED (the journal after a health buff pulse keeps the record the journal before that pulse wrote when nothing in it changed; in the v094_fix adapter; a latched multiplayer session writes every time)')
end

function V094.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   -- default ON since 2026-09-12 (G-939 GO after the batch191/192b save/load cells); kill switch mods.aoc.v094_fix=false
   if radiant.util.get_config('v094_fix', true) == false then
      log:always('PATCH v094_fix SKIPPED (kill switch mods.aoc.v094_fix=false)')
      V094._arm_journal(false)
      return
   end
   _trace = radiant.util.get_config('v094_trace', false) == true
   local ok, err = pcall(_install)
   log:always('PATCH v094_fix %s', ok and 'INSTALLED (six timer buff scripts keep their saved pulse deadline, sampled period and incapacitation budget across load; MP delegates to the captured chain)' or ('SKIPPED err=' .. tostring(err)))
   if ok then
      pcall(function() require('lib.perf_counters').register('v094', _c) end)
   end
   V094._arm_journal(ok)
end

return V094
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 02c4a247
