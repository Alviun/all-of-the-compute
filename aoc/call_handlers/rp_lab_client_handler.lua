--[[
   Renderer lab endpoints (client; gated by mods.aoc.drive_rpc) for tools/cells/fpsab.ps1 and fpscam.ps1, which measure
   frame time per setting inside one paused boot. rp_shadow_maps sets the PSSM split count of every sky celestial light
   (stock sky_renderer_service:add_celestial uses 3); the engine reads it each frame, and a sky transition recreates the
   celestials with stock values. rp_camera turns the camera towards the horizon.
]]

local RpLabClientHandler = class()

function RpLabClientHandler:rp_shadow_maps(session, response, count)
   if radiant.util.get_config('drive_rpc', false) ~= true then
      response:resolve({ ok_n = 0, err = 'drive_rpc off' })
      return
   end
   count = tonumber(count)
   local sky = stonehearth.sky_renderer
   local lights = sky and sky._celestials
   if not count or count < 1 or count > 4 or type(lights) ~= 'table' then
      response:resolve({ ok_n = 0, err = 'bad count or no celestials' })
      return
   end
   local set, names = 0, {}
   for _, c in pairs(lights) do
      local ok = c.node and pcall(function() c.node:set_shadow_map_count(count) end)
      if ok then
         set = set + 1
         names[#names + 1] = tostring(c.name)
      end
   end
   response:resolve({ ok_n = set > 0 and 1 or 0, set = set, count = count, names = table.concat(names, ',') })
end

-- Research only (shadow cost by caster size, 2026-11-08): turns shadow casting of every client entity's render node on or
-- off by the size of its bounding box ('small': largest side up to 2.5 blocks, 'medium': up to 6, 'all'). Entities are
-- found by id from 1 to maxid; ones created later keep the engine default. Returns counts and size buckets.
function RpLabClientHandler:rp_casts_shadows(session, response, kind, on, maxid)
   if radiant.util.get_config('drive_rpc', false) ~= true then
      response:resolve({ ok_n = 0, err = 'drive_rpc off' })
      return
   end
   local limit = ({ small = 2.5, medium = 6.0, all = 1.0e9 })[tostring(kind)]
   if not limit then
      response:resolve({ ok_n = 0, err = 'kind must be small, medium or all' })
      return
   end
   local cast = tonumber(on) == 1
   local top = tonumber(maxid) or 300000
   local seen, set, failed, buckets = 0, 0, 0, { s = 0, m = 0, l = 0 }
   for id = 1, top do
      local e = _radiant.client.get_entity(id)
      if e and e:is_valid() then
         seen = seen + 1
         local ok, size = pcall(function()
            local re = _radiant.client.get_render_entity(e)
            local node = re and re:get_node()
            if not node then return nil end
            local b = node:get_aabb()
            local d = b.max - b.min
            local s = math.max(d.x, d.y, d.z)
            if s <= limit then
               node:set_casts_shadows(cast)
            end
            return s
         end)
         if not ok then
            failed = failed + 1
         elseif size then
            if size <= limit then set = set + 1 end
            local k = size <= 2.5 and 's' or (size <= 6.0 and 'm' or 'l')
            buckets[k] = buckets[k] + 1
         end
      end
   end
   response:resolve({ ok_n = set > 0 and 1 or 0, kind = tostring(kind), on = cast and 1 or 0, seen = seen, set = set,
      failed = failed, small = buckets.s, medium = buckets.m, large = buckets.l })
end

-- Sets the PSSM split lambda of every sky celestial light (stock 0.95; closer to 1 moves the splits towards the camera).
function RpLabClientHandler:rp_shadow_lambda(session, response, lambda)
   if radiant.util.get_config('drive_rpc', false) ~= true then
      response:resolve({ ok_n = 0, err = 'drive_rpc off' })
      return
   end
   lambda = tonumber(lambda)
   local lights = stonehearth.sky_renderer and stonehearth.sky_renderer._celestials
   if not lambda or lambda < 0 or lambda > 1 or type(lights) ~= 'table' then
      response:resolve({ ok_n = 0, err = 'bad lambda or no celestials' })
      return
   end
   local set = 0
   for _, c in pairs(lights) do
      if c.node and pcall(function() c.node:set_shadow_split_lambda(lambda) end) then
         set = set + 1
      end
   end
   response:resolve({ ok_n = set > 0 and 1 or 0, set = set, lambda = lambda })
end

-- Enables or disables pipeline stages by id (`_radiant.renderer.set_pipeline_stage_enabled`) for in-boot renderer A/B
-- legs. `name` is one stage id with `on` 1 or 0, or a list 'Light=0,AocLightHS=1' applied in this one call, so a swap
-- never leaves a frame in which neither stage writes the light buffer.
function RpLabClientHandler:rp_stage(session, response, name, on)
   if radiant.util.get_config('drive_rpc', false) ~= true then
      response:resolve({ ok_n = 0, err = 'drive_rpc off' })
      return
   end
   local pairs_list = {}
   local spec = tostring(name)
   if spec:find('=', 1, true) then
      for id, v in spec:gmatch('([^,=]+)=(%d)') do
         pairs_list[#pairs_list + 1] = { id, v == '1' }
      end
   else
      pairs_list[1] = { spec, tonumber(on) == 1 }
   end
   local ok, err = pcall(function()
      for _, p in ipairs(pairs_list) do
         _radiant.renderer.set_pipeline_stage_enabled(p[1], p[2])
      end
   end)
   -- the stages a cell sets by hand stay: AOC shadows stop re-asserting their light stages until the next run()
   pcall(function() require('patches.v1003_hshadow').lab_stages() end)
   pcall(function() require('patches.v1256_lod0').lab_stages() end)
   pcall(function() require('patches.v1274_waterpass').lab_stages() end)
   response:resolve({ ok_n = (ok and #pairs_list > 0) and 1 or 0, stages = #pairs_list, err = ok and '' or tostring(err) })
end

-- A fire inside its own fixture (aoc_lamp_seg.shader): 'on' clears the control bit (the fixture's own columns are left
-- out), 'off' sets it (every item column shades the lamp), 'auto' gives it back to the switch. For pictures of one view.
function RpLabClientHandler:rp_lamp_own(session, response, mode, fade)
   if radiant.util.get_config('drive_rpc', false) ~= true then
      response:resolve({ ok_n = 0, err = 'drive_rpc off' })
      return
   end
   -- mode: the lamp fix ('on' | 'off' | 'auto'); fade: V-1505's sun rule the same way ('off' = the old brightness rule)
   local over = nil
   if mode == 'on' then over = false elseif mode == 'off' then over = true end
   local fover = nil
   if fade == 'off' then fover = true elseif fade == 'on' then fover = false end
   local ok, bits = pcall(function() return require('patches.v1003_hshadow').apply_style(nil, nil, nil, over, fover) end)
   response:resolve({ ok_n = ok and 1 or 0, bits = ok and bits or -1, err = ok and '' or tostring(bits) })
end

-- The building vision mode ('xray' hides roofs, as the hide-roof button does; 'normal'), for pictures.
function RpLabClientHandler:rp_vision(session, response, mode)
   if radiant.util.get_config('drive_rpc', false) ~= true then
      response:resolve({ ok_n = 0, err = 'drive_rpc off' })
      return
   end
   local ok, err = pcall(function() stonehearth.renderer:set_building_vision_mode(tostring(mode)) end)
   local cur = nil
   pcall(function() cur = stonehearth.renderer:get_building_vision_mode() end)
   -- what the snow cover gets on this client: the weather datastore's amount and the snapshot the frame uses
   local ds, snap, sxray, sclip = '-', '-', '-', '-'
   pcall(function() ds = tostring(rawget(stonehearth, 'weather_render')._weather_service:get_data().current_snow_amount) end)
   pcall(function()
      local v = require('patches.client_weather')._v268
      snap, sxray, sclip = tostring(v.snow), tostring(v.xray), tostring(v.clip)
   end)
   response:resolve({ ok_n = ok and 1 or 0, mode = tostring(cur), snow_ds = ds, snow_snap = snap, sub_xray = sxray, sub_clip = sclip,
                      err = ok and '' or tostring(err) })
end

-- The camera exactly: its position and forward vector. Without arguments it only reads; with six numbers it puts the
-- camera there first (a cell returns to a view it left).
function RpLabClientHandler:rp_camera_pose(session, response, px, py, pz, fx, fy, fz)
   if radiant.util.get_config('drive_rpc', false) ~= true then
      response:resolve({ ok_n = 0, err = 'drive_rpc off' })
      return
   end
   local ok, res = pcall(function()
      local cam = stonehearth.camera
      local P = _radiant.csg.Point3
      if px ~= nil then
         px, py, pz, fx, fy, fz = tonumber(px), tonumber(py), tonumber(pz), tonumber(fx), tonumber(fy), tonumber(fz)
         assert(px and py and pz and fx and fy and fz, 'six numbers')
         cam:set_position(P(px, py, pz))
         cam:look_at(P(px + 200 * fx, py + 200 * fy, pz + 200 * fz))
      end
      local p, f = cam:get_position(), cam:get_forward()
      return { ok_n = 1, px = p.x, py = p.y, pz = p.z, fx = f.x, fy = f.y, fz = f.z }
   end)
   response:resolve(ok and res or { ok_n = 0, err = tostring(res) })
end

-- V-1274 lab: 'pass' draws the water through AOC's one-pass stage, 'loop' through the game's Water stage with its
-- light loop, 'auto' gives the choice back to the module, 'state' only reports. A cell compares the two pictures of
-- one paused frame with it.
function RpLabClientHandler:rp_water_pass(session, response, mode)
   if radiant.util.get_config('drive_rpc', false) ~= true then
      response:resolve({ ok_n = 0, err = 'drive_rpc off' })
      return
   end
   local ok, out = pcall(function() return require('patches.v1274_waterpass').lab(mode) end)
   response:resolve(ok and out or { ok_n = 0, err = tostring(out) })
end

-- V-229's state (its kill switch draws the game's own anti-aliasing stage again).
function RpLabClientHandler:rp_smaa(session, response)
   if radiant.util.get_config('drive_rpc', false) ~= true then
      response:resolve({ ok_n = 0, err = 'drive_rpc off' })
      return
   end
   local ok, out = pcall(function() return require('patches.v229_smaaedges').state() end)
   if ok then out.ok_n = 1 end
   response:resolve(ok and out or { ok_n = 0, err = tostring(out) })
end

-- Height-map shadow research: keeps the engine's shadow maps off for the sky's celestial lights (the sun's PSSM
-- cascades) while omni lights keep theirs. Stock SkyRenderer:_update switches shadows back on for the most important
-- celestial on every update, so the instance's _update is wrapped once; `on` 1 restores stock behaviour at the next
-- update.
local SUN_SHADOW = { off = false, wrapped = false }
function RpLabClientHandler:rp_sun_shadow(session, response, on)
   if radiant.util.get_config('drive_rpc', false) ~= true then
      response:resolve({ ok_n = 0, err = 'drive_rpc off' })
      return
   end
   local ok, err = pcall(function()
      local sky = stonehearth.sky_renderer
      assert(sky and type(sky._update) == 'function', 'no sky renderer')
      SUN_SHADOW.off = tonumber(on) ~= 1
      if not SUN_SHADOW.wrapped then
         local orig = sky._update
         rawset(sky, '_update', function(self, ...)
            local r = orig(self, ...)
            if SUN_SHADOW.off then
               for _, c in pairs(self._celestials or {}) do
                  if c.node then c.node:set_shadows_enabled(0) end
               end
            end
            return r
         end)
         SUN_SHADOW.wrapped = true
      end
      if SUN_SHADOW.off then
         for _, c in pairs(sky._celestials or {}) do
            if c.node then c.node:set_shadows_enabled(0) end
         end
      end
   end)
   response:resolve({ ok_n = ok and 1 or 0, off = SUN_SHADOW.off and 1 or 0, err = ok and '' or tostring(err) })
end

-- Moves the camera `dist` units along its view direction (negative moves back) without turning it.
-- V-1256 (harness only): 'on' / 'off' set the module's run-time switch, 'state' changes nothing; the reply carries the
-- module's state and the engine's own triangle count of the last frame (a work counter that does not depend on load).
function RpLabClientHandler:rp_lod0(session, response, what)
   if radiant.util.get_config('drive_rpc', false) ~= true then
      response:resolve({ ok_n = 0, err = 'drive_rpc off' })
      return
   end
   local ok, res = pcall(function()
      local V = require('patches.v1256_lod0')
      local out = { ok_n = 1 }
      if what == 'on' or what == 'off' then
         V._cell_active = true
         out.set = tostring(V.set(what == 'on'))
      elseif what == 'quad_on' or what == 'quad_off' then
         -- V-1257's run-time switch: the LOD 0 mode's fog as the screen pass, or as the second draw
         V._cell_active = true
         out.set = tostring(V.set_quad(what == 'quad_on'))
      elseif what == 'end' then
         V._cell_active = false
      end
      local st = V.state()
      for k, v in pairs(st) do out[k] = v end
      out.tris = _radiant.renderer.perf.get_tri_count()
      out.ui_mode = tostring(stonehearth.renderer:get_ui_mode())
      return out
   end)
   response:resolve(ok and res or { ok_n = 0, err = tostring(res) })
end

function RpLabClientHandler:rp_camera_zoom(session, response, dist)
   if radiant.util.get_config('drive_rpc', false) ~= true then
      response:resolve({ ok_n = 0, err = 'drive_rpc off' })
      return
   end
   local cam = stonehearth.camera
   local ok, res = pcall(function()
      local p, f = cam:get_position(), cam:get_forward()
      local d = tonumber(dist) or 0
      cam:set_position(_radiant.csg.Point3(p.x + f.x * d, p.y + f.y * d, p.z + f.z * d))
      local q = cam:get_position()
      return { ok_n = 1, py = p.y, ny = q.y }
   end)
   response:resolve(ok and res or { ok_n = 0, err = tostring(res) })
end

-- Keeps the camera where it is and turns it to look `pitch_deg` below the horizon along its current heading, so the
-- far landscape, distance fog and sky are on screen (the save's own camera looks steeply down).
function RpLabClientHandler:rp_camera(session, response, pitch_deg)
   if radiant.util.get_config('drive_rpc', false) ~= true then
      response:resolve({ ok_n = 0, err = 'drive_rpc off' })
      return
   end
   local cam = stonehearth.camera
   local ok, res = pcall(function()
      local p, f = cam:get_position(), cam:get_forward()
      local h = math.sqrt(f.x * f.x + f.z * f.z)
      if h < 0.001 then
         return { ok_n = 0, err = 'camera looks straight down' }
      end
      local d = 300
      local drop = math.tan(math.rad(tonumber(pitch_deg) or 8)) * d
      cam:look_at(_radiant.csg.Point3(p.x + f.x / h * d, p.y - drop, p.z + f.z / h * d))
      return { ok_n = 1, px = p.x, py = p.y, pz = p.z, fy = f.y }
   end)
   response:resolve(ok and res or { ok_n = 0, err = tostring(res) })
end

-- Places the camera `dist` blocks out along the horizontal normal (nx, nz) and up, a little to the side, looking at
-- (x, y, z): the V-931 before/after picture frames one wall the same way in both shots.
function RpLabClientHandler:rp_camera_at(session, response, x, y, z, nx, nz, dist)
   if radiant.util.get_config('drive_rpc', false) ~= true then
      response:resolve({ ok_n = 0, err = 'drive_rpc off' })
      return
   end
   local ok, res = pcall(function()
      local cam = stonehearth.camera
      local P = _radiant.csg.Point3
      x, y, z, nx, nz, dist = tonumber(x), tonumber(y), tonumber(z), tonumber(nx) or 1, tonumber(nz) or 0, tonumber(dist) or 20
      -- the side offset runs along the wall (perpendicular to the normal) so the wall is seen slightly at an angle
      local sx, sz = -nz, nx
      cam:set_position(P(x + nx * dist + sx * dist * 0.45, y + dist * 0.75, z + nz * dist + sz * dist * 0.45))
      cam:look_at(P(x, y, z))
      local q = cam:get_position()
      return { ok_n = 1, px = q.x, py = q.y, pz = q.z }
   end)
   response:resolve(ok and res or { ok_n = 0, err = tostring(res) })
end

-- V-931 picture cell: switches BuildingMonitorRenderer:_update_shape between the stock body ('stock') and V-931's
-- outline ('outline', optionally with its face tint alpha) for the next redraw; needs v931_fix=true at boot (the module
-- keeps the stock body)
function RpLabClientHandler:rp_v931_mode(session, response, mode, alpha)
   if radiant.util.get_config('drive_rpc', false) ~= true then
      response:resolve({ ok_n = 0, err = 'drive_rpc off' })
      return
   end
   local ok, res = pcall(function()
      local V = require 'patches.v931_erroroutline'
      local R = radiant.mods.require('stonehearth.components.building2.building_monitor_renderer')
      assert(V.stock and rawget(R, '_aoc_v931'), 'v931 not installed')
      rawset(R, '_update_shape', mode == 'stock' and V.stock or V._update_shape)
      if mode ~= 'stock' and tonumber(alpha) then V.FACE_ALPHA = tonumber(alpha) end
      return { ok_n = 1, mode = tostring(mode), alpha = V.FACE_ALPHA }
   end)
   response:resolve(ok and res or { ok_n = 0, err = tostring(res) })
end

-- V-639 studio shot: the camera `dist` blocks out along the horizontal direction (nx, nz), `down` blocks below (x, y, z),
-- looking at a point 0.8 above it, so a figure floating high above the ground is seen slightly from below against the sky.
function RpLabClientHandler:rp_camera_studio(session, response, x, y, z, nx, nz, dist, down)
   if radiant.util.get_config('drive_rpc', false) ~= true then
      response:resolve({ ok_n = 0, err = 'drive_rpc off' })
      return
   end
   local ok, res = pcall(function()
      local cam = stonehearth.camera
      local P = _radiant.csg.Point3
      x, y, z = tonumber(x), tonumber(y), tonumber(z)
      nx, nz, dist, down = tonumber(nx) or 1, tonumber(nz) or 0, tonumber(dist) or 6, tonumber(down) or 1
      local h = math.sqrt(nx * nx + nz * nz)
      if h < 0.001 then nx, nz, h = 1, 0, 1 end
      cam:set_position(P(x + nx / h * dist, y - down, z + nz / h * dist))
      cam:look_at(P(x, y + 0.8, z))
      local q = cam:get_position()
      return { ok_n = 1, px = q.x, py = q.y, pz = q.z }
   end)
   response:resolve(ok and res or { ok_n = 0, err = tostring(res) })
end

-- AOC shadow cost with a moving camera (2026-11-09, Alviun: "inte gjort ett fps test när kameran rör sig"): 'start'
-- moves the camera on every frame from one owned frame trace along a fixed loop of `period` seconds around (x, y, z):
-- the focus circles 12 blocks out, the camera turns once round it and zooms between `dmin` and `dmax` blocks twice, at
-- 50 degrees down, so the item window pans and changes size as a player's camera does. The loop's phase is the time
-- since 'start', so every leg that starts it runs the same path. 'stop' ends it and puts the camera back, and returns
-- the leg's frame times by the engine's own clock (the time from one frame's start to the next: median, 99th
-- percentile and mean in ms). PresentMon sees no frame while the game window is shown on no display (c283/c285: the
-- machine run over a remote desktop with nobody connected), the engine renders on all the same.
local _path = { trace = nil, p0 = nil, frames = 0, dt = nil, last = nil }
local function _frame_stats(dt)
   local n = dt and #dt or 0
   if n < 30 then
      return nil
   end
   table.sort(dt)
   local sum, over16, over25, over50 = 0, 0, 0, 0
   for i = 1, n do
      local d = dt[i]
      sum = sum + d
      if d >= 1 / 60 then over16 = over16 + 1 end
      if d >= 0.025 then over25 = over25 + 1 end
      if d >= 0.05 then over50 = over50 + 1 end
   end
   -- (no field named n: the engine hands a table with one to the browser as a list, and every named field is lost)
   -- over16/over25/over50: frames of at least 16.667, 25 and 50 ms
   return {
      samples = n,
      secs = sum,
      mean_ms = sum / n * 1000,
      med_ms = dt[math.floor(n * 0.5) + 1] * 1000,
      p99_ms = dt[math.min(n, math.floor(n * 0.99) + 1)] * 1000,
      max_ms = dt[n] * 1000,
      over16 = over16, over25 = over25, over50 = over50,
   }
end
function RpLabClientHandler:rp_camera_path(session, response, cmd, x, y, z, period, dmin, dmax)
   if radiant.util.get_config('drive_rpc', false) ~= true then
      response:resolve({ ok_n = 0, err = 'drive_rpc off' })
      return
   end
   local ok, res = pcall(function()
      local cam = stonehearth.camera
      local P = _radiant.csg.Point3
      local function now_s()
         local h = rawget(_G, '_host')
         assert(h and h.get_realtime_us, 'no realtime clock')
         return h:get_realtime_us() / 1e6
      end
      if _path.trace then
         _path.trace:destroy()
         _path.trace = nil
      end
      if cmd == 'stop' then
         if _path.p0 then
            cam:set_position(_path.p0)
            cam:look_at(_path.look0)
         end
         local frames = _path.frames
         local st = _frame_stats(_path.dt)
         _path.p0, _path.look0, _path.frames, _path.dt, _path.last = nil, nil, 0, nil, nil
         local out = { ok_n = 1, frames = frames }
         if st then
            out.samples, out.secs, out.mean_ms, out.med_ms, out.p99_ms = st.samples, st.secs, st.mean_ms, st.med_ms, st.p99_ms
            out.max_ms, out.over16, out.over25, out.over50 = st.max_ms, st.over16, st.over25, st.over50
         end
         return out
      end
      x, y, z = tonumber(x), tonumber(y), tonumber(z)
      assert(x and y and z, 'no centre')
      period = math.max(4, tonumber(period) or 12)
      dmin, dmax = tonumber(dmin) or 30, tonumber(dmax) or 70
      if not _path.p0 then
         local p = cam:get_position()
         _path.p0, _path.look0 = P(p.x, p.y, p.z), P(x, y, z)
      end
      _path.frames = 0
      _path.dt, _path.last = {}, nil
      local t0 = now_s()
      local down = math.rad(50)
      _path.trace = _radiant.client.trace_render_frame():on_frame_start('aoc camera path', function()
         local now = now_s()
         if _path.last then
            _path.dt[#_path.dt + 1] = now - _path.last
         end
         _path.last = now
         local a = 2 * math.pi * ((now - t0) / period)
         local fx, fz = x + 12 * math.cos(a), z + 12 * math.sin(a)
         local d = (dmin + dmax) / 2 + (dmax - dmin) / 2 * math.sin(2 * a)
         local b = a + math.pi / 4
         cam:set_position(P(fx + d * math.cos(down) * math.cos(b), y + d * math.sin(down), fz + d * math.cos(down) * math.sin(b)))
         cam:look_at(P(fx, y, fz))
         _path.frames = _path.frames + 1
      end)
      return { ok_n = 1, period = period, dmin = dmin, dmax = dmax }
   end)
   response:resolve(ok and res or { ok_n = 0, err = tostring(res) })
end

-- V-1619 cells: the client VM's GC step multiplier. 'set' v sets it (the first 'set' keeps the value it found),
-- 'restore' puts that value back, 'read' changes nothing; every reply carries the multiplier in force (read back by
-- setting it to itself) and the client's Lua heap in MiB.
local _gc_stock = nil
function RpLabClientHandler:rp_gc_stepmul(session, response, cmd, v)
   if radiant.util.get_config('drive_rpc', false) ~= true then
      response:resolve({ ok_n = 0, err = 'drive_rpc off' })
      return
   end
   local ok, res = pcall(function()
      local function current()
         local cur = collectgarbage('setstepmul', 400)
         collectgarbage('setstepmul', cur)
         return cur
      end
      if cmd == 'set' then
         v = tonumber(v)
         assert(v and v >= 10 and v <= 1000, 'multiplier out of range')
         local old = collectgarbage('setstepmul', v)
         if _gc_stock == nil then _gc_stock = old end
      elseif cmd == 'restore' then
         if _gc_stock ~= nil then
            collectgarbage('setstepmul', _gc_stock)
         end
      else
         assert(cmd == 'read', 'unknown command')
      end
      return { ok_n = 1, stepmul = current(), stock = _gc_stock or -1, heap_mib = collectgarbage('count') / 1024 }
   end)
   response:resolve(ok and res or { ok_n = 0, err = tostring(res) })
end

-- Research (tools/cells/stagecost.ps1, stagenight.ps1): what each pipeline stage costs a frame. 'state' reports the AOC
-- modules' stage plans; 'items_hold' / 'lamps_hold' stop V-1003's item and sun maps or its lamp maps from being redrawn
-- while they keep what they last drew (its lab holds: the cadence switches those stages every frame, so a hand switch
-- would not hold). Until G-1343 these modes were 'items_off' / 'lamps_off' and passed an interval of 1e9, which V-1003
-- limits to 8 frames: they measured a slower redraw (every 8th frame instead of every 2nd / 4th), not none. 'restore'
-- ends both holds and lets V-1003, V-1256 and V-1274 write their own stage sets again (it ends what rp_stage held).
-- Every answer carries V-1003's cadence (intervals, holds, and the frames each map stage was drawn).
function RpLabClientHandler:rp_stagecost(session, response, mode)
   if radiant.util.get_config('drive_rpc', false) ~= true then
      response:resolve({ ok_n = 0, err = 'drive_rpc off' })
      return
   end
   mode = tostring(mode or 'state')
   local ok, res = pcall(function()
      local out = { ok_n = 1, mode = mode }
      local H = require 'patches.v1003_hshadow'
      local L = require 'patches.v1256_lod0'
      local W = require 'patches.v1274_waterpass'
      if mode == 'items_hold' then
         out.v1003 = tostring(H.hold_items(true))
      elseif mode == 'lamps_hold' then
         out.v1003 = tostring(H.hold_lamps(true))
      elseif mode == 'restore' then
         H.hold_items(false)
         H.hold_lamps(false)
         out.v1003 = tostring(H.run())
         out.v1256 = tostring(L.run())
         local okw, rw = pcall(W.lab, 'auto')
         out.v1274 = okw and tostring(type(rw) == 'table' and rw.mode or rw) or ('err ' .. tostring(rw))
      end
      local on, deferred, shadows, quality, lamps = H.settings({})
      local spec = H.plan(on, deferred, shadows, quality, lamps)
      local list = {}
      for _, id in ipairs(H.STAGES) do
         if spec and spec[id] then list[#list + 1] = id end
      end
      out.v1003_on = table.concat(list, ',')
      local cad = H.cadence_state()
      out.item_every, out.lamp_every = cad.item_every, cad.lamp_every
      out.hold_items, out.hold_lamps = cad.hold_items and 1 or 0, cad.hold_lamps and 1 or 0
      out.cad_frames, out.item_frames, out.lamp_frames, out.find_frames = cad.cad_frames, cad.item_frames, cad.lamp_frames, cad.find_frames
      local st = L.state()
      out.v1256_state, out.v1256_fog, out.v1256_quad = st.state, st.fog, st.quad
      return out
   end)
   response:resolve(ok and res or { ok_n = 0, err = tostring(res) })
end

-- The frames the client drew, by the engine's own frame callback and clock: 'start' begins a count, 'read' returns the
-- frames and the seconds since then with the median, mean and 99th percentile frame time, 'stop' ends it. PresentMon
-- sees no frame while another program covers the game window; this count does not depend on what is on screen
-- (tools/cells/shadowcpu.ps1).
local _frames = { trace = nil, count = 0, t0 = nil, last = nil, dt = nil }
function RpLabClientHandler:rp_frames(session, response, cmd)
   if radiant.util.get_config('drive_rpc', false) ~= true then
      response:resolve({ ok_n = 0, err = 'drive_rpc off' })
      return
   end
   local ok, res = pcall(function()
      local h = rawget(_G, '_host')
      assert(h and h.get_realtime_us, 'no realtime clock')
      local function now_s()
         return h:get_realtime_us() / 1e6
      end
      if cmd == 'start' then
         if _frames.trace then
            _frames.trace:destroy()
         end
         _frames.count, _frames.t0, _frames.last, _frames.dt = 0, now_s(), nil, {}
         _frames.trace = _radiant.client.trace_render_frame():on_frame_start('aoc frame count', function()
            local now = now_s()
            if _frames.last then
               _frames.dt[#_frames.dt + 1] = now - _frames.last
            end
            _frames.last = now
            _frames.count = _frames.count + 1
         end)
         return { ok_n = 1, frames = 0, secs = 0 }
      end
      local out = { ok_n = 1, frames = _frames.count, secs = _frames.t0 and (now_s() - _frames.t0) or 0 }
      local st = _frame_stats(_frames.dt)
      if st then
         out.mean_ms, out.med_ms, out.p99_ms = st.mean_ms, st.med_ms, st.p99_ms
      end
      if cmd == 'stop' and _frames.trace then
         _frames.trace:destroy()
         _frames.trace = nil
      end
      return out
   end)
   response:resolve(ok and res or { ok_n = 0, err = tostring(res) })
end

-- Shadow research: the on-screen entity whose uri contains `needle` nearest the screen centre (query_scene over a grid
-- of the w x h window, `step` pixels apart), with its world location, so a camera sweep can orbit one object.
function RpLabClientHandler:rp_scene_find(session, response, needle, w, h, step)
   if radiant.util.get_config('drive_rpc', false) ~= true then
      response:resolve({ ok_n = 0, err = 'drive_rpc off' })
      return
   end
   local ok, res = pcall(function()
      needle, w, h, step = tostring(needle), tonumber(w) or 0, tonumber(h) or 0, math.max(4, tonumber(step) or 16)
      assert(w > 0 and h > 0, 'window size missing')
      local seen, best, best_d, hits = {}, nil, math.huge, 0
      for y = 0, h - 1, step do
         for x = 0, w - 1, step do
            for r in _radiant.client.query_scene(x, y):each_result() do
               local e = r.entity
               if e and e:is_valid() then
                  local id = e:get_id()
                  local uri = seen[id] or e:get_uri() or ''
                  seen[id] = uri
                  if uri:find(needle, 1, true) then
                     hits = hits + 1
                     local d = (x - w / 2) ^ 2 + (y - h / 2) ^ 2
                     if d < best_d then best, best_d = e, d end
                  end
               end
            end
         end
      end
      if not best then
         return { ok_n = 0, err = 'not on screen', hits = 0 }
      end
      local mob = best:get_component('mob')
      local loc = mob and mob:get_world_location()
      assert(loc, 'no location')
      return { ok_n = 1, uri = best:get_uri(), id = best:get_id(), x = loc.x, y = loc.y, z = loc.z, hits = hits,
               facing = mob:get_facing() }
   end)
   response:resolve(ok and res or { ok_n = 0, err = tostring(res) })
end

-- AOC weather A/B: on 0 makes the next weather change keep the stock particle effect, 1 lets the GPU pass take over
-- again (patches/aoc_weather.lua); the cell changes the weather afterwards so the choice applies.
function RpLabClientHandler:rp_gpu_weather(session, response, on)
   if radiant.util.get_config('drive_rpc', false) ~= true then
      response:resolve({ ok_n = 0, err = 'drive_rpc off' })
      return
   end
   local ok, M = pcall(function()
      local m = require('patches.aoc_weather')
      return m
   end)
   if not ok or type(M) ~= 'table' then
      response:resolve({ ok_n = 0, err = 'aoc_weather missing' })
      return
   end
   M.runtime_off = tonumber(on) ~= 1
   local c = M.counters or {}
   response:resolve({ ok_n = 1, gpu = M.runtime_off and 0 or 1, taken = c.taken or 0, stock = c.stock or 0, faults = c.faults or 0 })
end

-- AOC shadows lab: low views take the window around the far hit point as before (on = 0) or at the camera (1).
function RpLabClientHandler:rp_low_views(session, response, on)
   if radiant.util.get_config('drive_rpc', false) ~= true then
      response:resolve({ ok_n = 0, err = 'drive_rpc off' })
      return
   end
   local ok, res = pcall(function() return require('patches.v1003_hshadow').lab_low_views(tonumber(on) ~= 0) end)
   response:resolve({ ok_n = ok and 1 or 0, low_n = (ok and res) and 1 or 0, err = ok and '' or tostring(res) })
end

-- Shader diagnostics: sets one engine global vec4 (only names starting with aocDiag or aocLampDiag; full-screen passes
-- read globals, light loops do not).
function RpLabClientHandler:rp_uniform(session, response, name, x, y, z, w)
   if radiant.util.get_config('drive_rpc', false) ~= true then
      response:resolve({ ok_n = 0, err = 'drive_rpc off' })
      return
   end
   if type(name) ~= 'string' or not (name:find('^aocDiag') or name:find('^aocLampDiag')) then
      response:resolve({ ok_n = 0, err = 'name not allowed' })
      return
   end
   local ok, err = pcall(_radiant.renderer.set_global_uniform_vec4, name, tonumber(x) or 0, tonumber(y) or 0,
      tonumber(z) or 0, tonumber(w) or 0)
   response:resolve({ ok_n = ok and 1 or 0, err = ok and nil or tostring(err) })
end

-- AOC shadows lab: holds the lamp shadow maps as they are (on = 1) or lets them redraw again (0), so a cell can
-- photograph one paused frame whose lamp maps are a known time old; age_ms (optional) sets the figure margin for maps
-- that old.
function RpLabClientHandler:rp_lamp_hold(session, response, on, age_ms)
   if radiant.util.get_config('drive_rpc', false) ~= true then
      response:resolve({ ok_n = 0, err = 'drive_rpc off' })
      return
   end
   local ok, M = pcall(function()
      local m = require('patches.v1003_hshadow')
      return m
   end)
   if not ok or type(M) ~= 'table' or type(M.hold_lamps) ~= 'function' then
      response:resolve({ ok_n = 0, err = 'v1003_hshadow missing' })
      return
   end
   local held = M.hold_lamps(tonumber(on) == 1, tonumber(age_ms))
   local st = type(M._figure_state) == 'function' and M._figure_state() or {}
   response:resolve({ ok_n = 1, held = held and 1 or 0, margin = st.margin, dt_ms = st.dt and st.dt * 1000 or nil,
                      speed = st.speed })
end

-- V-1197 (tools/cells/v1197.ps1): the client VM's aoc/lib/clock_us.lua with its raw input offset so the 32-bit wrap
-- comes `to_wrap_s` seconds from now ('shift'), put back ('unshift'), or read ('state'). The library's receipt is held
-- back while shifted (a cell never writes it).
local _clock_keep = nil
function RpLabClientHandler:rp_clock(session, response, cmd, to_wrap_s)
   if radiant.util.get_config('drive_rpc', false) ~= true then
      response:resolve({ ok_n = 0, err = 'drive_rpc off' })
      return
   end
   local ok, res = pcall(function()
      local C = require('lib.clock_us')
      if cmd == 'shift' then
         assert(_clock_keep == nil, 'the clock is already shifted')
         local real = C._deps.raw
         local s = tonumber(to_wrap_s) or 30
         local off = (C.WRAP - s * 1000000) - real()
         if off < 0 then off = off + C.WRAP end
         _clock_keep = real
         C._cell_active = true
         C._deps.raw = function() return (real() + off) % C.WRAP end
      elseif cmd == 'unshift' then
         if _clock_keep then C._deps.raw = _clock_keep; _clock_keep = nil end
         C.now_us()
         C._cell_active = false
      end
      local whole = C.now_us()
      -- whole goes as text too: an integral number above 2^32 came back as its low 32 bits (cells_fix_20261117_082650)
      return { ok_n = 1, raw = C._deps.raw(), whole = whole, whole_text = string.format('%.0f', whole), enabled = C.enabled() and 1 or 0,
               wraps = C.counters.wraps, delivered = C.counters.delivered, shifted = _clock_keep and 1 or 0 }
   end)
   response:resolve(ok and res or { ok_n = 0, err = tostring(res) })
end

-- Lamp-flame lab (2026-11-24, research; tools/cells/flamelab.ps1): one mesh node holding `k` sparkle particles for
-- every emitter in `emitters` ({x, y, z} world positions from the server's CELL.flame_lab 'swap'), drawn with
-- materials/aoc_flame_batch.material.json (TRANSLUCENT and BLOOM, aoc/data/flames/aoc_flame_batch.shader). A particle
-- is a cube of eight vertices: position = its emitter, normal = the cube corner, colour = four random bytes the shader
-- turns into its path and age. 'build' replaces any earlier mesh; 'clear' destroys it. `corner_scale` (default 1)
-- enlarges every cube: the lab's positive control that the mesh is drawn at all. `material` picks the particle kind's
-- shader (default the sparkles; materials/aoc_flame_glow.material.json for bantonia's window glow).
local _flame = { node = nil }
local CUBE = { 1, 3, 7, 1, 7, 5, 0, 4, 6, 0, 6, 2, 2, 6, 7, 2, 7, 3, 0, 1, 5, 0, 5, 4, 4, 5, 7, 4, 7, 6, 0, 2, 3, 0, 3, 1 }
function RpLabClientHandler:rp_flame_batch(session, response, cmd, emitters, k, corner_scale, material)
   if radiant.util.get_config('drive_rpc', false) ~= true then
      response:resolve({ ok_n = 0, err = 'drive_rpc off' })
      return
   end
   local ok, res = pcall(function()
      if _flame.node then
         _flame.node:destroy()
         _flame.node = nil
      end
      if cmd ~= 'build' then return { ok_n = 1, cleared = 1 } end
      local Mesh, Vertex, Color4, Point3 = _radiant.csg.Mesh, _radiant.csg.Vertex, _radiant.csg.Color4, _radiant.csg.Point3
      local rng = _radiant.math.get_default_rng()
      local per = tonumber(k) or 24
      local half = 0.5 * (tonumber(corner_scale) or 1)
      local mesh = Mesh()
      local n, verts = 0, 0
      for _, em in ipairs(emitters or {}) do
         local p = Point3(tonumber(em[1]), tonumber(em[2]), tonumber(em[3]))
         for _ = 1, per do
            local c = Color4(rng:get_int(0, 255), rng:get_int(0, 255), rng:get_int(0, 255), rng:get_int(0, 255))
            local base
            for corner = 0, 7 do
               local cx = (corner % 2 == 1) and half or -half
               local cy = (math.floor(corner / 2) % 2 == 1) and half or -half
               local cz = (math.floor(corner / 4) % 2 == 1) and half or -half
               local idx = mesh:add_vertex(Vertex(p, Point3(cx, cy, cz), c))
               if corner == 0 then base = idx end
            end
            for _, ci in ipairs(CUBE) do mesh:add_index(base + ci) end
            verts = verts + 8
         end
         n = n + 1
      end
      if n == 0 then return { ok_n = 0, err = 'no emitters' } end
      _flame.node = _radiant.client.create_mesh_node(RenderRootNode, mesh)
      _flame.node:set_can_query(false)
      _flame.node:set_material(material and tostring(material) or 'materials/aoc_flame_batch.material.json')
      return { ok_n = 1, emitters = n, particles = n * per, vertices = verts, corner_scale = half * 2 }
   end)
   response:resolve(ok and res or { ok_n = 0, err = tostring(res) })
end

-- Lamp rebuild spike (V-1309, 2026-11-24, research; tools/cells/lampspike.ps1): one mesh node per baked cubemitter
-- `file` (tools/gen_lamp_particles.py, lib/lamp_particles_map.lua) with the file's k particle slots for every entry of
-- `lamps` ({lamp id, x, y, z, ...}: the lamp and its removed track's offset, from CELL.flame_lab 'swap'). The client
-- reads the emitter's place itself in candidate forms the cell checks against the engine's own emitters (R = the
-- lamp's facing, mo = its mob model origin): plain = world location + R(offset), model = location + mo + R(offset),
-- model_rot = location + R(mo + offset), wt = the mob's world transform position + R(offset), rend = the render
-- entity's position + R(offset), mnode = location + the render model node's own position + R(offset); `formula` picks the one the mesh uses (default plain); with 'abs' the entry's x, y, z
-- are the emitter's world position itself (the lab places the mesh on the engine's own emitters). A slot is a cube of eight
-- vertices: position = the emitter, normal = the corner (+-0.5), colour bytes = emitter seed, slot number, emitter
-- phase. 'build' replaces the file's mesh and returns every candidate; 'clear' destroys every mesh.
local _lamp = { nodes = {} }
function RpLabClientHandler:rp_lamp_particles(session, response, cmd, file, lamps, formula)
   if radiant.util.get_config('drive_rpc', false) ~= true then
      response:resolve({ ok_n = 0, err = 'drive_rpc off' })
      return
   end
   local ok, res = pcall(function()
      if cmd == 'clear' then
         local n = 0
         for f, node in pairs(_lamp.nodes) do
            node:destroy()
            _lamp.nodes[f] = nil
            n = n + 1
         end
         return { ok_n = 1, cleared = n }
      end
      local MAP = require('lib.lamp_particles_map')
      local m = MAP[tostring(file)]
      if not m then return { ok_n = 0, err = 'file not baked: ' .. tostring(file) } end
      if _lamp.nodes[file] then
         _lamp.nodes[file]:destroy()
         _lamp.nodes[file] = nil
      end
      local Mesh, Vertex, Color4, Point3 = _radiant.csg.Mesh, _radiant.csg.Vertex, _radiant.csg.Color4, _radiant.csg.Point3
      local rng = _radiant.math.get_default_rng()
      local mesh = Mesh()
      local pick = formula and tostring(formula) or 'plain'
      local n, missing, cands = 0, 0, { plain = {}, model = {}, model_rot = {}, wt = {}, rend = {}, mnode = {} }
      local info = {}   -- the first lamps' mob data, for fitting the engine's place of the effect node
      local function r3(x, y, z) return { math.floor(x * 1000 + 0.5) / 1000, math.floor(y * 1000 + 0.5) / 1000, math.floor(z * 1000 + 0.5) / 1000 } end
      for _, l in ipairs(lamps or {}) do
         local e = radiant.entities.get_entity(tonumber(l[1]))
         local okl, loc = pcall(function() return e and radiant.entities.get_world_location(e) end)
         if okl and loc then
            local r = math.rad(radiant.entities.get_facing(e) or 0)
            local c, s = math.cos(r), math.sin(r)
            local mob = e:get_component('mob')
            local okm, mo = pcall(function() return mob:get_model_origin() end)
            local mx, my, mz = 0, 0, 0
            if okm and mo then mx, my, mz = mo.x, mo.y, mo.z end
            local ox, oy, oz = tonumber(l[2]) or 0, tonumber(l[3]) or 0, tonumber(l[4]) or 0
            local function turned(x, z) return x * c + z * s, -x * s + z * c end
            local px, pz = turned(ox, oz)
            local qx, qz = turned(ox + mx, oz + mz)
            local forms = {
               plain = { loc.x + px, loc.y + oy, loc.z + pz },
               model = { loc.x + mx + px, loc.y + my + oy, loc.z + mz + pz },
               model_rot = { loc.x + qx, loc.y + my + oy, loc.z + qz },
            }
            local okw, wt = pcall(function() return mob:get_world_transform() end)
            if okw and wt and wt.position then
               forms.wt = { wt.position.x + px, wt.position.y + oy, wt.position.z + pz }
            end
            local okr, rp = pcall(function() return _radiant.client.get_render_entity(e):get_position() end)
            if okr and rp then forms.rend = { rp.x + px, rp.y + oy, rp.z + pz } end
            local okn, np = pcall(function() return _radiant.client.get_render_entity(e):get_model():get_position() end)
            if okn and np then forms.mnode = { loc.x + np.x + px, loc.y + np.y + oy, loc.z + np.z + pz } end
            for k, v in pairs(forms) do cands[k][#cands[k] + 1] = r3(v[1], v[2], v[3]) end
            if #info < 24 then
               local row = { id = tonumber(l[1]), facing = radiant.entities.get_facing(e) or 0, loc = r3(loc.x, loc.y, loc.z) }
               pcall(function() row.align = mob:get_align_to_grid_flags() end)
               pcall(function() local ro = mob:get_region_origin(); row.ro = r3(ro.x, ro.y, ro.z) end)
               row.mo = { mx, my, mz }
               pcall(function()
                  local rcs = e:get_component('region_collision_shape')
                  local b = rcs and rcs:get_region():get():get_bounds()
                  if b then row.rcs = { b.min.x, b.min.y, b.min.z, b.max.x, b.max.y, b.max.z } end
               end)
               pcall(function() row.uri = e:get_uri() end)
               info[#info + 1] = row
            end
            local f = forms[pick] or forms.plain
            if pick == 'abs' then f = { ox, oy, oz } end
            local p = Point3(f[1], f[2], f[3])
            local seed, phase = rng:get_int(0, 255), rng:get_int(0, 255)
            for slot = 0, m.k - 1 do
               local col = Color4(seed, slot, phase, 255)
               local base
               for corner = 0, 7 do
                  local cx = (corner % 2 == 1) and 0.5 or -0.5
                  local cy = (math.floor(corner / 2) % 2 == 1) and 0.5 or -0.5
                  local cz = (math.floor(corner / 4) % 2 == 1) and 0.5 or -0.5
                  local idx = mesh:add_vertex(Vertex(p, Point3(cx, cy, cz), col))
                  if corner == 0 then base = idx end
               end
               for _, ci in ipairs(CUBE) do mesh:add_index(base + ci) end
            end
            n = n + 1
         else
            missing = missing + 1
         end
      end
      if n == 0 then return { ok_n = 0, err = 'no lamp with a place', missing = missing } end
      local node = _radiant.client.create_mesh_node(RenderRootNode, mesh)
      node:set_can_query(false)
      node:set_material(m.material)
      _lamp.nodes[file] = node
      return { ok_n = 1, emitters = n, missing = missing, k = m.k, material = m.material, formula = pick,
               plain = cands.plain, model = cands.model, model_rot = cands.model_rot, wt = cands.wt, rend = cands.rend,
               mnode = cands.mnode, info = info }
   end)
   response:resolve(ok and res or { ok_n = 0, err = tostring(res) })
end

-- V-1309 (tools/cells/v1309.ps1): the client side's state and, with `places`, the emitter places it built per particle
-- file (aoc/patches/v1309_lampparts_client.lua); with a number `probe` (tools/cells/nightcam.ps1) the cost of one full
-- emitter pass against one scan, each timed `probe` times; `probe` = 'reset' clears the longest-step counters first.
function RpLabClientHandler:rp_v1309_state(session, response, places, probe)
   if radiant.util.get_config('drive_rpc', false) ~= true then
      response:resolve({ ok_n = 0, err = 'drive_rpc off' })
      return
   end
   local ok, res = pcall(function()
      local M = require('patches.v1309_lampparts_client')
      if probe == 'reset' then M.reset_max() end
      local out = { ok_n = 1 }
      -- 'blame' arms (or clears) the long-gap record after reading it; 'bench:<n>' builds n particle cubes, timed
      for k, v in pairs(M.blame(false) or {}) do out['blame_' .. k] = v end
      if probe == 'blame' then M.blame(true) end
      if type(probe) == 'string' and probe:sub(1, 6) == 'bench:' then
         for k, v in pairs(M.bench(tonumber(probe:sub(7)) or 0)) do out['bench_' .. k] = v end
      end
      for k, v in pairs(M.state()) do out[k] = v end
      if places then out.places = M.places(2000) end
      local n = tonumber(probe)
      if n and n > 0 then
         for k, v in pairs(M.probe(math.min(n, 10))) do out['probe_' .. k] = v end
      end
      return out
   end)
   response:resolve(ok and res or { ok_n = 0, err = tostring(res) })
end

-- V-1312 lab (tools/cells/v1312.ps1): 'on' / 'off' switch the path tail fix (off: the stock body, second nodes
-- dropped), 'redraw' makes every renderer that drew draw again now, 'state' reads its counters.
function RpLabClientHandler:rp_v1312(session, response, mode)
   if radiant.util.get_config('drive_rpc', false) ~= true then
      response:resolve({ ok_n = 0, err = 'drive_rpc off' })
      return
   end
   local ok, res = pcall(function()
      local M = require('patches.v1312_pathtail')
      local out = { ok_n = 1, mode = tostring(mode) }
      if mode == 'on' then M.set_on(true) elseif mode == 'off' then M.set_on(false) end
      if mode == 'redraw' or mode == 'on' or mode == 'off' then out.redrawn, out.redraw_faults = M.redraw_all() end
      for k, v in pairs(M.state()) do out[k] = v end
      return out
   end)
   response:resolve(ok and res or { ok_n = 0, err = tostring(res) })
end

-- V-1387 lab (tools/cells/v1387.ps1): 'arm' counts the outline renderer's _update_shape calls (a counting wrapper on the
-- stock renderer class, put back by 'disarm'); every mode also reads V-1387's counters, the buildings and the stored
-- is_active of the building the build editor works on. The mode switches themselves come from the page.
local _v1387_arm = nil
function RpLabClientHandler:rp_v1387(session, response, mode)
   if radiant.util.get_config('drive_rpc', false) ~= true then
      response:resolve({ ok_n = 0, err = 'drive_rpc off' })
      return
   end
   local ok, res = pcall(function()
      local out = { ok_n = 1, mode = tostring(mode) }
      local R = radiant.mods.require('stonehearth.renderers.building2.active_building_renderer')
      if mode == 'arm' and not _v1387_arm then
         local st = { n = 0, orig = R._update_shape }
         R._update_shape = function(self, ...) st.n = st.n + 1; return st.orig(self, ...) end
         _v1387_arm = st
         out.armed = 1
      end
      out.renders = _v1387_arm and _v1387_arm.n or -1
      if mode == 'disarm' and _v1387_arm then
         R._update_shape = _v1387_arm.orig
         _v1387_arm = nil
         out.disarmed = 1
      end
      local M = require('patches.v1387_activebuilding')   -- radiant's require: AOC modules are not in package.loaded under the short name
      local C = radiant.mods.require('stonehearth.components.building2.active_building')
      out.installed = (type(C) == 'table' and rawget(C, '_aoc_v1387') == true) and 1 or 0
      local c = M and M.counters
      out.same = c and c.same or -1
      out.changed = c and c.changed or -1
      out.other = c and c.other or -1
      out.delivered = c and c.delivered or -1
      local B = stonehearth.building
      local n, actives, cur_active = 0, 0, 'none'
      local cur = B and B:get_current_building_id() or -1
      if B and B._buildings then
         for id, b in B._buildings:each() do
            n = n + 1
            local bc = b:get('stonehearth:build2:building')
            local ae = bc and bc._building_active_entity
            local ab = ae and ae:get('stonehearth:build2:active_building')
            local v = ab and ab._sv.is_active
            if v == true then actives = actives + 1 end
            if id == cur then cur_active = tostring(v) end
         end
      end
      out.buildings, out.actives, out.current, out.current_active = n, actives, cur, cur_active
      out.ui_mode = tostring(stonehearth.renderer:get_ui_mode())
      return out
   end)
   response:resolve(ok and res or { ok_n = 0, err = tostring(res) })
end

-- V-1503 lab (tools/cells/v1503snow.ps1, overlay v1503snow): every shadow node V-1503 placed gets `material` (a horde
-- material path; '' puts V-1503's own back), and with `visible` the drawn structures it changed get the stock material
-- or its own, so a cell compares pictures of the same paused frame.
function RpLabClientHandler:rp_v1503_material(session, response, material, visible)
   if radiant.util.get_config('drive_rpc', false) ~= true then
      response:resolve({ ok_n = 0, err = 'drive_rpc off' })
      return
   end
   local ok, res = pcall(function()
      local V = require('patches.v1503_wholeshadow')   -- radiant's require: AOC modules are not in package.loaded under the short name
      local m = (type(material) == 'string' and material ~= '') and material or nil
      local n = V.lab_material(m)
      -- `visible`: 'stock' gives the drawn structures V-1503 changed their stock material back, 'aoc' V-1503's
      local nv = (visible == 'stock' or visible == 'aoc') and V.lab_visible(visible) or -1
      return { ok_n = 1, nodes = n, material = m or V.MATERIAL, placed = V.counters.placed, visible_nodes = nv,
               visible = V.counters.visible, visible_kept = V.counters.visible_kept }
   end)
   response:resolve(ok and res or { ok_n = 0, err = tostring(res) })
end

-- V-1591 lab (tools/cells/v1591.ps1): V-1591's counters and, for every client building, its widgets, visibility
-- handles, pending render entities and whether it holds the render-dispatch listener. Reads only.
function RpLabClientHandler:rp_v1591(session, response)
   if radiant.util.get_config('drive_rpc', false) ~= true then
      response:resolve({ ok_n = 0, err = 'drive_rpc off' })
      return
   end
   local ok, res = pcall(function()
      local out = { ok_n = 1 }
      local M = require('patches.v1591_renderlistener')   -- radiant's require: AOC modules are not in package.loaded under the short name
      local C = radiant.mods.require('stonehearth.components.building2.client_building')
      out.installed = (type(C) == 'table' and rawget(C, '_aoc_v1591') == true) and 1 or 0
      for k, v in pairs(M.state()) do out['m_' .. k] = v end
      local B = stonehearth.building
      local n, widgets, handles, pending, listening, pending_b = 0, 0, 0, 0, 0, 0
      if B and B._buildings then
         for _, b in B._buildings:each() do
            local bc = b:get('stonehearth:build2:building')
            if bc then
               n = n + 1
               for _ in pairs(bc._widgets or {}) do widgets = widgets + 1 end
               for _ in pairs(bc._building_visibility_handles or {}) do handles = handles + 1 end
               local p = 0
               for _ in pairs(bc._pending_render_entities or {}) do p = p + 1 end
               pending = pending + p
               if p > 0 then pending_b = pending_b + 1 end
               if bc._on_re_creation_listener ~= nil then listening = listening + 1 end
            end
         end
      end
      out.buildings, out.widgets, out.handles, out.pending, out.pending_buildings, out.listening = n, widgets, handles, pending, pending_b, listening
      out.ui_mode = tostring(stonehearth.renderer:get_ui_mode())
      return out
   end)
   response:resolve(ok and res or { ok_n = 0, err = tostring(res) })
end

-- V-1592 cell (tools/cells/v1592.ps1). On a real building of the town, with its own state put back in the same call:
--   stale      a bid X whose widget has a visibility handle gets, as its waiting render entry, the entity of another
--              widget Y whose render entity exists (the removed part of a reused bid); the building's own render
--              handler then runs. Reports whether X kept its handle and whether the entry is gone; the handle a stock
--              run made on Y is destroyed and X's handle put back.
--   blueprint  a bid no building uses gets a waiting blueprint entry; the building's own removal of that bid runs
--              (inside pcall: with no data for the bid the stock body throws). Reports whether the entry is gone.
-- The module's cell flag is set while it runs (no receipt).
function RpLabClientHandler:rp_v1592(session, response, action)
   if radiant.util.get_config('drive_rpc', false) ~= true then
      response:resolve({ ok_n = 0, err = 'drive_rpc off' })
      return
   end
   local M = require('patches.v1592_stalepending')
   local ok, res = pcall(function()
      local out = { ok_n = 1, action = tostring(action) }
      local C = radiant.mods.require('stonehearth.components.building2.client_building')
      out.installed = (type(C) == 'table' and rawget(C, '_aoc_v1592') == true) and 1 or 0
      local B = stonehearth.building
      local pick
      if B and B._buildings then
         for _, b in B._buildings:each() do
            local bc = b:get('stonehearth:build2:building')
            if not pick and bc and type(bc._widgets) == 'table' then
               local x, y
               for bid, w in pairs(bc._widgets) do
                  if bc._building_visibility_handles[bid] and w._entity and _radiant.client.get_render_entity(w._entity) then
                     if not x then x = bid elseif not y then y = bid end
                  end
               end
               if x and y then pick = { bc = bc, x = x, y = y } end
            end
         end
      end
      assert(pick, 'no building with two widgets that have handles')
      local bc = pick.bc
      M._cell_active = true
      if action == 'stale' then
         local x, wy = pick.x, bc._widgets[pick.y]
         local hx, p0 = bc._building_visibility_handles[x], bc._pending_render_entities[x]
         bc._pending_render_entities[x] = wy._entity
         local okh, errh = pcall(bc._on_render_entities_created, bc)
         local h1 = bc._building_visibility_handles[x]
         out.kept = rawequal(h1, hx) and 1 or 0
         out.left = (bc._pending_render_entities[x] ~= nil) and 1 or 0
         out.handler_ok = okh and 1 or 0
         if not okh then out.handler_err = tostring(errh) end
         if not rawequal(h1, hx) and h1 ~= nil then pcall(function() h1:destroy() end) end
         bc._building_visibility_handles[x] = hx
         bc._pending_render_entities[x] = p0
         out.x, out.y = x, pick.y
      elseif action == 'blueprint' then
         local fake = -424242
         assert(bc._pending_blueprints[fake] == nil and bc._widgets[fake] == nil, 'the cell bid is in use')
         bc._pending_blueprints[fake] = { aoc_cell = true }
         local okr, errr = pcall(bc._on_remove_building_data, bc, fake)
         out.left = (bc._pending_blueprints[fake] ~= nil) and 1 or 0
         out.remove_ok = okr and 1 or 0
         if not okr then out.remove_err = tostring(errr):sub(1, 120) end
         bc._pending_blueprints[fake] = nil
      end
      for k, v in pairs(M.state()) do out['m_' .. k] = v end
      return out
   end)
   M._cell_active = false
   response:resolve(ok and res or { ok_n = 0, err = tostring(res) })
end

-- G-1343 census (tools/cells/g1343.ps1): the counters of patches/g1343_census.lua (fixture owner lookups, path redraws).
-- Reads only.
function RpLabClientHandler:rp_g1343_census(session, response)
   if radiant.util.get_config('drive_rpc', false) ~= true then
      response:resolve({ ok_n = 0, err = 'drive_rpc off' })
      return
   end
   local ok, res = pcall(function()
      local G = require('patches.g1343_census')
      local out = G.state()
      out.ok_n = 1
      return out
   end)
   response:resolve(ok and res or { ok_n = 0, err = tostring(res) })
end

-- Scene-node lab (2026-11-24, research; tools/cells/nodelab.ps1): sets `material` on the model of every entity in
-- `ids` (render_entity:get_model():set_material(material, true), as V-070 does), so a cell can compare the frame with
-- the voxel material against variants that carry fewer contexts (aoc/data/nodelab). Pixels must not change: the
-- variants keep every context the HD pipeline and the portrait draw.
function RpLabClientHandler:rp_material_lab(session, response, ids, material)
   if radiant.util.get_config('drive_rpc', false) ~= true then
      response:resolve({ ok_n = 0, err = 'drive_rpc off' })
      return
   end
   local ok, res = pcall(function()
      local set, missing, failed = 0, 0, 0
      for _, id in ipairs(ids or {}) do
         local e = radiant.entities.get_entity(tonumber(id))
         local re = e and _radiant.client.get_render_entity(e)
         if re and re:is_valid() then
            local okm = pcall(function() re:get_model():set_material(tostring(material), true) end)
            if okm then set = set + 1 else failed = failed + 1 end
         else
            missing = missing + 1
         end
      end
      return { ok_n = 1, set = set, missing = missing, failed = failed, material = tostring(material) }
   end)
   response:resolve(ok and res or { ok_n = 0, err = tostring(res) })
end

-- Tree batching probe (Alviun 2026-11-30 "börja med träden"; memory static-batching-project): for the first `limit`
-- tree ids, what a merged mesh would need: the uri's model_variants and render_info data, the render entity's scale,
-- the mob's facing and place, and whether a model file reads into a coloured voxel region on the client
-- (_radiant.voxel.create_qubicle_brush(file):paint_once(), as landmark_lib does) and at what cost. Reads only.
function RpLabClientHandler:rp_treebatch(session, response, cmd, ids, limit)
   if radiant.util.get_config('drive_rpc', false) ~= true then
      response:resolve({ ok_n = 0, err = 'drive_rpc off' })
      return
   end
   local ok, res = pcall(function()
      local host = rawget(_G, '_host')
      local function now() return host and host.get_realtime_us and host:get_realtime_us() or 0 end
      local out = { ok_n = 1, cmd = tostring(cmd), voxel_api = (rawget(_G, '_radiant') and _radiant.voxel and _radiant.voxel.create_qubicle_brush) and 1 or 0 }
      local rows, files, nfiles = {}, {}, 0
      local n = 0
      for _, id in ipairs(ids or {}) do
         if n >= (tonumber(limit) or 8) then break end
         local e = radiant.entities.get_entity(tonumber(id))
         if e and e:is_valid() then
            n = n + 1
            local uri = e:get_uri()
            local mv = radiant.entities.get_component_data(uri, 'model_variants')
            local json = radiant.resources.load_json(uri)
            local ri = json and json.components and json.components.render_info
            local okp, canon = pcall(radiant.resources.convert_to_canonical_path, uri)
            local dir = okp and type(canon) == 'string' and canon:match('^(.*/)') or ''
            local re = _radiant.client.get_render_entity(e)
            local okf, facing = pcall(radiant.entities.get_facing, e)
            local okl, loc = pcall(radiant.entities.get_world_grid_location, e)
            local okb, aabb = pcall(function() local b = re:get_node():get_aabb(); return string.format('%.2f,%.2f,%.2f..%.2f,%.2f,%.2f', b.min.x, b.min.y, b.min.z, b.max.x, b.max.y, b.max.z) end)
            local mvs = mv and radiant.util.table_tostring(mv) or 'nil'
            local function add(f)
               if f:sub(1, 1) ~= '/' then f = dir .. f end
               if not files[f] then files[f] = uri; nfiles = nfiles + 1 end
            end
            for f in mvs:gmatch('file%(([^%)]+)%)') do add(f) end
            for f in mvs:gmatch('"([^"]+%.qb)"') do add(f) end
            rows[#rows + 1] = string.format('%d %s facing=%s loc=%s aabb=%s ri=%s mv=%s', tonumber(id), tostring(uri),
               okf and tostring(facing) or 'err', okl and tostring(loc) or 'err', okb and aabb or 'err',
               ri and radiant.util.table_tostring(ri):gsub('%s+', ' '):sub(1, 120) or 'nil', mvs:gsub('%s+', ' '):sub(1, 260))
         end
      end
      out.rows = table.concat(rows, ' || ')
      if cmd == 'batch' or cmd == 'unbatch' then
         -- the final probe: every listed tree drawn as part of one voxel node per CELL x CELL area (its shown model,
         -- turned by its facing, at its place; the area's mean sink), the trees' own nodes hidden; 'unbatch' destroys
         -- the areas and shows the trees again
         local st = rawget(RpLabClientHandler, '_treebatch') or { nodes = {}, hidden = {} }
         rawset(RpLabClientHandler, '_treebatch', st)
         for _, node in pairs(st.nodes) do pcall(function() node:destroy() end) end
         for _, re in pairs(st.hidden) do pcall(function() re:get_node():set_visible(true) end) end
         st.nodes, st.hidden = {}, {}
         if cmd == 'unbatch' then return { ok_n = 1, cmd = 'unbatch' } end
         local CELL = 32
         local Region3, Point3 = _radiant.csg.Region3, _radiant.csg.Point3
         local cache, areas = {}, {}
         local trees, nomodel, mismatch, sinkmin, sinkmax = 0, 0, 0, 1, -1
         local bad = {}
         local t0 = now()
         for _, id in ipairs(ids or {}) do
            local e = radiant.entities.get_entity(tonumber(id))
            local re = e and e:is_valid() and _radiant.client.get_render_entity(e)
            if re then
               local okv, vname = pcall(function() return e:get_component('render_info'):get_model_variant() end)
               local file
               pcall(function()
                  local v = e:get_component('model_variants'):get_variant((okv and vname ~= '' and vname) or 'default')
                  for mdl in v:each_model() do file = file or tostring(mdl) end
               end)
               local okl, loc = pcall(radiant.entities.get_world_grid_location, e)
               local okf, facing = pcall(radiant.entities.get_facing, e)
               local okb, b = pcall(function() return re:get_node():get_aabb() end)
               if file and okl and loc and okf and okb then
                  local base = cache[file]
                  if not base then base = _radiant.voxel.create_qubicle_brush(file):paint_once(); cache[file] = base end
                  local deg = (math.floor((facing or 0) / 90 + 0.5) * 90) % 360
                  local r = base:rotated(deg):translated(Point3(loc.x, loc.y, loc.z))
                  local rb = r:get_bounds()
                  local sink = b.min.y - rb.min.y
                  if math.abs(b.min.x - (rb.min.x - 0.5)) > 0.01 or math.abs(b.min.z - (rb.min.z - 0.5)) > 0.01
                        or math.abs(b.max.x - (rb.max.x - 0.5)) > 0.01 or math.abs(b.max.z - (rb.max.z - 0.5)) > 0.01 then
                     mismatch = mismatch + 1
                     if #bad < 4 then bad[#bad + 1] = string.format('%d deg=%d node=%.1f,%.1f..%.1f,%.1f region=%d,%d..%d,%d', tonumber(id), deg, b.min.x, b.min.z, b.max.x, b.max.z, rb.min.x, rb.min.z, rb.max.x, rb.max.z) end
                  else
                     local key = math.floor(loc.x / CELL) .. ',' .. math.floor(loc.z / CELL)
                     local a = areas[key]
                     if not a then a = { region = Region3(), sink = 0, n = 0, ents = {} }; areas[key] = a end
                     a.region:add_region(r)
                     a.sink, a.n = a.sink + sink, a.n + 1
                     a.ents[#a.ents + 1] = re
                     sinkmin, sinkmax = math.min(sinkmin, sink), math.max(sinkmax, sink)
                     trees = trees + 1
                  end
               else
                  nomodel = nomodel + 1
               end
            end
         end
         local t1 = now()
         local nodes = 0
         for key, a in pairs(areas) do
            local node = _radiant.client.create_voxel_node(RenderRootNode, a.region, 'materials/tree.material.json', Point3(-0.5, a.sink / a.n, -0.5))
            if node then
               pcall(function() node:set_can_query(false) end)
               st.nodes[key] = node
               nodes = nodes + 1
               for _, re in ipairs(a.ents) do
                  re:get_node():set_visible(false)
                  st.hidden[#st.hidden + 1] = re
               end
            end
         end
         return { ok_n = 1, cmd = 'batch', trees = trees, areas = nodes, nomodel = nomodel, mismatch = mismatch,
                  bad = table.concat(bad, ' | '), files = (function() local n = 0; for _ in pairs(cache) do n = n + 1 end; return n end)(),
                  sink_min = sinkmin, sink_max = sinkmax, collect_us = t1 - t0, build_us = now() - t1 }
      end
      if cmd == 'variant' then
         -- which 'one_of' model each tree shows: its active variant, the variant's models as the component lists them,
         -- and every candidate's bounds (turned by the facing) against the render node's measured size
         local vrows = {}
         local m = 0
         for _, id in ipairs(ids or {}) do
            if m >= (tonumber(limit) or 8) then break end
            local e = radiant.entities.get_entity(tonumber(id))
            if e and e:is_valid() then
               m = m + 1
               local okv, vname = pcall(function() return e:get_component('render_info'):get_model_variant() end)
               local listed = {}
               pcall(function()
                  local v = e:get_component('model_variants'):get_variant((okv and vname ~= '' and vname) or 'default')
                  for mdl in v:each_model() do listed[#listed + 1] = tostring(mdl) end
               end)
               local okb, size = pcall(function()
                  local b = _radiant.client.get_render_entity(e):get_node():get_aabb()
                  return { x = b.max.x - b.min.x, y = b.max.y - b.min.y, z = b.max.z - b.min.z }
               end)
               local cands = {}
               local json = radiant.entities.get_component_data(e:get_uri(), 'model_variants') or {}
               local vj = json[(okv and vname ~= '' and vname) or 'default'] or json.default or {}
               for _, mm in ipairs(vj.models or {}) do
                  if type(mm) == 'table' and mm.items then
                     for k, f in ipairs(mm.items) do
                        local okc, d = pcall(function()
                           local b = _radiant.voxel.create_qubicle_brush(f):paint_once():get_bounds()
                           return string.format('%dx%dx%d', b.max.x - b.min.x, b.max.y - b.min.y, b.max.z - b.min.z)
                        end)
                        cands[#cands + 1] = string.format('%d:%s=%s', k, (f:match('([^/]+)%.qb$') or f), okc and d or 'err')
                     end
                  elseif type(mm) == 'string' then
                     cands[#cands + 1] = 'fixed:' .. (mm:match('([^/]+)%.qb$') or mm)
                  end
               end
               vrows[#vrows + 1] = string.format('%d variant=%s listed=[%s] node=%s cands=[%s] id%%n=%s', tonumber(id),
                  okv and tostring(vname) or 'err', table.concat(listed, ','):gsub('/stonehearth/entities/trees/', ''),
                  okb and string.format('%.1fx%.1fx%.1f', size.x, size.y, size.z) or 'err', table.concat(cands, ' '),
                  #cands > 0 and tostring(tonumber(id) % #cands + 1) or '-')
            end
         end
         out.variants = table.concat(vrows, ' || ')
      end
      -- the first model file found, read into a region (the merged mesh would be made of such regions)
      local tried = {}
      for f, uri in pairs(files) do
         if #tried >= 3 then break end
         local t0 = now()
         local okr, info = pcall(function()
            local path = f
            local brush = _radiant.voxel.create_qubicle_brush(path)
            local region = brush:paint_once()
            local b = region:get_bounds()
            return string.format('area=%d bounds=%s..%s', region:get_area(), tostring(b.min), tostring(b.max))
         end)
         tried[#tried + 1] = string.format('%s (%s): %s %dus', f, uri, okr and info or ('ERR ' .. tostring(info):sub(1, 160)), now() - t0)
      end
      out.files = nfiles
      out.brush = table.concat(tried, ' || ')
      return out
   end)
   response:resolve(ok and res or { ok_n = 0, err = tostring(res) })
end

return RpLabClientHandler
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file ba0177b8
