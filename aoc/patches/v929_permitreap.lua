--[[
   V-929 Build2 chunk permits: each released builder keeps its own 750 ms grace (gate v929_fix, default on after its
   fix/control cells; kill switch mods.aoc.v929_fix=false; SP only via lib.mp_gate).

   Defect (chunk_permits.lua:75-83). A builder who steps off a chunk (FabricateChunk:stop) keeps its permit for
   PERMIT_REAP_TIMEOUT (750 ms realtime) so it can come back. release destroys and restarts ONE shared reap timer for
   every released builder, so each later release postpones the reaping of all earlier ones. A builder that left at 0 ms
   is still counted while another one releases at 600 ms, and while that one keeps releasing and re-acquiring the first
   permit is never reaped; a waiting builder is refused all that time.

   Fix. release is a pinned replica with one change: the timer belongs to the released builder alone and reaps only
   that builder at its own deadline (still 750 ms after its own release, still only if it is still released). The
   per-builder timers live in a sentinel stored in self._reap_timer, so stock's own uses of that field keep working:
   acquire destroys it when the last released builder comes back (:115-118), destroy() on chunk teardown (:15-20).
   A stale timer of a builder that came back or was revoked does nothing. A pending stock timer, MP and a drifted
   body keep stock. Receipt: one bounded `V929 DELIVERED #1` the first time, outside a cell, a builder was reaped while
   a later release would have held it under stock.
]]

local MPGate = require 'lib.mp_gate'
local TXN = require 'lib.txn_install'

local V929 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v929'))
local _installed = false
local _active = false
local _c = { releases = 0, held_others = 0, reaped = 0, early_reaps = 0, stale = 0, stock_timer = 0, mp = 0, delivered = 0 }
V929.counters = _c
V929._cell_active = false

local PATH = 'stonehearth.components.building2.plan.chunk_permits'
local FILE = 'stonehearth/components/building2/plan/chunk_permits.lua'
local PINS = {
   release = { 75, 83, 'd0f97517:527' },
}
V929.PINS = PINS
V929.TIMEOUT_MS = 750 -- stock PERMIT_REAP_TIMEOUT (:5)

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

local function _receipt()
   if V929._cell_active or _c.delivered ~= 0 then return end
   _c.delivered = 1
   pcall(function() log:always('V929 DELIVERED #1 a released builder left its building chunk at its own deadline while a later release was pending') end)
end

local function _is_sentinel(s)
   return type(s) == 'table' and rawget(s, '_aoc_v929') == true
end

-- stock calls only :destroy() on self._reap_timer; this one releases every pending per-builder timer
local function _new_sentinel()
   local s = { _aoc_v929 = true, timers = {} }
   s.destroy = function(me)
      local timers = me.timers
      me.timers = {}
      for _, t in pairs(timers) do t:destroy() end
   end
   return s
end

-- any other builder still released with a pending deadline (stock would still hold everyone)
local function _others_pending(self, s, id)
   for other in pairs(s.timers) do
      if other ~= id and self._released_permits[other] then return true end
   end
   return false
end

local function _reap_one(self, s, id)
   local t = s.timers[id]
   if t == nil then return end
   s.timers[id] = nil
   t:destroy()
   if self._reap_timer ~= s then return end
   local reaped = false
   if self._released_permits[id] then
      if _others_pending(self, s, id) then
         _c.early_reaps = _c.early_reaps + 1
         _receipt()
      end
      log:info('%s reaps %s', self._chunk, id)
      self._released_permits[id] = nil
      self._workers[id] = nil
      reaped = true
      _c.reaped = _c.reaped + 1
   else
      _c.stale = _c.stale + 1
   end
   if next(s.timers) == nil and radiant.empty(self._released_permits) then
      self._reap_timer = nil
   end
   if reaped then
      self:_maybe_trigger_reconsider()
   end
end

function V929._make(CP)
   local o_release = rawget(CP, 'release')
   local W = {}

   -- replica of :75-83 with a timer per released builder
   W.release = function(self, worker)
      if not _active or MPGate.latched() then
         if MPGate.latched() then _c.mp = _c.mp + 1 end
         return o_release(self, worker)
      end
      local s = self._reap_timer
      if s ~= nil and not _is_sentinel(s) then
         _c.stock_timer = _c.stock_timer + 1
         return o_release(self, worker)
      end
      if s == nil then
         s = _new_sentinel()
         self._reap_timer = s
      end
      local id = worker:get_id()
      local old = s.timers[id]
      if old then old:destroy() end
      _c.releases = _c.releases + 1
      if _others_pending(self, s, id) then _c.held_others = _c.held_others + 1 end
      s.timers[id] = radiant.set_realtime_timer('chunk permit reap', V929.TIMEOUT_MS, function()
            _reap_one(self, s, id)
         end)
      self._released_permits[id] = true
   end
   return W
end

local function _install(t)
   local CP
   t:preflight(function()
      CP = radiant.mods.require(PATH)
      assert(type(CP) == 'table', 'ChunkPermits missing')
      assert(rawget(CP, '_aoc_v929') == nil, 'already patched')
      for name in pairs(PINS) do _pin(rawget(CP, name), name) end
   end)
   local W = V929._make(CP)
   t:mut(CP, 'release', W.release)
   t:sentinel(CP, '_aoc_v929', true)
   t:fault('after_wraps')
end

function V929.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v929_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v929_fix', true) == false then
      log:always('PATCH v929_fix SKIPPED (kill switch mods.aoc.v929_fix=false)')
      return
   end
   local ok, err = TXN.run('v929_fix', _install)
   if ok then _active = true end
   log:always('PATCH v929_fix %s', ok and 'INSTALLED (a released builder keeps its own 750 ms grace on a building chunk; a later release no longer holds it; MP keeps stock)'
      or ('SKIPPED err=' .. tostring(err)))
   if ok then
      pcall(function() require('lib.perf_counters').register('v929', _c) end)
   end
end

V929._set_active = function(on) _active = on == true end

return V929
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 5851a24c
