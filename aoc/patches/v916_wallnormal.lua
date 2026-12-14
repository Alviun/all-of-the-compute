--[[
   V-916 a Build2 wall chunk works out its wall direction once per adjacency update, not twice (gate v916_fix, default
   on; kill switch mods.aoc.v916_fix=false; SP only via lib.mp_gate; Codex G-1250).

   Defect (stonehearth components/building2/plan/chunk.lua:899-906 and 756-784). Chunk:_update_adjacent_region asks
   _get_normal() which branch to take, and the wall branch _update_adjacent_for_wall asks it again at once, with nothing
   in between that can change the chunk's material region. Every wall update (each placed batch of blocks, every
   adjacency reservation and release) reads that region's bounds and size and builds the same two Point3 twice.

   Fix: the dispatcher is a pinned replica that hands the pair it computed to a private copy of the wall body (pinned,
   otherwise stock line for line); the public _update_adjacent_for_wall stays for any other caller. If another mod later
   replaces _get_normal or _update_adjacent_for_wall on the class, the dispatcher routes exactly as stock does. No cache
   across calls; the volume branch is stock's own method.
]]

local MPGate = require 'lib.mp_gate'

local Point3 = _radiant.csg.Point3
local Region3 = _radiant.csg.Region3

local V916 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v916'))
local _installed = false
local _active = false
local _c = { walls = 0, volumes = 0, stock = 0, mp = 0 }
V916.counters = _c

local CLASS = 'stonehearth.components.building2.plan.chunk'
local FILE = 'stonehearth/components/building2/plan/chunk.lua'
local PINS = {
   _update_adjacent_region = { 899, 906, '811f4109:248' },
   _update_adjacent_for_wall = { 756, 784, 'd15913ad:1509' },
   _get_normal = { 683, 695, '90709057:540' },
}
V916.PINS = PINS

-- chunk.lua:756-784 with the normal pair handed in instead of asked for again (:757)
local function _wall(self, normal, perp)
   assert(normal)
   local adjacent

   local origin = radiant.entities.get_world_grid_location(self._entity)
   local all_region = self:_get_projected_work_blocks()

   if all_region:empty() then
      adjacent = Region3.zero
   else
      -- Now, fan out.
      adjacent = all_region:translated(normal) + all_region:translated(-normal)
         + all_region:translated(perp) + all_region:translated(-perp)

      -- "Grommit Requirement" (see comment in volume adjacent)
      adjacent:add_region(adjacent:translated(Point3(0, 1, 0)) + adjacent:translated(Point3(0, 2, 0)))

      if not self:is_solid() then
         adjacent:add_region(all_region)
      end
   end

   assert(adjacent:get_bounds():get_size().y <= 3)
   self._dst:get_adjacent():modify(function(cursor)
         cursor:copy_region(adjacent)
         cursor:subtract_region(self._dst:get_reserved():get())
      end)
end
V916._wall = _wall

-- chunk.lua:899-906, keeping the pair _get_normal returned
function V916._make(orig, orig_wall, orig_normal)
   return function(self)
      if not _active or MPGate.latched_for('v916_fix') then
         if MPGate.latched_for('v916_fix') then _c.mp = _c.mp + 1 end
         return orig(self)
      end
      if self._get_normal ~= orig_normal or self._update_adjacent_for_wall ~= orig_wall then
         _c.stock = _c.stock + 1
         return orig(self)
      end
      local n, perp = self:_get_normal()
      if not n then
         _c.volumes = _c.volumes + 1
         self:_update_adjacent_for_volume()
         return
      end
      _c.walls = _c.walls + 1
      _wall(self, n, perp)
   end
end

local function _pinned(C, name)
   local p = PINS[name]
   local fn = rawget(C, name)
   assert(type(fn) == 'function', name .. ' missing')
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source):gsub('^@', ''):gsub('\\', '/'):lower()
   assert(src:sub(-#FILE) == FILE and d.linedefined == p[1] and d.lastlinedefined == p[2],
      name .. ' drifted: ' .. src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   local h, why = require('patches.v630_legacylist').body_hash(fn)
   assert(h == p[3], name .. ' body differs: read ' .. tostring(h or why) .. ' pinned ' .. p[3])
   return fn
end

local function _install()
   local C = radiant.mods.require(CLASS)
   assert(type(C) == 'table', 'Chunk class missing')
   assert(rawget(C, '_aoc_v916') == nil, 'already patched')
   local dispatch = _pinned(C, '_update_adjacent_region')
   local wall = _pinned(C, '_update_adjacent_for_wall')
   local normal = _pinned(C, '_get_normal')
   rawset(C, '_update_adjacent_region', V916._make(dispatch, wall, normal))
   rawset(C, '_aoc_v916', true)
end

function V916.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v916_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v916_fix', true) == false then
      log:always('PATCH v916_fix SKIPPED (kill switch mods.aoc.v916_fix=false)')
      return
   end
   local ok, err = pcall(_install)
   if not ok then
      log:always('PATCH v916_fix SKIPPED (fault: %s)', tostring(err))
      return
   end
   _active = true
   pcall(function() require('lib.perf_counters').register('v916', _c) end)
   log:always('PATCH v916_fix INSTALLED (a wall chunk works out its direction once per adjacency update; MP keeps stock)')
end

V916._set_active = function(on) _active = on == true end

return V916
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 23aee302
