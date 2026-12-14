--[[
   V-884 (server; kill switch mods.aoc.v884_fix): a building chunk's allowed mask is not copied when the answer is
   already in the remaining region's first cube.

   The game's Chunk:_update_allowed_mask (components/building2/plan/chunk.lua:203-215) moves the mask up a layer only
   when nothing of the remaining region lies inside it, and asks that with _remaining_l:intersect_cube(mask):empty();
   the engine's intersect_cube copies every rectangle of the region before clipping. With real builders 94.5 % of the
   calls that reach it had a remaining region whose first cube already overlaps the mask with positive volume
   (cells_fix_20261213_142630): then the answer is "not empty" and the body does nothing. In that case the wrapper does
   nothing too; in every other case the game's body runs. The overlap test is the engine's: cubes are half-open, so a
   positive extent on all three axes is a non-empty intersection. Pinned body; MPGate.latched_for first.
]]

local MPGate = require 'lib.mp_gate'
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v884'))

local V = {}
local _installed = false
local _c = { calls = 0, kept = 0, body = 0, faults = 0 }
V.counters = _c
V.on = false
V.CLASS = 'stonehearth.components.building2.plan.chunk'
V.PIN = { 'stonehearth/components/building2/plan/chunk.lua', 203, 215, 'c9b951e4:539' }
V._deps = { body_hash = function(fn) return require('patches.thought_icon_guard').body_hash(fn) end }

local function _pinned(fn, pin)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   local h = V._deps.body_hash(fn)
   if src:sub(-#pin[1]) == pin[1] and d.linedefined == pin[2] and d.lastlinedefined == pin[3] and h == pin[4] then return true end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(h)
end
V._pinned = _pinned

-- true when the region's first cube overlaps the cube with positive volume on every axis
function V.first_overlaps(region, mask)
   for c in region:each_cube() do
      local ox = math.min(c.max.x, mask.max.x) - math.max(c.min.x, mask.min.x)
      local oy = math.min(c.max.y, mask.max.y) - math.max(c.min.y, mask.min.y)
      local oz = math.min(c.max.z, mask.max.z) - math.max(c.min.z, mask.min.z)
      return ox > 0 and oy > 0 and oz > 0
   end
   return false
end

function V.wrap(orig)
   return function(self, ...)
      if V.on and not MPGate.latched_for('v884_fix') then
         _c.calls = _c.calls + 1
         local ok, skip = pcall(function()
            local sv = self._sv
            if sv._allow_unrestricted_building or sv._remaining_l:empty() then return false end
            return V.first_overlaps(sv._remaining_l, sv._allowed_mask)
         end)
         if not ok then
            _c.faults = _c.faults + 1
         elseif skip then
            _c.kept = _c.kept + 1
            return   -- the game's body does nothing here: something of the remaining region is inside the mask
         end
         _c.body = _c.body + 1
      end
      return orig(self, ...)
   end
end

function V._install(C)
   assert(type(C) == 'table' and rawget(C, '_aoc_v884') == nil, 'Chunk missing or already patched')
   local orig = rawget(C, '_update_allowed_mask')
   local ok, why = _pinned(orig, V.PIN)
   assert(ok, '_update_allowed_mask is not the pinned body: ' .. tostring(why))
   C._aoc_v884 = true
   V.orig = orig
   C._update_allowed_mask = V.wrap(orig)
   V.on = true
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v884_fix', true) == false then
      log:always('PATCH v884_fix SKIPPED (kill switch mods.aoc.v884_fix=false)')
      return
   end
   local ok, err = pcall(function() V._install(radiant.mods.require(V.CLASS)) end)
   log:always('PATCH v884_fix %s', ok and 'INSTALLED (a chunk\'s mask question is answered from the first remaining cube when it overlaps)' or ('SKIPPED err=' .. tostring(err)))
   if ok then pcall(function() require('lib.perf_counters').register('v884', _c) end) end
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file d531aa95
