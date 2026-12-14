--[[
   V-1001 Water under two sky lights: both the sun and the moon light the water at dawn and dusk, instead of whichever
   light the engine draws last (kill switch v1001_fix=false; client-local; needs AOC's water material override and
   data/hshadow/aoc_water_lighting.shader).

   The high-quality water's sky light is the material context DIRECTIONAL_LIGHTING_WATER, run once per ACTIVE
   directional light by the Water stage's light loop (forward_postprocess.pipeline.xml) with BlendMode Replace
   (states/voxel/water.state): each pass overwrites the one before, so the water shows a single light, intensity =
   length(lightAmbientColor) * (max(dot(-N, lightDir), 0) * 0.5 + 0.5) (shaders/water_lighting.shader). A sky light is
   active while its light COLOUR is not zero (sky_renderer_service.lua:454-460): the sun from sunrise_start (05:00) to
   sunset_end, the moon until sunrise_peak_start (05:30) and from sunset_peak_end. So for half an hour at dawn and at
   dusk two passes run, and the water steps when the set of active lights changes: at 05:00 the sun switches on with
   an ambient of zero while the moon's is at its brightest, and the water changes at once (Alviun 2026-11-06 and
   2026-11-12: every game morning, also in the unmodified game).

   Fix: after every sky update this module publishes each light's direction and the length of its ambient colour (0
   while the light is off) as engine globals, and AOC's water shader writes the SUM of both lights in every pass.
   Whichever pass is last, the water is the same; with one light active the sum is exactly the game's value (the same
   formula, the same numbers), and through dawn and dusk it follows both curves, which meet zero where a light
   switches. The direction is taken from the angles the game itself applies (pass-through on _light_angles). Scope: the
   first-party pair {sun, moon} only; a modded sky, an active light without recorded angles, the switch off or AOC's
   Lua not running leave aocWaterMix at zero, where the shader runs the game's own formula.
]]

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1001'))
local _installed = false
local _fix = false
local _c = { updates = 0, mixed = 0, both = 0, stock = 0, faults = 0, delivered = 0 }
V.counters = _c
V._cell_active = false

local SKY_PATH = 'stonehearth.services.client.sky_renderer.sky_renderer_service'
-- { source suffix, linedefined, lastlinedefined } of the functions this module may sit on
local UPDATE_OWNERS = {
   { 'stonehearth/services/client/sky_renderer/sky_renderer_service.lua', 347, 393 },
}
local UPDATE_WRAPPERS = { 'aoc/patches/v110_client.lua', 'aoc/patches/v447_lowqwater.lua' }
local ANGLES_OWNER = { 'stonehearth/services/client/sky_renderer/sky_renderer_service.lua', 678, 680 }

local function _src(fn)
   local d = debug.getinfo(fn, 'S')
   local s = tostring(d.source or '')
   if s:sub(1, 1) == '@' then s = s:sub(2) end
   return s:gsub('\\', '/'):lower(), d.linedefined, d.lastlinedefined
end

