--[[
   V-605 harness fixture (route aoc:drive_v605 via call_handlers/cell_dispatch_handler.lua, gated by mods.aoc.drive_rpc;
   harness only, disposable worlds). It drives the LIVE action classes the AI loads through their pack aliases
   (radiant.mods.load_script('stonehearth:actions:destroy_entity' / 'stonehearth:actions:kill_entity')) with a stub
   ai on disposable stonehearth:object:transient entities and the REAL calendar timer. Per class:
     X  run, then an external radiant.entities.destroy_entity before the one-game-second timer (the V-605 carrier);
     N  run and let the timer destroy/kill it (normal path; the kill class gets an ACE kill_data table and a
        stonehearth:kill_event listener on N records whether its marker value arrived);
     G  run, external destroy, then a second run for the SAME id through a stand-in that is valid at run time and
        invalid before its timer (a newer generation for one id: the older timer must not drop the newer entry).
   The ledger is read only through the live start_thinking (a stand-in entity with the probed id and a counting ai),
   the same instrument in both legs.
   Commands: arm (fixtures + timers, cell provenance raised), check (after the timers fired; pending_n=1 while N is
   still valid), cleanup (any fixture left). Nothing is judged here; tools/cells/v605.ps1 judges per leg.
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v605_cell'))

local KINDS = { 'destroy', 'kill' }
local PATHS = { destroy = 'stonehearth.ai.actions.destroy_entity_action', kill = 'stonehearth.ai.actions.kill_entity' }

local function V()
   local m = require 'patches.v605_destroyledger'   -- not a tail call: env.lua resolves the requiring module from this frame
   return m
end

local fx = nil   -- arm state until cleanup

local function live_class(Vm, kind)
   return radiant.mods.load_script(Vm.ALIASES[kind])
end

-- The live start_thinking on a stand-in carrying `id`: 1 = not scheduled (think output), 0 = scheduled.
local function probe(C, id)
   local calls = 0
   local ai = { set_think_output = function() calls = calls + 1 end }
   local stand_in = { get_id = function() return id end }
   C.start_thinking({}, ai, stand_in, {})
   return calls
end

local function counters(Vm)
   local c = {}
   for k, v in pairs(Vm.counters) do c[k] = v end
   return c
end

function CELL.arm(arg)
   local out = { ok_n = 0, err = '' }
   local Vm = V()
   local ok, err = pcall(function()
      assert(fx == nil, 'arm state exists; cleanup first')
      fx = { kinds = {}, entities = {}, listeners = {}, c0 = counters(Vm) }
      out.nonce = tostring(radiant.util.get_config('v605_nonce', 'none'))
      Vm._cell_active = true
      for _, kind in ipairs(KINDS) do
         local C = live_class(Vm, kind)
         assert(type(C) == 'table', kind .. ' class not loaded')
         local st = { C = C }
         fx.kinds[kind] = st
         out[kind .. '_fix_live_n'] = rawget(C, '_aoc_v605') == true and 1 or 0
         out[kind .. '_stock_pin_n'] = Vm._variant(kind, C) ~= nil and 1 or 0
         out[kind .. '_variant'] = tostring(Vm._variants[kind] or Vm._variant(kind, C) or 'none')
         local okR, R = pcall(radiant.mods.require, PATHS[kind])
         out[kind .. '_same_as_require_n'] = (okR and rawequal(R, C)) and 1 or 0
         local kd = { aoc_v605_cell = kind .. ':' .. out.nonce }
         st.kd = kd
         local function args() if kind == 'kill' then return { kill_data = kd } end; return {} end
         local function make()
            local e = radiant.entities.create_entity('stonehearth:object:transient', { debug_text = 'aoc v605 cell' })
            fx.entities[#fx.entities + 1] = e
            return e
         end
         -- X: the carrier
         local X = make()
         st.x_id = X:get_id()
         out[kind .. '_x_pre'] = probe(C, st.x_id)
         C.run({}, nil, X, args())
         out[kind .. '_x_post'] = probe(C, st.x_id)
         radiant.entities.destroy_entity(X)
         out[kind .. '_x_gone_n'] = X:is_valid() and 0 or 1
         -- N: the normal path
         local N = make()
         st.n_id, st.N = N:get_id(), N
         st.kd_events, st.kd_same = 0, 0
         fx.listeners[#fx.listeners + 1] = radiant.events.listen(N, 'stonehearth:kill_event', function(e)
               st.kd_events = st.kd_events + 1
               -- by value: the native event bus may hand the payload over as a copy
               if type(e) == 'table' and type(e.kill_data) == 'table' and e.kill_data.aoc_v605_cell == kd.aoc_v605_cell then st.kd_same = st.kd_same + 1 end
            end)
         C.run({}, nil, N, args())
         out[kind .. '_n_post'] = probe(C, st.n_id)
         -- G: an older and a newer generation of one id
         local G = make()
         st.g_id = G:get_id()
         C.run({}, nil, G, args())
         radiant.entities.destroy_entity(G)
         local gid = st.g_id
         local F = { valid = true }
         function F:get_id() return gid end
         function F:is_valid() return self.valid end
         C.run({}, nil, F, args())
         out[kind .. '_g_post'] = probe(C, gid)
         F.valid = false
      end
      out.now_arm = radiant.gamestate.now()
      out.ok_n = 1
   end)
   Vm._cell_active = false
   if not ok then out.err = tostring(err) end
   log:always('V605CELL arm ok=%d nonce=%s err=%s', out.ok_n, tostring(out.nonce), out.err)
   return out
end

function CELL.check(arg)
   local out = { ok_n = 0, err = '', pending_n = 0 }
   local Vm = V()
   local ok, err = pcall(function()
      assert(fx ~= nil, 'no arm state')
      out.now_check = radiant.gamestate.now()
      for _, kind in ipairs(KINDS) do
         local st = fx.kinds[kind]
         if st.N:is_valid() then out.pending_n = 1 end
      end
      if out.pending_n == 1 then
         out.ok_n = 1
         return
      end
      local c1 = counters(Vm)
      local left = 0
      for _, kind in ipairs(KINDS) do
         local st = fx.kinds[kind]
         out[kind .. '_n_fired_n'] = st.N:is_valid() and 0 or 1
         out[kind .. '_kd_events'] = st.kd_events
         out[kind .. '_kd_same'] = st.kd_same
         out[kind .. '_x_probe'] = probe(st.C, st.x_id)
         out[kind .. '_g_probe'] = probe(st.C, st.g_id)
         out[kind .. '_n_probe'] = probe(st.C, st.n_id)
         local ledger = Vm._ledgers[kind]
         if ledger then
            for _, id in ipairs({ st.x_id, st.g_id, st.n_id }) do
               if ledger[id] ~= nil then left = left + 1 end
            end
         end
      end
      out.cell_entries_left = left
      for _, k in ipairs({ 'cell_cleaned', 'cleaned', 'foreign_kept', 'already_gone', 'fired_valid', 'fired_gone', 'runs', 'scheduled', 'delivered', 'mp_runs', 'mp_thinks' }) do
         out['d_' .. k] = (c1[k] or 0) - (fx.c0[k] or 0)
      end
      out.cell_ids = string.format('%d,%d,%d,%d,%d,%d', fx.kinds.destroy.x_id, fx.kinds.destroy.n_id, fx.kinds.destroy.g_id,
         fx.kinds.kill.x_id, fx.kinds.kill.n_id, fx.kinds.kill.g_id)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   log:always('V605CELL check ok=%d pending=%d destroy[x=%s g=%s n=%s] kill[x=%s g=%s n=%s kd=%s/%s] left=%s cell_cleaned=%s err=%s',
      out.ok_n, out.pending_n, tostring(out.destroy_x_probe), tostring(out.destroy_g_probe), tostring(out.destroy_n_probe),
      tostring(out.kill_x_probe), tostring(out.kill_g_probe), tostring(out.kill_n_probe), tostring(out.kill_kd_same),
      tostring(out.kill_kd_events), tostring(out.cell_entries_left), tostring(out.d_cell_cleaned), out.err)
   return out
end

function CELL.cleanup(arg)
   local out = { ok_n = 0, cleanup_err = '', fixture_total = 0, fixture_left = 0, listeners_released = 0 }
   local ok, err = pcall(function()
      if fx == nil then return end
      for _, h in ipairs(fx.listeners) do
         if pcall(function() h:destroy() end) then out.listeners_released = out.listeners_released + 1 end
      end
      for _, e in ipairs(fx.entities) do
         out.fixture_total = out.fixture_total + 1
         if e:is_valid() then radiant.entities.destroy_entity(e) end
         if e:is_valid() then out.fixture_left = out.fixture_left + 1 end
      end
      if out.fixture_left == 0 then fx = nil end
   end)
   out.ok_n = ok and 1 or 0
   if not ok then out.cleanup_err = tostring(err) end
   log:always('V605CELL cleanup ok=%d total=%d left=%d err=%s', out.ok_n, out.fixture_total, out.fixture_left, out.cleanup_err)
   return out
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v605_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 2b4bbed1
