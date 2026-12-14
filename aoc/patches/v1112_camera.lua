--[[
   V-1112 client half (off only when v1112_fix, v1116_fix, v1119_fix and v1140_fix are all false): tells the server
   where the camera stands and which way it looks, so that patches/v1112_algaesway.lua can let only the water plants
   in view sway, patches/v1116_fishrest.lua can let the fish out of view rest, patches/v1119_figurehold.lua can leave
   the figures out of view unanimated and patches/v1140_wildrest.lua can let the wild animals out of view rest. One
   small call when the camera has moved MOVE blocks or turned, at most once every
   REPORT_S seconds, and a keep-alive every KEEP_S seconds while it stands still. The server's reply says whether the
   reports are wanted (engaged); when they are not, the next report waits IDLE_S seconds, so a save without the
   features sends four calls a minute. It also says whether a module that judges figures reads them (fast): then a
   report goes out at most every FAST_S seconds, after FAST_MOVE blocks or a smaller turn, so a figure coming into
   view is animated again within a few frames.

   A changed window size (resolution or shape) is a change too, so a still camera reports its new frustum at the next
   tick instead of at the keep-alive (Codex G-1423).

   Since V-1119 the report also carries the camera's left vector and the tangents of half its horizontal and vertical
   field of view. The tangents are measured with the engine's own projection (a point one block sideways per block
   forward lands 1/tan half-screens from the centre), so they follow the window's shape and any field of view.
   Without a usable measurement the report goes out with place and direction only, as before.

   The native timer stores whole seconds and fires on every client loop for a shorter interval (V-290), so the tick
   is gated on radiant.get_realtime(). Client-local; in a multiplayer session the server answers "not engaged".
]]

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1112c'))

local V = {}
local _installed = false
local _last_tick, _last_sent, _wait_until = nil, nil, 0
local _sent = nil
local _fast = false
local _timer = nil
local _c = { ticks = 0, reports = 0, engaged = 0, fast = 0, frustum = 0, faults = 0 }
V.counters = _c
V.REPORT_S = 1
V.FAST_S = 0.2
V.KEEP_S = 10
V.FAST_KEEP_S = 2
V.IDLE_S = 15
V.MOVE = 4
V.TURN = 0.02
V.FAST_MOVE = 1
V.FAST_TURN = 0.005

V._deps = {
   camera = function()
      local cam = stonehearth.camera
      return cam:get_position(), cam:get_forward()
   end,
   -- the left vector and the two tangents; nil when anything about the projection is not as expected
   frustum = function(p, f)
      local l = stonehearth.camera:get_left()
      local rc = _radiant.renderer.get_camera()
      local scr = _radiant.renderer.screen
      local ok, sw, sh = pcall(function() return scr.get_width(), scr.get_height() end)
      if not ok then sw, sh = scr:get_width(), scr:get_height() end
      return V._measure(p, f, l, sw, sh, function(x, y, z)
         local s = rc:world_to_screen(_radiant.csg.Point3(x, y, z))
         return s.x, s.y, s.w
      end)
   end,
   call = function(p, f, fr, cb)
      if fr then
         _radiant.call('aoc:v1112_camera', p.x, p.y, p.z, f.x, f.y, f.z, fr.lx, fr.ly, fr.lz, fr.tx, fr.ty):done(cb)
      else
         _radiant.call('aoc:v1112_camera', p.x, p.y, p.z, f.x, f.y, f.z):done(cb)
      end
   end,
   interval = function(name, ms, fn) return radiant.set_realtime_interval(name, ms, fn) end,
   now = function() return radiant.get_realtime() end,
   -- the window's size: a new shape changes the frustum while the camera stands still (Codex G-1423)
   screen = function()
      local scr = _radiant.renderer.screen
      local ok, sw, sh = pcall(function() return scr.get_width(), scr.get_height() end)
      if not ok then sw, sh = scr:get_width(), scr:get_height() end
      return tonumber(sw) or 0, tonumber(sh) or 0
   end,
}

