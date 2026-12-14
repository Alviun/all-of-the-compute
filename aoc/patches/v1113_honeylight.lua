--[[
   V-1113 Honey follows the sky's light: ACE's honey is drawn with the glass material, whose colour pass shades it with
   a fixed pretend light, so it is as bright at midnight as at noon (default on since Alviun judged the before/after
   pictures 2026-11-19: kill switch mods.aoc.v1113_fix=false; client-local; needs AOC's material row for the honey's three
   colours and data/hshadow/aoc_honey.shader).

   The honey's colour pass (context BLUEPRINTS_COLOR_PASS) is a plain DrawGeometry in the Translucent stage of both
   pipelines, outside every light loop: the engine uploads lightColor and lightAmbientColor only for a light loop's
   current light, so no shader there is handed the scene's light. What it can read is an engine global, as the game's
   own shader in that pass reads global_desaturate_multiplier. After every sky update this module publishes
   aocHoneyLight: rgb = colour plus ambient colour summed over the ACTIVE sky lights, taken from the light nodes after
   the game set them (weather transitions included), w = 1. That sum is what the game's lighting gives an unshadowed
   face turned straight at each light. AOC's honey shader multiplies the honey by it, capped at 1 per channel, on top
   of the pretend light's shading: in full daylight the honey is exactly as before, and it dims and takes the light's
   tint with the sky. No shadow and no lamp light reaches the honey.

   The material row is static data and is there with the switch off too; the switch is this module. With it off, with
   AOC's Lua not running, before the sky exists or with no active sky light, aocHoneyLight.w is 0 and the shader runs
   the game's own formula unchanged.
]]

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1113'))
local _installed = false
local _fix = false
local _c = { updates = 0, lit = 0, stock = 0, faults = 0, delivered = 0 }
V.counters = _c
V._cell_active = false

local SKY_PATH = 'stonehearth.services.client.sky_renderer.sky_renderer_service'
-- { source suffix, linedefined, lastlinedefined } of the stock body
local UPDATE_STOCK = { 'stonehearth/services/client/sky_renderer/sky_renderer_service.lua', 347, 393 }
-- AOC modules that may already sit on SkyRenderer._update when this one installs (aoc_client.lua's order)
local UPDATE_WRAPPERS = {
   'aoc/patches/v570_client_wins.lua', 'aoc/patches/v110_client.lua', 'aoc/patches/v447_lowqwater.lua',
   'aoc/patches/v1001_watermix.lua',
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

-- Overridable seam for the offline test.
V._env = {
   set_vec4 = function(name, x, y, z, w)
      _radiant.renderer.set_global_uniform_vec4(name, x, y, z, w)
   end,
}

local function _finite(v)
   return type(v) == 'number' and v == v and v ~= math.huge and v ~= -math.huge
end

-- Colour plus ambient colour over the active sky lights; nil when no light is active or a value is not a number.
function V._level(celestials)
   local r, g, b, n = 0, 0, 0, 0
   for _, o in pairs(celestials) do
      if type(o) == 'table' and type(o.importance) == 'number' and o.importance > 0 and o.node ~= nil then
         local c, a = o.node:get_color(), o.node:get_ambient_color()
         if not (_finite(c.x) and _finite(c.y) and _finite(c.z) and _finite(a.x) and _finite(a.y) and _finite(a.z)) then
            return nil
         end
         r = r + math.max(c.x, 0) + math.max(a.x, 0)
         g = g + math.max(c.y, 0) + math.max(a.y, 0)
         b = b + math.max(c.z, 0) + math.max(a.z, 0)
         n = n + 1
      end
   end
   if n == 0 then return nil end
   return r, g, b
end

local function _receipt(r, g, b)
   if V._cell_active or _c.delivered ~= 0 then return end
   _c.delivered = 1
   pcall(function()
      log:always('V1113 DELIVERED #1 the honey shader was handed a sky light below full daylight (%.2f %.2f %.2f)', r, g, b)
   end)
end

-- What the shader gets for the current sky state. Returns the flag (1 = the sky's light, 0 = the game's own formula).
function V._publish(sky)
   _c.updates = _c.updates + 1
   local r, g, b = nil, nil, nil
   if _fix and sky.sky_gradient and type(sky._celestials) == 'table' then
      r, g, b = V._level(sky._celestials)
   end
   if r == nil then
      V._env.set_vec4('aocHoneyLight', 0, 0, 0, 0)
      _c.stock = _c.stock + 1
      return 0
   end
   V._env.set_vec4('aocHoneyLight', r, g, b, 1)
   _c.lit = _c.lit + 1
   if r < 1 or g < 1 or b < 1 then _receipt(r, g, b) end
   return 1
end

-- outermost on _update; false from below = V-110's frame gate skipped the recomputation, nothing changed
function V._wrap_update(orig)
   return function(self, seconds)
      local r = orig(self, seconds)
      if r == false then return r end
      local ok = pcall(V._publish, self)
      if not ok then
         _c.faults = _c.faults + 1
         pcall(V._env.set_vec4, 'aocHoneyLight', 0, 0, 0, 0)
      end
      return r
   end
end

function V._set_fix(on) _fix = on and true or false end
function V.state()
   return { on = _fix and 1 or 0, updates = _c.updates, lit = _c.lit, stock = _c.stock, faults = _c.faults }
end

function V._install(Sky)
   assert(type(Sky) == 'table', 'SkyRenderer missing')
   assert(rawget(Sky, '_aoc_v1113') == nil, 'already patched')
   local upd = Sky._update
   assert(type(upd) == 'function', '_update missing')
   local s, a, b = _src(upd)
   local owner = nil
   if _ends(s, UPDATE_STOCK[1]) and a == UPDATE_STOCK[2] and b == UPDATE_STOCK[3] then owner = 'stock' end
   for _, f in ipairs(UPDATE_WRAPPERS) do
      if _ends(s, f) then owner = f:match('([%w_]+)%.lua$') end
   end
   assert(owner, '_update foreign: ' .. s .. ':' .. tostring(a) .. '-' .. tostring(b))
   Sky._aoc_v1113 = true
   Sky._update = V._wrap_update(upd)
   return owner
end

-- Every path that leaves the fix off hands the shader the game's formula again: whether an engine global outlives
-- the Lua state that set it (a second load in one process, the switch changed in between) is not known.
local function _stock_look()
   pcall(V._env.set_vec4, 'aocHoneyLight', 0, 0, 0, 0)
end

function V.install(ctx)
   if _installed or ctx ~= 'client' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      _stock_look()
      log:always('PATCH v1113_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v1113_fix', true) == false then
      _stock_look()
      log:always('PATCH v1113_fix SKIPPED (kill switch mods.aoc.v1113_fix=false)')
      return
   end
   local ok, r = pcall(function() return V._install(radiant.mods.require(SKY_PATH)) end)
   _fix = ok
   if not ok then _stock_look() end
   log:always('PATCH v1113_fix %s', ok and ('INSTALLED (honey dims and takes the tint of the sky light instead of staying at full brightness; over '
      .. tostring(r) .. '; client-local)') or ('SKIPPED err=' .. tostring(r)))
   if ok then pcall(function() require('lib.perf_counters').register('v1113', _c) end) end
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 83e12e63
