--[[
   V-696 fix cell (CLIENT route aoc:drive_v1696 via call_handlers/cell_dispatch_handler.lua, pseudo-id 1696 so the
   pinned census route aoc:drive_v696 stays untouched; gated by mods.aoc.drive_rpc; harness only).
   Module under test: patches/v696_inactivemute.lua.

   'probe'                   read-only: module state, the live service's mode, its location traces (live callback /
                             muted under the module's observer / other), overrides, census counters, nonce.
   'sample'/'window'         natural window: grid positions of up to 300 traced entities before and after, census
                             deltas (a muted trace never reaches the census's counting filter).
   'pend_arm'/'pend_sample'/'pend_end'
                             natural pending-delivery detector: private transform traces on up to 120 traced entities
                             record the grid location at each dispatch; each 'pend_sample' RPC counts entities whose
                             current grid location differs from the one at their last dispatch (a grid-changing
                             delivery still queued while a UI RPC runs: the residual's precondition). RECORDED.
   rig_*                     a harness service: a private instance of the live class over a disposable authoring
                             parent with four twins; renderer methods inert. REAL ACE _create_entity_traces, REAL stock
                             setters and _update_all_entities_visibility; the fix leg arms the module on it. The rig's
                             _update_visiblity mirrors stock :552-568 with a rig rule (current grid parity) and keeps
                             each twin's last value, so the END STATE is judged directly: after every settled active
                             step each twin's value must equal the rule on its CURRENT location, in both legs.
                               still  never moved
                               clean  moved inside the activation RPC (its delivery queued across the activation)
                               dirty  delivered while muted, nothing queued at the activation
                               pend   delivered while muted AND moved inside the activation RPC (dirty + queued:
                                      stock's late callback is a no-op recompute, the fix consumes it at the activation)
                             'rig_same' moves every twin a quarter cell inside its own grid cell: no callback may
                             follow (every baseline is current); 'rig_back' moves all four: exactly one callback each.
                             'rig_oob' writes clip_enabled raw (no setter) and moves 'clean': the delivery must reach the
                             consumer, the fix state disarm with nothing muted; 'rig_refresh' then takes the stock full
                             refresh and 'rig_end' judges the end state again.
   'spike'                   RECORDED: toggle_xray_mode('full') on and off on the live service; wall per call and the
                             module's activation/mute pass counters (inside the cell scope: never the receipt).
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1696_cell'))
local Point3 = _radiant.csg.Point3

local TWINS = { 'still', 'clean', 'dirty', 'pend' }
CELL.TWINS = TWINS
local PEND_REASON = 'aoc v696fix pending detector'

local _rig = nil
local _win = nil
local _pend = nil

local function M()
   local m = require 'patches.v696_inactivemute'   -- not a tail call: env.lua resolves the requiring module from this frame
   return m
end

local function census()
   local m = require 'patches.v696_census'
   return m
end

local function now()
   local h = rawget(_G, '_host')
   return (h and h.get_realtime_us) and h:get_realtime_us() or 0
end

local function svc_live()
   local sh = rawget(_G, 'stonehearth')
   return type(sh) == 'table' and rawget(sh, 'subterranean_view') or nil
end

local function key(p)
   if p == nil then return 'nil' end
   return string.format('%d,%d,%d', p.x, p.y, p.z)
end

local function step(name, fn)
   local out = { ok_n = 0, err = '', step = name }
   local ok, err = pcall(fn, out)
   if not ok then out.err = tostring(err) else out.ok_n = 1 end
   log:always('V696FIXCELL %s ok=%d fix=%s effects=%s err=%s', name, out.ok_n, tostring(_rig and _rig.fix),
      _rig and table.concat(_rig.effects, ';') or '-', out.err)
   return out
end

local function copy_state(out, prefix, st)
   if not st then return end
   for k, v in pairs(st) do
      if type(v) ~= 'table' then out[prefix .. k] = v end
   end
end

local function traces_of(s)
   local list = {}
   for id, t in pairs(s._entity_traces) do
      local loc = type(t) == 'table' and rawget(t, 'location') or nil
      if type(loc) == 'table' then list[#list + 1] = { id = id, loc = loc } end
   end
   return list
end

---------------------------------------------------------------------------------------------------------------------
-- live service

function CELL.probe(arg)
   return step('probe', function(out)
      local Mm = M()
      out.nonce = tostring(radiant.util.get_config('v696_nonce', 'none'))
      out.module_live_n = Mm.is_live() and 1 or 0
      local s = svc_live()
      out.svc_n = s and 1 or 0
      assert(s, 'stonehearth.subterranean_view missing')
      out.inactive_n = Mm.exact_inactive(s) and 1 or 0
      out.xray_mode = tostring(s.xray_mode)
      out.clip_enabled = tostring(s.clip_enabled)
      local located, muted, fncb, other = 0, 0, 0, 0
      for _, t in ipairs(traces_of(s)) do
         located = located + 1
         local ts_ = Mm.trace_state(s, t.loc)
         local cb = rawget(t.loc, '_changed_cb')
         if ts_ and ts_.muted and ts_.observer and cb == nil then muted = muted + 1
         elseif type(cb) == 'function' then fncb = fncb + 1
         else other = other + 1 end
      end
      out.located, out.muted, out.fn_callbacks, out.other_callbacks = located, muted, fncb, other
      out.override_clip_n = rawget(s, 'set_clip_enabled') ~= nil and 1 or 0
      out.override_xray_n = rawget(s, 'toggle_xray_mode') ~= nil and 1 or 0
      out.table_hooked_n = getmetatable(s._entity_traces) ~= nil and 1 or 0
      copy_state(out, 'st_', Mm.state(s))
      out.receipt_delivered = Mm.counters.delivered
      local Cn = census()
      out.census_armed_n = Cn.is_armed() and 1 or 0
      for k, v in pairs(Cn.counters) do out['cen_' .. k] = v end
   end)
end

function CELL.sample(arg)
   return step('sample', function(out)
      local s = svc_live()
      assert(s, 'stonehearth.subterranean_view missing')
      local cap = tonumber(arg) or 300
      _win = { pos = {}, count = 0, c0 = {} }
      for _, t in ipairs(traces_of(s)) do
         if _win.count >= cap then break end
         local e = radiant.entities.get_entity(t.id)
         if e and e:is_valid() then
            _win.pos[t.id] = key(radiant.entities.get_world_grid_location(e))
            _win.count = _win.count + 1
         end
      end
      for k, v in pairs(census().counters) do _win.c0[k] = v end
      _win.t0 = now()
      local st = M().state(s)
      _win.md0 = st and st.c_muted_dispatches or 0
      out.sampled = _win.count
   end)
end

function CELL.window(arg)
   return step('window', function(out)
      assert(_win, 'no sample')
      local moved, valid = 0, 0
      for id, k0 in pairs(_win.pos) do
         local e = radiant.entities.get_entity(id)
         if e and e:is_valid() then
            valid = valid + 1
            if key(radiant.entities.get_world_grid_location(e)) ~= k0 then moved = moved + 1 end
         end
      end
      out.sampled, out.still_valid, out.moved = _win.count, valid, moved
      out.window_us = now() - (_win.t0 or 0)
      for k, v in pairs(census().counters) do
         if type(v) == 'number' and type(_win.c0[k]) == 'number' then out['d_' .. k] = v - _win.c0[k] end
      end
      local s = svc_live()
      out.inactive_n = (s and M().exact_inactive(s)) and 1 or 0
      local st = s and M().state(s)
      out.d_muted_dispatches = st and (st.c_muted_dispatches - _win.md0) or 0
      copy_state(out, 'st_', st)
   end)
end

function CELL.pend_arm(arg)
   return step('pend_arm', function(out)
      assert(_pend == nil, 'detector already armed')
      local s = svc_live()
      assert(s, 'stonehearth.subterranean_view missing')
      local cap = tonumber(arg) or 120
      _pend = { items = {}, samples = 0, pending = 0, dispatches = 0, rpcs = 0 }
      for _, t in ipairs(traces_of(s)) do
         if #_pend.items >= cap then break end
         local e = radiant.entities.get_entity(t.id)
         local mob = e and e:is_valid() and e:get_component('mob') or nil
         if mob then
            local it = { e = e, last = key(radiant.entities.get_world_grid_location(e)) }
            it.tr = mob:trace_transform(PEND_REASON)
               :on_changed(function()
                     _pend.dispatches = _pend.dispatches + 1
                     if it.e:is_valid() then it.last = key(radiant.entities.get_world_grid_location(it.e)) end
                  end)
            _pend.items[#_pend.items + 1] = it
         end
      end
      out.armed_traces = #_pend.items
   end)
end

function CELL.pend_sample(arg)
   return step('pend_sample', function(out)
      assert(_pend, 'detector not armed')
      local pending = 0
      for _, it in ipairs(_pend.items) do
         if it.e:is_valid() then
            _pend.samples = _pend.samples + 1
            if key(radiant.entities.get_world_grid_location(it.e)) ~= it.last then pending = pending + 1 end
         end
      end
      _pend.pending = _pend.pending + pending
      _pend.rpcs = _pend.rpcs + 1
      out.pending_now, out.pending_total, out.samples_total, out.dispatches_total = pending, _pend.pending, _pend.samples, _pend.dispatches
   end)
end

function CELL.pend_end(arg)
   return step('pend_end', function(out)
      local destroyed, failed = 0, 0
      if _pend then
         for _, it in ipairs(_pend.items) do
            if it.tr then
               if pcall(function() it.tr:destroy() end) then destroyed = destroyed + 1 else failed = failed + 1 end
               it.tr = nil
            end
         end
         out.rpcs, out.samples_total, out.pending_total, out.dispatches_total = _pend.rpcs, _pend.samples, _pend.pending, _pend.dispatches
      end
      _pend = nil
      out.traces_destroyed, out.destroy_failed = destroyed, failed
   end)
end

function CELL.spike(arg)
   return step('spike', function(out)
      local Mm = M()
      local s = svc_live()
      assert(s, 'stonehearth.subterranean_view missing')
      out.inactive_n = Mm.exact_inactive(s) and 1 or 0
      assert(out.inactive_n == 1, 'live view is not exactly inactive; spike not taken')
      out.located = #traces_of(s)
      local st0 = Mm.state(s)
      Mm.cell_scope(true)
      local ok, err = pcall(function()
         local t0 = now()
         s:toggle_xray_mode('full')
         local t1 = now()
         s:toggle_xray_mode('full')
         local t2 = now()
         out.on_us, out.off_us = t1 - t0, t2 - t1
      end)
      Mm.cell_scope(false)
      if not ok then error(err, 0) end
      out.inactive_after_n = Mm.exact_inactive(s) and 1 or 0
      local st1 = Mm.state(s)
      if st0 and st1 then
         out.activation_us = st1.c_activation_us_last
         out.activation_traces = st1.c_activation_traces_last
         out.activation_dirty = st1.c_activation_dirty_last
         out.mute_us = st1.c_mute_us_last
         out.mute_traces = st1.c_mute_traces_last
         out.d_activations = st1.c_activations - st0.c_activations
         out.d_mute_passes = st1.c_mute_passes - st0.c_mute_passes
         out.d_cert_ok = st1.c_cert_ok - st0.c_cert_ok
         out.d_cert_bad = (st1.c_cert_false + st1.c_cert_nil) - (st0.c_cert_false + st0.c_cert_nil)
         out.armed_after_n = st1.armed and 1 or 0
         out.muted_after = st1.muted
      end
   end)
end

---------------------------------------------------------------------------------------------------------------------
-- harness service rig

-- The rig's visibility rule on a grid location (stands in for the interior-tile/clip test of stock :570-671).
local function rule(p)
   if p == nil then return true end
   return ((p.x + p.z) % 2) == 0
end

local function record(name, before, after)
   _rig.effects[#_rig.effects + 1] = _rig.phase .. ':' .. name .. ':' .. tostring(before) .. '>' .. tostring(after)
end

local function since(mark)
   local out = {}
   for i = (mark or 0) + 1, #_rig.effects do out[#out + 1] = _rig.effects[i] end
   return out
end

local function tally(list, prefix)
   local t, k = {}, 0
   for _, e in ipairs(list) do
      if prefix == nil or e:sub(1, #prefix) == prefix then
         local base = e:match('^([^:]+:[^:]+)') or e
         t[base] = (t[base] or 0) + 1
         k = k + 1
      end
   end
   return t, k
end

local function move(tw, p)
   radiant.entities.move_to(tw.e, p)
   tw.at = p
   return key(radiant.entities.get_world_grid_location(tw.e)) == key(_rig.origin + p)
end

-- The END STATE: every twin's last value equals the rule on its current location (an active view after a stock
-- full refresh and its deliveries); mismatches listed.
local function end_state(out)
   local bad, vals = {}, {}
   for _, name in ipairs(TWINS) do
      local tw = _rig.twins[name]
      local want = rule(radiant.entities.get_world_grid_location(tw.e))
      local have = _rig.vis[name]
      vals[#vals + 1] = name .. '=' .. tostring(have)
      if have ~= want then bad[#bad + 1] = name .. ':' .. tostring(have) .. '~=' .. tostring(want) end
   end
   out.end_values = table.concat(vals, ',')
   out.end_mismatch = table.concat(bad, ',')
   out.end_exact_n = (#bad == 0) and 1 or 0
end

local function rig_state(out, prefix)
   prefix = prefix or 'rs_'
   if _rig.fix then copy_state(out, prefix, M().state(_rig.svc)) end
   local muted = 0
   for _, t in ipairs(traces_of(_rig.svc)) do
      if rawget(t.loc, '_changed_cb') == nil then muted = muted + 1 end
   end
   out[prefix .. 'raw_muted'] = muted
end

local function rig_step(name, fn)
   return step(name, function(out)
      assert(_rig, 'no rig')
      fn(out)
      _rig.marks[name] = #_rig.effects
      out.effects_total = #_rig.effects
   end)
end

function CELL.rig_setup(arg)
   return step('rig_setup', function(out)
      assert(_rig == nil, 'a rig already exists; run rig_cleanup first')
      local live = svc_live()
      assert(live, 'stonehearth.subterranean_view missing')
      local C = getmetatable(live)
      local auth = rawget(radiant, '_authoring_root_entity')
      assert(auth ~= nil, 'radiant._authoring_root_entity missing')
      local a = type(arg) == 'table' and arg or {}
      local uri = tostring(a.uri or 'stonehearth:camp_standard')
      local origin = Point3(tonumber(a.x) or 21000, tonumber(a.y) or 50, tonumber(a.z) or 21000)
      _rig = { twins = {}, by_id = {}, effects = {}, marks = {}, vis = {}, phase = 'S', origin = origin, tiles = 0,
               fix = M().is_live(), C = C }
      out.fix_n = _rig.fix and 1 or 0
      local P = radiant.entities.create_entity(uri)
      assert(P and P:is_valid(), 'create_entity failed for ' .. uri)
      _rig.P = P
      radiant.entities.add_child(auth, P, origin)
      local pre_ok = key(radiant.entities.get_world_grid_location(P)) == key(origin)
      for i, name in ipairs(TWINS) do
         local tw = { name = name }
         tw.b, tw.a = Point3(10 * i, 0, 0), Point3(10 * i, 0, 1)
         tw.e = radiant.entities.create_entity(uri)
         assert(tw.e and tw.e:is_valid(), 'create_entity failed for ' .. uri)
         radiant.entities.add_child(P, tw.e, tw.b)
         tw.at = tw.b
         if key(radiant.entities.get_world_grid_location(tw.e)) ~= key(origin + tw.b) then pre_ok = false end
         _rig.twins[name] = tw
         _rig.by_id[tw.e:get_id()] = tw
      end
      out.precondition_n = pre_ok and 1 or 0
      assert(pre_ok, 'a harness twin world grid location is not its placement (env cannot certify)')
      local container = P:add_component('entity_container')
      local svc = setmetatable({ xray_mode = nil, clip_enabled = false, clip_height = 24, _entity_traces = {},
         _entity_visibility_handles = {}, _interior_region_traces = {}, _interior_region_tiles = {}, _dirty_xray_tiles = {},
         _visible_volume_dirty = true, _finished_initialization = false }, C)
      svc._get_root_entity_container = function() return container end
      svc._update_clip_height = function() end
      svc._update_xray_mode = function() end
      svc._update_dirty_tiles = function(self)
         if self.xray_mode ~= nil and self.xray_mode ~= '' then _rig.tiles = _rig.tiles + 1 end   -- stock :420-423 gate
      end
      svc._update_all_entities_visibility = function(self)
         local p = _rig.phase
         _rig.phase = 'R'
         local ok, err = pcall(C._update_all_entities_visibility, self)
         _rig.phase = p
         if not ok then error(err, 0) end
      end
      -- stock :552-568 shape: an explicit value is applied, nil computes from the current location
      svc._update_visiblity = function(self, entity, visible)
         if not _rig or not entity:is_valid() then return end
         local tw = _rig.by_id[entity:get_id()]
         if not tw then return end
         if visible == nil then visible = rule(radiant.entities.get_world_grid_location(entity)) end
         local before = _rig.vis[tw.name]
         _rig.vis[tw.name] = visible
         record(tw.name, before, visible)
      end
      _rig.svc = svc
      if _rig.fix then M().arm_service(svc, { cell = true }) end
      C._create_entity_traces(svc)
      out.traced = #traces_of(svc)
      rig_state(out)
      _rig.phase = 'C'
      _rig.marks.rig_setup = #_rig.effects
      out.setup_effects = table.concat(_rig.effects, ';')
   end)
end

-- dirty and pend are delivered while muted (their deliveries land before the next RPC)
function CELL.rig_dirty(arg)
   return rig_step('rig_dirty', function(out)
      out.moved_dirty_n = move(_rig.twins.dirty, _rig.twins.dirty.a) and 1 or 0
      out.moved_pend_n = move(_rig.twins.pend, _rig.twins.pend.a) and 1 or 0
   end)
end

-- One RPC: clean and pend move (their deliveries stay queued), then the activation runs.
function CELL.rig_on(arg)
   return rig_step('rig_on', function(out)
      local m0 = #_rig.effects
      if _rig.fix then
         local st = M().state(_rig.svc)
         out.pre_dirty, out.pre_muted = st.dirty, st.muted
      end
      out.moved_clean_n = move(_rig.twins.clean, _rig.twins.clean.a) and 1 or 0
      out.moved_pend_n = move(_rig.twins.pend, _rig.twins.pend.b) and 1 or 0
      _rig.phase = 'O'
      _rig.svc:toggle_xray_mode('full')
      _rig.phase = 'C'
      local during = since(m0)
      out.during = table.concat(during, ';')
      local _, r = tally(during, 'R:')
      out.during_reconcile, out.during_total, out.tiles = r, #during, _rig.tiles
      out.mode_active_n = (_rig.svc.xray_mode == 'full') and 1 or 0
      end_state(out)        -- the full refresh already used current locations
      rig_state(out)
   end)
end

-- After the activation's queued deliveries: the clean late callback (exact) in both legs; pend's stock late callback
-- is a no-op recompute (control) and absent (fix); the end state is exact in both.
function CELL.rig_late(arg)
   return rig_step('rig_late', function(out)
      local list = since(_rig.marks.rig_on)
      out.since = table.concat(list, ';')
      local t, k = tally(list, 'C:')
      out.c_still, out.c_clean, out.c_dirty, out.c_pend = t['C:still'] or 0, t['C:clean'] or 0, t['C:dirty'] or 0, t['C:pend'] or 0
      out.consumer_since, out.total_since = k, #list
      local noop = 1
      for _, e in ipairs(list) do
         if e:sub(1, 7) == 'C:pend:' then
            local b, a = e:match('^C:pend:([^>]*)>(.*)$')
            if b ~= a then noop = 0 end
         end
      end
      out.pend_late_noop_n = noop
      end_state(out)
   end)
end

-- Every twin moved by a quarter cell inside its own grid cell (a transform delivery without a grid change): with every
-- baseline current, no callback may follow.
function CELL.rig_same(arg)
   return rig_step('rig_same', function(out)
      local ok = 1
      for _, name in ipairs(TWINS) do
         local tw = _rig.twins[name]
         radiant.entities.move_to(tw.e, Point3(tw.at.x + 0.25, tw.at.y, tw.at.z))
         if key(radiant.entities.get_world_grid_location(tw.e)) ~= key(_rig.origin + tw.at) then ok = 0 end
      end
      out.moved_all_n = ok
   end)
end

function CELL.rig_same_check(arg)
   return rig_step('rig_same_check', function(out)
      local list = since(_rig.marks.rig_same)
      out.since, out.total_since = table.concat(list, ';'), #list
      end_state(out)
   end)
end

function CELL.rig_back(arg)
   return rig_step('rig_back', function(out)
      local ok = 1
      local tw = _rig.twins
      if not move(tw.dirty, tw.dirty.b) then ok = 0 end
      if not move(tw.pend, tw.pend.a) then ok = 0 end
      if not move(tw.clean, tw.clean.b) then ok = 0 end
      if not move(tw.still, tw.still.a) then ok = 0 end
      out.moved_all_n = ok
   end)
end

function CELL.rig_check(arg)
   return rig_step('rig_check', function(out)
      local list = since(_rig.marks.rig_back)
      out.since = table.concat(list, ';')
      local t = tally(list)
      out.c_still, out.c_clean, out.c_dirty, out.c_pend = t['C:still'] or 0, t['C:clean'] or 0, t['C:dirty'] or 0, t['C:pend'] or 0
      out.total_since = #list
      end_state(out)
   end)
end

-- Active -> active must not touch the traces; the last call returns to exactly inactive and mutes.
function CELL.rig_aa(arg)
   return rig_step('rig_aa', function(out)
      local s = _rig.svc
      local st0 = _rig.fix and M().state(s) or nil
      s:toggle_xray_mode('flat')
      s:set_clip_enabled(true)
      s:toggle_xray_mode('flat')
      out.active_before_off_n = (rawequal(s.xray_mode, nil) and s.clip_enabled == true) and 1 or 0
      local st1 = _rig.fix and M().state(s) or nil
      s:set_clip_enabled(false)
      out.inactive_n = M().exact_inactive(s) and 1 or 0
      if st0 and st1 then
         out.aa_d_activations = st1.c_activations - st0.c_activations
         out.aa_d_mutes = st1.c_mutes - st0.c_mutes
      end
      rig_state(out)
   end)
end

function CELL.rig_keep(arg)
   return rig_step('rig_keep', function(out)
      local s = _rig.svc
      local st0 = _rig.fix and M().state(s) or nil
      s:set_clip_enabled(false)
      s:toggle_xray_mode(nil)
      out.inactive_n = M().exact_inactive(s) and 1 or 0
      local st1 = _rig.fix and M().state(s) or nil
      if st0 and st1 then
         out.keep_d_activations = st1.c_activations - st0.c_activations
         out.keep_d_keep_calls = st1.c_keep_calls - st0.c_keep_calls
      end
      rig_state(out)
   end)
end

-- Out-of-band mode write (no setter), then a move of the clean twin.
function CELL.rig_oob(arg)
   return rig_step('rig_oob', function(out)
      rawset(_rig.svc, 'clip_enabled', true)
      out.moved_clean_n = move(_rig.twins.clean, _rig.twins.clean.a) and 1 or 0
   end)
end

function CELL.rig_oob_check(arg)
   return rig_step('rig_oob_check', function(out)
      local list = since(_rig.marks.rig_oob)
      out.since = table.concat(list, ';')
      local t = tally(list)
      out.c_clean, out.total_since = t['C:clean'] or 0, #list
      rig_state(out)
   end)
end

-- The stock full refresh after the out-of-band write (xray nil -> flat), then the end state.
function CELL.rig_refresh(arg)
   return rig_step('rig_refresh', function(out)
      _rig.svc:toggle_xray_mode('flat')
      out.mode_active_n = (_rig.svc.xray_mode == 'flat') and 1 or 0
   end)
end

function CELL.rig_end(arg)
   return rig_step('rig_end', function(out)
      local list = since(_rig.marks.rig_refresh)
      out.since, out.total_since = table.concat(list, ';'), #list
      end_state(out)
      rig_state(out)
      rawset(_rig.svc, 'clip_enabled', false)
   end)
end

function CELL.rig_cleanup(arg)
   return step('rig_cleanup', function(out)
      local traces, entities, alive = 0, 0, 0
      if _rig then
         local s = _rig.svc
         if s then
            if _rig.fix then
               M().disarm_service(s, 'cell cleanup')
               out.override_left = (rawget(s, 'set_clip_enabled') ~= nil and 1 or 0) + (rawget(s, 'toggle_xray_mode') ~= nil and 1 or 0)
               out.hook_left = getmetatable(s._entity_traces) ~= nil and 1 or 0
               local st = M().state(s)
               out.observer_left = st and st.observer or -1
               out.muted_left = st and st.muted or -1
            end
            traces = #traces_of(s)
            _rig.C._destroy_all_entity_traces(s)
         end
         for _, name in ipairs(TWINS) do
            local tw = _rig.twins[name]
            if tw and tw.e then
               radiant.entities.destroy_entity(tw.e)
               entities = entities + 1
               if tw.e:is_valid() then alive = alive + 1 end
            end
         end
         if _rig.P then
            radiant.entities.destroy_entity(_rig.P)
            entities = entities + 1
            if _rig.P:is_valid() then alive = alive + 1 end
         end
      end
      _rig = nil
      out.traces_destroyed, out.entities_destroyed, out.entities_alive = traces, entities, alive
   end)
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive' and cmd ~= 'TWINS', 'v1696_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 2beb1375