-- The frustum from the camera's own projection: project(x, y, z) gives the screen position in pixels and the clip
-- sign of a world point. Returns { lx, ly, lz, tx, ty } or nil.
function V._measure(p, f, l, sw, sh, project)
   sw, sh = tonumber(sw) or 0, tonumber(sh) or 0
   if sw <= 0 or sh <= 0 then return nil end
   local fl = math.sqrt(f.x * f.x + f.y * f.y + f.z * f.z)
   local ll = math.sqrt(l.x * l.x + l.y * l.y + l.z * l.z)
   if fl < 1e-6 or ll < 1e-6 then return nil end
   local fx, fy, fz = f.x / fl, f.y / fl, f.z / fl
   local lx, ly, lz = l.x / ll, l.y / ll, l.z / ll
   local ux, uy, uz = fy * lz - fz * ly, fz * lx - fx * lz, fx * ly - fy * lx
   local d = 100
   local ax, _, aw = project(p.x + (fx + lx) * d, p.y + (fy + ly) * d, p.z + (fz + lz) * d)
   local _, by, bw = project(p.x + (fx + ux) * d, p.y + (fy + uy) * d, p.z + (fz + uz) * d)
   if type(ax) ~= 'number' or type(by) ~= 'number' or (aw and aw < 0) or (bw and bw < 0) then return nil end
   local nx = math.abs(ax - sw / 2) / (sw / 2)
   local ny = math.abs(by - sh / 2) / (sh / 2)
   if nx < 0.01 or ny < 0.01 or nx > 100 or ny > 100 then return nil end
   return { lx = lx, ly = ly, lz = lz, tx = 1 / nx, ty = 1 / ny }
end

local function _changed(p, f, sw, sh)
   if not _sent then return true end
   if sw ~= _sent.sw or sh ~= _sent.sh then return true end
   local move, turn = _fast and V.FAST_MOVE or V.MOVE, _fast and V.FAST_TURN or V.TURN
   local dx, dy, dz = p.x - _sent.x, p.y - _sent.y, p.z - _sent.z
   if dx * dx + dy * dy + dz * dz >= move * move then return true end
   local tx, ty, tz = f.x - _sent.fx, f.y - _sent.fy, f.z - _sent.fz
   return tx * tx + ty * ty + tz * tz >= turn * turn
end

-- the timer for the wanted pace: one second, or a sub-second one (it fires on every client loop, gated in tick)
function V._set_rate(fast)
   fast = fast == true
   if _timer and fast == _fast then return end
   _fast = fast
   _c.fast = fast and 1 or 0
   if _timer then pcall(function() _timer:destroy() end) end
   _timer = V._deps.interval('aoc v1112 camera', (fast and V.FAST_S or V.REPORT_S) * 1000, function() pcall(V.tick) end)
end

function V.tick()
   local now = V._deps.now()
   if _last_tick and now >= _last_tick and now - _last_tick < (_fast and V.FAST_S or V.REPORT_S) then return end
   _last_tick = now
   _c.ticks = _c.ticks + 1
   if now < _wait_until then return end
   local ok, p, f = pcall(V._deps.camera)
   if not ok or not p or not f then return end
   local oks, sw, sh = pcall(V._deps.screen)
   if not oks then sw, sh = nil, nil end
   local keep = _fast and V.FAST_KEEP_S or V.KEEP_S
   if not _changed(p, f, sw, sh) and _last_sent and now - _last_sent < keep then return end
   _sent = { x = p.x, y = p.y, z = p.z, fx = f.x, fy = f.y, fz = f.z, sw = sw, sh = sh }
   _last_sent = now
   _c.reports = _c.reports + 1
   local okf, fr = pcall(V._deps.frustum, p, f)
   if not okf then fr = nil end
   if fr then _c.frustum = _c.frustum + 1 end
   local okc = pcall(V._deps.call, p, f, fr, function(r)
      local engaged = type(r) == 'table' and tonumber(r.engaged) == 1
      _c.engaged = engaged and 1 or 0
      if not engaged then _wait_until = V._deps.now() + V.IDLE_S end
      pcall(V._set_rate, engaged and tonumber(r.fast) == 1)
   end)
   if not okc then
      _c.faults = _c.faults + 1
      _wait_until = now + V.IDLE_S
   end
end

function V._reset()
   _installed, _last_tick, _last_sent, _wait_until, _sent, _fast, _timer = false, nil, nil, 0, nil, false, nil
   for k in pairs(_c) do _c[k] = 0 end
end

function V.install(ctx)
   if _installed or ctx ~= 'client' then return end
   _installed = true
   -- the fish (V-1116), the figures (V-1119) and the wild animals (V-1140) out of view read the same camera, so the
   -- reports stop only when all four are switched off
   if radiant.util.get_config('v1112_fix', true) == false and radiant.util.get_config('v1116_fix', true) == false
      and radiant.util.get_config('v1119_fix', true) == false and radiant.util.get_config('v1140_fix', true) == false then
      log:always('PATCH v1112_camera SKIPPED (kill switch mods.aoc.v1112_fix=false, mods.aoc.v1116_fix=false, mods.aoc.v1119_fix=false and mods.aoc.v1140_fix=false)')
      return
   end
   V._set_rate(false)
   log:always('PATCH v1112_camera INSTALLED (reports the camera to the server for the water plants, fish and figures in view; client-local)')
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 84730780
