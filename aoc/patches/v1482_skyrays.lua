--[[
   V-1482 A field's sky check builds its five sun rays once instead of on every row (kill switch v1482_fix, default on;
   server, ACE; MPGate first; live switch). Codex G-1391 point 2.4.
   ACE's TerrainService:get_sky_visibility (monkey_patches/ace_terrain_service.lua:34-56; its only caller is
   AceFarmerFieldComponent:_check_sky_visibility, every field's centre line every three game hours) builds for every
   row, for each of the NUM_SUNLIGHT_CHECK_ANGLES - 1 angles, Point3(cos, sin, 0) * distance and its weight sin, which
   are the same for the same distance and angle count. The replica below is :34-56 line for line with those rays and
   weights built once per (distance, angle count) by the same expressions (ACE's cached sine and cosine, the same
   Point3 and multiplication) and kept; every ray is still cast through raycast_lib.is_sight_blocked as looked up at
   each call (V-156's wrapper sees every one), with the same location, target and filter, in the same order. Only
   numeric keys are kept, at most 8; anything else is built per call as ACE does. The game's debug library has no
   getupvalue, so the file's locals come from where the file takes them (Point3, the raycast_lib module) or are its
   own lines (SKYRAY_DISTANCE and the cached sine and cosine of :8-30: the same math.sin / math.cos of the same angle).
]]
local MPGate = require 'lib.mp_gate'
local LiveSwitch = require 'lib.live_switch'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1482'))
local _installed = false
local _c = { calls = 0, rays_reused = 0, builds = 0, uncached = 0, mp = 0, live_off = 0 }
V.counters = _c
V.PIN = { 'stonehearth_ace/monkey_patches/ace_terrain_service.lua', 34, 56, '3bddf83d:956' }
local MAX_KEYS = 8

-- ace_terrain_service.lua:8-30: the sky distance and the cached sine and cosine (pure: the cache only keeps a value)
local _SINE, _COSINE = {}, {}
local function _get_sine(pi_coeff)
   local sine = _SINE[pi_coeff]
   if not sine then
      local angle = pi_coeff * math.pi
      sine = math.sin(angle)
      _SINE[pi_coeff] = sine
   end
   return sine
end
local function _get_cosine(pi_coeff)
   local cosine = _COSINE[pi_coeff]
   if not cosine then
      local angle = pi_coeff * math.pi
      cosine = math.cos(angle)
      _COSINE[pi_coeff] = cosine
   end
   return cosine
end
V._deps = {
   resolve = function()
      return { SKYRAY_DISTANCE = 100, _get_cosine = _get_cosine, _get_sine = _get_sine, Point3 = _radiant.csg.Point3,
               raycast_lib = radiant.mods.require('stonehearth.ai.lib.raycast_lib') }
   end,
}
local function _upvalues(fn, names)
   local out = V._deps.resolve()
   for _, n in ipairs(names) do assert(out[n] ~= nil, 'file local ' .. n .. ' missing') end
   return out
end
V._upvalues = _upvalues

-- ace_terrain_service.lua:34-56
function V._make(u)
   local SKYRAY_DISTANCE, _get_cosine, _get_sine, Point3, raycast_lib = u.SKYRAY_DISTANCE, u._get_cosine, u._get_sine, u.Point3, u.raycast_lib
   local sets, nkeys = {}, 0
   -- the rays and weights of one (distance, angle count), by ACE's expressions
   local function build(distance, num_angles)
      local rays, ys = {}, {}
      for i = 1, num_angles - 1 do
         local x = _get_cosine(i / num_angles)
         local y = _get_sine(i / num_angles)
         rays[i] = Point3(x, y, 0) * distance
         ys[i] = y
      end
      return { rays = rays, ys = ys }
   end
   return function(self, location, distance, ignore_entity_fn)
      -- check straight above and at several east-west (x+ to x-) angles to determine amount of sunlight
      distance = distance or SKYRAY_DISTANCE

      local total_weight = 0
      local vis_weight = 0
      local num_angles = stonehearth.constants.terrain.NUM_SUNLIGHT_CHECK_ANGLES
      local set
      if type(distance) == 'number' and type(num_angles) == 'number' then
         local by = sets[distance]
         set = by and by[num_angles]
         if not set and nkeys < MAX_KEYS then
            set = build(distance, num_angles)
            sets[distance] = by or {}
            sets[distance][num_angles] = set
            nkeys = nkeys + 1
            _c.builds = _c.builds + 1
         elseif set then
            _c.rays_reused = _c.rays_reused + #set.rays
         end
      end
      if not set then
         _c.uncached = _c.uncached + 1
         set = build(distance, num_angles)
      end
      local rays, ys = set.rays, set.ys
      for i = 1, num_angles - 1 do
         local y = ys[i]
         local ray = rays[i]

         local target = location + ray
         if not raycast_lib.is_sight_blocked(location, target, ignore_entity_fn) then
            vis_weight = vis_weight + y
         end
         total_weight = total_weight + y
      end

      return vis_weight / total_weight
   end
end

function V._wrap(orig, replica)
   return function(self, ...)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return orig(self, ...)
      end
      if not LiveSwitch.on('v1482_fix') then
         _c.live_off = _c.live_off + 1
         return orig(self, ...)
      end
      _c.calls = _c.calls + 1
      return replica(self, ...)
   end
end

-- exposed for the offline test
function V._install(C, pin)
   pin = pin or V.PIN
   assert(type(C) == 'table', 'TerrainService missing')
   assert(rawget(C, '_aoc_v1482_installed') == nil, 'already patched')
   local orig = C.get_sky_visibility
   local ok, why = require('patches.thought_icon_guard')._matches(orig, pin)
   assert(ok, 'get_sky_visibility is not the pinned ACE body: ' .. tostring(why))
   local replica = V._make(_upvalues(orig, { 'SKYRAY_DISTANCE', '_get_cosine', '_get_sine', 'Point3', 'raycast_lib' }))
   rawset(C, '_aoc_v1482_installed', true)
   C.get_sky_visibility = V._wrap(orig, replica)
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1482_fix', true) == false then
      log:always('PATCH v1482_fix SKIPPED (kill switch mods.aoc.v1482_fix=false)')
      return
   end
   local ok, err = pcall(function() V._install(radiant.mods.require('stonehearth.services.server.terrain.terrain_service')) end)
   if ok then
      pcall(function() require('lib.perf_counters').register('v1482', _c) end)
      LiveSwitch.register('v1482_fix', true)
   end
   log:always('PATCH v1482_fix %s', ok and 'INSTALLED (a field\'s sky check builds its sun rays once per distance and angle count)'
      or ('SKIPPED err=' .. tostring(err)))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 7537db4d
