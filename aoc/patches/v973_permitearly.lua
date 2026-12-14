--[[
   V-973 A full project (a mining zone holds four) wakes at the earliest released permit's deadline (kill switch
   mods.aoc.v973_fix=false; default on since its fix/control cells c366/c367, 2026-11-12: the freed place and the
   project's reconsider come 1.0 graces after the first worker stopped instead of 1.5; server, MPGate first).

   WorkerPermitManager:end_working (worker_permit_manager.lua:112-133) gives a worker that stops a deadline of now plus
   four seconds and, while the project stays full, arms the expire timer; _start_expire_timer (:142-160) waits for the
   LATEST of all future deadlines (:148-152). When two workers stop a few seconds apart, the first one's slot stays
   taken until the second one's deadline: with deadlines 40 and 70 nothing expires at 40, everything at 70. V-622
   (v622_permitwake.lua) keeps that maximum on purpose and only repairs the lost re-arm and the deadline boundary.

   Fix: _start_expire_timer waits for the EARLIEST future deadline instead. Its callback is the shipped sweep (V-622's
   replica when installed); if the project is still full afterwards, for example because the earliest holder renewed,
   it arms again for the next deadline. One owned timer as shipped (same name, same assert that none exists), the
   four-slot cap, every grace and every holder renewal are shipped behaviour; only an earlier slot frees earlier.
]]

local MPGate = require 'lib.mp_gate'

local V973 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v973'))
local _installed = false
local _c = { armed = 0, fired = 0, rearmed = 0, freed = 0, mp = 0, faults = 0, delivered = 0 }
V973.counters = _c
V973._cell_active = false

local CLASS = 'stonehearth.lib.worker.worker_permit_manager'
local SRC = 'stonehearth/lib/worker/worker_permit_manager.lua'
local PINS = {
   _start_expire_timer = { SRC, 142, 160, '8d32d00c:1052' },
   _stop_expire_timer = { SRC, 135, 140, '552f0c8e:162' },
   end_working = { SRC, 112, 133, '5d28ac3c:926' },
}
V973.PINS = PINS

local function _matches(fn, pin)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or d.short_src or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   local h = require('patches.thought_icon_guard').body_hash(fn)
   if src:sub(-#pin[1]) == pin[1] and d.linedefined == pin[2] and d.lastlinedefined == pin[3] and h == pin[4] then return true end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(h)
end

local function _count(t)
   local n = 0
   for _ in pairs(t or {}) do n = n + 1 end
   return n
end

-- worker_permit_manager.lua:142-160 with the earliest instead of the latest future deadline
function V973._start(self)
   assert(not self._expire_timer)

   local now = stonehearth.calendar:get_elapsed_time()
   local duration

   for id, permit in pairs(self._work_permits) do
      if permit.expire_time and permit.expire_time > now then
         local d = permit.expire_time - now
         if not duration or d < duration then duration = d end
      end
   end

   if duration and duration > 0 then
      self:_log('debug', 'starting expire permit timer for %d calendar seconds', duration)
      _c.armed = _c.armed + 1
      self._expire_timer = stonehearth.calendar:set_timer('worker permit expire', duration, function()
            _c.fired = _c.fired + 1
            local before = _count(self._work_permits)
            self:_expire_work_permits()
            local after = _count(self._work_permits)
            if after < before then
               _c.freed = _c.freed + 1
               if not V973._cell_active and _c.delivered == 0 then
                  _c.delivered = 1
                  pcall(function() log:always('V973 DELIVERED #1 a full project freed a released permit at its own deadline') end)
               end
            end
            -- still full with later deadlines: watch the next one
            if not self._expire_timer and after >= self._max_workers then
               _c.rearmed = _c.rearmed + 1
               self:_start_expire_timer()
            end
         end)
   end
end

function V973._install(C)
   assert(type(C) == 'table', 'WorkerPermitManager missing')
   assert(rawget(C, '_aoc_v973') == nil, 'already patched')
   for name, pin in pairs(PINS) do
      local ok, why = _matches(rawget(C, name), pin)
      assert(ok, name .. ' is not the pinned stock body: ' .. tostring(why))
   end
   assert(type(C._expire_work_permits) == 'function', '_expire_work_permits missing')
   local orig = rawget(C, '_start_expire_timer')
   C._aoc_v973 = true
   C._start_expire_timer = function(self)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return orig(self)
      end
      return V973._start(self)
   end
end

function V973.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v973_fix', true) == false then
      log:always('PATCH v973_fix SKIPPED (kill switch mods.aoc.v973_fix=false)')
      return
   end
   local ok, err = pcall(function() V973._install(radiant.mods.require(CLASS)) end)
   if ok then pcall(function() require('lib.perf_counters').register('v973', _c) end) end
   log:always('PATCH v973_fix %s', ok and 'INSTALLED (a full project wakes at the earliest released permit\'s deadline)'
      or ('SKIPPED err=' .. tostring(err)))
end

return V973
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 386a853c
