--[[
   V-914 a building chunk lets in one builder per 4 blocks of its open band instead of per 8 (gate v914_fix, DEFAULT
   OFF: parked; only mods.aoc.v914_fix=true installs it; SP only via lib.mp_gate).

   Parked 2026-10-31 after two build-world pairs (ace_asc_t1_a): all done 55.0 vs 51.5 h and 48.5 vs 49.5 h, the
   single-chunk tail 22 vs 37 and 31.5 vs 23.5 house-hours; no gain beyond the run-to-run spread.

   Defect (stonehearth components/building2/plan/chunk.lua:552-556; CR-166). A chunk (one wall, slab or roof part) is
   built in bands of build_height rows (3 at tier 1, constants.json building.build_height), and after every placed
   block its worker cap is set to ceil(remaining blocks in the band / 8). The last 8 blocks of every band and of every
   chunk therefore take one builder at a time, and a plan phase waits for its last chunk: in the build world the active
   chunk phase had a single chunk left for 0.5 to 11.5 hours per house, 28-30 house-hours a run. Builders refused a
   permit walk to another building.

   Fix: the same body with 4 blocks per builder. Order, bands, reservations, adjacency and permits (V-907) are stock;
   only how many builders may hold the chunk at once changes. Nothing is saved (ChunkPermits is rebuilt from the
   volume on every update).
]]

local MPGate = require 'lib.mp_gate'

local V914 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v914'))
local _installed = false
local _active = false
local _c = { updates = 0, raised = 0, mp = 0, err = 0, delivered = 0 }
V914.counters = _c
V914._cell_active = false
V914.PER = 4

local CLASS = 'stonehearth.components.building2.plan.chunk'
local FILE = 'stonehearth/components/building2/plan/chunk.lua'
local PIN = { 552, 556, '18ead7ec:388' }
V914.PIN = PIN

function V914._make(orig)
   -- chunk.lua:552-556 with V914.PER blocks per builder instead of 8
   return function(self)
      if not _active or MPGate.latched() then
         if MPGate.latched() then _c.mp = _c.mp + 1 end
         return orig(self)
      end
      _c.updates = _c.updates + 1
      local volume = self._sv._remaining_l:intersect_cube(self._sv._allowed_mask):get_area()
      local n = math.ceil(volume / V914.PER)
      if n > math.ceil(volume / 8) then
         _c.raised = _c.raised + 1
         if not V914._cell_active and _c.delivered == 0 then
            _c.delivered = 1
            pcall(function() log:always('V914 DELIVERED #1 a building chunk band of %d blocks lets in %d builders instead of %d', volume, n, math.ceil(volume / 8)) end)
         end
      end
      self._permits:set_max_workers(n)
   end
end

local function _install()
   local C = radiant.mods.require(CLASS)
   assert(type(C) == 'table', 'Chunk class missing')
   assert(rawget(C, '_aoc_v914') == nil, 'already patched')
   local fn = rawget(C, '_update_max_workers')
   assert(type(fn) == 'function', '_update_max_workers missing')
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source):gsub('^@', ''):gsub('\\', '/'):lower()
   assert(src:sub(-#FILE) == FILE and d.linedefined == PIN[1] and d.lastlinedefined == PIN[2],
      '_update_max_workers drifted: ' .. src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   local h, why = require('patches.v630_legacylist').body_hash(fn)
   assert(h == PIN[3], '_update_max_workers body differs: read ' .. tostring(h or why) .. ' pinned ' .. PIN[3])
   rawset(C, '_update_max_workers', V914._make(fn))
   rawset(C, '_aoc_v914', true)
end

function V914.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v914_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   local gate = radiant.util.get_config('v914_fix')
   if gate == nil then
      log:always('PATCH v914_fix SKIPPED (default off; parked: no gain in two fix/control pairs)')
      return
   end
   if gate ~= true then
      log:always('PATCH v914_fix SKIPPED (kill switch mods.aoc.v914_fix=%s)', tostring(gate))
      return
   end
   local ok, err = pcall(_install)
   if not ok then
      log:always('PATCH v914_fix SKIPPED (fault: %s)', tostring(err))
      return
   end
   _active = true
   pcall(function() require('lib.perf_counters').register('v914', _c) end)
   log:always('PATCH v914_fix INSTALLED (a building chunk lets in one builder per %d blocks of its open band instead of 8; MP keeps stock)', V914.PER)
end

V914._set_active = function(on) _active = on == true end

return V914
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 15a4b397
