--[[
   V-574 (DEFAULT OFF since V-826, CR-56: on a real save with workers set to mining only, the local-nearest order
   mined 769 and 767 blocks in 0.83 game day against 1377 with v574_fix off and 1559 without AOC, and left idle
   workers with no mining search at all; mods.aoc.v574_fix=true enables it): ACE's MiningService:get_block_to_mine
   (monkey_patches/ace_mining_service.lua:113-182) builds the reachable and eligible regions in ZONE-LOCAL coordinates
   (:134-136) but measures every local cube against the WORLD `from` (:145-146, get_closest_point / distance_to) before
   translating the chosen local block back to the world (:154). The nearest block therefore depends on where in the
   world the zone sits: a zone and worker moved together by +100 pick a different block than at the origin.

   Fix (Codex's exact text): a pinned replica of :113-182 that forms `local_from = from - location` once where the
   shipped body already used it for the reachable query and uses it in BOTH local nearest-point operations only.
   Everything else is byte-for-byte the shipped logic: the world block = closest + location, the assert, the
   adjacency check, the reservation contract and the world return all keep the world `from`; cube order and the
   strict `<` tie rule, one subtract_point per rejected candidate, no sorting, RNG, cache or lease change.

   Guard: MPGate.latched() first delegates to the captured original; master/own switch; the four ACE bodies the
   replica replaces or relies on (get_block_to_mine, get_reachable_region, get_reserved_region_for_block,
   get_adjacent_for_destination_block) pinned by file + span + body hash; an input whose provenance is unknown (a
   `from` without numeric x/y/z, an invalid zone, a zone without a world location) runs the original before any
   region is built -- no catch-and-replay.

   Receipt: until the first receipt (and always under a cell) the shipped selection is shadowed with the same replica
   measured against the world `from`; the first natural call whose shipped block differs from the local nearest one
   logs `V574 DELIVERED #1`; cell-driven calls book cell_changed through V574._cell_active.
]]

local MPGate = require 'lib.mp_gate'

local V574 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v574'))
local _installed = false
local _c = { calls = 0, delegated_mp = 0, unknown_input = 0, picks = 0, exhausted = 0, shadowed = 0, shadow_errors = 0,
   changed = 0, tie_only = 0, cell_changed = 0, delivered = 0 }
V574.counters = _c
V574._cell_active = false

local FILE = 'ace_mining_service.lua'
-- ACE 0.9.6.22 monkey_patches/ace_mining_service.lua E083789AE268EC40B8B6755BE4E0E0FE287F655B1C332D1B40626BB636AA4BCC
local PINS = {
   get_block_to_mine = { 113, 182, '544034f9:2244' },
   get_reachable_region = { 100, 110, '52559945:377' },
   get_reserved_region_for_block = { 187, 211, 'd5b7e1b6:1102' },
   get_adjacent_for_destination_block = { 216, 260, '77d6aba8:1586' },
}

-- Lua 5.1 dump layout: 12-byte header, then the top-level prototype whose first field is the source string
-- (size_t length + bytes); nested protos carry an empty source. Skipping that string makes the checksum
-- independent of the load path while it still covers code, constants, line info, upvalue names and nested closures.
function V574.body_hash(fn)
   if type(fn) ~= 'function' or type(string.dump) ~= 'function' then return nil, 'no dump' end
   local ok, d = pcall(require('lib.body_dump').dump, fn)
   if not ok or type(d) ~= 'string' or #d < 21 then return nil, 'dump failed' end
   local sizet = d:byte(9)
   if sizet ~= 4 and sizet ~= 8 then return nil, 'unexpected size_t ' .. tostring(sizet) end
   local len = 0
   for i = sizet, 1, -1 do len = len * 256 + d:byte(12 + i) end
   local body = d:sub(12 + sizet + len + 1)
   if #body == 0 then return nil, 'empty body' end
   local h = 5381
   for i = 1, #body do
      h = (h * 33 + body:byte(i)) % 4294967296
   end
   return string.format('%08x:%d', h, #body)
end

local function _basename(short_src)
   local s = tostring(short_src):gsub('\\', '/')
   return s:match('([^/]+)%.lua$') or s
end

local function _pin(fn, name)
   local p = PINS[name]
   assert(type(fn) == 'function', name .. ' missing')
   local d = debug.getinfo(fn, 'S')
   assert(_basename(d.short_src) .. '.lua' == FILE and d.linedefined == p[1] and d.lastlinedefined == p[2],
      name .. ' drifted: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   local h, why = V574.body_hash(fn)
   assert(h == p[3], name .. ' body differs: read ' .. tostring(h or why) .. ' pinned ' .. p[3])
   return fn
end

local function _known_input(from, mining_zone)
   if from == nil or type(from.x) ~= 'number' or type(from.y) ~= 'number' or type(from.z) ~= 'number' then return false end
   if not mining_zone or type(mining_zone.is_valid) ~= 'function' or not mining_zone:is_valid() then return false end
   local ok, loc = pcall(radiant.entities.get_world_grid_location, mining_zone)
   return ok and loc ~= nil
end

local function _same(a, b)
   if a == nil or b == nil then return a == nil and b == nil end
   return a.x == b.x and a.y == b.y and a.z == b.z
end

-- Squared zone-local distance from the worker to a world block (nil when the block is absent).
local function _local_dist_sq(block, from, location)
   if block == nil then return nil end
   local dx, dy, dz = (block.x - location.x) - (from.x - location.x), (block.y - location.y) - (from.y - location.y), (block.z - location.z) - (from.z - location.z)
   return dx * dx + dy * dy + dz * dz
end
V574._local_dist_sq = _local_dist_sq

-- Exact replica of ace_mining_service.lua:113-182. With local_pick=true the two nearest-point operations measure the
-- local cubes against local_from (the fix); with local_pick=false they measure against the world `from` exactly as
-- the shipped body does (the shadow used only to detect a changed outcome). Every world contract keeps `from`.
function V574._select(self, from, mining_zone, log_debug, local_pick)
   local location = radiant.entities.get_world_grid_location(mining_zone)
   local destination_component = mining_zone:add_component('destination')
   local destination_region = destination_component:get_region():get()
   local reserved_region = destination_component:get_reserved():get()

   -- get the reachable region in local coordinates to the zone
   local local_from = from - location
   local reachable_region = self:get_reachable_region(local_from)
   local eligible_region = reachable_region - reserved_region
   local eligible_destination_region = eligible_region:intersect_region(destination_region)
   local block = nil
   local probe = local_pick and local_from or from

   while not eligible_destination_region:empty() do
      local distance
      local closest

      -- pick any closest point in the region
      for cube in eligible_destination_region:each_cube() do
         local point = cube:get_closest_point(probe)
         local dist = point:distance_to(probe)
         if not distance or dist < distance then
            closest = point
            distance = dist
         end
      end

      -- subtract one to get terrain coordinates from closest and convert to world coordinates
      block = closest + location
      if log_debug then
         log:debug('considering mining block %s from %s distance...', block, distance)
      end

      -- double check that we're not mining a block directly *below us only*
      assert(block.x ~= from.x or block.z ~= from.z or block.y >= from.y)

      -- check if our current location is in the adjacent for the block
      local poi_adjacent = self:get_adjacent_for_destination_block(block)
      if poi_adjacent:contains(from) then
         if log_debug then
            log:debug('poi_adjacent %s contains %s!', poi_adjacent:get_bounds(), from)
         end
         -- check if the we can reserve the dependent blocks
         local reserved_region_for_block = self:get_reserved_region_for_block(block, from, mining_zone)
         local temp = reserved_region_for_block:translated(-location)

         if not temp:intersects_region(reserved_region) then
            return block, reserved_region_for_block
         end
      end

      -- look for another block
      eligible_destination_region:subtract_point(closest)
   end

   return nil, nil
end

-- Wraps the live MiningService class; exposed for the offline test.
function V574._wrap(M)
   assert(type(M) == 'table', 'MiningService class missing')
   assert(rawget(M, '_aoc_v574') == nil, 'already patched')
   local old = _pin(M.get_block_to_mine, 'get_block_to_mine')
   _pin(M.get_reachable_region, 'get_reachable_region')
   _pin(M.get_reserved_region_for_block, 'get_reserved_region_for_block')
   _pin(M.get_adjacent_for_destination_block, 'get_adjacent_for_destination_block')
   M._aoc_v574 = true
   M.get_block_to_mine = function(self, from, mining_zone, log_debug)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return old(self, from, mining_zone, log_debug)
      end
      if not _known_input(from, mining_zone) then
         _c.unknown_input = _c.unknown_input + 1
         return old(self, from, mining_zone, log_debug)
      end
      _c.calls = _c.calls + 1
      local block, reserved = V574._select(self, from, mining_zone, log_debug, true)
      if block then _c.picks = _c.picks + 1 else _c.exhausted = _c.exhausted + 1 end
      if _c.delivered == 0 or V574._cell_active then
         _c.shadowed = _c.shadowed + 1
         local ok, shipped = pcall(V574._select, self, from, mining_zone, false, false)
         if not ok then
            _c.shadow_errors = _c.shadow_errors + 1
         elseif not _same(block, shipped) then
            -- a changed outcome only when the shipped block is strictly farther from the worker in zone-local
            -- terms; two equidistant blocks resolved differently are a tie, not a correction
            local location = radiant.entities.get_world_grid_location(mining_zone)
            local d_fix, d_shipped = _local_dist_sq(block, from, location), _local_dist_sq(shipped, from, location)
            local strictly_better = (block ~= nil and shipped == nil) or (d_fix ~= nil and d_shipped ~= nil and d_shipped > d_fix + 1e-6)
            if not strictly_better then
               _c.tie_only = _c.tie_only + 1
            elseif V574._cell_active then
               _c.cell_changed = _c.cell_changed + 1
            else
               _c.changed = _c.changed + 1
               if _c.delivered == 0 then
                  _c.delivered = 1
                  log:always('V574 DELIVERED #1 nearest mining block measured in zone-local coordinates: %s at local distance^2 %s (the shipped world/local mix would have chosen %s at %s) for a worker at %s on zone %s',
                     tostring(block), tostring(d_fix), tostring(shipped), tostring(d_shipped), tostring(from), tostring(mining_zone))
               end
            end
         end
      end
      return block, reserved
   end
end

local function _install()
   local M = radiant.mods.require('stonehearth.services.server.mining.mining_service')
   V574._wrap(M)
end

function V574.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v574_fix', false) ~= true then
      log:always('PATCH v574_fix SKIPPED (default off since V-826; mods.aoc.v574_fix=true enables it)')
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v574_fix %s', ok and 'INSTALLED (nearest mining block measured against the zone-local worker position; world adjacency/reservation/return contracts unchanged; MP delegates to stock)' or ('SKIPPED err=' .. tostring(err)))
   if ok then
      pcall(function() require('lib.perf_counters').register('v574', _c) end)
   end
end

return V574
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 1003f76b
