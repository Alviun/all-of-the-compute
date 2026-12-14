--[[
   V-352 broker shadow (gate v352_bshadow, default OFF). Post-census
   phase (G-506): proves whether a shared per-TARGET broker could
   reproduce stock's per-(observer,target) notification exactly,
   without taking anything over. Stock runs untouched; every wrap
   calls the previous body exactly once.

   - Registry: per target id, the ordered observer lists for the
     player-id trace and the battery listener, maintained from the
     same four seams v352_bind uses (cooperative: spans are checked
     against stock OR the _sperf_v352b marker is accepted).
   - Shadow handles: ONE trace_player_id and ONE battery listener per
     registered target. They are the group boundary: when the shadow
     fires, a next-tick close collects the stock callbacks of the same
     flush and compares recipient SET and ORDER against the registry's
     registration order (the broker's would-be fanout order).
   - Battery groups key on context-table identity (radiant.events
     passes one table to every listener of a trigger); player-id
     groups use seq watermarks per target closed one tick later.
   - Net material: at each snapshot, live (obs,target) pairs versus
     targets (the broker's handle count) for both handle kinds.
   Read-only oracle; mismatches are logged, never corrected.
   Disposable measurement worlds only.
]]

local V352BS = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v352'))
local _installed = false
local _c = { grp_upd = 0, upd_set_ok = 0, upd_ord_ok = 0, upd_dup = 0,
             grp_bat = 0, bat_set_ok = 0, bat_ord_ok = 0,
             miss_logged = 0, err = 0 }
V352BS.counters = _c

local _next_oid = 0
-- _t[target_id] = { pid_obs = {oid...}, bat_obs = {oid...},
--                   trace = h|nil, bat = h|nil,
--                   upd_buf = {{oid,seq}...}, upd_mark = 0,
--                   bat_buf = {{oid,seq,ctx}...} }
local _t = {}
local _seq = 0
local _in_create = false

local function _oid(obs)
   local id = rawget(obs, '_sperf_v352bs_oid')
   if id == nil then
      _next_oid = _next_oid + 1
      id = _next_oid
      obs._sperf_v352bs_oid = id
   end
   return id
end

local function _list_remove(list, oid)
   for i = #list, 1, -1 do
      if list[i] == oid then table.remove(list, i) end
   end
end

local function _miss(fmt, ...)
   if _c.miss_logged < 12 then
      log:always(fmt, ...)
   end
   _c.miss_logged = _c.miss_logged + 1
end

-- Compare actual [{oid,...}] against expected oid array. Duplicate
-- actual oids (merged flushes) are deduped on first occurrence and
-- counted separately so a merge cannot masquerade as a set miss.
local function _compare(target_id, kind, actual_oids, expected)
   local seen, deduped, dups = {}, {}, 0
   for _, oid in ipairs(actual_oids) do
      if seen[oid] then dups = dups + 1
      else seen[oid] = true; deduped[#deduped + 1] = oid end
   end
   local set_ok = (#deduped == #expected)
   if set_ok then
      local exp_set = {}
      for _, oid in ipairs(expected) do exp_set[oid] = true end
      for _, oid in ipairs(deduped) do
         if not exp_set[oid] then set_ok = false; break end
      end
   end
   local ord_ok = set_ok
   if ord_ok then
      for i = 1, #expected do
         if deduped[i] ~= expected[i] then ord_ok = false; break end
      end
   end
   if not set_ok or not ord_ok then
      _miss('V352BS MISS kind=%s target=%s set_ok=%s ord_ok=%s actual=[%s] expected=[%s] dups=%d',
         kind, tostring(target_id), tostring(set_ok), tostring(ord_ok),
         table.concat(deduped, ','), table.concat(expected, ','), dups)
   end
   return set_ok, ord_ok, dups
end

local function _entry(target_id)
   local e = _t[target_id]
   if e == nil then
      e = { pid_obs = {}, bat_obs = {}, trace = nil, bat = nil,
            upd_buf = {}, upd_mark = 0, bat_buf = {} }
      _t[target_id] = e
   end
   return e
end

local function _drop_if_empty(target_id)
   local e = _t[target_id]
   if e and #e.pid_obs == 0 and #e.bat_obs == 0 then
      pcall(function() if e.trace then e.trace:destroy() end end)
      pcall(function() if e.bat then e.bat:destroy() end end)
      _t[target_id] = nil
   end
end

local function _close_upd_group(target_id)
   local e = _t[target_id]
   if e == nil then return end
   local actual = {}
   for _, row in ipairs(e.upd_buf) do
      if row[2] > e.upd_mark then actual[#actual + 1] = row[1] end
   end
   e.upd_mark = _seq
   e.upd_buf = {}
   _c.grp_upd = _c.grp_upd + 1
   local set_ok, ord_ok, dups = _compare(target_id, 'upd', actual, e.pid_obs)
   if set_ok then _c.upd_set_ok = _c.upd_set_ok + 1 end
   if ord_ok then _c.upd_ord_ok = _c.upd_ord_ok + 1 end
   _c.upd_dup = _c.upd_dup + dups
end

local function _close_bat_group(target_id, ctx, expected)
   local e = _t[target_id]
   if e == nil then return end
   local actual, rest = {}, {}
   for _, row in ipairs(e.bat_buf) do
      if row[3] == ctx then actual[#actual + 1] = row[1]
      else rest[#rest + 1] = row end
   end
   e.bat_buf = rest
   _c.grp_bat = _c.grp_bat + 1
   local set_ok, ord_ok = _compare(target_id, 'bat', actual, expected)
   if set_ok then _c.bat_set_ok = _c.bat_set_ok + 1 end
   if ord_ok then _c.bat_ord_ok = _c.bat_ord_ok + 1 end
end

local function _arm_shadow(target, target_id)
   local e = _entry(target_id)
   if e.trace == nil then
      e.trace = target:trace_player_id('aoc v352 broker shadow')
         :on_changed(function()
               pcall(function()
                  radiant.set_realtime_timer('sperf v352bs upd ' .. target_id,
                     1, function()
                        local ok = pcall(_close_upd_group, target_id)
                        if not ok then _c.err = _c.err + 1 end
                     end)
               end)
            end)
   end
   if e.bat == nil then
      e.bat = radiant.events.listen(target, 'stonehearth:combat:battery',
         function(ctx)
            pcall(function()
               local exp = {}
               for i, oid in ipairs(e.bat_obs) do exp[i] = oid end
               radiant.set_realtime_timer('sperf v352bs bat ' .. target_id,
                  1, function()
                     local ok = pcall(_close_bat_group, target_id, ctx, exp)
                     if not ok then _c.err = _c.err + 1 end
                  end)
            end)
         end)
   end
end

local function _snapshot()
   local ok = pcall(function()
      local targets, pid_pairs, bat_pairs, bat_targets = 0, 0, 0, 0
      for _, e in pairs(_t) do
         targets = targets + 1
         pid_pairs = pid_pairs + #e.pid_obs
         bat_pairs = bat_pairs + #e.bat_obs
         if #e.bat_obs > 0 then bat_targets = bat_targets + 1 end
      end
      log:always('V352BS SNAP targets=%d pid_pairs=%d bat_pairs=%d bat_targets=%d grp_upd=%d/%d/%d grp_bat=%d/%d/%d upd_dup=%d miss=%d err=%d (grupper=total/set_ok/ord_ok; broker-handles=targets+bat_targets, stock=pairs)',
         targets, pid_pairs, bat_pairs, bat_targets,
         _c.grp_upd, _c.upd_set_ok, _c.upd_ord_ok,
         _c.grp_bat, _c.bat_set_ok, _c.bat_ord_ok,
         _c.upd_dup, _c.miss_logged, _c.err)
   end)
   if not ok then _c.err = _c.err + 1 end
   radiant.set_realtime_timer('sperf v352bs snap', 120000, _snapshot)
end

local function _guard(AO, name, span, src)
   local fn = AO[name]
   assert(type(fn) == 'function', name .. ' saknas')
   if rawget(AO, '_sperf_v352b') == true then
      return fn  -- v352_bind already wraps this seam; layer on top.
   end
   local d = debug.getinfo(fn, 'S')
   assert(d.short_src:find(src, 1, true)
      and d.linedefined == span[1] and d.lastlinedefined == span[2],
      name .. ' driftad: ' .. tostring(d.linedefined) .. '-'
         .. tostring(d.lastlinedefined))
   return fn
end

local function _install()
   local AO = radiant.mods.require('stonehearth.ai.observers.aggro_observer')
   assert(type(AO) == 'table', 'AggroObserver saknas')
   assert(rawget(AO, '_sperf_v352bs') == nil, 'already shadowed')

   local old_trace = _guard(AO, '_trace_entity_in_sensor', { 126, 136 }, 'aggro_observer')
   local old_rme   = _guard(AO, '_remove_entity_traces', { 147, 157 }, 'aggro_observer')
   local old_addb  = _guard(AO, '_add_battery_trace', { 197, 203 }, 'aggro_observer')
   local old_rmb   = _guard(AO, '_remove_battery_trace', { 205, 211 }, 'aggro_observer')
   -- These two are never bind-wrapped: strict stock/ACE spans.
   local old_upd = AO._update_target
   do
      local d = debug.getinfo(old_upd, 'S')
      assert(d.short_src:find('aggro_observer', 1, true)
         and d.linedefined == 172 and d.lastlinedefined == 195,
         '_update_target driftad')
   end
   local old_bat = AO._on_ally_battery
   do
      local d = debug.getinfo(old_bat, 'S')
      assert(d.short_src:find('ace_aggro_observer', 1, true)
         and d.linedefined == 23 and d.lastlinedefined == 61,
         '_on_ally_battery ar inte ACE-kroppen')
   end
   AO._sperf_v352bs = true

   AO._trace_entity_in_sensor = function(self, target)
      local id, had = nil, false
      pcall(function()
         id = target:get_id()
         local tr = self._entity_traces[id]
         had = tr ~= nil and tr.player_id_trace ~= nil
      end)
      -- Stock calls _update_target once inline at creation (:134);
      -- span-scoped flag keeps it out of the firing groups.
      _in_create = true
      local ok, r = pcall(old_trace, self, target)
      _in_create = false
      if not ok then error(r, 0) end
      local okA = pcall(function()
         if id == nil then return end
         local tr = self._entity_traces[id]
         if not had and tr ~= nil and tr.player_id_trace ~= nil then
            local e = _entry(id)
            e.pid_obs[#e.pid_obs + 1] = _oid(self)
            _arm_shadow(target, id)
         end
      end)
      if not okA then _c.err = _c.err + 1 end
      return r
   end

   AO._add_battery_trace = function(self, target)
      local id, had = nil, false
      pcall(function()
         id = target:get_id()
         local tr = self._entity_traces[id]
         had = tr ~= nil and tr.battery_trace ~= nil
      end)
      local r = old_addb(self, target)
      local okA = pcall(function()
         if id == nil then return end
         local tr = self._entity_traces[id]
         if not had and tr ~= nil and tr.battery_trace ~= nil then
            local e = _entry(id)
            e.bat_obs[#e.bat_obs + 1] = _oid(self)
            _arm_shadow(target, id)
         end
      end)
      if not okA then _c.err = _c.err + 1 end
      return r
   end

   AO._remove_battery_trace = function(self, target)
      local r = old_rmb(self, target)
      local okA = pcall(function()
         local id = target:get_id()
         local e = _t[id]
         if e then
            _list_remove(e.bat_obs, _oid(self))
            _drop_if_empty(id)
         end
      end)
      if not okA then _c.err = _c.err + 1 end
      return r
   end

   AO._remove_entity_traces = function(self, id)
      local r = old_rme(self, id)
      local okA = pcall(function()
         local e = _t[id]
         if e then
            local oid = _oid(self)
            _list_remove(e.pid_obs, oid)
            _list_remove(e.bat_obs, oid)
            _drop_if_empty(id)
         end
      end)
      if not okA then _c.err = _c.err + 1 end
      return r
   end

   AO._update_target = function(self, target)
      local okA = pcall(function()
         if _in_create then return end
         local id = target and target:get_id()
         local e = id and _t[id]
         if e then
            _seq = _seq + 1
            e.upd_buf[#e.upd_buf + 1] = { _oid(self), _seq }
         end
      end)
      if not okA then _c.err = _c.err + 1 end
      return old_upd(self, target)
   end

   AO._on_ally_battery = function(self, context)
      local okA = pcall(function()
         local id = context and context.target and context.target:get_id()
         -- The listener is keyed on the TARGET entity the listener was
         -- attached to; context.target is the damaged ally = that entity.
         local e = id and _t[id]
         if e then
            _seq = _seq + 1
            e.bat_buf[#e.bat_buf + 1] = { _oid(self), _seq, context }
         end
      end)
      if not okA then _c.err = _c.err + 1 end
      return old_bat(self, context)
   end

   radiant.set_realtime_timer('sperf v352bs snap0', 120000, _snapshot)
   log:always('PATCH v352_bshadow INSTALLED (broker shadow oracle, %s)',
      rawget(AO, '_sperf_v352b') == true and 'ovanpa v352_bind' or 'direkt pa stock')
end

function V352BS.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v352_bshadow', false) ~= true then
      log:always('PATCH v352_bshadow SKIPPED (gate off)')
      return
   end
   local ok, err = pcall(_install)
   if not ok then
      log:always('PATCH v352_bshadow SKIPPED err=' .. tostring(err))
   end
end

return V352BS
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file d12d5fba
