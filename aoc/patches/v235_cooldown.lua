
local V235 = {}

local _installed = false
local _c = { starts = 0, scans = 0, skipped_scans = 0, removed = 0 }
V235.counters = _c

local function _get_class()
   local CS = radiant.mods.require('stonehearth.components.combat_state.combat_state_component')
   assert(type(CS) == 'table', 'CombatStateComponent saknas')
   return CS
end

local function _install()
   local CS = _get_class()
   assert(rawget(CS, '_sperf_v235') == nil, 'already patched')
   assert(rawget(CS, '_sperf_k068c') == nil, 'k068_census aktiv -- ömsesidigt exklusiva')

   local guards = {
      { CS.start_cooldown, 98, 105, 'start_cooldown' },
      { CS._remove_expired_cooldowns, 481, 497, '_remove_expired_cooldowns' },
   }
   for _, g in ipairs(guards) do
      local d = debug.getinfo(g[1], 'S')
      assert(d.short_src:find('combat_state_component', 1, true)
         and d.linedefined == g[2] and d.lastlinedefined == g[3],
         g[4] .. ' moved/wrapped: ' .. tostring(d.short_src)
         .. '@' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   end
   CS._sperf_v235 = true
   -- Use the pristine method bodies as the cell oracle.
   V235._stock_start = CS.start_cooldown
   V235._stock_clean = CS._remove_expired_cooldowns

   CS._remove_expired_cooldowns = function(self)
      local now = radiant.gamestate.now()
      local hint = self._sperf_v235_next_expiry
      if hint ~= nil and now < hint then
         _c.skipped_scans = _c.skipped_scans + 1
         return
      end
      _c.scans = _c.scans + 1
      local cooldowns = self._sv.cooldowns
      local changed = false
      local new_min = nil

      -- safe to remove entries in a pairs loop (stock :486-492).
      for name, cooldown_end_time in pairs(cooldowns) do
         if now >= cooldown_end_time then
            cooldowns[name] = nil
            changed = true
            _c.removed = _c.removed + 1
         else
            if new_min == nil or cooldown_end_time < new_min then
               new_min = cooldown_end_time
            end
         end
      end
      self._sperf_v235_next_expiry = new_min

      if changed then
         self.__saved_variables:mark_changed()
      end
   end

   CS.start_cooldown = function(self, name, duration)
      _c.starts = _c.starts + 1
      self:_remove_expired_cooldowns()

      local now = radiant.gamestate.now()
      local expiry = now + duration
      self._sv.cooldowns[name] = expiry
      self.__saved_variables:mark_changed()

      local hint = self._sperf_v235_next_expiry
      if hint == nil or expiry < hint then
         self._sperf_v235_next_expiry = expiry
      end
   end
end

-- ==== Telemetry ==========================================================
local function _start_telemetry(log)
   local done = false
   local interval = nil
   interval = radiant.set_realtime_interval('v235 telemetry', 60000, function()
      if done then
         return
      end
      local sp = rawget(_G, 'aoc')
      local finished = sp and sp.benchmark_done == true
      log:always('V235COUNTERS %s starts=%d scans=%d skipped=%d removed=%d',
         finished and 'FINAL' or 'SUMMARY',
         _c.starts, _c.scans, _c.skipped_scans, _c.removed)
      if finished then
         done = true
         if interval then
            interval:destroy()
            interval = nil
         end
      end
   end)
end

-- ==== Cell ================================================================
local function _mk_fake(CS, marks)
   return setmetatable({
      _sv = { cooldowns = {} },
      __saved_variables = { mark_changed = function() marks.n = marks.n + 1 end },
   }, { __index = CS })
end

local function _digest(map)
   local keys = {}
   for k in pairs(map) do keys[#keys + 1] = k end
   table.sort(keys)
   local out = {}
   for _, k in ipairs(keys) do out[#out + 1] = k .. '=' .. tostring(map[k]) end
   return table.concat(out, ';')
end

local function _run_cell(k)
   local CS = _get_class()
   assert(rawget(CS, '_sperf_v235') == true, 'v235_fix ej installerad')
   local stock_start, stock_clean = V235._stock_start, V235._stock_clean

   local m1 = { n = 0 }
   local f1 = _mk_fake(CS, m1)
   f1:_remove_expired_cooldowns()
   k.empty_clean = (m1.n == 0 and f1._sperf_v235_next_expiry == nil) and 1 or 0

   local seq = {
      { 'melee', 5000 }, { 'ranged', 3000 }, { 'melee', 8000 },
      { 'heal', 0 }, { 'summon', -100 }, { 'shared_a', 2000 },
      { 'shared_a', 2000 }, { 'defense', 1 },
   }
   local mS, mP = { n = 0 }, { n = 0 }
   local fS, fP = _mk_fake(CS, mS), _mk_fake(CS, mP)
   fS._remove_expired_cooldowns = stock_clean
   fS.start_cooldown = stock_start
   for _, s in ipairs(seq) do
      fS:start_cooldown(s[1], s[2])
      fP:start_cooldown(s[1], s[2])
   end
   fS:_remove_expired_cooldowns()
   fP:_remove_expired_cooldowns()
   k.parity = (_digest(fS._sv.cooldowns) == _digest(fP._sv.cooldowns)
      and mS.n == mP.n) and 1 or 0

   local m3 = { n = 0 }
   local f3 = _mk_fake(CS, m3)
   f3:start_cooldown('future', 60000)
   local before_digest = _digest(f3._sv.cooldowns)
   local marks_before = m3.n
   local skipped_before = _c.skipped_scans
   f3:_remove_expired_cooldowns()
   f3:_remove_expired_cooldowns()
   k.skip_scan = (_c.skipped_scans == skipped_before + 2
      and _digest(f3._sv.cooldowns) == before_digest
      and m3.n == marks_before) and 1 or 0

   local m4 = { n = 0 }
   local f4 = _mk_fake(CS, m4)
   f4:start_cooldown('boundary', 0)
   local scans_before = _c.scans
   f4:_remove_expired_cooldowns()
   k.boundary = (_c.scans == scans_before + 1
      and f4._sv.cooldowns['boundary'] == nil and m4.n == 2) and 1 or 0

   local m5 = { n = 0 }
   local f5 = _mk_fake(CS, m5)
   f5:start_cooldown('x', 30000)
   f5:start_cooldown('y', 60000)
   f5:start_cooldown('x', 90000)
   local real_min = math.min(f5._sv.cooldowns.x, f5._sv.cooldowns.y)
   k.early_hint_kept = (f5._sperf_v235_next_expiry ~= nil
      and f5._sperf_v235_next_expiry < real_min) and 1 or 0
   f5._sperf_v235_next_expiry = radiant.gamestate.now() - 1
   local scans5 = _c.scans
   local marks5 = m5.n
   f5:_remove_expired_cooldowns()
   k.early_hint_scans = (_c.scans == scans5 + 1 and m5.n == marks5
      and f5._sv.cooldowns.x ~= nil and f5._sv.cooldowns.y ~= nil
      and f5._sperf_v235_next_expiry == real_min) and 1 or 0
   local skipped5 = _c.skipped_scans
   f5:_remove_expired_cooldowns()
   k.hint_recovers = (_c.skipped_scans == skipped5 + 1) and 1 or 0

   local m6 = { n = 0 }
   local f6 = _mk_fake(CS, m6)
   f6._sv.cooldowns = { restored = radiant.gamestate.now() + 90000 }
   local scans6 = _c.scans
   f6:_remove_expired_cooldowns()
   k.restore_scan = (_c.scans == scans6 + 1
      and f6._sperf_v235_next_expiry == f6._sv.cooldowns.restored) and 1 or 0
end

function V235.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v235'))
   if radiant.util.get_config('v235_fix', true) ~= true then
      log:always('PATCH v235_fix SKIPPED (kill switch)')
      return
   end
   if radiant.util.get_config('k068_census', false) == true then
      log:always('PATCH v235_fix SKIPPED (k068_census aktiv -- ömsesidigt exklusiva)')
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v235_fix %s%s',
      ok and 'INSTALLED (cooldown next-expiry hint)' or 'SKIPPED',
      ok and '' or (' err=' .. tostring(err)))
   if not ok then
      return
   end

   if radiant.util.get_config('v235_telemetry', false) == true then
      _start_telemetry(log)
   end

   if radiant.util.get_config('v235_cell', false) == true then
      local nonce = tostring(radiant.util.get_config('v235_nonce', 'none'))
      radiant.set_realtime_timer('v235 cell start', 25000, function()
         local k = { empty_clean = -1, parity = -1, skip_scan = -1, boundary = -1,
                     early_hint_kept = -1, early_hint_scans = -1, hint_recovers = -1,
                     restore_scan = -1, err = 0 }
         local okc, errc = pcall(_run_cell, k)
         if not okc then
            k.err = k.err + 1
            log:always('V235CELL korfel: %s', tostring(errc))
         end
         log:always('V235CELL RESULT nonce=%s schema=1 empty_clean=%d parity=%d skip_scan=%d boundary=%d early_hint_kept=%d early_hint_scans=%d hint_recovers=%d restore_scan=%d err=%d',
            nonce, k.empty_clean, k.parity, k.skip_scan, k.boundary,
            k.early_hint_kept, k.early_hint_scans, k.hint_recovers,
            k.restore_scan, k.err)
      end)
   end
end

return V235
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 73a6d452
