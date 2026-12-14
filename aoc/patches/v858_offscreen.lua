--[[
   V-858 client half: the opt-in option perf_offscreen_figures (AOC's settings, part of the Graphics performance preset;
   kill switch for the whole feature v858_fix=false). Alviun 2026-10-28: build it into the Max optimization preset.

   The client's scene update (horde updateNodes) also updates the render nodes of figures nobody can see. A 2026-10-28
   test on Ottoman (cells_fix_20261028_115444, benchmarks/hitch/v858_anim_20261028_1.jsonl) hid 182 of 227 AI entities
   through their visibility override handles: "updating node" fell from 14.0 to 7.2 % of the client main thread while
   "render scene" stayed at 32-33 % (most of them were off-screen anyway) and "update animation" did not fall
   (animation runs regardless; research/REA_ANIMATION_2026-10-22).

   With the option on, every figure (an entity with an AI component; ids from the server's registry,
   patches/v858_figures.lua, refreshed every IDS_MS) is projected with the camera's own world_to_screen (pixels, w < 0
   behind the camera, z outside 0..1 beyond the near or far plane, as stock's offscreen signal indicator reads it). A
   figure more than HIDE_MARGIN of the screen's width or height outside its edge, behind the camera or beyond the far
   plane is hidden through its own visibility override handle, and shown again within SHOW_MARGIN (hysteresis), so a
   camera move between two checks (CHECK_MS) never reaches a hidden figure. Figures within NEAR blocks of the camera are
   never hidden; without a readable screen size nothing is hidden. Turning the option off shows every hidden figure at
   once. A first form tested a cone around the view direction: with the steep game camera far figures beside the view
   stayed inside it and it hid nothing (benchmarks/hitch/v858b_20261028_130327). The native timer stores whole seconds,
   so a sub-second interval fires on every client loop (V-290); the check is gated on radiant.get_realtime() to CHECK_MS
   (benchmarks/hitch/v858b_20261028_131455 ran ~9500 checks/s ungated). Measured on Ottoman (off/on/off windows):
   with the save's far camera 30 figures were hidden and frame time did not change (v858b_20261028_133027); zoomed in
   to 40 blocks 176 were hidden, median frame 11.44 ms against 11.85/12.53 ms, "updating node" 7.0 % against
   12.7/10.8 % and "render scene" 23.8 % against 29.2/27.1 % of the client thread (v858c_20261028_134114): a hidden
   node also leaves the shadow passes, so a long shadow of a figure just beyond the margin can be missing at a low
   sun. Client-local.
]]

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v858c'))

local V858C = {}
local _installed = false
local _on = false
local _figs = {}          -- id -> { e = entity, h = visibility handle while hidden }
local _order, _cursor = {}, 1
local _version = -1
local _timers = {}
local _last_tick = nil
local _c = { checks = 0, ticks = 0, hides = 0, shows = 0, hidden = 0, fetches = 0, fetch_err = 0, faults = 0, delivered = 0 }
V858C.counters = _c
V858C.CHECK_MS = 100
V858C.SLICE = 400         -- figures checked per tick at most
V858C.IDS_MS = 5000
V858C.HIDE_MARGIN = 0.35   -- fraction of the screen width/height beyond its edge
V858C.SHOW_MARGIN = 0.25
V858C.NEAR = 16

V858C._deps = {
   camera = function()
      local cam = _radiant.renderer.get_camera()
      local scr = _radiant.renderer.screen
      -- the binding is a namespace (screen.get_width()); a method form is tried too
      local ok, sw, sh = pcall(function() return scr.get_width(), scr.get_height() end)
      if not ok then sw, sh = scr:get_width(), scr:get_height() end
      return cam, cam:get_position(), sw, sh
   end,
   project = function(cam, loc) local p = cam:world_to_screen(loc); return p.x, p.y, p.z, p.w end,
   location = function(e) return radiant.entities.get_world_location(e) end,
   entity = function(id) return radiant.entities.get_entity(id) end,
   handle = function(e)
      local re = _radiant.client.get_render_entity(e)
      return re and re:get_visibility_override_handle()
   end,
   call = function(since, cb) _radiant.call('aoc:v858_figure_ids', since):done(cb) end,
   interval = function(name, ms, fn) return radiant.set_realtime_interval(name, ms, fn) end,
   now = function() return radiant.get_realtime() end,
   option = function()
      local V805 = require 'patches.v805_perfrender'   -- not a tail call: env.lua resolves the mod from this frame
      return V805._option('perf_offscreen_figures')
   end,
}

local function _show(f)
   if f.h then
      pcall(function() f.h:set_visible(true); if f.h.destroy then f.h:destroy() end end)
      f.h = nil
      _c.shows = _c.shows + 1
      _c.hidden = _c.hidden - 1
   end
end

local function _hide(f)
   local ok, h = pcall(V858C._deps.handle, f.e)
   if ok and h then
      h:set_visible(false)
      f.h = h
      _c.hides = _c.hides + 1
      _c.hidden = _c.hidden + 1
      if _c.delivered == 0 then
         _c.delivered = 1
         pcall(function() log:always('V858 DELIVERED #1 a figure outside the camera view skipped its scene updates') end)
      end
   end
end

-- true when the projected point (x, y in pixels, z depth, w clip sign) lies more than margin (a fraction of the screen)
-- outside a w x h screen, behind the camera or beyond its near/far planes
local function _outside(x, y, z, w, sw, sh, margin)
   if w < 0 or z < 0 or z > 1 then return true end
   local mx, my = sw * margin, sh * margin
   return x < -mx or x > sw + mx or y < -my or y > sh + my
end

