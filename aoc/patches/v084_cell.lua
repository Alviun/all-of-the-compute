--[[
   V084CELL (gate v084_cell, default OFF) -- two-session reporter fixture
   for PerfCallHandler:report_counters (V-084: module-global reporter
   state and throttle mix every MP client). Drives the REAL handler class
   with two fake sessions (host player_1, guest player_2) in crossed
   timing and fake response objects; no RPC, no world dependency.

   Expectations follow the v084_fix gate read at cell time, so the same
   cell is the positive control (fix off: guest overwrites host state and
   the guest's first report is throttled by the host's) and the
   acceptance arm (fix on: host state invariant, per-reporter throttle,
   guest state kept separately with a reporter tag).

   A real host+guest session remains the external confirmation; this
   fixture proves the exact code path with two session identities.
]]

local V084Cell = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v084_cell'))
local _installed = false

local function _response()
   local r = { resolved = nil, rejected = nil }
   function r:resolve(v) self.resolved = v end
   function r:reject(v) self.rejected = v end
   return r
end

local function _report(thinks, ui_ok)
   return {
      ai_sums = { thinks = thinks, runs = thinks * 2, aborts = 0, publishes = 1 },
      ui_ok = ui_ok,
      counters_server = { x = thinks },
      heals = 0,
   }
end

local function _run()
   local PCH = require 'call_handlers.perf_call_handler'
   assert(type(PCH) == 'table' and type(PCH.report_counters) == 'function', 'PerfCallHandler saknas')
   local fixed = radiant.util.get_config('v084_fix', true) ~= false
   local sp = rawget(_G, 'aoc')
   assert(type(sp) == 'table', '_G.aoc saknas')
   local h = PCH()
   local host = { player_id = 'player_1' }
   local guest = { player_id = 'player_2' }
   local pass, fail = 0, 0
   local function check(name, cond, detail)
      if cond then
         pass = pass + 1
         log:always('V084CELL %s PASS (fix=%s)', name, tostring(fixed))
      else
         fail = fail + 1
         log:always('V084CELL %s FAIL (fix=%s) %s', name, tostring(fixed), tostring(detail or ''))
      end
   end
   local saved_state = sp.probe_state

   -- A1: host reports; state must carry the host payload.
   local r1 = _response()
   h:report_counters(host, r1, _report(10, 1))
   local s1 = sp.probe_state
   check('A1_host_state', type(s1) == 'table' and s1.ai_sums and s1.ai_sums.thinks == 10,
      'thinks=' .. tostring(s1 and s1.ai_sums and s1.ai_sums.thinks))

   -- A2: guest reports immediately after with a different payload.
   local r2 = _response()
   h:report_counters(guest, r2, _report(999, 0))
   local s2 = sp.probe_state
   local guest_throttled = r2.resolved and r2.resolved.throttled == true
   if fixed then
      check('A2_host_invariant', s2.ai_sums.thinks == 10 and s2.reporter == 'player_1',
         string.format('thinks=%s reporter=%s', tostring(s2.ai_sums.thinks), tostring(s2.reporter)))
      local bp = sp.probe_state_by_player
      check('A2b_guest_separate', type(bp) == 'table' and bp.player_2 and bp.player_2.ai_sums.thinks == 999,
         'by_player=' .. tostring(bp and bp.player_2 and bp.player_2.ai_sums.thinks))
      check('A2c_guest_not_throttled_by_host', not guest_throttled,
         'guest resolved=' .. tostring(r2.resolved and r2.resolved.throttled))
   else
      -- Positive control of the defect: last writer wins, shared throttle.
      check('A2_control_overwrite', s2.ai_sums.thinks == 999, 'thinks=' .. tostring(s2.ai_sums.thinks))
      check('A2c_control_shared_throttle', guest_throttled == true,
         'guest resolved=' .. tostring(r2.resolved and r2.resolved.throttled))
   end

   -- A3: host again within the gap -- its OWN throttle applies, state still kept.
   local r3 = _response()
   h:report_counters(host, r3, _report(11, 1))
   local s3 = sp.probe_state
   check('A3_host_own_throttle', r3.resolved and r3.resolved.throttled == true
      and s3.ai_sums.thinks == 11, string.format('throttled=%s thinks=%s',
         tostring(r3.resolved and r3.resolved.throttled), tostring(s3.ai_sums.thinks)))

   -- A4: a guest cannot become the host reporter by reporting first after a gap
   -- (fix on): probe_state.reporter stays player_1 even when only the guest reports.
   if fixed then
      local r4 = _response()
      h:report_counters(guest, r4, _report(1000, 0))
      check('A4_guest_never_host', sp.probe_state.reporter == 'player_1'
         and sp.probe_state.ai_sums.thinks == 11,
         string.format('reporter=%s thinks=%s', tostring(sp.probe_state.reporter),
            tostring(sp.probe_state.ai_sums.thinks)))
   end

   sp.probe_state = saved_state
   log:always('V084CELL FINAL pass=%d fail=%d fix=%s', pass, fail, tostring(fixed))
end

function V084Cell.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v084_cell', false) ~= true then
      return
   end
   local ok, err = pcall(_run)
   if ok then
      log:always('PATCH v084_cell INSTALLED (two-session reporter fixture run)')
   else
      log:always('PATCH v084_cell SKIPPED err=%s', tostring(err))
   end
end

return V084Cell
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 1b532ac6
