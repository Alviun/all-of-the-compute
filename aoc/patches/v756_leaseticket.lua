--[[
   V-756 LeaseHolder backpointers of consumed crafting items (gate v756_fix, default ON since its fix/control cells
   cells_fix_20261021_175450 / cells_control_20261021_175801; kill switch false; SP only via lib.mp_gate). Contract G1165.

   Defect. Lease:acquire (lease_component.lua:57-109) stores the holder's backpointer through
   LeaseHolder:add_lease (lease_holder_component.lua:27-35): _sv.leases.ai_reservation[target id] = target. Crafting
   consumes its ingredients before the crafting progress destroys their reservation Destructors (stock Produce :24
   before finish :63, ACE :21 before :62). Lease:release (stock :160-163, ACE's mixin :14-20 delegates) returns at once
   when the target is no longer valid, before the holder deletion (:191-194), and Holder:_remove_lease (:41-52) refuses
   invalid targets too. So every consumed ingredient leaves a dead entry in the crafter's map until the next load
   (:13-17 clears ai_reservation then).

   Fix (stock everywhere else). Only future successful acquisitions of ai_reservation with persistent == false,
   duration == nil and a valid target and owner:
     ticket   the original acquire runs under a pushed context (popped on return and on throw; errors propagate). A
              replica of the pinned nine-line add_lease takes an immutable ticket right after leases[id] = target and
              BEFORE mark_changed (a dirty notification can release and re-acquire before acquire returns): exact
              holder, _sv.leases table, category map, primitive id read while valid, target value. No or an
              ambiguous ticket returns the original Destructor untouched
     destroy  the returned Destructor's destroy runs the original first (stock keeps _destroy_cb until its callback
              succeeded); then, even after an original error, the backpointer is removed only if the target is
              terminally invalid and the holder's table, the category map and the slot value are still exactly the
              ticket's. A live lease, its ref count and faction are never touched; a newer generation or a foreign
              same-id value is kept. An emptied category is removed only if it is still the same table; mark_changed
              follows. The original error is re-raised
     retry    a mark_changed that throws keeps a cleanup-only retry owner (it never calls destroy or release again),
              served by a one-shot timer that is armed only while the list is non-empty
   Admission: stock Lease acquire, Holder add_lease, radiant Destructor destroy and ACE's release mixin at pinned spans
   and body hashes; one transaction (lib.txn_install). MP: MPGate.latched() first. Receipt: one bounded
   `V756 DELIVERED #1` the first time, outside a cell, a consumed item's backpointer was removed.
]]

local MPGate = require 'lib.mp_gate'
local TXN = require 'lib.txn_install'

local V756 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v756'))
local _installed = false
local _active = false
local _c = { acquires = 0, tickets = 0, ambiguous = 0, untouched = 0, destroys = 0, retired = 0, kept_live = 0,
             kept_foreign = 0, unreadable = 0, mark_failed = 0, retry_ok = 0, retry_pending = 0, delegated_mp = 0,
             delivered = 0 }
V756.counters = _c
V756._cell_active = false

local LEASE = 'ai_reservation'
local RETRY_MS = 1000
local PINS = {
   acquire = { 'stonehearth/components/lease/lease_component.lua', 57, 109, 'e84992e0:2173' },
   add_lease = { 'stonehearth/components/lease_holder/lease_holder_component.lua', 27, 35, 'a4032940:360' },
   destructor_destroy = { 'radiant/modules/destructor.lua', 17, 24, 'afbdf0e2:174' },
   release = { 'stonehearth_ace/monkey_patches/ace_lease_component.lua', 14, 20, '2a65626e:272' },
}
V756.PINS = PINS

local _stack = {}        -- acquisition contexts (strong only for the duration of one acquire)
local _retry = {}        -- holder component -> true (a mark_changed that threw)
local _retry_n, _retry_timer = 0, nil

