--[[
   V-1273 the Graphics settings page (ui/gfx_menu/aoc_gfx_menu.js), client endpoints.
     aoc:gfx_fov(degrees)   sets the main camera's field of view (30..90, steps of 5; the engine's own is 45 and it
                            puts 45 back at every Apply of the Graphics page and at every window resize, so the page
                            calls this again after both and when the game page loads)
     aoc:gfx_fov_state()    the value last set here (0 = never) and the angle the picture shows now
   Both answer { ok_n, fov, ray_deg }: ray_deg is the angle between the camera's forward direction and the ray
   through the point a quarter of the screen height below the top edge (11.7 at 45 degrees), measured, so a cell can
   see that the picture follows. Replies carry numbers and strings only (no Lua booleans, V-446).
]]

local GfxHandler = class()

local FOV_MIN, FOV_MAX, FOV_STEP = 30, 90, 5
local _last = 0

local function _ray_deg()
   local ok, deg = pcall(function()
      local cam = _radiant.renderer.get_camera()
      local f = cam:get_forward()
      local w, h = _radiant.renderer.screen.get_width(), _radiant.renderer.screen.get_height()
      local d = _radiant.renderer.scene.get_screen_ray(w / 2, h / 4).direction
      local dot = math.abs(d.x * f.x + d.y * f.y + d.z * f.z)
         / (math.sqrt(d.x * d.x + d.y * d.y + d.z * d.z) * math.sqrt(f.x * f.x + f.y * f.y + f.z * f.z))
      return math.deg(math.acos(math.min(1, dot)))
   end)
   return (ok and type(deg) == 'number' and deg == deg) and deg or -1
end

function GfxHandler:gfx_fov(session, response, degrees)
   local v = tonumber(degrees)
   if not v or v ~= v then
      response:resolve({ ok_n = 0, fov = _last, ray_deg = -1, err = 'no value' })
      return
   end
   v = math.floor(v / FOV_STEP + 0.5) * FOV_STEP
   v = math.max(FOV_MIN, math.min(FOV_MAX, v))
   local ok, err = pcall(function() _radiant.renderer.get_camera():set_fov(v) end)
   if ok then
      _last = v
   end
   response:resolve({ ok_n = ok and 1 or 0, fov = v, ray_deg = _ray_deg(), err = (not ok) and tostring(err) or nil })
end

function GfxHandler:gfx_fov_state(session, response)
   response:resolve({ ok_n = 1, fov = _last, ray_deg = _ray_deg() })
end

return GfxHandler
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 98922ddd
