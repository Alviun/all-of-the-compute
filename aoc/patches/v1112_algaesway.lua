--[[
   V-1112 Water plants sway only where the player looks (kill switch v1112_fix, default on; engaged per save, see
   below; a multiplayer session keeps the engine's own effects).

   The client poses every entity that has an animation in its effect list on every frame, seen or not (R-776). ACE's
   algae carry a looping idle animation for as long as they live, so a save with much water pays for every alga on
   every frame: New Sumter, 241 algae, 1.29 ms of a 6.77 ms frame (hmove 2026-11-13, lower in 8 of 8 rounds).
   With this fix a frame there takes 5.50 ms against 6.85 ms without it (hmove_20261113_113452, 8 of 8 rounds); cells
   cells_fix_20261113_112446 10/10 and cells_control_20261113_113008 3/3.

   Method: the client reports where the camera stands and which way it looks (patches/v1112_camera.lua, about once a
   second while it moves). An alga keeps its idle effect while it is within RADIUS blocks of the camera and inside a
   wide cone around the view direction (or within ALWAYS blocks whatever the direction), nearest first up to
   MAX_NEAR. Every other alga has its idle effect taken off its effect_list: with an empty list the client no longer
   poses it and its bones keep the pose they stand in. Coming back into view it gets the same effect again with its
   own start time. The limits to come back are tighter than the limits to leave, so an alga at the edge does not
   flicker between the two.

   Engaged per save (Alviun 2026-11-13): always on the Archipelago biome, otherwise once the world holds MIN algae
   (mods.aoc.v1112_min, default 25) and until it holds fewer than four fifths of that. The limit is low on purpose:
   a town with little water, such as Ottoman's about 70 algae, is near the least players usually have and is to be
   inside. Below the limit nothing is touched. Without a camera report for STALE_S seconds every alga gets its effect
   back.

   A save never holds the change: inside radiant:save (fired before the native serializer, V-862) every alga gets its
   effect back; the next poll holds them again. An alga that leaves the world, or whose list holds anything but its
   own idle effect (a harvest mark), is left alone.

   Only entities whose uri begins with one of PREFIXES, without an AI component, whose JSON lists exactly one effect,
   and that effect has animation tracks and nothing else.

   Still mode (Alviun 2026-11-13; opt-in mods.aoc.v1112_still, default off because it changes the look): no alga
   sways, in view or not. Engaged with any algae on any map, no camera needed; every alga in the world is held and
   the set is gone over again every SLOW_POLLS polls (a harvest mark that ended, an alga put back in the world). The
   save rule above is the same. It installs on its own when v1112_fix is switched off.
]]

local MPGate = require 'lib.mp_gate'
local LoadPhase = require 'lib.load_phase'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1112'))

V.PREFIXES = { 'stonehearth_ace:algae:' }
V.MIN = 25
V.OFF_SHARE = 0.8
V.RADIUS = 128
V.RADIUS_OUT = 144
V.COS_IN = 0.574     -- 55 degrees from the view direction
V.COS_OUT = 0.5      -- 60 degrees
V.ALWAYS = 24
V.MAX_NEAR = 96
V.POLL_MS = 1000
V.SLOW_POLLS = 10
V.STALE_S = 30
V.MOVE = 4           -- blocks the camera must move before the near set is judged again
V.TURN = 0.02        -- or this much change of its direction

local _installed = false
local _armed = false
local _on = false
local _engaged = false
local _still = false    -- still mode: every alga held, whatever the camera
local _cand = {}        -- entity id -> { e, el, id, x, y, z, held, name, start, skip }
local _verdict = {}     -- uri -> true/false, effect name -> true/false
local _cam = nil        -- { x, y, z, fx, fy, fz, at }
local _cams = {}        -- player id -> that player's last report (V-1473)
local _wants = {}       -- name -> fn: other modules that read the camera (V-1116) and want its reports to go on
local _reports = {}     -- name -> fn: called after every camera report (V-1119 judges at once)
local _judged = nil     -- the camera of the last judging
local _dirty = false
local _polls = 0
local _c = { scans = 0, candidates = 0, in_world = 0, engaged = 0, held = 0, holds = 0, releases = 0, judges = 0,
             cam_reports = 0, stale = 0, saves = 0, skipped = 0, faults = 0, delivered = 0, mp = 0 }
V.counters = _c
V._cell_active = false

V._deps = {
   all = function() return _radiant.sim.get_all_entities() end,
   interval = function(name, ms, fn) return radiant.set_realtime_interval(name, ms, fn) end,
   realtime = function() return radiant.get_realtime() end,
   now = function() return radiant.gamestate.now() end,
   component_data = function(uri, key) return radiant.entities.get_component_data(uri, key) end,
   load_json = function(path) return radiant.resources.load_json(path, true, false) end,
   location = function(e) return radiant.entities.get_world_grid_location(e) end,
   biome = function() return stonehearth.world_generation:get_biome_alias() end,
   min = function() return radiant.util.get_config('v1112_min', V.MIN) end,
   still = function() return radiant.util.get_config('v1112_still', false) == true end,
   is_mp = function() return MPGate.is_mp_now() end,
}

local function _prefixed(uri)
   for _, p in ipairs(V.PREFIXES) do
      if uri:sub(1, #p) == p then return true end
   end
   return false
end

-- an effect whose tracks are animations and nothing else
local function _animation_only(name)
   local v = _verdict[name]
   if v == nil then
      v = false
      local ok, json = pcall(V._deps.load_json, name)
      if ok and type(json) == 'table' and type(json.tracks) == 'table' then
         local n = 0
         v = true
         for _, info in pairs(json.tracks) do
            n = n + 1
            if type(info) ~= 'table' or info.type ~= 'animation_effect' then v = false end
         end
         if n == 0 then v = false end
      end
      _verdict[name] = v
   end
   return v
end

-- the entity's JSON lists one effect and it is animation only
local function _uri_ok(uri)
   local v = _verdict[uri]
   if v == nil then
      v = false
      local ok, data = pcall(V._deps.component_data, uri, 'effect_list')
      local list = ok and type(data) == 'table' and data.effects
      if type(list) == 'table' and #list == 1 and type(list[1]) == 'string' and (data.default == nil or data.default == '') then
         v = _animation_only(list[1])
      end
      _verdict[uri] = v
   end
   return v
end

function V._consider(e)
   if not (e and e:is_valid()) then return end
   local uri = e:get_uri()
   if type(uri) ~= 'string' or not _prefixed(uri) then return end
   local id = e:get_id()
   if _cand[id] ~= nil then return end
   local el = e:get_component('effect_list')
   if not el or e:get_component('stonehearth:ai') then return end
   if not _uri_ok(uri) then return end
   _cand[id] = { e = e, el = el, id = id, held = false }
   _c.candidates = _c.candidates + 1
   _dirty = true
end

-- the list's one effect when it is an animation-only effect, else nil
local function _sole(c)
   if c.el:num_effects() ~= 1 then return nil end
   for _, eff in c.el:each_effect() do
      if _animation_only(eff:get_name()) then return eff end
      return nil
   end
   return nil
end

local function _in_world(c)
   if c.mob == nil then c.mob = c.e:get_component('mob') or false end
   return c.mob and c.mob:get_parent() ~= nil
end

local function _skip(c)
   c.skip = true
   _c.skipped = _c.skipped + 1
end

-- the idle effect back, starting where its loop stood when it was held (V._resume_start)
local function _release(c)
   if not c.held then return end
   c.held = false
   _c.held = _c.held - 1
   _c.releases = _c.releases + 1
   for _, eff in c.el:each_effect() do
      if eff:get_name() == c.name then return end   -- somebody put it back already
   end
   c.el:add_effect(c.name, V._resume_start(c))
end

local function _receipt()
   if V._cell_active or _c.delivered ~= 0 then return end
   _c.delivered = 1
   pcall(function() log:always('V1112 DELIVERED #1 a water plant out of view is no longer posed every frame') end)
end

local function _hold(c)
   if c.held then return end
   local eff = _sole(c)
   if not eff then return end
   c.name, c.start, c.held_at = eff:get_name(), eff:get_start_time(), V._deps.now()
   c.el:remove_effect(eff)
   if c.el:num_effects() ~= 0 then
      -- a shape this module does not know: the effect goes back and the entity is left alone
      c.held = true
      _c.held = _c.held + 1
      _release(c)
      _c.faults = _c.faults + 1
      _skip(c)
      return
   end
   c.held = true
   _c.held = _c.held + 1
   _c.holds = _c.holds + 1
   _receipt()
end

local function _fault(c)
   _c.faults = _c.faults + 1
   pcall(_release, c)
   _skip(c)
end

local function _each(fn)
   for id, c in pairs(_cand) do
      if not c.e:is_valid() then
         if c.held then _c.held = _c.held - 1 end
         _cand[id] = nil
      elseif not c.skip then
         if not pcall(fn, c) then _fault(c) end
      end
   end
end

local function _release_all()
   _each(_release)
   _judged = nil
end

-- 'near' or nil for one alga at (dx, dy, dz) from the camera looking along (fx, fy, fz); the limits depend on whether
-- it is held now (returns its squared distance too)
function V._near(dx, dy, dz, fx, fy, fz, held)
   local d2 = dx * dx + dy * dy + dz * dz
   if d2 <= V.ALWAYS * V.ALWAYS then return true, d2 end
   local r = held and V.RADIUS or V.RADIUS_OUT
   if d2 > r * r then return false, d2 end
   local along = dx * fx + dy * fy + dz * fz
   if along <= 0 then return false, d2 end
   local cos = held and V.COS_IN or V.COS_OUT
   return along * along >= cos * cos * d2, d2
end

-- The screen rule for what the player must never see stand wrong (V-1119 figures, V-1116 fish, V-1140 wild animals):
-- with a report that carries the frustum, a thing is in view within SCREEN_NEAR blocks of the camera, or when it
-- projects inside the screen widened by SCREEN_HIDE half-screens on every side (to leave) or SCREEN_SHOW (to come
-- back), however far away. The cone above stops at RADIUS blocks, and a zoomed-out camera shows animals farther than
-- that (Vyrael 2026-12-05: wild animals frozen in plain view, V-1140). Algae keep the cone.
V.SCREEN_NEAR = 48
V.SCREEN_HIDE = 1.6        -- half-screens from the centre: 1 is the screen's edge
V.SCREEN_SHOW = 1.4

function V.has_frustum(cam)
   return type(cam) == 'table' and type(cam.lx) == 'number' and type(cam.ux) == 'number'
      and type(cam.tx) == 'number' and type(cam.ty) == 'number' and cam.tx > 0.01 and cam.ty > 0.01
end

function V.in_screen(cam, dx, dy, dz, held)
   if dx * dx + dy * dy + dz * dz <= V.SCREEN_NEAR * V.SCREEN_NEAR then return true end
   local z = dx * cam.fx + dy * cam.fy + dz * cam.fz
   if z <= 0.5 then return false end
   local m = held and V.SCREEN_SHOW or V.SCREEN_HIDE
   return math.abs((dx * cam.lx + dy * cam.ly + dz * cam.lz) / (z * cam.tx)) <= m
      and math.abs((dx * cam.ux + dy * cam.uy + dz * cam.uz) / (z * cam.ty)) <= m
end

-- The rule the resting modules judge with, in V._near's signature: the screen when the report has the frustum (unless
-- the cells-only control bit mods.aoc.v1140_screen=false asks for the cone), the cone otherwise.
-- read from a function of this file: the game's get_config finds the mod from its caller's frame, and handed straight
-- to pcall it read another namespace (the control bit was never seen, cells_control_20261206_223437)
local function _screen_on()
   local v = radiant.util.get_config('v1140_screen', true)
   return v ~= false
end

function V.view_rule(cam)
   local ok, screen = pcall(_screen_on)
   if V.has_frustum(cam) and not (ok and screen == false) then
      return function(dx, dy, dz, _, _, _, held) return V.in_screen(cam, dx, dy, dz, held) end
   end
   return V._near
end

-- cam is nil in still mode: every alga in the world is held
function V.judge(cam)
   _c.judges = _c.judges + 1
   local near, in_world = {}, 0
   _each(function(c)
      if not _in_world(c) then
         c.x = nil
         c.want = true   -- out of the world: its own effect, as stock
         return
      end
      in_world = in_world + 1
      if not cam then
         c.want = false
         return
      end
      if c.x == nil then
         local p = V._deps.location(c.e)
         if not p then c.want = true return end
         c.x, c.y, c.z = p.x, p.y, p.z
      end
      local ok, d2 = V._near(c.x - cam.x, c.y - cam.y, c.z - cam.z, cam.fx, cam.fy, cam.fz, c.held)
      c.want = false
      if ok then
         c.d2 = d2
         near[#near + 1] = c
      end
   end)
   _c.in_world = in_world
   if #near > V.MAX_NEAR then
      table.sort(near, function(a, b) if a.d2 ~= b.d2 then return a.d2 < b.d2 end return a.id < b.id end)
   end
   for i = 1, math.min(#near, V.MAX_NEAR) do near[i].want = true end
   _each(function(c)
      if c.want then _release(c) else _hold(c) end
   end)
end

local function _count()
   local n = 0
   for id, c in pairs(_cand) do
      if c.e:is_valid() then
         n = n + 1
      else
         if c.held then _c.held = _c.held - 1 end
         _cand[id] = nil
      end
   end
   _c.candidates = n
   return n
end

-- always in still mode and on the Archipelago biome; otherwise from MIN algae and until fewer than OFF_SHARE of it
function V._should_engage(n, engaged)
   if _still then return n > 0 end
   local ok, biome = pcall(V._deps.biome)
   if ok and type(biome) == 'string' and biome:find('archipelago', 1, true) then return n > 0 end
   local okm, min = pcall(V._deps.min)
   min = okm and tonumber(min) or V.MIN
   if min < 1 then min = 1 end
   if engaged then return n >= min * V.OFF_SHARE end
   return n >= min
end

local function _set_engaged(on)
   if on == _engaged then return end
   _engaged = on
   _c.engaged = on and 1 or 0
   if on then _dirty = true else _release_all() end
end

function V.scan()
   _c.scans = _c.scans + 1
   for _, e in pairs(V._deps.all()) do
      pcall(V._consider, e)
   end
end

-- no_scan: the install passes it while radiant:game_loaded is still to come; that handler walks the loaded world
-- (lib/load_phase), so the world is not walked twice in a load
function V.set(on, no_scan)
   on = on == true
   if on == _on then return end
   _on = on
   if on then
      if not no_scan then V.scan() end
      _set_engaged(V._should_engage(_count(), false))
   else
      _set_engaged(false)
   end
end

-- Switched off for a multiplayer session. The game never switches the module on again after that (the harness can,
-- and V.set(true) then walks the world again), and the poll no longer goes through the candidates, so they are
-- forgotten here: an alga that dies later is not kept by this table until the VM ends. Only an entry that has its
-- effect and never faulted goes; one that is still held or was left alone after a fault (skip) keeps its record, as
-- before. V.set(false) alone keeps every candidate: the harness reads them after a switch-off in single player.
function V._mp_off()
   V.set(false)
   local n = 0
   for id, c in pairs(_cand) do
      if c.held or c.skip then n = n + 1 else _cand[id] = nil end
   end
   _c.candidates = n
end

local function _moved(a, b)
   if not b then return true end
   local dx, dy, dz = a.x - b.x, a.y - b.y, a.z - b.z
   if dx * dx + dy * dy + dz * dz >= V.MOVE * V.MOVE then return true end
   local tx, ty, tz = a.fx - b.fx, a.fy - b.fy, a.fz - b.fz
   return tx * tx + ty * ty + tz * tz >= V.TURN * V.TURN
end

-- MP first: a multiplayer session gets every effect back and keeps it
function V.poll()
   _polls = _polls + 1
   if MPGate.latched() or V._deps.is_mp() then
      if _on then _c.mp = _c.mp + 1 end
      V._mp_off()
      return
   end
   if not _on then return end
   if _polls % V.SLOW_POLLS == 0 then
      _set_engaged(V._should_engage(_count(), _engaged))
   end
   if not _engaged then return end
   if _still then
      if _dirty or _polls % V.SLOW_POLLS == 0 then
         _dirty = false
         _judged = nil
         V.judge(nil)
      end
      return
   end
   local cam = _cam
   if not cam or V._deps.realtime() - cam.at > V.STALE_S then
      if _c.held > 0 then
         _c.stale = _c.stale + 1
         _release_all()
      end
      return
   end
   if _dirty or _moved(cam, _judged) then
      _dirty = false
      _judged = cam
      V.judge(cam)
   end
end

-- the client's report (call_handlers/v1112_call_handler.lua); the reply says whether reports are wanted often
-- lx, ly, lz (the camera's left vector) and tx, ty (the tangents of half its horizontal and vertical field of view)
-- are optional: with them the report carries the frustum (V-1119 reads it), without them only place and direction.
function V.on_camera(x, y, z, fx, fy, fz, lx, ly, lz, tx, ty, player_id)
   if type(x) ~= 'number' or type(y) ~= 'number' or type(z) ~= 'number' then return 0 end
   fx, fy, fz = tonumber(fx) or 0, tonumber(fy) or -1, tonumber(fz) or 0
   local len = math.sqrt(fx * fx + fy * fy + fz * fz)
   if len < 1e-6 then fx, fy, fz, len = 0, -1, 0, 1 end
   local cam = { x = x, y = y, z = z, fx = fx / len, fy = fy / len, fz = fz / len, at = V._deps.realtime() }
   V._frustum(cam, tonumber(lx), tonumber(ly), tonumber(lz), tonumber(tx), tonumber(ty))
   _cam = cam
   _cams[type(player_id) == 'string' and player_id or '?'] = cam
   _c.cam_reports = _c.cam_reports + 1
   for _, fn in pairs(_reports) do pcall(fn) end
   if _on and _engaged and not _still then return 1 end
   for _, fn in pairs(_wants) do
      local ok, want = pcall(fn)
      if ok and want then return 1 end
   end
   return 0
end

-- the last camera report (nil before the first), a module that wants the reports to keep coming, and a module that
-- wants to hear of every report
function V.camera() return _cam end
-- the last report of each player (V-1473: a figure is held in a multiplayer session only when no player sees it)
function V.cameras() return _cams end
function V.want_camera(name, fn) _wants[name] = fn end
function V.on_report(name, fn) _reports[name] = fn end

-- still mode on or off (install, and the harness): the set is judged again at the next poll
function V.set_still(on)
   on = on == true
   if on == _still then return end
   _still = on
   _dirty = true
   _judged = nil
   if _on then _set_engaged(V._should_engage(_count(), _engaged)) end
end

-- inside radiant:save: stock state for the serializer; the next poll holds them again
function V.on_save()
   if not _on or _c.held == 0 then return end
   _c.saves = _c.saves + 1
   _release_all()
   _dirty = true
end

function V.on_post_create(ev)
   if _on then pcall(V._consider, ev and ev.entity) end
end

-- a loaded game brings its entities without post_create
function V.on_game_loaded()
   if _on and not MPGate.latched() then
      V.scan()
      _set_engaged(V._should_engage(_count(), _engaged))
   end
end

-- harness: the module's state, and its view of one entity
function V.state()
   return { on = _on and 1 or 0, armed = _armed and 1 or 0, engaged = _engaged and 1 or 0, candidates = _c.candidates,
            in_world = _c.in_world, held = _c.held, holds = _c.holds, releases = _c.releases, judges = _c.judges,
            cam_reports = _c.cam_reports, stale = _c.stale, saves = _c.saves, skipped = _c.skipped, faults = _c.faults,
            delivered = _c.delivered, has_camera = _cam and 1 or 0, still = _still and 1 or 0 }
end
function V.peek(id)
   local c = _cand[id]
   if not c then return nil end
   return { held = c.held == true, skip = c.skip == true, name = c.name, x = c.x, y = c.y, z = c.z }
end
function V.each_candidate(fn)
   for id, c in pairs(_cand) do fn(id, c.e, c.held == true) end
end
function V.active() return _on end
function V.armed() return _armed end

function V._reset()
   _on, _engaged, _cand, _verdict, _cam, _judged, _dirty, _polls, _installed, _armed = false, false, {}, {}, nil, nil, false, 0, false, false
   _still = false
   _wants = {}
   _reports = {}
   _cams = {}
   for k in pairs(_c) do _c[k] = 0 end
end

-- The start time that lets the sway go on from the pose the plant stands in: its own start moved on by the time it was
-- held, so the loop is as far along as when the effect left the list. With the old start a plant coming back into
-- range jumped to where the loop had got to meanwhile (Alviun 2026-11-13, looking around New Sumter).
function V._resume_start(c)
   local now = V._deps.now()
   if type(c.start) ~= 'number' then return now end
   if type(c.held_at) ~= 'number' or type(now) ~= 'number' or now < c.held_at then return c.start end
   return c.start + (now - c.held_at)
end

-- Adds the frustum to a camera report when the client sent it: the left vector made perpendicular to the view
-- direction, the up vector from the two, and the two tangents. A report without usable values keeps place and
-- direction only.
function V._frustum(cam, lx, ly, lz, tx, ty)
   if not (lx and ly and lz and tx and ty) or tx <= 0.01 or ty <= 0.01 or tx > 100 or ty > 100 then return false end
   local along = lx * cam.fx + ly * cam.fy + lz * cam.fz
   lx, ly, lz = lx - along * cam.fx, ly - along * cam.fy, lz - along * cam.fz
   local len = math.sqrt(lx * lx + ly * ly + lz * lz)
   if len < 1e-3 then return false end
   lx, ly, lz = lx / len, ly / len, lz / len
   cam.lx, cam.ly, cam.lz = lx, ly, lz
   cam.ux = cam.fy * lz - cam.fz * ly
   cam.uy = cam.fz * lx - cam.fx * lz
   cam.uz = cam.fx * ly - cam.fy * lx
   cam.tx, cam.ty = tx, ty
   return true
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v1112_fix SKIPPED (patches disabled -- baseline mode)')
      log:always('PATCH v1112_still SKIPPED (patches disabled -- baseline mode)')
      return
   end
   local fix = radiant.util.get_config('v1112_fix', true) ~= false
   local still = false
   pcall(function() still = V._deps.still() == true end)
   if not fix then
      log:always('PATCH v1112_fix SKIPPED (kill switch mods.aoc.v1112_fix=false)')
   end
   if not still then
      log:always('PATCH v1112_still SKIPPED (default off; mods.aoc.v1112_still=true installs it)')
   end
   if not fix and not still then return end
   _armed = true
   _still = still
   pcall(function() MPGate.subscribe('v1112', function() pcall(V._mp_off) end) end)
   require('lib.post_create').add('v1112', function(ev) pcall(V.on_post_create, ev) end)
   radiant.events.listen(radiant, 'radiant:save', function() pcall(V.on_save) end)
   radiant.events.listen(radiant, 'radiant:game_loaded', function() pcall(V.on_game_loaded) end)
   V._deps.interval('aoc v1112 poll', V.POLL_MS, function() pcall(V.poll) end)
   pcall(function() V.set(not (MPGate.latched() or V._deps.is_mp()), not LoadPhase.fired()) end)
   pcall(function() require('lib.perf_counters').register('v1112', _c) end)
   if fix then
      log:always('PATCH v1112_fix INSTALLED (water plants sway only where the player looks, in saves with many of them or on the Archipelago biome; candidates=%d engaged=%d)', _c.candidates, _c.engaged)
   end
   if still then
      log:always('PATCH v1112_still INSTALLED (water plants stand still everywhere; candidates=%d engaged=%d)', _c.candidates, _c.engaged)
   end
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 8cec513f