local function _ends(s, suffix)
   return s:sub(-#suffix) == suffix
end

-- Overridable seam for the offline test.
V._env = {
   set_vec4 = function(name, x, y, z, w)
      _radiant.renderer.set_global_uniform_vec4(name, x, y, z, w)
   end,
   -- V-1274: mixed = the uniforms hold the sum of the sun and the moon. The module is looked up once: this runs on
   -- every sky update, and require resolves the mod through env.lua on every call.
   water_pass = function(mixed)
      local W = V._v1274
      if W == nil then
         W = require('patches.v1274_waterpass')   -- not a tail call: env.lua resolves the mod from this frame
         V._v1274 = W
      end
      W.sky(mixed)
   end,
}

-- The direction a sky light travels, from the rotation the game gives its node with set_transform(0,0,0, x,y,z, 1,1,1)
-- (sky_renderer_service.lua:678-680). The engine's rotation order is Y*X*Z and a light shines along its node's
-- negative Z axis, so the direction is Ry*Rx*(0,0,-1): straight down at (-90, 90), along the ground at (0, y).
function V._dir(ax, ay)
   local a, b = math.rad(ax), math.rad(ay)
   return -math.cos(a) * math.sin(b), math.sin(a), -math.cos(a) * math.cos(b)
end

function V._is_firstparty_set(celestials)
   local n, sun, moon = 0, false, false
   for _, o in pairs(celestials) do
      n = n + 1
      if o.name == 'sun' then sun = true elseif o.name == 'moon' then moon = true end
   end
   return n == 2 and sun and moon
end

local function _receipt()
   if V._cell_active or _c.delivered ~= 0 then return end
   _c.delivered = 1
   pcall(function() log:always('V1001 DELIVERED #1 the water was lit by the sun and the moon together') end)
end

-- What the shader gets for the current sky state. Returns the mix flag (1 = the sum, 0 = the game's own formula).
function V._publish(sky)
   _c.updates = _c.updates + 1
   local cs = sky._celestials
   local out, active, complete = {}, 0, true
   if _fix and sky.sky_gradient and type(cs) == 'table' and V._is_firstparty_set(cs) then
      for _, o in pairs(cs) do
         local w, dx, dy, dz = 0, 0, -1, 0
         if type(o.importance) == 'number' and o.importance > 0 and o.node ~= nil then
            if o._aoc_v1001_ax == nil then
               complete = false
            else
               local c = o.node:get_ambient_color()
               w = math.sqrt(c.x * c.x + c.y * c.y + c.z * c.z)
               dx, dy, dz = V._dir(o._aoc_v1001_ax, o._aoc_v1001_ay)
               active = active + 1
            end
         end
         out[o.name] = { dx, dy, dz, w }
      end
   else
      complete = false
   end
   if not complete then
      V._env.set_vec4('aocWaterMix', 0, 0, 0, 0)
      _c.stock = _c.stock + 1
      return 0
   end
   V._env.set_vec4('aocWaterSun', out.sun[1], out.sun[2], out.sun[3], out.sun[4])
   V._env.set_vec4('aocWaterMoon', out.moon[1], out.moon[2], out.moon[3], out.moon[4])
   V._env.set_vec4('aocWaterMix', 1, 0, 0, 0)
   _c.mixed = _c.mixed + 1
   if active >= 2 then
      _c.both = _c.both + 1
      _receipt()
   end
   return 1
end

-- pass-through: remembers the angles the game applies to a sky light
function V._wrap_angles(orig)
   return function(self, light, x, y, z)
      if type(light) == 'table' then
         light._aoc_v1001_ax, light._aoc_v1001_ay = x, y
      end
      return orig(self, light, x, y, z)
   end
end

-- outermost on _update; false from below = V-110's frame gate skipped the recomputation, nothing changed
function V._wrap_update(orig)
   return function(self, seconds)
      local r = orig(self, seconds)
      if r == false then return r end
      local ok, mix = pcall(V._publish, self)
      if not ok then
         _c.faults = _c.faults + 1
         pcall(V._env.set_vec4, 'aocWaterMix', 0, 0, 0, 0)
      end
      -- V-1274: the water is drawn in one pass only while the uniforms hold the sum (the same call, so the stage
      -- and the mix can never disagree for a frame)
      pcall(V._env.water_pass, ok and mix == 1)
      return r
   end
end

function V._set_fix(on) _fix = on and true or false end

local function _install()
   local Sky = radiant.mods.require(SKY_PATH)
   assert(type(Sky) == 'table', 'SkyRenderer missing')
   assert(rawget(Sky, '_aoc_v1001') == nil, 'already patched')
   local upd, ang = Sky._update, Sky._light_angles
   assert(type(upd) == 'function' and type(ang) == 'function', '_update or _light_angles missing')
   local s, a, b = _src(upd)
   local owner = nil
   for _, o in ipairs(UPDATE_OWNERS) do
      if _ends(s, o[1]) and a == o[2] and b == o[3] then owner = 'stock' end
   end
   for _, f in ipairs(UPDATE_WRAPPERS) do
      if _ends(s, f) then owner = f:match('([%w_]+)%.lua$') end
   end
   assert(owner, '_update foreign: ' .. s .. ':' .. tostring(a) .. '-' .. tostring(b))
   local s2, a2, b2 = _src(ang)
   assert(_ends(s2, ANGLES_OWNER[1]) and a2 == ANGLES_OWNER[2] and b2 == ANGLES_OWNER[3],
      '_light_angles foreign: ' .. s2 .. ':' .. tostring(a2) .. '-' .. tostring(b2))
   Sky._aoc_v1001 = true
   Sky._light_angles = V._wrap_angles(ang)
   Sky._update = V._wrap_update(upd)
   return owner
end

function V.install(ctx)
   if _installed or ctx ~= 'client' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v1001_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v1001_fix', true) == false then
      log:always('PATCH v1001_fix SKIPPED (kill switch mods.aoc.v1001_fix=false)')
      return
   end
   _fix = true
   local ok, r = pcall(_install)
   if not ok then _fix = false end
   log:always('PATCH v1001_fix %s', ok and ('INSTALLED (water lit by the sun and the moon together at dawn and dusk instead of the light drawn last; over '
      .. tostring(r) .. '; client-local)') or ('SKIPPED err=' .. tostring(r)))
   if ok then pcall(function() require('lib.perf_counters').register('v1001', _c) end) end
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 35d10d3f
