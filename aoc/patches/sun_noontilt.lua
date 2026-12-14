--[[
   The sun and the moon pass a little beside the zenith instead of through it (gate sun_noon_tilt, default on;
   mods.aoc.sun_noon_tilt=false keeps the game's own path; mods.aoc.sun_noon_tilt_deg sets the angle, default 12;
   client). No finding id: shadow work.

   The game turns a sky light with one angle (sky_renderer_service.lua:424-452, :678-680): yaw fixed at 90, pitch
   from 0 at the horizon through -90 at midday (14:00) to -180. At midday the light shines straight down, and for
   about twenty game minutes around it every shadow lies under the thing that casts it: the shadows are gone (a
   player's report, twice; the game's own shadow maps and AOC's do the same, because both follow the light).

   Here the direction the light travels gets a sideways push that is full within 20 degrees of straight down and
   fades out by 45 degrees: at midday the light stands sun_noon_tilt_deg from the vertical and the short shadows
   swing round the foot of what casts them instead of vanishing and reappearing on the other side. More than 45
   degrees from the vertical (before about 10:00 and after about 18:00 for the sun) the angles are passed on
   untouched. The push is perpendicular to the plane the light moves in, taken from its yaw, so any sky that moves
   its lights the game's way is covered; a light with a roll is left alone.

   The new direction is handed down as angles in the game's own form (pitch past -90 in the afternoon, as the game
   gives it), so the wrappers below (V-1001's record of the applied angles, then the game's set_transform) see one
   consistent light: lighting, the game's shadows, AOC's shadows and the water all follow it.
]]

local T = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('noontilt'))
local _installed = false
local _on = false
local _c = { calls = 0, tilted = 0, passed = 0, faults = 0 }
T.counters = _c
T.FULL_DEG = 20      -- within this angle of the vertical the push is whole
T.END_DEG = 45       -- beyond this angle the game's angles are passed on
T.MAX_DEG = 3600     -- an angle beyond ten turns is not a sky's: passed on
T.tilt_deg = 12

local SKY_PATH = 'stonehearth.services.client.sky_renderer.sky_renderer_service'
local ANGLES_STOCK = { 'stonehearth/services/client/sky_renderer/sky_renderer_service.lua', 678, 680 }

local rad, deg = math.rad, math.deg
local sin, cos, sqrt, acos, asin, atan2 = math.sin, math.cos, math.sqrt, math.acos, math.asin, math.atan2

-- The direction a sky light travels for the game's angles: Ry*Rx*(0,0,-1) (see v1001_watermix.lua).
function T.dir(ax, ay)
   local a, b = rad(ax), rad(ay)
   return -cos(a) * sin(b), sin(a), -cos(a) * cos(b)
end

local function _weight(alpha_deg)
   if alpha_deg <= T.FULL_DEG then return 1 end
   if alpha_deg >= T.END_DEG then return 0 end
   local u = (T.END_DEG - alpha_deg) / (T.END_DEG - T.FULL_DEG)
   return u * u * (3 - 2 * u)
end

