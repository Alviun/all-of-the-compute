--[[
   V-233 temporal camera leg (harness only; client endpoint aoc:v233_camera, gated by mods.aoc.drive_rpc). G-976 asks
   for the same camera history in S and B: the lab puts the client camera at an exact position and look-at point and
   freezes camera movement (enable_camera_movement(false): no controller, edge scroll or input moves it) before each
   capture.
     get                    the current camera, unchanged
     set {pos, look}        exact integer position and look-at point, then movement frozen
     release                movement enabled again
     ui_mode {mode}         stonehearth.renderer:set_ui_mode(mode) ('build' enables BuildingFilter/Buildings)
   The reply carries the camera's actual position and orientation read back after the command.
]]

local Point3 = _radiant.csg.Point3
local V233CameraCallHandler = class()

function V233CameraCallHandler:v233_camera(session, response, cmd, arg)
   if radiant.util.get_config('drive_rpc', false) ~= true then
      response:reject({ error = 'drive_rpc gate off' })
      return
   end
   local out = { ok_n = 0, cmd = tostring(cmd), pos = '', orient = '', err = '' }
   local ok, err = pcall(function()
      local cam = stonehearth.camera
      if cmd == 'set' then
         cam:set_position(Point3(arg.pos.x, arg.pos.y, arg.pos.z))
         cam:look_at(Point3(arg.look.x, arg.look.y, arg.look.z))
         cam:enable_camera_movement(false)
      elseif cmd == 'release' then
         cam:enable_camera_movement(true)
      elseif cmd == 'ui_mode' then
         -- the building service turns the BuildingFilter and Buildings pipeline stages on in 'build' (G-978 carrier)
         stonehearth.renderer:set_ui_mode(tostring(arg.mode))
         out.ui_mode = stonehearth.renderer:get_ui_mode()
      elseif cmd ~= 'get' then
         error('unknown command ' .. tostring(cmd))
      end
      local p = cam:get_position()
      out.pos = string.format('%.4f,%.4f,%.4f', p.x, p.y, p.z)
      out.ok_n = 1
      -- the orientation readback is informative only; a binding without x/y/z/w fields must not fail the command
      local okq, s = pcall(function()
         local q = cam:get_orientation()
         return string.format('%.6f,%.6f,%.6f,%.6f', q.x, q.y, q.z, q.w)
      end)
      out.orient = okq and s or ('? ' .. tostring(s))
   end)
   if not ok then
      out.err = tostring(err)
   end
   response:resolve(out)
end

return V233CameraCallHandler
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file b91ca695
