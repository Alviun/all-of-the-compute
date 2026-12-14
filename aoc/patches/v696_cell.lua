--[[
   V-696 census cell (CLIENT route aoc:drive_v696 via call_handlers/cell_dispatch_handler.lua, gated by
   mods.aoc.drive_rpc; harness only). Never touches the subterranean service's traces, callbacks or state.

   'probe'        read-only: census state, the live service's mode and trace table, whether every service location
                  trace is an instance of the class the census wrapped (identity) and tagged (coverage), the
                  census counters and the timer floor (calibrate on an empty filter).
   certification  the read-only question of the Verified gate -- can a muted location trace get a CURRENT filter
                  baseline back without a lost or extra callback -- answered on harness-owned twins: client
                  authoring entities under radiant._authoring_root_entity (never a child of the world root the
                  service traces), each with its own trace from the stock factory radiant.entities.
                  trace_grid_location (reason 'aoc v696 cert'), moved B -> A -> B over separate RPCs so queued
                  deliveries can land in between:
                    live       never muted (positive control: A then B must arrive);
                    norefresh  muted, moved to A, callback restored without refresh, moved back to B (the known
                               stale-baseline loss; negative control: the B move must be swallowed);
                    refresh    muted, moved to A, a counting no-op callback + push_object_state, the real callback
                               restored, moved back to B (RECORDED: no-op hits inside the push = synchronous push,
                               real callbacks before the B move = extra, B delivered = no loss);
                    burst      mute/A/refresh/mute/B/refresh inside one RPC, then moved to C (RECORDED).
                  Steps: cert_setup, cert_mute, cert_move_a, cert_enable, burst, cert_settle, cert_move_b,
                  cert_result, cert_cleanup. Every entity and trace is destroyed by cert_cleanup.
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v696_cell'))
local Point3 = _radiant.csg.Point3

local CERT_REASON = 'aoc v696 cert'
local ARMS = { 'live', 'norefresh', 'refresh', 'burst' }
CELL.ARMS = ARMS

local _rig = nil
CELL._rig = function() return _rig end

local function V()
   local m = require 'patches.v696_census'   -- not a tail call: env.lua resolves the requiring module from this frame
   return m
end

local function count(t)
   local k = 0
   if type(t) == 'table' then for _ in pairs(t) do k = k + 1 end end
   return k
end

local function key(p)
   if p == nil then return 'nil' end
   if p == false then return 'false' end
   return string.format('%d,%d,%d', p.x, p.y, p.z)
end

local function same(p, q)
   return p ~= nil and q ~= nil and p.x == q.x and p.y == q.y and p.z == q.z
end

local function seq(arm, from)
   local out = {}
   for i = (from or 0) + 1, #arm.cbs do out[#out + 1] = arm.cbs[i] end
   return table.concat(out, ';'), #out
end

local function svc()
   local sh = rawget(_G, 'stonehearth')
   return type(sh) == 'table' and rawget(sh, 'subterranean_view') or nil
end

function CELL.probe(arg)
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      local Vm = V()
      out.nonce = tostring(radiant.util.get_config('v696_nonce', 'none'))
      out.census_live_n = Vm.is_armed() and 1 or 0
      local C = Vm.class()
      out.class_n = C ~= nil and 1 or 0
      local s = svc()
      out.svc_n = s ~= nil and 1 or 0
      out.xray_mode = s and tostring(s.xray_mode) or 'none'
      out.clip_enabled_n = (s and s.clip_enabled) and 1 or 0
      local traces, located, instance, tagged = 0, 0, 0, 0
      if s and type(s._entity_traces) == 'table' then
         for _, t in pairs(s._entity_traces) do
            traces = traces + 1
            local loc = type(t) == 'table' and t.location or nil
            if loc ~= nil then
               located = located + 1
               if C ~= nil and rawequal(getmetatable(loc), C) then instance = instance + 1 end
               if Vm.is_tagged(loc) then tagged = tagged + 1 end
            end
         end
      end
      out.svc_traces, out.svc_location_traces, out.svc_class_instances, out.svc_tagged = traces, located, instance, tagged
      out.tagged_live, out.tagged_seen = Vm.live_traces()
      local floor = Vm.calibrate(tonumber(arg) or 2000)
      out.calib_us_x1000 = floor and math.floor(floor * 1000 + 0.5) or -1
      for k, v in pairs(Vm.counters) do out['c_' .. k] = v end
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   log:always('V696CELL probe ok=%d nonce=%s live=%s class=%s svc_traces=%s located=%s instances=%s tagged=%s raw[inactive=%s active=%s] value[inactive=%s active=%s] calib_us_x1000=%s err=%s',
      out.ok_n, tostring(out.nonce), tostring(out.census_live_n), tostring(out.class_n), tostring(out.svc_traces),
      tostring(out.svc_location_traces), tostring(out.svc_class_instances), tostring(out.svc_tagged),
      tostring(out.c_raw_inactive), tostring(out.c_raw_active), tostring(out.c_ret_value_inactive),
      tostring(out.c_ret_value_active), tostring(out.calib_us_x1000), out.err)
   return out
end

---------------------------------------------------------------------------------------------------------------------
-- certification rig

local function step(name, fn)
   local out = { ok_n = 0, err = '', step = name }
   local ok, err = pcall(fn, out)
   if not ok then out.err = tostring(err) else out.ok_n = 1 end
   local parts = {}
   for _, a in ipairs(ARMS) do
      local arm = _rig and _rig.arms[a]
      if arm then parts[#parts + 1] = string.format('%s=[%s]', a, (seq(arm))) end
   end
   log:always('V696CELL %s ok=%d %s err=%s', name, out.ok_n, table.concat(parts, ' '), out.err)
   return out
end

local function recorder(arm)
   return function(loc)
      arm.cbs[#arm.cbs + 1] = key(loc)
   end
end

local function move(arm, p)
   radiant.entities.move_to(arm.e, p)
   arm.expect = p
   local now = radiant.entities.get_world_grid_location(arm.e)
   arm.moved_ok = same(now, p)
end

local function refresh_enable(arm)
   local before = arm.noop
   arm.ft:on_changed(function() arm.noop = arm.noop + 1 end)
   arm.ft:push_object_state()
   local sync = arm.noop - before
   arm.ft:on_changed(arm.cb)
   return sync
end

function CELL.cert_setup(arg)
   return step('cert_setup', function(out)
      assert(_rig == nil, 'a rig already exists; run cert_cleanup first')
      local root = rawget(radiant, '_authoring_root_entity')
      assert(root ~= nil, 'radiant._authoring_root_entity missing')
      local a = type(arg) == 'table' and arg or {}
      local uri = tostring(a.uri or 'stonehearth:camp_standard')
      local x0, y0, z0 = tonumber(a.x) or 20000, tonumber(a.y) or 50, tonumber(a.z) or 20000
      _rig = { arms = {}, uri = uri }
      local pre_ok = 1
      for i, name in ipairs(ARMS) do
         local arm = { name = name, cbs = {}, noop = 0 }
         _rig.arms[name] = arm
         arm.b = Point3(x0 + 10 * i, y0, z0)
         arm.a = Point3(x0 + 10 * i, y0, z0 + 1)
         arm.c = Point3(x0 + 10 * i, y0, z0 + 2)
         arm.e = radiant.entities.create_entity(uri)
         assert(arm.e and arm.e:is_valid(), 'create_entity failed for ' .. uri)
         radiant.entities.add_child(root, arm.e, arm.b)
         local loc = radiant.entities.get_world_grid_location(arm.e)
         if not same(loc, arm.b) then pre_ok = 0 end
         out['pre_' .. name] = key(loc)
      end
      out.precondition_n = pre_ok
      assert(pre_ok == 1, 'world grid location of a harness entity is not its placement (env cannot certify)')
      for _, name in ipairs(ARMS) do
         local arm = _rig.arms[name]
         arm.cb = recorder(arm)
         arm.ft = radiant.entities.trace_grid_location(arm.e, CERT_REASON)
            :on_changed(arm.cb)
            :push_object_state()
         out['setup_cbs_' .. name] = #arm.cbs
      end
      out.tagged_cert_n = V().is_tagged(_rig.arms.live.ft) and 1 or 0   -- must stay 0: the census marks only its reason
   end)
end

function CELL.cert_mute()
   return step('cert_mute', function(out)
      assert(_rig, 'no rig')
      for _, name in ipairs({ 'norefresh', 'refresh' }) do
         local arm = _rig.arms[name]
         arm.mute_mark = #arm.cbs
         arm.ft:on_changed(nil)
      end
      for _, name in ipairs(ARMS) do out['cbs_' .. name] = #_rig.arms[name].cbs end
   end)
end

function CELL.cert_move_a()
   return step('cert_move_a', function(out)
      assert(_rig, 'no rig')
      for _, name in ipairs({ 'live', 'norefresh', 'refresh' }) do
         local arm = _rig.arms[name]
         local before = #arm.cbs
         move(arm, arm.a)
         out['moved_' .. name .. '_n'] = arm.moved_ok and 1 or 0
         out['sync_cbs_' .. name] = #arm.cbs - before   -- a delivery inside move_to = synchronous transform traces
      end
   end)
end

function CELL.cert_enable()
   return step('cert_enable', function(out)
      assert(_rig, 'no rig')
      for _, name in ipairs({ 'norefresh', 'refresh' }) do
         local arm = _rig.arms[name]
         out['muted_cbs_' .. name] = #arm.cbs - (arm.mute_mark or 0)   -- deliveries that reached a muted trace
      end
      local nr = _rig.arms.norefresh
      nr.enable_mark = #nr.cbs
      nr.ft:on_changed(nr.cb)
      local r = _rig.arms.refresh
      r.enable_mark = #r.cbs
      r.noop_sync = refresh_enable(r)
      out.refresh_noop_sync = r.noop_sync
      out.refresh_real_in_enable = #r.cbs - r.enable_mark
   end)
end

function CELL.burst()
   return step('burst', function(out)
      assert(_rig, 'no rig')
      local arm = _rig.arms.burst
      arm.mute_mark = #arm.cbs
      arm.ft:on_changed(nil)
      move(arm, arm.a)
      local s1 = refresh_enable(arm)
      arm.ft:on_changed(nil)
      move(arm, arm.b)
      local s2 = refresh_enable(arm)
      arm.enable_mark = #arm.cbs
      out.burst_noop_sync1, out.burst_noop_sync2 = s1, s2
      out.burst_real_in_burst = #arm.cbs - arm.mute_mark
   end)
end

function CELL.cert_settle()
   return step('cert_settle', function(out)
      assert(_rig, 'no rig')
      for _, name in ipairs({ 'norefresh', 'refresh', 'burst' }) do
         local arm = _rig.arms[name]
         local s, k = seq(arm, arm.enable_mark or 0)
         out['extra_' .. name] = k              -- real callbacks after the enable, before any further move
         out['extra_seq_' .. name] = s
         out['noop_total_' .. name] = arm.noop
      end
      out.live_seq = (seq(_rig.arms.live))
   end)
end

function CELL.cert_move_b()
   return step('cert_move_b', function(out)
      assert(_rig, 'no rig')
      for _, name in ipairs({ 'live', 'norefresh', 'refresh' }) do
         local arm = _rig.arms[name]
         arm.b_mark = #arm.cbs
         move(arm, arm.b)
         out['moved_' .. name .. '_n'] = arm.moved_ok and 1 or 0
      end
      local bu = _rig.arms.burst
      bu.b_mark = #bu.cbs
      move(bu, bu.c)
      out.moved_burst_n = bu.moved_ok and 1 or 0
   end)
end

function CELL.cert_result()
   return step('cert_result', function(out)
      assert(_rig, 'no rig')
      local L = _rig.arms.live
      out.live_seq, out.live_count = seq(L)
      out.live_ok_n = (out.live_seq == key(L.a) .. ';' .. key(L.b)) and 1 or 0
      for _, name in ipairs({ 'norefresh', 'refresh' }) do
         local arm = _rig.arms[name]
         local s, k = seq(arm, arm.b_mark or 0)
         out['after_b_seq_' .. name], out['after_b_count_' .. name] = s, k
         out['after_b_hit_' .. name .. '_n'] = (s == key(arm.b)) and 1 or 0
         local se, ke = seq(arm, arm.enable_mark or 0)
         out['since_enable_seq_' .. name], out['since_enable_count_' .. name] = se, ke
      end
      local bu = _rig.arms.burst
      out.burst_after_c_seq, out.burst_after_c_count = seq(bu, bu.b_mark or 0)
      out.burst_since_mute_seq, out.burst_since_mute_count = seq(bu, bu.mute_mark or 0)
      out.burst_c_hit_n = (out.burst_after_c_seq == key(bu.c)) and 1 or 0
      out.refresh_noop_sync = _rig.arms.refresh.noop_sync
      out.refresh_noop_total = _rig.arms.refresh.noop
   end)
end

function CELL.cert_cleanup()
   return step('cert_cleanup', function(out)
      local traces, entities, alive = 0, 0, 0
      if _rig then
         for _, name in ipairs(ARMS) do
            local arm = _rig.arms[name]
            if arm and arm.ft then arm.ft:destroy(); traces = traces + 1 end
            if arm and arm.e then
               radiant.entities.destroy_entity(arm.e)
               entities = entities + 1
               if arm.e:is_valid() then alive = alive + 1 end
            end
         end
      end
      _rig = nil
      out.traces_destroyed, out.entities_destroyed, out.entities_alive = traces, entities, alive
   end)
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive' and cmd ~= 'ARMS' and cmd ~= '_rig', 'v696_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 0917ca1c