-- 'hide', 'show' or 'keep' for one figure at loc, with the camera at pos on a sw x sh screen
function V858C._verdict(cam, pos, sw, sh, loc, hidden)
   local dx, dy, dz = loc.x - pos.x, loc.y - pos.y, loc.z - pos.z
   if dx * dx + dy * dy + dz * dz < V858C.NEAR * V858C.NEAR then return hidden and 'show' or 'keep' end
   local x, y, z, w = V858C._deps.project(cam, loc)
   if hidden then
      return _outside(x, y, z, w, sw, sh, V858C.SHOW_MARGIN) and 'keep' or 'show'
   end
   return _outside(x, y, z, w, sw, sh, V858C.HIDE_MARGIN) and 'hide' or 'keep'
end

-- the check timer fires on every client loop; run at most once per CHECK_MS of real time
local function _due()
   local now = tonumber(V858C._deps.now())
   if not now then return false end
   if _last_tick and now >= _last_tick and now - _last_tick < V858C.CHECK_MS / 1000 then return false end
   _last_tick = now
   return true
end
V858C._due = _due

function V858C._tick()
   if not _on or #_order == 0 then return end
   _c.ticks = _c.ticks + 1
   local ok, cam, pos, sw, sh = pcall(V858C._deps.camera)
   if not (ok and cam and pos and (tonumber(sw) or 0) > 0 and (tonumber(sh) or 0) > 0) then _c.faults = _c.faults + 1; return end
   local n = math.min(V858C.SLICE, #_order)
   for _ = 1, n do
      if _cursor > #_order then _cursor = 1 end
      local id = _order[_cursor]
      _cursor = _cursor + 1
      local f = _figs[id]
      if f then
         if not f.e:is_valid() then
            _figs[id] = nil
            if f.h then _c.hidden = _c.hidden - 1 end
         else
            local okl, loc = pcall(V858C._deps.location, f.e)
            _c.checks = _c.checks + 1
            local okv, v = false, nil
            if okl and loc then okv, v = pcall(V858C._verdict, cam, pos, sw, sh, loc, f.h ~= nil) end
            if okv then
               if v == 'hide' then _hide(f) elseif v == 'show' then _show(f) end
            elseif f.h then
               _show(f)
            end
         end
      end
   end
end

-- G-1333: a figure of the server's list whose client object has not arrived yet is tried again at the next replies,
-- at most PENDING_TRIES times, instead of only when the server list changes again
V858C.PENDING_TRIES = 20
local _pending = {}   -- figure id -> tries left
local function _reorder()
   _order = {}
   for id in pairs(_figs) do _order[#_order + 1] = id end
   table.sort(_order)
   _cursor = 1
end
local function _resolve_pending()
   local added = false
   for id, left in pairs(_pending) do
      local e = V858C._deps.entity(id)
      if e and e:is_valid() then
         _figs[id] = { e = e }
         _pending[id] = nil
         added = true
      elseif left <= 1 then
         _pending[id] = nil
      else
         _pending[id] = left - 1
      end
   end
   if added then _reorder() end
end

function V858C._figs_for_test() return _figs end

function V858C._take_ids(r)
   if not (r and r.version) then _c.fetch_err = _c.fetch_err + 1; return end
   _version = r.version
   if r.same_n == 1 or not r.ids then
      if next(_pending) ~= nil then _resolve_pending() end
      return
   end
   local seen = {}
   for s in tostring(r.ids):gmatch('[^,]+') do
      local id = tonumber(s)
      if id then
         seen[id] = true
         if not _figs[id] then
            local e = V858C._deps.entity(id)
            if e and e:is_valid() then
               _figs[id] = { e = e }
               _pending[id] = nil
            elseif _pending[id] == nil then
               _pending[id] = V858C.PENDING_TRIES
            end
         end
      end
   end
   for id in pairs(_pending) do
      if not seen[id] then _pending[id] = nil end
   end
   for id, f in pairs(_figs) do
      if not seen[id] then _show(f); _figs[id] = nil end
   end
   _reorder()
end

local function _fetch()
   if not _on then return end
   _c.fetches = _c.fetches + 1
   local ok = pcall(V858C._deps.call, _version, function(r) pcall(V858C._take_ids, r) end)
   if not ok then _c.fetch_err = _c.fetch_err + 1 end
end

function V858C.set(on)
   on = on == true
   if on == _on then return end
   _on = on
   if on then
      _fetch()
      _timers[1] = V858C._deps.interval('aoc v858 figure ids', V858C.IDS_MS, _fetch)
      _last_tick = nil
      _timers[2] = V858C._deps.interval('aoc v858 offscreen check', V858C.CHECK_MS, function()
         local ok, due = pcall(_due)
         if ok and due then pcall(V858C._tick) end
      end)
   else
      for _, t in ipairs(_timers) do pcall(function() t:destroy() end) end
      _timers = {}
      for _, f in pairs(_figs) do _show(f) end
      _figs, _order, _cursor, _version = {}, {}, 1, -1
      for id in pairs(_pending) do _pending[id] = nil end
   end
end

function V858C.apply()
   local ok, want = pcall(V858C._deps.option)
   V858C.set(ok and want == true)
end

function V858C.install(ctx)
   if _installed or ctx ~= 'client' then return end
   _installed = true
   if radiant.util.get_config('v858_fix', true) == false then
      log:always('PATCH v858_client SKIPPED (kill switch mods.aoc.v858_fix=false)')
      return
   end
   radiant.events.listen(radiant, 'stonehearth_ace:client_config_changed', function() V858C.apply() end)
   radiant.events.listen_once(radiant, 'radiant:client:game_joined', function() V858C.apply() end)
   V858C.apply()
   log:always('PATCH v858_client INSTALLED (opt-in perf_offscreen_figures=%s: figures outside the camera view skip their scene updates)', tostring(_on))
end

return V858C
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file f15f5e58
