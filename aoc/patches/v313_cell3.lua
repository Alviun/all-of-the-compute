--[[
   V313CELL3 (gate v313_cell3, default OFF) -- offline unit cell for
   V313FIX3's record machinery plus the installer/API binding. Same
   shape as v313_cell2: fake handles, no world dependency, harvested on
   PASS/FAIL rows at boot. The live G-702 matrix owns the integration
   proof (R244 fixture, hint-mid-search, stop/restart, save/load).
]]

local V313Cell3 = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v313cell3'))
local _installed = false

local function _fake_handle()
   local h = { destroyed = 0 }
   function h:destroy() self.destroyed = self.destroyed + 1 end
   return h
end

local function _run()
   local F3 = require 'patches.v313_fix3'
   local T = F3._test
   assert(type(T) == 'table' and type(T.new_attempt) == 'function'
      and type(T.reap) == 'function' and type(T.kill_timer) == 'function', '_test-sommar saknas')
   local pass, fail = 0, 0
   local function check(name, cond, detail)
      if cond then
         pass = pass + 1
         log:always('V313CELL3 %s PASS', name)
      else
         fail = fail + 1
         log:always('V313CELL3 %s FAIL %s', name, tostring(detail or ''))
      end
   end

   -- C1: atomic reap before token change; wait timer reaped with the record.
   local self1 = {}
   local a1 = T.new_attempt(self1, 'po1')
   local pf1, tm1 = _fake_handle(), _fake_handle()
   a1.pathfinder = pf1
   a1.wait_timer = tm1
   self1._pathfinder = pf1
   local tok1 = a1.token
   local a2 = T.new_attempt(self1, 'po2')
   check('C1_atomisk_reap_med_timer', pf1.destroyed == 1 and tm1.destroyed == 1
      and a1.wait_timer == nil and a1.status == 'dead' and a2.token == tok1 + 1
      and a2.status == 'live' and a2.exhaustions == 0 and a2.segment == 0,
      string.format('pf=%d tm=%d s=%s t=%s', pf1.destroyed, tm1.destroyed, a1.status, tostring(a2.token)))
   check('C1b_stockfalt_nollat', rawget(self1, '_pathfinder') == nil)

   -- C2: kill_timer idempotent and nil-safe.
   local tm2 = _fake_handle()
   local a3 = { wait_timer = tm2 }
   T.kill_timer(a3)
   T.kill_timer(a3)
   T.kill_timer(nil)
   check('C2_kill_timer_idempotent', tm2.destroyed == 1 and a3.wait_timer == nil)

   -- C3: foreign stock field untouched on reap (identity rule).
   local self3 = {}
   local a4 = T.new_attempt(self3, 'po')
   local own, foreign = _fake_handle(), _fake_handle()
   a4.pathfinder = own
   self3._pathfinder = foreign
   T.reap(self3, a4)
   T.reap(self3, a4)
   check('C3_frammande_falt_orort_idempotent', own.destroyed == 1 and foreign.destroyed == 0
      and rawget(self3, '_pathfinder') == foreign)

   -- C4: stale-token guard shape (token match AND live).
   local self5 = {}
   local a5 = T.new_attempt(self5, 'po')
   local captured = a5.token
   T.new_attempt(self5, 'po_b')
   local cur = self5._sperf_attempt
   check('C4_tokenvakt', (cur.token ~= captured or a5.status ~= 'live') and cur.status == 'live')

   -- C5: installer/API binding -- drive the REAL txn_body against a stub
   -- whose callable names are exactly a real lib.txn_install transaction's
   -- methods; preflight runs for real, mutations are only recorded.
   local TXN = require 'lib.txn_install'
   local real = TXN.begin('v313_cell3_probe')
   local calls = { preflight = 0, mut = 0, sentinel = 0, fault = 0, commit = 0 }
   local stub = setmetatable({}, { __index = function(_, k)
      if type(real[k]) ~= 'function' then return nil end
      return function(_, a)
         calls[k] = (calls[k] or 0) + 1
         if k == 'preflight' then a() end
      end
   end })
   local GPR = radiant.mods.require('stonehearth.ai.actions.get_patrol_route_action')
   local before_find, before_stop = GPR._find_path, GPR.stop_thinking
   local ok5, err5 = pcall(F3.txn_body, stub)
   local unchanged = GPR._find_path == before_find and GPR.stop_thinking == before_stop
   if not ok5 and tostring(err5):find('already patched', 1, true) then
      check('C5_txn_api_bunden', calls.preflight == 1 and unchanged,
         string.format('preflight=%d (fix live) unchanged=%s err=%s', calls.preflight,
            tostring(unchanged), tostring(err5)))
   else
      check('C5_txn_api_bunden', ok5 and calls.preflight == 1 and calls.sentinel >= 1
         and calls.mut >= 3 and calls.commit == 1 and unchanged
         and rawget(GPR, '_sperf_v313f3') == nil,
         string.format('ok=%s err=%s pre=%d sent=%d mut=%d commit=%d unchanged=%s',
            tostring(ok5), tostring(err5), calls.preflight, calls.sentinel, calls.mut,
            calls.commit, tostring(unchanged)))
   end

   -- C6 (G-708 p1): the deferred terminal resume may run ONLY for the exact
   -- attempt object AND the exact token; a nil current attempt (after
   -- stop_thinking) must not authorize re-entry into a new session.
   if type(T.resume_guard) == 'function' then
      local s6 = {}
      local a6 = T.new_attempt(s6, 'po')
      local tok6 = a6.token
      check('C6a_guard_current', T.resume_guard(s6, a6, tok6) == true)
      s6._sperf_attempt = nil                 -- stop_thinking cleared it
      s6._sperf_token = (s6._sperf_token or 0) + 1
      check('C6b_guard_nil_after_stop', T.resume_guard(s6, a6, tok6) == false)
      local a6b = T.new_attempt(s6, 'po2')    -- a new session's attempt
      check('C6c_guard_foreign_attempt', T.resume_guard(s6, a6, tok6) == false
         and T.resume_guard(s6, a6b, a6b.token) == true)
      check('C6d_guard_same_attempt_wrong_token', T.resume_guard(s6, a6b, a6b.token + 1) == false)
   else
      check('C6_resume_guard_exported', false, 'resume_guard saknas')
   end

   -- C7 (G-708 p3): exact restart cap. MAX_RESTARTS restarts are allowed;
   -- exhaustion number MAX_RESTARTS+1 on a still-connected finish is
   -- terminal; a disconnected finish is terminal at once.
   if type(T.decide) == 'function' and type(T.MAX_RESTARTS) == 'number' then
      local cap = T.MAX_RESTARTS
      local ok7 = (cap == 3) and T.decide(1, true) == 'restart' and T.decide(cap, true) == 'restart'
         and T.decide(cap + 1, true) == 'terminal' and T.decide(1, false) == 'terminal'
         and T.decide(cap + 1, false) == 'terminal'
      check('C7_restart_cap_exact', ok7, string.format('cap=%d d1=%s dcap=%s dcap1=%s dnc=%s',
         cap, T.decide(1, true), T.decide(cap, true), T.decide(cap + 1, true), T.decide(1, false)))
   else
      check('C7_decide_exported', false, 'decide/MAX_RESTARTS saknas')
   end

   log:always('V313CELL3 FINAL pass=%d fail=%d', pass, fail)
end

function V313Cell3.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v313_cell3', false) ~= true then
      log:always('PATCH v313_cell3 SKIPPED (gate off)')
      return
   end
   local ok, err = pcall(_run)
   if ok then
      log:always('PATCH v313_cell3 INSTALLED (record-cell kord)')
   else
      log:always('PATCH v313_cell3 SKIPPED err=%s', tostring(err))
   end
end

return V313Cell3
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 568d2dfa