-- The angles to apply for the game's (ax, ay, az). Returns them unchanged outside the window.
function T.angles(ax, ay, az)
   if type(ax) ~= 'number' or type(ay) ~= 'number' or ax ~= ax or ay ~= ay then return ax, ay, az, false end
   if az ~= nil and az ~= 0 then return ax, ay, az, false end
   -- an unbounded or non-finite angle would never leave the folding loops below
   if ax < -T.MAX_DEG or ax > T.MAX_DEG or ay < -T.MAX_DEG or ay > T.MAX_DEG then return ax, ay, az, false end
   local dx, dy, dz = T.dir(ax, ay)
   if dy >= 0 then return ax, ay, az, false end                 -- at or below the horizon
   local alpha = deg(acos(math.min(1, -dy)))                    -- angle from straight down
   local w = _weight(alpha)
   if w <= 0 then return ax, ay, az, false end
   -- horizontal unit vector perpendicular to the plane the light moves in (its yaw)
   local b = rad(ay)
   local k = math.tan(rad(T.tilt_deg)) * w
   local nx, ny, nz = dx + k * cos(b), dy, dz - k * sin(b)
   local n = sqrt(nx * nx + ny * ny + nz * nz)
   nx, ny, nz = nx / n, ny / n, nz / n
   local a2 = deg(asin(math.max(-1, math.min(1, ny))))          -- -90 .. 0
   local b2 = deg(atan2(-nx, -nz))
   -- the game's own form after midday: pitch past -90 with the yaw turned half a circle (the same direction)
   local folded = ax
   while folded <= -180 do folded = folded + 360 end
   while folded > 180 do folded = folded - 360 end
   if folded < -90 then
      a2, b2 = -180 - a2, b2 + 180
   end
   -- keep the yaw near the game's own so the angles stay continuous at the window's edge
   while b2 - ay > 180 do b2 = b2 - 360 end
   while b2 - ay < -180 do b2 = b2 + 360 end
   return a2, b2, az, true
end

function T._wrap(prev)
   return function(self, light, x, y, z)
      _c.calls = _c.calls + 1
      if _on then
         local ok, x2, y2, z2, tilted = pcall(T.angles, x, y, z)
         if ok then
            if tilted then
               _c.tilted = _c.tilted + 1
               return prev(self, light, x2, y2, z2)
            end
            _c.passed = _c.passed + 1
         else
            _c.faults = _c.faults + 1
         end
      end
      return prev(self, light, x, y, z)
   end
end

local function _src(fn)
   local d = debug.getinfo(fn, 'S')
   return tostring(d.source or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower(), d
end

function T._install(Sky)
   assert(type(Sky) == 'table', 'SkyRenderer missing')
   assert(rawget(Sky, '_aoc_noontilt') == nil, 'already patched')
   local prev = Sky._light_angles
   assert(type(prev) == 'function', '_light_angles missing')
   local s, d = _src(prev)
   local stock = s:sub(-#ANGLES_STOCK[1]) == ANGLES_STOCK[1] and d.linedefined == ANGLES_STOCK[2] and d.lastlinedefined == ANGLES_STOCK[3]
   local owner = stock and 'stock' or (s:find('aoc/patches/', 1, true) and 'AOC') or nil
   assert(owner, '_light_angles is neither the stock body nor an AOC wrapper: ' .. s .. ':' .. tostring(d.linedefined))
   Sky._aoc_noontilt = true
   Sky._light_angles = T._wrap(prev)
   return owner
end

function T.set(on) _on = on and true or false end
function T.state() return { on = _on and 1 or 0, tilt_deg = T.tilt_deg, calls = _c.calls, tilted = _c.tilted, passed = _c.passed, faults = _c.faults } end
function T._reset()
   _installed, _on = false, false
   for k in pairs(_c) do _c[k] = 0 end
end

function T.install(ctx)
   if _installed or ctx ~= 'client' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH sun_noon_tilt SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('sun_noon_tilt', true) == false then
      log:always('PATCH sun_noon_tilt SKIPPED (kill switch mods.aoc.sun_noon_tilt=false)')
      return
   end
   local d = tonumber(radiant.util.get_config('sun_noon_tilt_deg', 12)) or 12
   T.tilt_deg = math.max(0, math.min(d, 30))
   local ok, owner = pcall(function() return T._install(radiant.mods.require(SKY_PATH)) end)
   if ok then _on = true end
   log:always('PATCH sun_noon_tilt %s', ok and (string.format('INSTALLED (the sun and the moon pass %d degrees beside the zenith, so midday shadows stay; angles by %s)', T.tilt_deg, tostring(owner)))
      or ('SKIPPED err=' .. tostring(owner)))
end

return T
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 9fec020e
