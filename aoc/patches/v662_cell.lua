--[[
   V-662 client cell (route aoc:drive_v662 via call_handlers/cell_dispatch_handler.lua, gated by mods.aoc.drive_rpc;
   harness only). sky loads the snow and chilly rain skies through the live SkyRenderer (stonehearth.sky_renderer, the
   method a weather change calls) and reads the sun's light at 17:00 and just before and after 20:00 with the live
   _find_value. Nothing is changed or applied.
]]

local CELL = {}

local function _sun(svc, sky, hour)
   local body = sky.celestials.sun
   if not body then local _, b = next(sky.celestials); body = b end
   local v = svc:_find_value(hour * 3600, body[1], { x = 0, y = 0, z = 0, w = 0 })
   return v.x
end

function CELL.sky()
   local svc = stonehearth.sky_renderer
   assert(svc, 'no client sky renderer')
   local SR = radiant.mods.require('stonehearth.services.client.sky_renderer.sky_renderer_service')
   local out = { live_is_class = (svc.load_sky_settings_json == SR.load_sky_settings_json) and 1 or 0,
      patched = (rawget(SR, '_aoc_v662') == true) and 1 or 0 }
   for key, uri in pairs({ snow = 'stonehearth:sky_settings:snow', rain = 'stonehearth_ace:sky_settings:rain:chilly' }) do
      local sky = svc:load_sky_settings_json(uri)
      local a, b, c = _sun(svc, sky, 17), _sun(svc, sky, 19.99), _sun(svc, sky, 20.01)
      out[key .. '_17'] = math.floor(a * 1000 + 0.5)
      out[key .. '_jump'] = math.floor(math.abs(b - c) * 1000 + 0.5)
   end
   return out
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v662_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file c9fce300
