--[[
   V-918 a builder at a wall keeps building the next columns within reach of where it stands (gate v918_fix, default
   on; kill switch mods.aoc.v918_fix=false; SP only via lib.mp_gate). Alviun 2026-10-31: houses go up in tiny sections
   and the hearthlings keep walking to the newest one.

   Defect. A wall chunk is built column by column: Chunk:_fabricate_blocks_for_wall (stonehearth chunk.lua:328-439)
   builds the available column closest to where the builder stands, up to the band height, and reports the work as
   done when that column is. ACE's FabricateChunkAdjacent:build_adjacent_to_current_block
   (monkey_patches/ace_fabricate_chunk_adjacent_action.lua:21-72) then ends the run. At tier 1 the build rate and the
   band are both 3 blocks, so every run is: find a chunk, find a path, walk, one work animation, at most 3 blocks, and
   think again. In AOC's build world a run placed 2.0 blocks on average (6517 blocks in 3223 runs). Floor and roof
   chunks (Chunk:_fabricate_blocks_for_volume, :441-503) already go on placing blocks within the game's reach of
   MAX_DEFAULT_MULTI_BLOCK_DISTANCE (3) from the builder; walls stop after one column.

   Fix: ACE's method, pinned (span and body hash), with one change at the end of the loop: when a column of a wall
   chunk in build mode is done and the closest open column of its current band lies within that same reach of the
   standing point, the loop goes on. The column, its height limit, materials, banking, statistics and the permit are
   the chunk's and ACE's own; teardown, volume chunks and every other outcome are unchanged.

   V-1338 (kill switch v1338_fix, default on; row v1338_builder): ACE's body reads the builder's grid location and
   job component at the start of every run and never uses either; the replica leaves both reads out (the statistics
   read on the next line is the same get_component on the same entity). One bounded `V1338 DELIVERED #1 builder`
   outside a cell.
]]

local MPGate = require 'lib.mp_gate'

local V918 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v918'))
local _installed = false
local _active = false
local _c = { runs = 0, columns = 0, extra = 0, mp = 0, delivered = 0, v1338_runs = 0, v1338_delivered = 0 }
local _v1338 = false   -- read at install (v1338_fix)
V918.counters = _c
V918._cell_active = false

local CLASS = 'stonehearth.ai.actions.fabrication.fabricate_chunk_adjacent_action'
local FILE = 'stonehearth_ace/monkey_patches/ace_fabricate_chunk_adjacent_action.lua'
local PIN = { 21, 72, 'eb311436:1666' }
V918.PIN = PIN
local CHUNK_CLASS = 'stonehearth.components.building2.plan.chunk'

-- ace_fabricate_chunk_adjacent_action.lua:7-19
local function get_build_rate(entity)
   local player_id = radiant.entities.get_player_id(entity)
   local tier = stonehearth.population:get_population(player_id):get_city_tier()

   if tier <= 1 then
      return stonehearth.constants.building.build_rate.TIER_1
   elseif tier == 2 then
      return stonehearth.constants.building.build_rate.TIER_2
   elseif tier >= 3 then
      return stonehearth.constants.building.build_rate.TIER_3
   end
   return 1
end

local _build_mode, _reach_sq

-- is the next column of this wall chunk's current band within reach of the standing point (chunk-local)?
local function _next_column_in_reach(chunk_c, standing_l)
   local sv = chunk_c._sv
   if sv._mode ~= _build_mode or not chunk_c:is_wall_chunk() then return false end
   local available = sv._remaining_l:intersect_cube(sv._allowed_mask)
   if available:get_bounds():get_area() == 0 then return false end
   local pt = available:get_closest_point(standing_l)
   local dx, dz = pt.x - standing_l.x, pt.z - standing_l.z
   return dx * dx + dz * dz <= _reach_sq
end
V918._next_column_in_reach = _next_column_in_reach

