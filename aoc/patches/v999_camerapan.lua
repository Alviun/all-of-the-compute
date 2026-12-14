--[[
   V-999 The camera skips its keyboard-pan vector math on frames without a pan key (gate v999_fix, default on; kill
   switch mods.aoc.v999_fix=false; client-local, so no MP gate).

   PlayerCameraController:_calculate_keyboard_pan (player_camera_controller.lua:504-555) runs every frame. Even when no
   pan or move key is held it reads the camera's left and forward vectors, normalizes one and scales all three to zero
   before storing their sum as the continuous delta.

   Fix: a replica of the pinned stock body that reads the camera height, the right mouse button and the six bindings in
   the same order and with the same results, and then, when all three scales are zero, stores a new zero vector and
   returns (stock's sum of three zero-scaled vectors is the same zero vector and it triggers no event). Otherwise the
   rest of the stock body runs unchanged, event included. Two differences remain: with a held key at camera height 0
   stock's zero delta carries -0 components where the fix stores +0 (numerically equal, the same position), and a
   camera basis that is not finite, which stock would carry into the delta as NaN, gives a fresh zero instead.
]]

local V999 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v999'))
local _installed = false
local _c = { idle = 0, panning = 0, delivered = 0 }
V999.counters = _c
V999._cell_active = false

local Point3 = _radiant.csg.Point3
local PIN = { 'stonehearth/services/client/camera/player_camera_controller.lua', 504, 555, '5d59a77d:1813' }

-- player_camera_controller.lua:504-555; the zero-scale branch returns early
function V999._calculate_keyboard_pan(self, bindings)
   local x_scale = 0
   local y_scale = 0
   local z_scale = 0
   local speed = stonehearth.camera:get_position().y

   if not _radiant.client.is_mouse_button_down(_radiant.client.MouseInput.MOUSE_BUTTON_2) then
      if bindings:is_action_active('cam:pan:left') then
         x_scale = -speed
      elseif bindings:is_action_active('cam:pan:right') then
         x_scale = speed
      end

      if bindings:is_action_active('cam:pan:fwrd') then
         y_scale = speed
      elseif bindings:is_action_active('cam:pan:back') then
         y_scale = -speed
      end

      if bindings:is_action_active('cam:move:up') then
         z_scale = speed
      elseif bindings:is_action_active('cam:move:down') then
         z_scale = -speed
      end
   end

   if x_scale == 0 and y_scale == 0 and z_scale == 0 then
      _c.idle = _c.idle + 1
      self._continuous_delta = Point3(0, 0, 0)
      return
   end
   _c.panning = _c.panning + 1

   local world_up = Point3(0, 1, 0)
   local left = stonehearth.camera:get_left()
   local forward = stonehearth.camera:get_forward()
   forward.y = 0

   left:scale(x_scale)

   forward:normalize()
   forward:scale(y_scale)

   world_up:scale(z_scale)

   self._continuous_delta = forward + left + world_up

   radiant.events.trigger_async(stonehearth.camera, 'stonehearth:camera:update', {
      pan = true,
      orbit = false,
      zoom = false,
   })
end

function V999._install(PCC, body_hash)
   assert(type(PCC) == 'table', 'PlayerCameraController missing')
   assert(rawget(PCC, '_aoc_v999') == nil, 'already patched')
   local orig = rawget(PCC, '_calculate_keyboard_pan')
   assert(type(orig) == 'function', '_calculate_keyboard_pan missing')
   local d = debug.getinfo(orig, 'S')
   local src = tostring(d.source or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   assert(src:sub(-#PIN[1]) == PIN[1] and d.linedefined == PIN[2] and d.lastlinedefined == PIN[3],
      '_calculate_keyboard_pan drifted: ' .. src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   local h = body_hash and body_hash(orig)
   assert(h == PIN[4], '_calculate_keyboard_pan body differs: ' .. tostring(h) .. ' pinned ' .. PIN[4])
   local bindings = _radiant.client.get_binding_system()
   assert(bindings and type(bindings.is_action_active) == 'function', 'binding system missing')
   rawset(PCC, '_aoc_v999', true)
   rawset(PCC, '_calculate_keyboard_pan', function(self)
      return V999._calculate_keyboard_pan(self, bindings)
   end)
end

function V999.install(ctx)
   if _installed or ctx ~= 'client' then return end
   _installed = true
   if radiant.util.get_config('v999_fix', true) == false then
      log:always('PATCH v999_fix SKIPPED (kill switch mods.aoc.v999_fix=false)')
      return
   end
   local ok, err = pcall(function()
      V999._install(radiant.mods.require('stonehearth.services.client.camera.player_camera_controller'),
         require('patches.thought_icon_guard').body_hash)
   end)
   if ok then pcall(function() require('lib.perf_counters').register('v999', _c) end) end
   log:always('PATCH v999_fix %s', ok and 'INSTALLED (no keyboard-pan vector math on frames without a pan key)'
      or ('SKIPPED err=' .. tostring(err)))
end

return V999
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 4840bd55
