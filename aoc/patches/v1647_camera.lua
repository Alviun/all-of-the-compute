--[[
   V-1647 Camera settings (camera_low_angle: normal | lower | ground, camera_invert: normal | up | both, both default
   normal; camera_edge_scroll, default off; kill switch mods.aoc.v1647_fix=false; client).

   The game's PlayerCameraController (services/client/camera/player_camera_controller.lua) has fixed values here. The
   settings work on the game's own functions:
     _orbit                    the lowest angle is its fifth argument (80 degrees from straight down in the game, 85 and
                               89 here)
     _calculate_zoom           the nearest it zooms in to what the pointer is on (15 blocks in the game, 7 and 3 here)
     _calculate_orbit          the mouse only: its tilt, or tilt and turn, change sign in _orbit
   The game never asks where the ground is, which shows once the camera can come down to it. With lower or ground:
     update                    the camera stays FLOOR blocks over the ground or the water. Up to FOLLOW blocks over it
                               follows the ground up and down, but passes over a hole (a mine) more than DEEP deep until
                               it has gone HOLE; higher up it keeps its height and only rises over a hill. It looks out
                               for the ground ahead only while it moves, so one can zoom down into a narrow shaft. In
                               the open under an overhang (a cave, a room in a mountain) the floor there counts.
                               A height the player gives (zoom, turn, keys, a jump) is the new one. Off while the slice
                               or x-ray view is on (there the player looks into the earth) and off the map
     _calculate_keyboard_pan   slower near the ground; _drag likewise (a pointer near the horizon asks for hundreds of
                               blocks at once)
     _orbit                    the game turns the camera's place around a point and looks at it; near the ground that place
                               would be in the ground. Here the view turns, the place follows around a point ahead, and
                               where the ground stops the place the view goes on. The same result higher up
     _get_orbit_target         along the ground the middle of the picture is far away or in the sky; the point ahead is
                               no farther off than the game's own lowest angle gives from the same height
   camera_edge_scroll moves the camera while the pointer is at the picture's edge, at the speed of the game's own keys and
   only when none of them moves it (the game has a gutter_size of -1 for this, never used). The engine gives no event when
   the pointer leaves a window and keeps its last place (V-1289), so the movement ends EDGE_REST after the last move.
   From SLOW_FROM blocks over the ground and within the game's own angles the keys, the drag and the turn are the game's.
   At normal every function returns exactly what the game's did. The settings are read when the game starts and when they
   are saved (ACE's event), not every frame.
]]

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1647'))
local _installed = false
local _c = { edges = 0, reads = 0, faults = 0, delivered = 0, lifts = 0 }
V.counters = _c
V._cell_active = false
V.low, V.close, V.flip_x, V.flip_y, V.edge, V.floor = false, false, false, false, false, true
V.EDGE_PX, V.EDGE_REST = 2, 8000   -- picture points from the edge; real ms
V.FLOOR, V.FOLLOW, V.AHEAD = 2, 8, { 4, 8 }  -- blocks: least height, highest that follows the ground, look-out for a hill
V.NEAR = 12                                 -- blocks: the point ahead that the view turns around at the ground
V.DEEP, V.HOLE = 12, 32                     -- blocks: a drop deeper than the land's own steps; its width
V.EASE, V.KEEP, V.FALL = 120, 500, 0.04     -- real ms: to take up a change of the ground; a height is read again; blocks down a ms
V.SLOW_FROM, V.SLOWEST, V.DRAG = 10, 0.25, 150  -- full speed from this height; share of it at the ground; blocks a second
V.LOW = { lower = { 85, 7 }, ground = { 89, 3 } }  -- degrees from straight down; blocks: the nearest zoom
V.HIGH, V.WIDE = 40, 8                         -- blocks: from this height over the ground a height holds for this many cells
V.INVERT = { up = 1, both = 2 }

V._deps = {
   setting = function(key) return radiant.util.get_global_config('mods.aoc.' .. key, 'normal') end,
   pointer = function()
      local p, s = _radiant.client.get_mouse_position(), _radiant.renderer.screen
      return p.x, p.y, s.get_width(), s.get_height()
   end,
   busy = function()   -- the right button turns the camera, the middle one drags it
      local c = _radiant.client
      return c.is_mouse_button_down(c.MouseInput.MOUSE_BUTTON_2) or c.is_mouse_button_down(c.MouseInput.MOUSE_BUTTON_3)
   end,
   now = function() return radiant.get_realtime() * 1000 end,
   point = function(x, y, z) return _radiant.csg.Point3(x, y, z) end,
   quat = function(axis, angle) return _radiant.csg.Quaternion(axis, angle) end,
   inside = function()   -- the slice and the x-ray view look into the earth
      local view = stonehearth.subterranean_view
      return view:get_clip_enabled() or view:get_xray_mode() ~= nil
   end,
   -- the ground for something at height y in a cell: under it when it is in the open, over it when it is in the rock (so
   -- a cellar under a street or a room over a cave does not count); with the water's surface, and the land alone. nil off the map
   ground = function(x, y, z)
      local Point3 = _radiant.csg.Point3
      local root = radiant.get_terrain_root(0)   -- the camera is there before the world is
      local terrain = root and root:is_valid() and root:get_component('terrain')
      if not terrain or terrain:is_empty() then return nil end
      if not radiant.terrain.in_bounds(Point3(x, 1000, z)) then return nil end
      local land = radiant.terrain.get_point_on_terrain(Point3(x, y, z)).y
      local level = land
      for _, e in pairs(radiant.terrain.get_entities_at_point(Point3(x, land, z))) do
         if e:get_uri() == 'stonehearth:terrain:water' then
            local water, at = e:get_component('stonehearth:water'), radiant.entities.get_world_grid_location(e)
            if water and at then level = math.max(level, at.y + (water:get_data().height or 0)) end
         end
      end
      return level, land
   end,
   roof = function(x, y, z)   -- is there land over it
      return radiant.terrain.get_point_on_terrain(_radiant.csg.Point3(x, 1000, z)).y > y
   end,
}

function V.read()
   _c.reads = _c.reads + 1
   local low = V.LOW[V._deps.setting('camera_low_angle')]
   V.low, V.close = low and low[1] or false, low and low[2] or false
   local inv = V.INVERT[V._deps.setting('camera_invert')]
   V.flip_y, V.flip_x = inv ~= nil, inv == 2
   V.edge = V._deps.setting('camera_edge_scroll') == true
   if (V.low or V.flip_y or V.edge) and _c.delivered == 0 and not V._cell_active then
      _c.delivered = 1
      log:always('V1647 DELIVERED #1 the player\'s camera settings are in use: lowest angle %s, inverted %s, screen edges %s',
         tostring(V.low or 'normal'), V.flip_x and 'both' or V.flip_y and 'up and down' or 'no', V.edge and 'on' or 'off')
   end
end

-- which way the pointer pushes: left/right and back/forward as -1, 0 or 1; nil when it does not
function V._edge()
   local x, y, w, h = V._deps.pointer()
   local now = V._deps.now()
   -- the first place read is not a movement: a pointer left outside the window would drive the camera off after a load
   if x ~= V._px or y ~= V._py then V._pt = V._px and now; V._px, V._py = x, y end
   if not (w > 0 and h > 0) or not V._pt or now - V._pt > V.EDGE_REST or V._deps.busy() then return nil end
   local side = x < V.EDGE_PX and -1 or x >= w - V.EDGE_PX and 1 or 0
   local ahead = y < V.EDGE_PX and 1 or y >= h - V.EDGE_PX and -1 or 0
   if side == 0 and ahead == 0 then return nil end
   return side, ahead
end

local function _edge_pan(self)
   local d = self._continuous_delta
   if not d or d.x ~= 0 or d.y ~= 0 or d.z ~= 0 then return end
   local side, ahead = V._edge()
   if not side then return end
   local cam = stonehearth.camera
   local speed = cam:get_position().y   -- as the game's own keys
   local left, forward = cam:get_left(), cam:get_forward()
   forward.y = 0
   forward:normalize()
   left:scale(side * speed)
   forward:scale(ahead * speed)
   self._continuous_delta = left + forward
   _c.edges = _c.edges + 1
   radiant.events.trigger_async(cam, 'stonehearth:camera:update', { pan = true, orbit = false, zoom = false })
end

-- the ground for a camera at x, y, z; slot: 1 where the camera goes, 2 where it is, 3 and 4 the look-out. An answer holds
-- KEEP for its cell (a few cells from HIGH over the ground) and for the heights that are as open, or as deep in the rock.
-- From a cave the rock is passed as the game does; the ground on top of it is not the camera's
function V._ground(s, slot, x, y, z)
   x, y, z = math.floor(x + 0.5), math.floor(y), math.floor(z + 0.5)
   local now, k = V._deps.now(), s[slot]
   local reach = k and k.y and y - k.y > V.HIGH and V.WIDE or 0
   if not k or now - k.t >= V.KEEP or y < k.lo or y > k.hi or math.abs(x - k.x) > reach or math.abs(z - k.z) > reach then
      local level, land = V._deps.ground(x, y, z)
      k = { x = x, z = z, t = now, y = level, rock = level ~= nil and land > y,
            lo = level and math.min(y, land) or -math.huge, hi = level and math.max(y, land - 1) or math.huge }
      s[slot] = k
   end
   if slot == 1 and not k.rock then s.open = k end
   local o = k.rock and s.open
   if o and o.y then
      if o.roof == nil then o.roof = V._deps.roof(o.x, o.hi, o.z) end
      if o.roof then return o.y end
   end
   return k.y
end

-- the share of the game's speed at this height over the ground
local function _pace(s)
   return V.SLOWEST + (1 - V.SLOWEST) * math.min(1, math.max(0, s.clear / V.SLOW_FROM))
end

-- after the game's own step from `was`: the height the camera goes to (self.position) and the place it has this frame
local function _over_ground(self, s, ft, was, at)
   local p = self.position
   local mx, mz = p.x - was.x, p.z - was.z
   local step = math.sqrt(mx * mx + mz * mz)
   local jump = step > 30   -- the camera is put somewhere else (home, a notice, a hearthling)
   if jump then s.open = nil end
   local here = not V._deps.inside() and V._ground(s, 1, p.x, p.y, p.z)
   if not here then
      s.y, s.clear, s.need, s.open = nil, nil, nil, nil
      return at
   end
   -- a drag writes the height it began at every frame; every other difference is the player's
   if not s.y or jump or (not self._dragging and math.abs(p.y - s.y) > 0.001) then
      s.base, s.g, s.to, s.own, s.hole = p.y, here, here, math.max(V.FLOOR, p.y - here), 0
   else
      local g = here
      if step > 0.0001 then
         for i, ahead in ipairs(V.AHEAD) do
            g = math.max(g, V._ground(s, 2 + i, p.x + mx / step * ahead, p.y, p.z + mz / step * ahead) or g)
         end
         local deep = s.own <= V.FOLLOW and g < s.to - V.DEEP
         s.hole = deep and s.hole + step or 0
         if not deep or s.hole > V.HOLE then s.to = g end
      end
      s.to = math.max(s.to, here)
      s.g = s.g + math.max(-V.FALL * ft, (s.to - s.g) * math.min(1, ft / V.EASE))
   end
   if s.own <= V.FOLLOW then
      s.base = s.g + s.own
      s.y = s.base
   else
      s.y = math.max(s.base, s.g + V.FLOOR)
   end
   s.clear, s.need = s.own <= V.FOLLOW and s.own or s.y - here, here + V.FLOOR
   if s.y ~= p.y then _c.lifts = _c.lifts + 1 end
   self.position = V._deps.point(p.x, s.y, p.z)
   local y = stonehearth.camera:get_position().y
   y = y + (s.y - y) * math.min(1, 0.0175 * ft)   -- the game's own smoothness
   local under = V._ground(s, 2, at.x, y, at.z)
   if under then y = math.max(y, under + V.FLOOR / 2) end
   return V._deps.point(at.x, y, at.z)
end

-- the game's _orbit from where the camera looks; the distance to the point ahead is kept for the whole turn
function V._turn(self, s, target, x_deg, y_deg, min_x)
   local cam, unit = stonehearth.camera, V._deps.point
   local p, look, left = cam:get_position(), cam:get_forward(), cam:get_left()
   if not s.turn or s.turn.target ~= target then s.turn = { target = target, far = (p - target):length() } end
   local far = s.turn.far
   look:normalize()
   local x = math.deg(math.acos(math.max(-1, math.min(1, -look.y))))
   x_deg = math.max(min_x, math.min(V.low, x + x_deg)) - x
   local out = unit(-look.x * far, -look.y * far, -look.z * far)   -- from the point ahead to the camera
   local ahead = p - out
   out = V._deps.quat(unit(0, 1, 0), math.rad(y_deg)):rotate(V._deps.quat(left, math.rad(x_deg)):rotate(out))
   local at = ahead + out
   at.y = math.max(at.y, s.need)
   self._continuous_delta = unit(0, 0, 0)
   cam:set_position(at)
   cam:look_at(at - out)
   radiant.events.trigger_async(cam, 'stonehearth:camera:update', { pan = false, orbit = true, zoom = false })
   return true
end

local function _guarded(self, fn, ...)
   local ok, r = pcall(fn, self, ...)
   if ok then return r end
   V.floor, self._aoc_low = false, nil
   _c.faults = _c.faults + 1
   log:always('V1647 the camera no longer keeps over the ground in this session: %s', tostring(r))
end

function V._install(C)
   assert(type(C) == 'table', 'PlayerCameraController missing')
   assert(rawget(C, '_aoc_v1647_installed') == nil, 'already patched')
   local pan, orbit, mouse = C._calculate_keyboard_pan, C._orbit, C._calculate_orbit
   local update, drag, around, zoom = C.update, C._drag, C._get_orbit_target, C._calculate_zoom
   for _, f in pairs({ 'update', '_drag', '_calculate_zoom', '_get_orbit_target', '_calculate_keyboard_pan', '_orbit', '_calculate_orbit' }) do
      assert(type(C[f]) == 'function', 'the camera function ' .. f .. ' is missing')
   end
   rawset(C, '_aoc_v1647_installed', true)

   C._calculate_keyboard_pan = function(self, ...)
      local r = pan(self, ...)
      if V.edge then
         local ok, err = pcall(_edge_pan, self)
         if not ok then
            V.edge = false
            _c.faults = _c.faults + 1
            log:always('V1647 the screen edges are off for this session: %s', tostring(err))
         end
      end
      local s = self._aoc_low
      if s and s.clear and s.clear < V.SLOW_FROM then self._continuous_delta:scale(_pace(s)) end
      return r
   end

   C.update = function(self, ft, ...)
      if not (V.low and V.floor) then
         self._aoc_low = nil
         return update(self, ft, ...)
      end
      local s = self._aoc_low or {}
      self._aoc_low, s.ft = s, ft
      local was = self.position
      local at, turn = update(self, ft, ...)
      return _guarded(self, _over_ground, s, ft, was, at) or at, turn
   end

   C._drag = function(self, ...)
      local was, s = self.position, self._aoc_low
      local r = drag(self, ...)
      if s and s.clear and s.clear < V.SLOW_FROM and s.ft then
         local p = self.position
         local mx, mz = p.x - was.x, p.z - was.z
         local step, most = math.sqrt(mx * mx + mz * mz), V.DRAG * _pace(s) * s.ft / 1000
         if step > most then self.position = V._deps.point(was.x + mx * most / step, p.y, was.z + mz * most / step) end
      end
      return r
   end

   C._calculate_zoom = function(self, ...)
      local nearest = self._min_zoom   -- written once, in the constructor
      if V.close and nearest > V.close then self._min_zoom = V.close end
      local r = zoom(self, ...)
      self._min_zoom = nearest
      return r
   end

   C._get_orbit_target = function(self, ...)
      local target, s = around(self, ...), self._aoc_low
      if not (s and s.clear) then return target end
      local p = stonehearth.camera:get_position()
      local most = math.max(V.NEAR, 6 * s.clear)
      if target and p:distance_to(target) <= most then return target end
      local forward = stonehearth.camera:get_forward()
      forward:normalize()
      forward:scale(most)
      return p + forward
   end

   C._orbit = function(self, target, x_deg, y_deg, min_x, max_x, ...)
      if V._by_mouse then
         x_deg = -x_deg   -- tilting; y_deg is the turn around the target
         if V.flip_x then y_deg = -y_deg end
      end
      if V.low and type(max_x) == 'number' and max_x < V.low then
         max_x = V.low
         local s = self._aoc_low
         if s and s.need and s.clear < V.SLOW_FROM and _guarded(self, V._turn, s, target, x_deg, y_deg, min_x) then return end
      end
      return orbit(self, target, x_deg, y_deg, min_x, max_x, ...)
   end

   -- the mouse's own call of _orbit is marked, so that the keys keep their directions
   C._calculate_orbit = function(self, ...)
      if not V.flip_y then return mouse(self, ...) end
      V._by_mouse = true
      -- V301-EXEMPT: raised again unchanged once the mark is gone.
      local ok, r = pcall(mouse, self, ...)
      V._by_mouse = false
      if not ok then error(r, 0) end
      return r
   end
end

function V.install(ctx)
   if _installed or ctx ~= 'client' then return end
   _installed = true
   if radiant.util.get_config('v1647_fix', true) == false then
      log:always('PATCH v1647_fix SKIPPED (kill switch mods.aoc.v1647_fix=false)')
      return
   end
   local ok, err = pcall(function()
      V._install(radiant.mods.require('stonehearth.services.client.camera.player_camera_controller'))
      V._listener = radiant.events.listen(radiant, 'stonehearth_ace:client_config_changed', function() V.read() end)
      V.read()
   end)
   if ok then pcall(function() require('lib.perf_counters').register('v1647', _c) end) end
   log:always('PATCH v1647_fix %s', ok and string.format('INSTALLED (camera settings: lowest angle %s, inverted %s, screen edges %s)', tostring(V.low or 'normal'), tostring(V.flip_y), tostring(V.edge))
      or ('SKIPPED err=' .. tostring(err)))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 89fc8a5e