-- ace_fabricate_chunk_adjacent_action.lua:21-72 with the V-918 step before `until`
local function _build(self, ai, entity, args)
   assert(self._current_block ~= nil)

   if _v1338 then
      -- V-1338: ACE's unused standing and job_component reads are left out
      _c.v1338_runs = _c.v1338_runs + 1
      if _c.v1338_delivered == 0 and not V918._cell_active then
         _c.v1338_delivered = 1
         pcall(function() log:always('V1338 DELIVERED #1 builder: a build run skipped the position and job reads it never used') end)
      end
   else
      local standing = radiant.entities.get_world_grid_location(entity)

      local job_component = entity:get_component('stonehearth:job')
   end
   local statistics_component = entity:get_component('stonehearth_ace:statistics')
   local num_times = get_build_rate(entity)

   local building_comp = self._chunk_c:get_owning_building():get_component('stonehearth:build2:building')

   _c.runs = _c.runs + 1
   local work_available = false
   repeat
      radiant.entities.turn_to_face(entity, self._current_block + self._origin)

      ai:execute('stonehearth:run_effect', { effect = 'work' })

      if not self._chunk:is_valid() then
         break
      end
      local num_blocks_added, work_available = self._chunk_c:fabricate_blocks(self._material, self._current_block, num_times)

      if num_blocks_added <= 0 then
         self._current_block = nil
         break
      end

      if statistics_component then
         statistics_component:increment_stat('performed_actions', 'build', num_blocks_added)
      end

      if self._has_material then
         building_comp:spend_banked_resource(self._material, num_blocks_added)
         if not building_comp:has_banked_resource(self._material) then
            self._current_block = nil
            break
         end
      end

      -- V-918: the column is done; the next one within reach is built from here
      if not work_available then
         _c.columns = _c.columns + 1
         local ok, more = pcall(_next_column_in_reach, self._chunk_c, self._current_block)
         if ok and more then
            work_available = true
            _c.extra = _c.extra + 1
            if not V918._cell_active and _c.delivered == 0 then
               _c.delivered = 1
               pcall(function() log:always('V918 DELIVERED #1 a builder went on to the next wall column within reach instead of ending its run') end)
            end
         end
      end
   until not work_available
end
V918._build = _build

function V918._make(orig)
   return function(self, ai, entity, args)
      if not _active or MPGate.latched() then
         if MPGate.latched() then _c.mp = _c.mp + 1 end
         return orig(self, ai, entity, args)
      end
      return _build(self, ai, entity, args)
   end
end

local function _install()
   local J = radiant.mods.require(CLASS)
   assert(type(J) == 'table', 'FabricateChunkAdjacent missing')
   assert(rawget(J, '_aoc_v918') == nil, 'already patched')
   local fn = J.build_adjacent_to_current_block
   assert(type(fn) == 'function', 'build_adjacent_to_current_block missing')
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source):gsub('^@', ''):gsub('\\', '/'):lower()
   assert(src:sub(-#FILE) == FILE and d.linedefined == PIN[1] and d.lastlinedefined == PIN[2],
      'build_adjacent_to_current_block drifted: ' .. src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   local h, why = require('patches.v630_legacylist').body_hash(fn)
   assert(h == PIN[3], 'build_adjacent_to_current_block body differs: read ' .. tostring(h or why) .. ' pinned ' .. PIN[3])
   local C = radiant.mods.require(CHUNK_CLASS)
   assert(type(C) == 'table' and C.BUILD_MODE ~= nil and type(C.is_wall_chunk) == 'function', 'Chunk class shape differs')
   _build_mode = C.BUILD_MODE
   local reach = stonehearth.constants.construction.MAX_DEFAULT_MULTI_BLOCK_DISTANCE
   assert(type(reach) == 'number', 'MAX_DEFAULT_MULTI_BLOCK_DISTANCE missing')
   _reach_sq = reach * reach
   rawset(J, 'build_adjacent_to_current_block', V918._make(fn))
   rawset(J, '_aoc_v918', true)
end

function V918.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v918_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v918_fix', true) == false then
      log:always('PATCH v918_fix SKIPPED (kill switch mods.aoc.v918_fix=false)')
      return
   end
   local ok, err = pcall(_install)
   if not ok then
      log:always('PATCH v918_fix SKIPPED (fault: %s)', tostring(err))
      return
   end
   _active = true
   pcall(function() require('lib.perf_counters').register('v918', _c) end)
   log:always('PATCH v918_fix INSTALLED (a builder at a wall goes on to the next column within %d blocks; MP keeps stock)', math.sqrt(_reach_sq))
   _v1338 = radiant.util.get_config('v1338_fix', true) ~= false
   if _v1338 then
      log:always('PATCH v1338_builder INSTALLED (a build run skips the position and job reads it never used)')
   else
      log:always('PATCH v1338_builder SKIPPED (kill switch mods.aoc.v1338_fix=false)')
   end
end

V918._set_active = function(on) _active = on == true end
V918._setup = function(build_mode, reach_sq) _build_mode, _reach_sq = build_mode, reach_sq end
V918._set_v1338 = function(on) _v1338 = on == true end
V918.v1338_on = function() return _v1338 end

return V918
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file af8b139b
