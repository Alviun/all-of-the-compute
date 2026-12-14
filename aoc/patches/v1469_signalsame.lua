--[[
   V-1469 A water signal that moves inside the chunks it already covers is not taken out of its buckets and put back
   (kill switch v1469_fix, default on; server; MPGate first; ACE only; live switch). Codex G-1387 track 4.

   ACE WaterSignalService:_update_signal_region (water_signal_service.lua:138-167) runs on every move of an entity with
   a water signal (ACE's wandering fish, for one). For a new region it takes the signal out of every chunk bucket it was
   in (deleting a bucket it leaves empty), works out the region's chunks (_get_chunks, 10 x 10) and puts it into each
   of them again: 64 moves inside one chunk gave 64 rebuilds where 1 is needed (offline).

   The replica is :138-167 line for line with one test first: when the region's chunks are exactly the chunks the
   signal already has, every one of those buckets already holds the signal, so the take-out and put-back is skipped and
   only the region and the chunk table are written, as stock writes them. Stock's round trip ends in the same buckets
   with the same members (a bucket the signal was alone in is a new, equal table there; nothing keeps a bucket across a
   move); a move into other chunks runs stock's steps. Installed after V-617, which pins this body at its own install.
]]

local MPGate = require 'lib.mp_gate'
local LiveSwitch = require 'lib.live_switch'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1469'))
local _installed = false
local _c = { calls = 0, kept = 0, moved = 0, mp = 0, live_off = 0 }
V.counters = _c

local CLASS = 'stonehearth_ace.services.server.water_signal.water_signal_service'
V.PIN = { 'stonehearth_ace/services/server/water_signal/water_signal_service.lua', 138, 167, '9dadff87:1066' }   -- ACE 0.9.6.22b, as V-617 pins it

local function _same(a, b)
   if type(a) ~= 'table' or type(b) ~= 'table' then return false end
   local n = 0
   for k in pairs(a) do
      if not b[k] then return false end
      n = n + 1
   end
   for _ in pairs(b) do n = n - 1 end
   return n == 0
end
V._same = _same

-- :138-167 with the same-chunks test before the round trip
function V._replica(self, signal)
   local region = signal.signal:get_world_signal_region()
   if region or (region == nil) ~= (signal.region == nil) then
      signal.region = region

      local chunks = self:_get_chunks(region)
      if signal.chunks and _same(signal.chunks, chunks) then
         -- every bucket of these chunks already holds the signal
         signal.chunks = chunks
         _c.kept = _c.kept + 1
         return
      end
      _c.moved = _c.moved + 1

      -- most of the time, an entity is only in 1 or maybe 2 chunks
      -- it's probably not worth it to compare the old chunks to the new chunks to cancel this process
      if signal.chunks then
         for chunk_id, _ in pairs(signal.chunks) do
            local chunk = self._signals_by_chunk[chunk_id]
            if chunk then
               chunk[signal.id] = nil
               if not next(chunk) then
                  self._signals_by_chunk[chunk_id] = nil
               end
            end
         end
      end

      signal.chunks = chunks
      for chunk_id, _ in pairs(signal.chunks) do
         local chunk = self._signals_by_chunk[chunk_id]
         if not chunk then
            chunk = {}
            self._signals_by_chunk[chunk_id] = chunk
         end
         chunk[signal.id] = true
      end
   end
end

function V._wrap(orig)
   return function(self, signal, ...)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return orig(self, signal, ...)
      end
      if not LiveSwitch.on('v1469_fix') then
         _c.live_off = _c.live_off + 1
         return orig(self, signal, ...)
      end
      _c.calls = _c.calls + 1
      return V._replica(self, signal)
   end
end

-- exposed for the offline test
function V._install(C, pin)
   pin = pin or V.PIN
   assert(type(C) == 'table', 'WaterSignalService missing')
   assert(rawget(C, '_aoc_v1469_installed') == nil, 'already patched')
   local orig = rawget(C, '_update_signal_region')
   local ok, why = require('patches.thought_icon_guard')._matches(orig, pin)
   assert(ok, '_update_signal_region is not the pinned ACE body: ' .. tostring(why))
   rawset(C, '_aoc_v1469_installed', true)
   C._update_signal_region = V._wrap(orig)
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1469_fix', true) == false then
      log:always('PATCH v1469_fix SKIPPED (kill switch mods.aoc.v1469_fix=false)')
      return
   end
   local ok, err = pcall(function()
      assert(rawget(_G, 'stonehearth_ace'), 'ACE not present')
      V._install(radiant.mods.require(CLASS))
   end)
   if ok then
      pcall(function() require('lib.perf_counters').register('v1469', _c) end)
      LiveSwitch.register('v1469_fix', true)
   end
   log:always('PATCH v1469_fix %s', ok and 'INSTALLED (a water signal moving inside its chunks keeps its buckets)'
      or ('SKIPPED err=' .. tostring(err)))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 690f89e2