function V756.body_hash(fn)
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
   for k = 1, #body do h = (h * 33 + body:byte(k)) % 4294967296 end
   return string.format('%08x:%d', h, #body)
end

local function _pin(fn, name)
   local p = PINS[name]
   assert(type(fn) == 'function', name .. ' missing')
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source):gsub('^@', ''):gsub('\\', '/'):lower()
   assert(src:sub(-#p[1]) == p[1] and d.linedefined == p[2] and d.lastlinedefined == p[3],
      name .. ' drifted: ' .. src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   local h, why = V756.body_hash(fn)
   assert(h == p[4], name .. ' body differs: read ' .. tostring(h or why) .. ' pinned ' .. p[4])
end

local function _valid(e)
   local ok, v = pcall(function() return e:is_valid() end)
   if not ok then return nil end
   return v == true
end

local function _receipt()
   if V756._cell_active or _c.delivered ~= 0 then return end
   _c.delivered = 1
   pcall(function()
      log:always('V756 DELIVERED #1 a consumed crafting item left its crafter\'s reservation map when its lease was destroyed instead of staying until the next load')
   end)
end

local function _serve_retry()
   _retry_timer = nil
   for holder in pairs(_retry) do
      local ok = pcall(function() holder.__saved_variables:mark_changed() end)
      if ok then _retry[holder] = nil; _retry_n = _retry_n - 1; _c.retry_ok = _c.retry_ok + 1 end
   end
   _c.retry_pending = _retry_n
   if _retry_n > 0 then _retry_timer = radiant.set_realtime_timer('v756 mark retry', RETRY_MS, _serve_retry) end
end

local function _mark(holder)
   local ok = pcall(function() holder.__saved_variables:mark_changed() end)
   if ok then return end
   _c.mark_failed = _c.mark_failed + 1
   if not _retry[holder] then _retry[holder] = true; _retry_n = _retry_n + 1; _c.retry_pending = _retry_n end
   if not _retry_timer then _retry_timer = radiant.set_realtime_timer('v756 mark retry', RETRY_MS, _serve_retry) end
end

-- the ticket's backpointer leaves only for a terminally invalid target and an exactly unchanged slot
local function _cleanup(t)
   if t.done then return end
   local v = _valid(t.value)
   if v == nil then _c.unreadable = _c.unreadable + 1; return end
   if v then _c.kept_live = _c.kept_live + 1; return end
   t.done = true
   local removed = false
   local ok = pcall(function()
      local sv = t.holder._sv
      if sv.leases ~= t.sv_leases then return end
      local map = sv.leases[t.lease_name]
      if map ~= t.map or not rawequal(rawget(map, t.id), t.value) then return end
      map[t.id] = nil
      if next(map) == nil and sv.leases[t.lease_name] == map then sv.leases[t.lease_name] = nil end
      removed = true
   end)
   if not removed then _c.kept_foreign = _c.kept_foreign + 1; return end
   _c.retired = _c.retired + 1
   _receipt()
   _mark(t.holder)
end
V756._cleanup = _cleanup

local function _arm(d, t)
   local o_destroy = d.destroy
   rawset(d, 'destroy', function(self, ...)
      _c.destroys = _c.destroys + 1
      local ok, r = pcall(o_destroy, self, ...)
      _cleanup(t)
      if not ok then error(r, 0) end
      return r
   end)
end

function V756._make(Lease, Holder)
   local o_acquire, o_add = rawget(Lease, 'acquire'), rawget(Holder, 'add_lease')
   local W = {}

   W.acquire = function(self, lease_name, entity, persistent, duration, faction)
      if not _active or MPGate.latched() then
         if MPGate.latched() then _c.delegated_mp = _c.delegated_mp + 1 end
         return o_acquire(self, lease_name, entity, persistent, duration, faction)
      end
      local target = rawget(self, '_entity')
      if lease_name ~= LEASE or persistent ~= false or duration ~= nil or target == nil or entity == nil
            or not _valid(target) or not _valid(entity) then
         return o_acquire(self, lease_name, entity, persistent, duration, faction)
      end
      _c.acquires = _c.acquires + 1
      local ctx = { lease_name = lease_name, target = target }
      _stack[#_stack + 1] = ctx
      local ok, d = pcall(o_acquire, self, lease_name, entity, persistent, duration, faction)
      for i = #_stack, 1, -1 do
         if _stack[i] == ctx then table.remove(_stack, i); break end
      end
      if not ok then error(d, 0) end
      if d == nil or ctx.ticket == nil or ctx.ambiguous then
         _c.untouched = _c.untouched + 1
         return d
      end
      _c.tickets = _c.tickets + 1
      _arm(d, ctx.ticket)
      return d
   end

   -- replica of add_lease (:27-35); the ticket is taken between :33 and :34
   W.add_lease = function(self, lease_name, entity)
      local ctx = _stack[#_stack]
      if not (_active and ctx and ctx.lease_name == lease_name and rawequal(ctx.target, entity)) then
         return o_add(self, lease_name, entity)
      end
      local leases = self._sv.leases[lease_name]
      if not leases then
         leases = {}
         self._sv.leases[lease_name] = leases
      end
      local id = entity:get_id()
      leases[id] = entity
      if ctx.ticket ~= nil then
         ctx.ambiguous = true
         _c.ambiguous = _c.ambiguous + 1
      else
         ctx.ticket = { holder = self, sv_leases = self._sv.leases, map = leases, id = id, value = entity, lease_name = lease_name }
      end
      self.__saved_variables:mark_changed()
   end
   return W
end

local function _install(t)
   local Lease, Holder
   t:preflight(function()
      Lease = radiant.mods.require('stonehearth.components.lease.lease_component')
      Holder = radiant.mods.require('stonehearth.components.lease_holder.lease_holder_component')
      local Destructor = radiant.lib.Destructor
      assert(type(Lease) == 'table' and type(Holder) == 'table' and type(Destructor) == 'table', 'lease classes missing')
      assert(rawget(Lease, '_aoc_v756') == nil, 'already patched')
      _pin(rawget(Lease, 'acquire'), 'acquire')
      _pin(rawget(Holder, 'add_lease'), 'add_lease')
      _pin(rawget(Destructor, 'destroy'), 'destructor_destroy')
      _pin(Lease.release, 'release')
   end)
   local W = V756._make(Lease, Holder)
   t:mut(Lease, 'acquire', W.acquire)
   t:mut(Holder, 'add_lease', W.add_lease)
   t:sentinel(Lease, '_aoc_v756', true)
   t:fault('after_wraps')
end

function V756.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v756_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v756_fix', true) == false then
      log:always('PATCH v756_fix SKIPPED (kill switch mods.aoc.v756_fix=false)')
      return
   end
   local ok, err = TXN.run('v756_fix', _install)
   if ok then _active = true end
   log:always('PATCH v756_fix %s', ok and 'INSTALLED (a consumed item\'s reservation backpointer leaves its holder when the lease is destroyed; MP delegates to stock)'
      or ('SKIPPED err=' .. tostring(err)))
   if ok then
      pcall(function() require('lib.perf_counters').register('v756', _c) end)
   end
end

V756._set_active = function(on) _active = on == true end

return V756
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 473e4355
