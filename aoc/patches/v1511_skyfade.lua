--[[
   V-1511 The shadows turn round in one frame at dusk and dawn (Alviun 2026-12-01, a player's video at sunset). The game
   lets only the brightest sky light cast shadows (sky_renderer_service.lua:463-466 switches every light's shadows off,
   :377-379 on again for the most important one), and calendar/sky_settings.json fades the sun out as the moon fades in
   over half an hour, so at the crossing (21:45 and 05:15 with the game's calendar) the shadows jump from the sun's side
   to the moon's. Default on, with no Advanced Settings row (Alviun 2026-12-02: no setting needed); the kill switch
   mods.aoc.v1511_fix=false is for diagnosis (client-local; acts at once through lib.live_switch).

   After every sky update this module compares the two lights as the game ranks them (importance = the largest colour
   channel, -1 for a dark light, which counts as 0): d = |sun - moon| / max(sun, moon) is 1 while one of them is dark
   and 0 at the crossing. The share of AOC's sun shadow taken away is 1 - smoothstep(0, D, d): the shadow fades out over
   the minutes before the swap and in again from the other light after it. Weather scales both lights alike, so d is
   the same under a cloudy sky (V-1505: a brightness rule made cloudy shadows light). patches/v1003_hshadow.lua sends
   the share as aocItemWin.w and aoc_sun_wlighting.shader scales its strength by 1 - w; 0 changes nothing.

   Only with exactly the game's pair named sun and moon; any other sky (a mod's third light, one light) sends 0. The
   game's own shadow maps (AOC shadows off) keep the jump.
]]

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1511'))
local _installed = false
local _fix = false
local _c = { updates = 0, faded = 0, faults = 0, delivered = 0 }
V.counters = _c
V._cell_active = false
V.D = 0.5

local SKY_PATH = 'stonehearth.services.client.sky_renderer.sky_renderer_service'
-- { source suffix, linedefined, lastlinedefined } of the stock body
local UPDATE_STOCK = { 'stonehearth/services/client/sky_renderer/sky_renderer_service.lua', 347, 393 }
-- AOC modules that may already sit on SkyRenderer._update when this one installs (aoc_client.lua's order)
local UPDATE_WRAPPERS = {
   'aoc/patches/v570_client_wins.lua', 'aoc/patches/v110_client.lua', 'aoc/patches/v447_lowqwater.lua',
   'aoc/patches/v1001_watermix.lua', 'aoc/patches/v1113_honeylight.lua',
}

local function _src(fn)
   local d = debug.getinfo(fn, 'S')
   local s = tostring(d.source or '')
   if s:sub(1, 1) == '@' then s = s:sub(2) end
   return s:gsub('\\', '/'):lower(), d.linedefined, d.lastlinedefined
end

local function _ends(s, suffix)
   return s:sub(-#suffix) == suffix
end

-- Overridable seam for the offline test. V-1003 is looked up once per VM (D4: a require on every frame went through
-- env.lua's module lookup); set_sky_cut is still read from it on every call.
local _hshadow = nil
V._env = {
   set_cut = function(c)
      local m = _hshadow
      if m == nil then
         m = require('patches.v1003_hshadow')
         _hshadow = m
      end
      m.set_sky_cut(c)
   end,
}

local function _imp(o)
   local v = o.importance
   if type(v) ~= 'number' or v ~= v then return nil end
   return math.max(v, 0)
end

-- The share of the sun shadow to take away for this sky state.
function V.cut(celestials)
   if type(celestials) ~= 'table' then return 0 end
   local sun, moon, n = nil, nil, 0
   for _, o in pairs(celestials) do
      n = n + 1
      if type(o) == 'table' then
         if o.name == 'sun' then sun = _imp(o) elseif o.name == 'moon' then moon = _imp(o) end
      end
   end
   if n ~= 2 or not sun or not moon then return 0 end
   local hi = math.max(sun, moon)
   if not (hi > 0 and hi < math.huge) then return 0 end
   local t = math.min(1, math.abs(sun - moon) / hi / V.D)
   return 1 - t * t * (3 - 2 * t)
end

local function _receipt(c)
   if V._cell_active or _c.delivered ~= 0 then return end
   _c.delivered = 1
   pcall(function()
      log:always('V1511 DELIVERED #1 the sun shadow faded while the sun and the moon swapped (share %.2f)', c)
   end)
end

function V._publish(sky)
   _c.updates = _c.updates + 1
   local c = 0
   if sky.sky_gradient then c = V.cut(sky._celestials) end
   if c > 0 then
      _c.faded = _c.faded + 1
      if c >= 0.5 then _receipt(c) end
   end
   V._env.set_cut(c)
   return c
end

-- outermost on _update; false from below = V-110's frame gate skipped the recomputation, nothing changed
function V._wrap_update(orig)
   return function(self, seconds)
      local r = orig(self, seconds)
      if r == false or not _fix then return r end
      if not pcall(V._publish, self) then
         _c.faults = _c.faults + 1
         pcall(V._env.set_cut, 0)
      end
      return r
   end
end

function V._set_fix(on)
   _fix = on and true or false
   if not _fix then pcall(V._env.set_cut, 0) end
end

function V.state()
   return { on = _fix and 1 or 0, updates = _c.updates, faded = _c.faded, faults = _c.faults }
end

function V._install(Sky)
   assert(type(Sky) == 'table', 'SkyRenderer missing')
   assert(rawget(Sky, '_aoc_v1511') == nil, 'already patched')
   local upd = Sky._update
   assert(type(upd) == 'function', '_update missing')
   local s, a, b = _src(upd)
   local owner = nil
   if _ends(s, UPDATE_STOCK[1]) and a == UPDATE_STOCK[2] and b == UPDATE_STOCK[3] then owner = 'stock' end
   for _, f in ipairs(UPDATE_WRAPPERS) do
      if _ends(s, f) then owner = f:match('([%w_]+)%.lua$') end
   end
   assert(owner, '_update foreign: ' .. s .. ':' .. tostring(a) .. '-' .. tostring(b))
   Sky._aoc_v1511 = true
   Sky._update = V._wrap_update(upd)
   return owner
end

function V.install(ctx)
   if _installed or ctx ~= 'client' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v1511_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v1511_fix', true) == false then
      log:always('PATCH v1511_fix SKIPPED (kill switch mods.aoc.v1511_fix=false)')
      return
   end
   local ok, r = pcall(function() return V._install(radiant.mods.require(SKY_PATH)) end)
   _fix = ok
   log:always('PATCH v1511_fix %s', ok and ('INSTALLED (the sun shadow fades out and in while the sun and the moon swap; over '
      .. tostring(r) .. '; client-local)') or ('SKIPPED err=' .. tostring(r)))
   if ok then
      pcall(function() require('lib.perf_counters').register('v1511', _c) end)
      pcall(function() require('lib.live_switch').register('v1511_fix', true, V._set_fix) end)
   end
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file eac9e124
