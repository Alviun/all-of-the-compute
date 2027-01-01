--[[
   V-1732 The slice view and x-ray hide and show the town's objects over a few frames (gate v1732_fix, default on; kill
   switch mods.aoc.v1732_fix=false; client).

   SubterraneanViewService:_update_all_entities_visibility (subterranean_view_service.lua 538-550) asks every object in
   the world in one call: 12 000 in a large town, 0.15 s. The engine then hides or shows each of them in the next frame
   and takes the finished ones off its list one at a time, moving the rest: the cost grows with the square, 0.1 s for
   8 000. Every floor stepped, and every switch of either view, holds the picture that long.

   Fix: the live service's own method is replaced by one that asks the same objects with the game's own per object
   method, BUDGET_US a frame: first what the step can change, then what is nearest the camera. The order comes from the
   heights and places seen in the last pass and never decides an answer. The ground's cut is the engine's and is made at
   once, as before.
     * An object is asked only while it is still in the world: when it was picked up its handle has been given back, and
       a new one would never be shown again.
     * A new step takes over what the last one had left.
     * An object asked about by name (is_visible: path lines, patrol banners) is brought up to date first.
     * One object that raises is skipped and counted; the rest go on.
   The class is not touched, so V-1111's pin holds. V-803 stands on this module's methods and waits for its pass.
]]

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1732'))
local _installed = false
local _c = { passes = 0, taken_over = 0, frames = 0, asked = 0, left_world = 0, gave_way = 0, by_name = 0, errors = 0, faults = 0, delivered = 0 }
V.counters = _c
V._cell_active = false
V.BUDGET_US = 8000
V.LATE = true            -- the order is not made in the call
V.SET_US = 30            -- what the engine pays, later in the frame, for an object that changes
V._deps = {
   body_hash = function(fn) return require('patches.thought_icon_guard').body_hash(fn) end,
   now_us = function() return require('lib.clock_us').now_us() end,
   trace = function(fn) return _radiant.client.trace_render_frame():on_frame_start('aoc slice view walk', fn) end,
   camera = function() return stonehearth.camera:get_position(), stonehearth.camera:get_forward() end,
}
local TAIL = 'services/client/subterranean_view/subterranean_view_service.lua'
V.PINS = {
   _update_all_entities_visibility = { 538, 550, '60a78c75:659' },
   _update_visiblity = { 552, 568, 'ac2c10ba:568' },
   _each_contained_entity = { 728, 740, '8f34a599:581' },
   _get_visibility_handle = { 681, 694, '8bfd8036:476' },
   is_visible = { 78, 82, '3c0fb326:246' },
}

