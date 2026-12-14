--[[
   V-907 Build2 chunk permits make room by the farthest builder, not the nearest (gate v907_fix, default on after its
   fix/control cells; kill switch mods.aoc.v907_fix=false; SP only via lib.mp_gate).

   Defect (chunk_permits.lua:43-69, 92-122). A chunk takes at most _max_workers (4) builders. When it is full, both
   can_acquire_permit and acquire compare a new builder's path cost with the LOWEST cost among the holders and let it in
   only below half of that; acquire then revokes that nearest holder. With holders at 10 and 100 a new builder at 20 is
   refused, and one at 4 takes the place of the holder at 10, not of the one at 100 that is still walking.

   Fix. Both bodies are pinned replicas with one change: the comparison and the revocation use the HIGHEST cost among
   the holders (same 0.5 threshold, same event, same bookkeeping). Everything else is stock; MP and a drifted body keep
   stock. Receipt: one bounded `V907 DELIVERED #1` the first time, outside a cell, a farther holder made room.
]]

local MPGate = require 'lib.mp_gate'
local TXN = require 'lib.txn_install'

local V907 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v907'))
local _installed = false
local _active = false
local _c = { checks = 0, admitted = 0, stock_would_refuse = 0, revoked = 0, nearest_spared = 0, mp = 0, delivered = 0 }
V907.counters = _c
V907._cell_active = false

local PATH = 'stonehearth.components.building2.plan.chunk_permits'
local FILE = 'stonehearth/components/building2/plan/chunk_permits.lua'
local PINS = {
   can_acquire_permit = { 43, 69, '1f34a72a:723' },
   acquire = { 92, 122, 'f12e2bad:1154' },
}
V907.PINS = PINS

local function _pin(fn, name)
   local p = PINS[name]
   assert(type(fn) == 'function', name .. ' missing')
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source):gsub('^@', ''):gsub('\\', '/'):lower()
   assert(src:sub(-#FILE) == FILE and not src:find('stonehearth_ace', 1, true) and d.linedefined == p[1] and d.lastlinedefined == p[2],
      name .. ' drifted: ' .. src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   local h, why = require('patches.v630_legacylist').body_hash(fn)
   assert(h == p[3], name .. ' body differs: read ' .. tostring(h or why) .. ' pinned ' .. p[3])
end

-- the farthest and the nearest holder (cost, id)
local function _extremes(workers)
   local far, far_id, near = -1, nil, nil
   for id, cost in pairs(workers) do
      if cost > far then far, far_id = cost, id end
      if near == nil or cost < near then near = cost end
   end
   return far, far_id, near
end

local function _receipt()
   if V907._cell_active or _c.delivered ~= 0 then return end
   _c.delivered = 1
   pcall(function() log:always('V907 DELIVERED #1 a full building chunk made room for a nearer builder by its farthest holder') end)
end

function V907._make(CP)
   local o_can, o_acquire = rawget(CP, 'can_acquire_permit'), rawget(CP, 'acquire')
   local W = {}

   -- replica of :43-69 with the farthest holder as the bar
   W.can_acquire_permit = function(self, worker, cost)
      if not _active or MPGate.latched() then
         if MPGate.latched() then _c.mp = _c.mp + 1 end
         return o_can(self, worker, cost)
      end
      local id = worker:get_id()
      if radiant.size(self._workers) < self._max_workers then
         return true
      end
      if self._workers[id] then
         return true
      end
      _c.checks = _c.checks + 1
      local far, _, near = _extremes(self._workers)
      if cost < far * 0.5 then
         _c.admitted = _c.admitted + 1
         if near and not (cost < near * 0.5) then _c.stock_would_refuse = _c.stock_would_refuse + 1 end
         return true
      end
      return false
   end

   -- replica of :92-122 with the farthest holder revoked
   W.acquire = function(self, worker, cost)
      if not _active or MPGate.latched() then return o_acquire(self, worker, cost) end
      local id = worker:get_id()

      if radiant.size(self._workers) >= self._max_workers and not self._workers[id] then
         local far, far_id, near = _extremes(self._workers)
         if far_id ~= nil and cost < far * 0.5 then
            _c.revoked = _c.revoked + 1
            if near ~= far then
               _c.nearest_spared = _c.nearest_spared + 1
               _receipt()
            end
            radiant.events.trigger_async(self._chunk, 'stonehearth:build2:permit_revoked', far_id)
         end
      end

      if self._released_permits[id] then
         self._released_permits[id] = nil

         if radiant.empty(self._released_permits) then
            self._reap_timer:destroy()
            self._reap_timer = nil
         end
      end

      self._workers[id] = cost
   end
   return W
end

local function _install(t)
   local CP
   t:preflight(function()
      CP = radiant.mods.require(PATH)
      assert(type(CP) == 'table', 'ChunkPermits missing')
      assert(rawget(CP, '_aoc_v907') == nil, 'already patched')
      for name in pairs(PINS) do _pin(rawget(CP, name), name) end
   end)
   local W = V907._make(CP)
   for _, name in ipairs({ 'can_acquire_permit', 'acquire' }) do t:mut(CP, name, W[name]) end
   t:sentinel(CP, '_aoc_v907', true)
   t:fault('after_wraps')
end

function V907.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v907_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v907_fix', true) == false then
      log:always('PATCH v907_fix SKIPPED (kill switch mods.aoc.v907_fix=false)')
      return
   end
   local ok, err = TXN.run('v907_fix', _install)
   if ok then _active = true end
   log:always('PATCH v907_fix %s', ok and 'INSTALLED (a full building chunk compares a new builder with its farthest holder and revokes that one; MP keeps stock)'
      or ('SKIPPED err=' .. tostring(err)))
   if ok then
      pcall(function() require('lib.perf_counters').register('v907', _c) end)
   end
end

V907._set_active = function(on) _active = on == true end

return V907
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file eb1ce3c2
