--[[
   V-560 (gate v560_fix, default on; kill switch mods.aoc.v560_fix=false; SP only via lib.mp_gate; Alviun 2026-10-29
   approved the gameplay change). Jacko (stock kitties encounter) and Mila (ACE) give their protection thought to the
   friends RaycastLib.get_visible_items_in_radius returns for radius 20 (jacko_script.lua:45, mila_script.lua:45), but
   that function (ai/lib/raycast_lib.lua:71-80) uses the radius only for the sampling cube and filters through
   _is_visible (:83-94), whose distance test is always the appeal radius (APPEAL_SAMPLE_RADIUS, 7). Friends 8 to 20 blocks
   away never get the thought.

   Fix: a pass-through on get_visible_items_in_radius (pinned span and body hash, with _is_visible pinned too). For a
   number radius larger than the appeal radius it runs the stock body with the requested radius in the distance test:
   the same sampling cube, filter first, then distance, then the same terrain/building sight check, in the cube's order.
   Every other radius (the appeal radius itself, smaller ones, zero, non-numbers) runs the original; _is_visible and the
   appeal sampling are untouched.
]]

local MPGate = require 'lib.mp_gate'
local Point3 = _radiant.csg.Point3
local Cube3 = _radiant.csg.Cube3

local V560 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v560'))
local _installed = false
local _c = { calls = 0, wide = 0, beyond = 0, mp = 0, delivered = 0 }
V560.counters = _c
V560._cell_active = false

local MODULE = 'stonehearth.ai.lib.raycast_lib'
local SRC = 'ai/lib/raycast_lib.lua'
-- stonehearth release-949 raycast_lib.lua: span and string.dump body hash (V-630's body_hash form)
local PINS = {
   get_visible_items_in_radius = { 71, 80, '53fd0799:840' },
   _is_visible = { 83, 94, 'e15be0c8:582' },   -- the appeal-radius distance test this fix leaves alone
}

function V560._wrap(orig, R)
   return function(origin, radius, filter_fn)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return orig(origin, radius, filter_fn)
      end
      _c.calls = _c.calls + 1
      local cap = stonehearth.constants.appeal and stonehearth.constants.appeal.APPEAL_SAMPLE_RADIUS
      if type(radius) ~= 'number' or type(cap) ~= 'number' or radius ~= radius or radius <= cap or radius == math.huge then
         return orig(origin, radius, filter_fn)
      end
      _c.wide = _c.wide + 1
      -- stock :72-79 with the requested radius in place of _is_visible's appeal radius (:89)
      local sampling_cube = Cube3(Point3.zero):inflated(Point3(radius, radius, radius)):translated(origin)
      local result = {}
      for _, item in pairs(radiant.terrain.get_entities_in_cube(sampling_cube)) do
         if filter_fn(item) then
            local target_point = item:get_component('mob'):get_world_location()
            if target_point then
               local d = origin:distance_to(target_point)
               if d <= radius and not R.is_sight_blocked_by_terrain_or_building(origin, target_point) then
                  table.insert(result, item)
                  if d > cap then
                     _c.beyond = _c.beyond + 1
                     if _c.delivered == 0 and not V560._cell_active then
                        _c.delivered = 1
                        pcall(function() log:always('V560 DELIVERED #1 a friend %.1f blocks away is within the requested radius %s', d, tostring(radius)) end)
                     end
                  end
               end
            end
         end
      end
      return result
   end
end

local function _pin(fn, name)
   local p = PINS[name]
   assert(type(fn) == 'function', name .. ' missing')
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source):gsub('\\', '/')
   assert(src:sub(-#SRC) == SRC and d.linedefined == p[1] and d.lastlinedefined == p[2],
      name .. ' drifted: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   local h, why = require('patches.v630_legacylist').body_hash(fn)
   assert(h == p[3], name .. ' body differs: read ' .. tostring(h or why) .. ' pinned ' .. p[3])
end

local function _install()
   local R = radiant.mods.require(MODULE)
   assert(type(R) == 'table', 'RaycastLib missing')
   assert(rawget(R, '_aoc_v560') == nil, 'already patched')
   local orig = rawget(R, 'get_visible_items_in_radius')
   _pin(orig, 'get_visible_items_in_radius')
   _pin(rawget(R, '_is_visible'), '_is_visible')
   assert(type(R.is_sight_blocked_by_terrain_or_building) == 'function', 'sight check missing')
   rawset(R, '_aoc_v560', true)
   rawset(R, 'get_visible_items_in_radius', V560._wrap(orig, R))
end

function V560.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v560_fix', true) == false then
      log:always('PATCH v560_fix SKIPPED (kill switch mods.aoc.v560_fix=false)')
      return
   end
   local ok, err = pcall(_install)
   if not ok then
      log:always('PATCH v560_fix SKIPPED (fault: %s)', tostring(err))
      return
   end
   pcall(function() require('lib.perf_counters').register('v560', _c) end)
   log:always('PATCH v560_fix INSTALLED (a visibility search wider than the appeal radius uses its own radius: Jacko and Mila reach friends within 20 blocks; MP keeps stock)')
end

return V560
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 04a5f75d