local function pinned(C, name)
   local fn, p = rawget(C, name), V.PINS[name]
   assert(type(fn) == 'function', name .. ' missing')
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   local h = V._deps.body_hash(fn)
   assert(src:sub(-#TAIL) == TAIL and d.linedefined == p[1] and d.lastlinedefined == p[2] and h == p[3],
          name .. ' is not the pinned body: ' .. src .. ':' .. tostring(d.linedefined) .. ' ' .. tostring(h))
end

-- One pass at a time over one service. S.x, S.y, S.z: where each object stood when it was last asked.
function V.arm(svc)
   assert(type(svc) == 'table', 'subterranean view service missing')
   local C = getmetatable(svc)
   assert(type(C) == 'table' and rawequal(rawget(C, '__index'), C), 'the service has no plain class')
   for name in pairs(V.PINS) do
      pinned(C, name)
      assert(rawget(svc, name) == nil, name .. ' is already replaced on the service')
   end
   local now = V._deps.now_us
   local handles = svc._entity_visibility_handles
   assert(type(handles) == 'table', 'no visibility handles')
   local root_id            -- the client knows its root only from its first update on: read when a pass starts
   local S = { x = {}, y = {}, z = {}, height = svc.clip_height }

   local function in_world(e)
      local mob = e:get_component('mob')
      local parent = mob and mob:get_parent()
      return parent ~= nil and parent:get_id() == root_id
   end
   local function active() return (svc.xray_mode or svc.clip_enabled) and true or false end
   local function ask(e, on)
      if on then svc:_update_visiblity(e) else svc:_update_visiblity(e, true) end
   end
   local function stop()
      local t = S.trace
      S.trace, S.pass = nil, nil
      if t then t:destroy() end
   end

   -- buckets by distance: in front of the camera first, behind it after, what this step cannot change last
   local function order(P)
      local c, f = V._deps.camera()
      local x, y, z, nx, ny, nz = S.x, S.y, S.z, {}, {}, {}
      local b, top = {}, 0
      svc:_each_contained_entity(svc:_get_root_entity_container(), function(e)
         if not (e and e:is_valid()) then return end
         local id = e:get_id()
         if not P.on then
            local h = handles[id]
            if not h or h:get_visible() then return end
         end
         local k, ex = 1, x[id]
         if ex then
            nx[id], ny[id], nz[id] = ex, y[id], z[id]
            local dx, dz = ex - c.x, z[id] - c.z
            k = math.floor(math.sqrt(dx * dx + dz * dz) / 16) + 1
            if dx * f.x + dz * f.z < 0 then k = k + 200 end
            if P.step and (y[id] <= P.lo or y[id] > P.hi) then k = k + 400 end
         end
         local t = b[k]
         if not t then t = {}; b[k] = t; if k > top then top = k end end
         t[#t + 1] = e
      end)
      -- places of objects that are gone are not carried on; a view that is off keeps what it knew
      if P.on then S.x, S.y, S.z = nx, ny, nz end
      P.b, P.top, P.k, P.i = b, top, 1, 0
   end

   local function run(budget)
      local P = S.pass
      if not P then return stop() end
      _c.frames = _c.frames + 1
      local t0, cost = now(), 0
      if not P.b then
         if V.LATE and budget ~= math.huge and not P.hurry and not P.cut then
            P.cut = true             -- the engine cuts the ground in this frame: nothing is added to it
            return
         end
         order(P)
         if budget ~= math.huge and not P.hurry then return end
      end
      while true do
         local t = P.b[P.k]
         P.i = P.i + 1
         local e = t and t[P.i]
         if e == nil then
            P.k, P.i = P.k + 1, 0
            if P.k > P.top then
               stop()
               if P.asked and _c.delivered == 0 and not V._cell_active then
                  _c.delivered = 1
                  log:always('V1732 DELIVERED #1 the slice view or x-ray changed over several frames (%d objects asked)', _c.asked)
               end
               return
            end
         elseif e:is_valid() then
            if in_world(e) then
               local id = e:get_id()
               local h = handles[id]
               local was = not h or h:get_visible()
               local ok, err = pcall(ask, e, P.on)
               _c.asked, P.asked = _c.asked + 1, true
               if not ok then
                  _c.errors = _c.errors + 1
                  if _c.errors <= 3 then log:always('V1732 an object was skipped: %s', tostring(err)) end
               end
               h = handles[id]
               if h and h:get_visible() ~= was then cost = cost + V.SET_US end
               if P.on then
                  local p = e:get_component('mob'):get_world_grid_location()
                  if p then S.x[id], S.y[id], S.z[id] = p.x, p.y, p.z end
               end
               if now() - t0 + cost >= budget then return end
            else
               _c.left_world = _c.left_world + 1
            end
         end
      end
   end
   S.run = run

   local old_all = svc._update_all_entities_visibility
   local function all(self)
      local left = S.pass
      stop()
      local cur = C._update_all_entities_visibility
      if not rawequal(cur, old_all) then
         -- another mod replaced the method on the class after this was armed: its own form from here on
         if rawequal(rawget(svc, '_update_all_entities_visibility'), S.all) then svc._update_all_entities_visibility = nil end   -- V-803 may stand on it
         _c.gave_way = _c.gave_way + 1
         return cur(self)
      end
      root_id = radiant._root_entity:get_id()
      _c.passes = _c.passes + 1
      local on, h = active(), svc.clip_height
      local P = { on = on, lo = math.min(S.height, h), hi = math.max(S.height, h),
                  step = on and S.on == true and not svc.xray_mode and not S.xray }
      if left then
         _c.taken_over = _c.taken_over + 1
         P.lo, P.hi, P.step = math.min(P.lo, left.lo), math.max(P.hi, left.hi), P.step and left.step
         P.hurry = not left.asked      -- a step in every frame: the last one never got to ask, so this one asks at once
      end
      S.height, S.on, S.xray = h, on, svc.xray_mode
      S.pass = P
      local ok, err = pcall(function()
         if not V.LATE then order(P) end
         S.trace = V._deps.trace(function()
            local fine, why = pcall(run, V.BUDGET_US)
            if not fine then
               -- whatever broke the pass, the game's own finishes the job
               _c.faults = _c.faults + 1
               stop()
               if _c.faults <= 3 then log:always('V1732 pass failed, the game\'s own runs: %s', tostring(why)) end
               old_all(svc)
            end
         end)
      end)
      if not ok then
         _c.faults = _c.faults + 1
         stop()
         if _c.faults <= 3 then log:always('V1732 pass not started, the game\'s own runs: %s', tostring(err)) end
         return old_all(self)
      end
   end
   S.all, svc._update_all_entities_visibility = all, all

   local old_is_visible = svc.is_visible
   svc.is_visible = function(self, entity)
      local P = S.pass
      if P and entity:is_valid() and in_world(entity) then
         _c.by_name = _c.by_name + 1
         if not pcall(ask, entity, P.on) then _c.errors = _c.errors + 1 end
      end
      return old_is_visible(self, entity)
   end

   local old_destroy = svc.destroy
   svc.destroy = function(self, ...)
      stop()
      return old_destroy(self, ...)
   end
   return S
end

function V.install(ctx)
   if _installed or ctx ~= 'client' then return end
   _installed = true
   if radiant.util.get_config('v1732_fix', true) == false then
      log:always('PATCH v1732_fix SKIPPED (kill switch mods.aoc.v1732_fix=false)')
      return
   end
   local ok, err = pcall(function() V._live = V.arm(stonehearth.subterranean_view) end)
   if ok then pcall(function() require('lib.perf_counters').register('v1732', _c) end) end
   log:always('PATCH v1732_fix %s', ok and 'INSTALLED (the slice view and x-ray hide and show the town over a few frames; client-local)'
      or ('SKIPPED (' .. tostring(err) .. ')'))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file b6b7a25f
