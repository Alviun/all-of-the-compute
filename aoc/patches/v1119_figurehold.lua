--[[
   V-1119 Figures out of view are not animated (kill switch v1119_fix, default on; a multiplayer session keeps every
   effect as the game has it).

   The client poses every entity that has an animation in its effect list on every frame, seen or not (R-776), and
   updates the scene nodes of its bones. After the water plants (V-1112) and the fish (V-1116) what is left of that is
   the figures: citizens, animals, monsters and critters, most of which stand somewhere the camera does not look.

   Their effects are started by the server (EffectManager:_add_effect -> EffectTracks, radiant/modules/effects), which
   times them with its own timers; the entry in the entity's effect_list only tells the clients what to play. So for a
   figure outside the view the entry is taken out and nothing else changes: the AI, the effect's timers, triggers and
   finish callbacks run as before. While a figure is held its list carries AOC's effect without tracks
   (aoc:effects:still_hold), so the engine does not start the entity's default effect in the empty list (EffectList's
   default bookkeeping, R-776), every effect it has running is remembered on its own EffectTracks, and every effect
   its AI starts is taken out of the list right after stock created it. Coming into view every running effect is put
   back with its own start time and parameters, and the hold effect goes.

   The view: the camera the client reports for V-1112 (patches/v1112_camera.lua), which since this fix also carries
   the camera's left vector and the tangents of half its field of view, measured on the client with the engine's own
   projection. A figure is in view by V-1112's screen rule (V1112.in_screen: within SCREEN_NEAR blocks of the camera, or
   projecting inside the screen widened by SCREEN_HIDE to leave or SCREEN_SHOW to come back, the rule the fish and the
   wild animals share). Judged at every camera report and once a second. Without a
   camera report for STALE_S seconds and inside radiant:save every figure has its stock list.

   A multiplayer session (V-1473, kill switch mods.aoc.v1473_fix=false): the effect list is the server's and every
   client animates it, so a figure is held only when no connected player's camera sees it. V-1112 keeps each player's
   last report; every connected player must have a fresh one with its frustum, otherwise (a player who just joined, a
   stale report) every figure has its stock list. The near rule is not used in a session. With the switch off a
   session gets every stock list back and the module stops for it, as before.

   Near the camera (Codex G-1449 #1, 2026-12-14; control bit mods.aoc.v1119_near=false): the screen rule shows
   everything within SCREEN_NEAR (48) blocks, also behind the camera. Once the camera's pose has been reported unchanged
   for NEAR_STILL_S seconds, a near figure that is outside the widened screen as well and whose centre stands more than
   NEAR_HOLD blocks outside a real view plane (or behind the camera) is held too; a held one wakes within NEAR_WAKE.
   A camera that moves (a report with another pose) has the 48 blocks back at once; figures without a known
   stonehearth:entity_radius up to NEAR_RADIUS (large or unknown rigs) keep them always.
   Slow motion (Codex G-1523, 2026-12-17; control bit mods.aoc.v1119_nearmove=false): while the camera moves slowly and
   evenly, the same near rule holds with the wider margins MOVE_HOLD/MOVE_WAKE. Slow is two report steps in a row, each
   within MOVE_GAP_S of the one before, with the same field of view and at most MOVE_MAX blocks and MOVE_TURN of the left
   and up vectors per step (a moving camera is reported about every 200 ms; every report is a step, also two that reach
   the server in one frame); a jump, a fast turn, a zoom, a gap or the first step after a stop gives the 48 blocks back.
   The same field of view: its tangents within MOVE_FOV of each other, relative (the client measures them from its
   projection at every report, and a moving camera's two measurements differ by up to about 3e-6).

   Only entities with an AI (or ai_packs), not the fish V-1116 rests. An entity with a running effect that was started
   before this module could record it is left alone until that effect has ended.

   Only effects with an animation track are taken out and put back (2026-11-26). An effect whose tracks all loop gets no
   finish time on the server (effect_tracks.lua:96-150), and a run-and-forget one is never stopped: ACE's strong heal
   (combat_heal_strong_effect, execute_heal_action.lua:110) stays on the target's manager for good while its client
   emitters play once (4 s). Putting such an entry back made every client play it again whenever the figure came into
   view: lingering heal beams, several at once, until a save and load. Particle, light and sound effects therefore stay
   in the list as the game keeps them; only animations make the client pose the figure (R-776).

   V-1545 is WITHDRAWN (0.99.9 hotfix, 2026-12-15; V.interp is always false, the code below stays unreached): when a
   held figure's interpolation was switched on again, the client went back to interpolating between the positions it
   had kept from before the hold, so a figure that stood still was drawn at its old place until it moved (a hearthling
   resting by the fire drawn in a field, animals in the air; Temp Ainz). What it did:
   V-1545 (its own kill switch v1545_fix, default on): every figure has mob.interpolate_movement (stonehearth/mixins/
   mob/mob.json), so each client moves it between the server's positions in every frame and recomputes the draw entries
   of every moved model part, seen or not (Ottoman: about 5 % of the client's main thread with nothing in view). While
   this module holds a figure its interpolation is off; it gets its own value back whenever the hold ends (coming into
   view, inside radiant:save, a stale camera, multiplayer, the module switched off). Only a figure whose value was true
   is touched. The engine's setter changes the mob's physics flags and triggers radiant:mob:physics_changed, whose one
   listener (the physics service) drops its never-stuck cache entry; no transform or location trace fires.
]]

local MPGate = require 'lib.mp_gate'
local LoadPhase = require 'lib.load_phase'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1119'))

V.HOLD = 'aoc:effects:still_hold'
V.SKIP_PREFIXES = { 'stonehearth_ace:fish:' }
V.POLL_MS = 1000
V.STALE_S = 6
-- V-1473 (opt-in mods.aoc.v1473_fix=true since RC1, CR-928): in a multiplayer session a figure is held only when no connected
-- player's camera sees it; without a fresh camera from every connected player everything is shown
V.MP_UNION = true
V.PIN = { 'modules/effects/effect_manager.lua', 156, 168 }

local _installed = false
local _armed = false
local _on = false
local _cls = nil            -- the live EffectManager class once wrapped
local _cand = {}            -- entity id -> { e, id, mgr, el, hold, held }
local _by_mgr = {}          -- EffectManager -> candidate while held
local _judged_at = nil
local _polls = 0
local _c = { candidates = 0, in_world = 0, held = 0, holds = 0, releases = 0, taken = 0, put_back = 0, judges = 0,
             unknown = 0, stale = 0, saves = 0, faults = 0, delivered = 0, mp = 0, left_in_list = 0, deferred = 0,
             near_held = 0, near_still = 0, near_moving = 0, move_judges = 0, move_held = 0,
             interp_off = 0, interp_back = 0, interp_held = 0, interp_delivered = 0 }
V.counters = _c
V._cell_active = false
V.defer = true   -- CR-903 (Codex G-1442 #1); v1119_defer=false (diagnosis): a held figure's new effect is made and taken out
V.near = true    -- Codex G-1449 #1; v1119_near=false (diagnosis): the near rule as V-1112 has it
V.interp = false  -- V-1545 withdrawn (0.99.9 hotfix): a held figure always keeps its client interpolation
V.NEAR_HOLD = 20
V.PRUNE_POLLS = 30   -- dead candidates go at least this often (polls, one a second)
V.NEAR_WAKE = 14
V.NEAR_STILL_S = 2
V.NEAR_RADIUS = 1.5
V.near_move = true   -- Codex G-1523; v1119_nearmove=false (diagnosis): a moving camera shows everything within 48 again
V.MOVE_HOLD = 24
V.MOVE_WAKE = 20
V.MOVE_MAX = 9       -- blocks per report step (about 200 ms)
V.MOVE_TURN = 0.18   -- change of the left or up vector per report step
V.MOVE_GAP_S = 0.5   -- a report later than this after the one before is no continuous motion
V.MOVE_FOV = 1e-3    -- relative change of the field of view's tangents that is still the same view
local _pose = nil   -- the last reported camera pose and since when it has been reported unchanged
local _mv = nil     -- the last report the motion rule saw, the run of slow steps and its verdict

V._deps = {
   all = function() return _radiant.sim.get_all_entities() end,
   interval = function(name, ms, fn) return radiant.set_realtime_interval(name, ms, fn) end,
   realtime = function() return radiant.get_realtime() end,
   now = function() return radiant.gamestate.now() end,
   location = function(e) return radiant.entities.get_world_grid_location(e) end,
   manager = function(e) return radiant.effects.get_effect_mgr(e) end,
   is_figure = function(e)
      -- false: an entity whose own file cannot be loaded (another mod's broken alias) must not raise an error row here
      return e:get_component('stonehearth:ai') ~= nil or radiant.entities.get_entity_data(e, 'stonehearth:ai_packs', false) ~= nil
   end,
   equipped_uri = function(e, slot)
      local item = radiant.entities.get_equipped_item(e, slot)
      return item and item:is_valid() and item:get_uri() or nil
   end,
   is_mp = function() return MPGate.is_mp_now() end,
   -- the connected human players (V-1473)
   players = function()
      local out = {}
      for pid in pairs((stonehearth.player:get_non_npc_players()) or {}) do
         if stonehearth.presence:is_player_connected(pid) then out[#out + 1] = pid end
      end
      return out
   end,
   radius = function(e) return tonumber(radiant.entities.get_entity_data(e, 'stonehearth:entity_radius', false)) end,
   view = function()
      local V1112 = require 'patches.v1112_algaesway'   -- not a tail call: env.lua resolves the mod from this frame
      return V1112
   end,
}

local function _skipped(uri)
   for _, p in ipairs(V.SKIP_PREFIXES) do
      if uri:sub(1, #p) == p then return true end
   end
   return false
end

function V._consider(e)
   if not (e and e:is_valid()) then return end
   local id = e:get_id()
   if _cand[id] ~= nil then return end
   local uri = e:get_uri()
   if type(uri) ~= 'string' or _skipped(uri) then return end
   if not V._deps.is_figure(e) then return end
   _cand[id] = { e = e, id = id, held = false }
   _c.candidates = _c.candidates + 1
end

local function _in_world(c)
   if c.mob == nil then c.mob = c.e:get_component('mob') or false end
   return c.mob and c.mob:get_parent() ~= nil
end

-- V-1112's screen rule (shared with the fish and the wild animals since 2026-12-06); view: the module, when the caller
-- already has it
function V._in_view(cam, dx, dy, dz, held, view)
   return (view or V._deps.view()).in_screen(cam, dx, dy, dz, held)
end

-- a camera report that carries the frustum (left vector and both tangents)
function V._has_frustum(cam, view)
   return (view or V._deps.view()).has_frustum(cam)
end

-- The live EffectManager class, wrapped once: radiant.effects keeps the class in a local, so it is reached through an
-- instance. Every effect start is recorded on its EffectTracks (start time and arguments, what a later put-back
-- needs), and a held figure's new effect leaves the list at once.
function V._wrap_class(mgr)
   if _cls then return true end
   local cls = getmetatable(mgr)
   if type(cls) ~= 'table' then return false end
   if type(cls._add_effect) ~= 'function' and type(cls.__index) == 'table' then cls = cls.__index end
   local orig = type(cls) == 'table' and cls._add_effect
   if type(orig) ~= 'function' then return false end
   cls._add_effect = function(self, name, when, trigger_handler, args)
      local tracks = orig(self, name, when, trigger_handler, args)
      if type(tracks) == 'table' then
         tracks._aoc_when = when
         tracks._aoc_args = args
         local c = _by_mgr[self]
         if c then
            local ok = pcall(V._take, c, tracks)
            if not ok then _c.faults = _c.faults + 1 end
         end
      end
      return tracks
   end
   _cls = cls
   return true
end

-- An effect's file, read without an error report (as stock's has_effect reads it, effect_manager.lua:170-175). The
-- getter EffectManager:get_effect_json reports a file it cannot load (:71-81); stock already did that when the effect
-- started, so asking it again only repeated the report (diagnostics c89e02f5/a2a282bc). Nil when it cannot be read.
function V._effect_json(path)
   if type(path) ~= 'string' then return nil end
   local ok, json = pcall(radiant.resources.load_json, path, true, false)
   if ok and type(json) == 'table' then return json end
   return nil
end

-- whether an effect has an animation track (cached per effect file); only those are taken out of a held list
local _anim = {}
function V._animated(c, tracks)
   local path = tracks._effect_path
   local v = path and _anim[path]
   if v == nil then
      v = false
      local json = V._effect_json(path)
      if json and type(json.tracks) == 'table' then
         for _, info in pairs(json.tracks) do
            if type(info) == 'table' and info.type == 'animation_effect' then
               v = true
               break
            end
         end
      end
      if path then _anim[path] = v end
   end
   return v
end

-- CR-903 (Codex G-1442 #1): asked by V-642's EffectTracks copy before it makes the list entry. For a figure held now,
-- a new effect with one animation track, no arguments and no trigger handler -- one this module would take out right
-- after it was made -- is left unpublished; V._release puts it back with its own start time like every taken effect.
function V.defer_start(mgr, effect_path, trigger_handler, args)
   local c = _by_mgr[mgr]
   if not (c and c.held and c.el and V.defer) then return false end
   if trigger_handler ~= nil or (args ~= nil and next(args) ~= nil) then return false end
   local json = V._effect_json(effect_path)
   local tracks = json and json.tracks
   if type(tracks) ~= 'table' then return false end
   local n, only = 0, nil
   for _, info in pairs(tracks) do
      n = n + 1
      only = info
      if n > 1 then return false end
   end
   if n ~= 1 or type(only) ~= 'table' or only.type ~= 'animation_effect' then return false end
   _c.deferred = _c.deferred + 1
   return true
end

-- one effect out of a held figure's list; stock's own cleanup then leaves the list alone (effect_tracks.lua:236-239)
function V._take(c, tracks)
   local el = tracks._effect_list
   if not el or tracks._aoc_held then return end
   if not V._animated(c, tracks) then
      _c.left_in_list = _c.left_in_list + 1
      return
   end
   el:remove_effect(tracks._effect)
   tracks._effect_list = nil
   tracks._aoc_held = true
   _c.taken = _c.taken + 1
end

local function _receipt()
   if V._cell_active or _c.delivered ~= 0 then return end
   _c.delivered = 1
   pcall(function() log:always('V1119 DELIVERED #1 a figure out of view kept its effects out of the list the clients animate') end)
end

-- V-1545: a held figure is not interpolated on the clients; its own value comes back when the hold ends
function V._interp_off(c)
   local mob = c.e:get_component('mob')
   if not (mob and mob:get_interpolate_movement()) then return end
   mob:set_interpolate_movement(false)
   c.interp = true
   _c.interp_off = _c.interp_off + 1
   _c.interp_held = _c.interp_held + 1
   if _c.interp_delivered == 0 and not V._cell_active then
      _c.interp_delivered = 1
      pcall(function() log:always('V1545 DELIVERED #1 a figure held out of view is not interpolated on the clients') end)
   end
end

function V._interp_back(c)
   if not c.interp then return end
   c.interp = nil
   _c.interp_held = _c.interp_held - 1
   local mob = c.e:is_valid() and c.e:get_component('mob')
   if mob then
      mob:set_interpolate_movement(true)
      _c.interp_back = _c.interp_back + 1
   end
end

function V._hold(c)
   if c.held or c.skip then return end
   local mgr = c.mgr
   if not mgr then
      mgr = V._deps.manager(c.e)
      c.mgr = mgr
   end
   if not mgr or not V._wrap_class(mgr) then
      c.skip = true
      _c.faults = _c.faults + 1
      return
   end
   local el = c.e:get_component('effect_list')
   if not el then return end
   -- every effect it has must be one that can be put back as stock made it
   for tracks in pairs(mgr._effects) do
      if V._animated(c, tracks) and (tracks._aoc_when == nil or tracks._effect == nil or (tracks._effect_list == nil and not tracks._aoc_held)) then
         _c.unknown = _c.unknown + 1
         return
      end
   end
   c.el = el
   c.hold = el:add_effect(V.HOLD, V._deps.now())
   c.held = true
   _by_mgr[mgr] = c
   _c.held = _c.held + 1
   _c.holds = _c.holds + 1
   for tracks in pairs(mgr._effects) do
      V._take(c, tracks)
   end
   if V.interp and not pcall(V._interp_off, c) then _c.faults = _c.faults + 1 end
   _receipt()
end

-- the parameters stock gives an effect (effect_tracks.lua:31-37 and 131-138)
function V._params(c, tracks, eff)
   local args = tracks._aoc_args
   if type(args) == 'table' then
      for name, value in pairs(args) do
         eff:add_param(name, value)
      end
   end
   local json = V._effect_json(tracks._effect_path)
   for _, info in pairs(json and type(json.tracks) == 'table' and json.tracks or {}) do
      if type(info) == 'table' and info.type == 'attach_item_effect' and info.item_in_slot then
         local uri = V._deps.equipped_uri(c.e, info.item_in_slot)
         if uri then eff:add_param('item_in_slot', uri) end
      end
   end
end

-- The hold ends only once its effects are back (G-1471): an add_effect that throws leaves the figure held, with the
-- effects not yet put back still marked and the hold effect still in the list, so the next try puts back the rest
-- without doubles (an effect is unmarked only after its entry is made).
function V._release(c)
   if not c.held then return end
   local el = c.el
   local hold = c.hold
   if el and el:is_valid() then
      for tracks in pairs(c.mgr._effects) do
         if tracks._aoc_held then
            local eff = el:add_effect(tracks._effect_path, tracks._aoc_when)
            tracks._aoc_held = nil
            tracks._effect = eff
            tracks._effect_list = el
            _c.put_back = _c.put_back + 1
            local ok = pcall(V._params, c, tracks, eff)
            if not ok then _c.faults = _c.faults + 1 end
         end
      end
      -- last, so the list is never empty in between (an empty list starts the entity's default effect)
      if hold then el:remove_effect(hold) end
   end
   c.held = false
   c.el, c.hold = nil, nil
   _c.held = _c.held - 1
   _c.releases = _c.releases + 1
   if c.mgr then _by_mgr[c.mgr] = nil end
   if c.interp and not pcall(V._interp_back, c) then _c.faults = _c.faults + 1 end
end

local function _drop(id, c)
   if c.held then
      _c.held = _c.held - 1
      if c.mgr then _by_mgr[c.mgr] = nil end
   end
   if c.interp then _c.interp_held = _c.interp_held - 1 end
   _cand[id] = nil
end

-- a figure whose step faulted: its stock list back, then it is left alone; while that release fails it stays held
-- and is tried again on every pass (c.stuck), never left with its effects out of the list
local function _unstick(c)
   pcall(V._release, c)
   if c.held then
      c.stuck = true
   else
      c.stuck = nil
      c.skip = true
   end
end

local function _each(fn)
   for id, c in pairs(_cand) do
      if not c.e:is_valid() then
         _drop(id, c)
      elseif c.stuck then
         _unstick(c)
      elseif not c.skip then
         if not pcall(fn, c) then
            _c.faults = _c.faults + 1
            _unstick(c)
         end
      end
   end
end

-- dead candidates go at least every PRUNE_POLLS polls, also while no judging runs (a session whose guest has no
-- fresh camera, a stale camera in single player)
function V._prune()
   for id, c in pairs(_cand) do
      if not c.e:is_valid() then _drop(id, c) end
   end
end

-- a figure's position, read once per server tick: camera reports in the same tick share it (V-1473: every report
-- is judged at once against every camera)
local function _pos(c, tick)
   if c.pat ~= tick then
      local p = V._deps.location(c.e)
      if not p then return nil end
      c.px, c.py, c.pz, c.pat = p.x, p.y, p.z, tick
   end
   return c.px, c.py, c.pz
end

local function _release_all()
   _each(V._release)
end

-- whether the camera's pose has been reported unchanged for NEAR_STILL_S seconds (one pose per report)
function V._still(cam)
   local p = _pose
   if not p or p.at ~= cam.at then
      local same = p ~= nil and math.abs(p.x - cam.x) + math.abs(p.y - cam.y) + math.abs(p.z - cam.z) < 0.01
         and math.abs(p.fx - cam.fx) + math.abs(p.fy - cam.fy) + math.abs(p.fz - cam.fz) < 1e-4
         and p.tx == cam.tx and p.ty == cam.ty
      _pose = { x = cam.x, y = cam.y, z = cam.z, fx = cam.fx, fy = cam.fy, fz = cam.fz, tx = cam.tx, ty = cam.ty, at = cam.at,
                since = same and p.since or cam.at }
   end
   return cam.at - _pose.since >= V.NEAR_STILL_S
end
function V._reset_pose() _pose = nil; _mv = nil end

-- whether the camera moves slowly and evenly: two report steps in a row, each within MOVE_GAP_S, the same field of view,
-- at most MOVE_MAX blocks and MOVE_TURN of the left and up vectors per step (one verdict per report, keyed by the report
-- itself). The steps are not scaled by the server's time: it stamps a report with its frame time, which puts reports the
-- client sent 200 ms apart anywhere from 0 to a frame or two apart; the gap is only a continuity guard.
function V._slow(cam)
   local p = _mv
   if p and p.cam == cam then return p.slow end
   local run, slow = 0, false
   if p and cam.lx and cam.ux and p.lx and p.ux then
      local dt = cam.at - p.at
      if dt >= 0 and dt <= V.MOVE_GAP_S and cam.tx and cam.ty and p.tx and p.ty and p.tx > 0 and p.ty > 0
         and math.abs(cam.tx - p.tx) <= V.MOVE_FOV * p.tx and math.abs(cam.ty - p.ty) <= V.MOVE_FOV * p.ty then
         local dist = math.sqrt((cam.x - p.x) ^ 2 + (cam.y - p.y) ^ 2 + (cam.z - p.z) ^ 2)
         local turn = math.sqrt((cam.lx - p.lx) ^ 2 + (cam.ly - p.ly) ^ 2 + (cam.lz - p.lz) ^ 2)
         local tilt = math.sqrt((cam.ux - p.ux) ^ 2 + (cam.uy - p.uy) ^ 2 + (cam.uz - p.uz) ^ 2)
         if dist <= V.MOVE_MAX and turn <= V.MOVE_TURN and tilt <= V.MOVE_TURN then
            run = p.run + 1
            slow = run >= 2
         end
      end
   end
   _mv = { cam = cam, x = cam.x, y = cam.y, z = cam.z, lx = cam.lx, ly = cam.ly, lz = cam.lz, ux = cam.ux, uy = cam.uy,
           uz = cam.uz, tx = cam.tx, ty = cam.ty, at = cam.at, run = run, slow = slow }
   return slow
end

-- a figure V-1112's rule shows only because it is near: outside the widened screen as well, and its centre more than
-- the margin outside a real view plane or behind the camera (the margin: NEAR_HOLD to hold, NEAR_WAKE to stay held)
function V._near_out(cam, dx, dy, dz, held, near, hide, show, hold_m, wake_m)
   if dx * dx + dy * dy + dz * dz > near * near then return false end
   local z = dx * cam.fx + dy * cam.fy + dz * cam.fz
   local a = math.abs(dx * cam.lx + dy * cam.ly + dz * cam.lz)
   local b = math.abs(dx * cam.ux + dy * cam.uy + dz * cam.uz)
   if z > 0.5 then
      local m = held and show or hide
      if a / (z * cam.tx) <= m and b / (z * cam.ty) <= m then return false end
   end
   local margin = held and (wake_m or V.NEAR_WAKE) or (hold_m or V.NEAR_HOLD)
   if z < -margin then return true end
   return a > z * cam.tx + margin * math.sqrt(1 + cam.tx * cam.tx) or b > z * cam.ty + margin * math.sqrt(1 + cam.ty * cam.ty)
end

-- a figure the near rule may hold: a known radius up to NEAR_RADIUS
local function _small(c)
   if c.small == nil then
      local ok, r = pcall(V._deps.radius, c.e)
      c.small = ok and type(r) == 'number' and r > 0 and r <= V.NEAR_RADIUS
   end
   return c.small
end

function V.judge(cam)
   _c.judges = _c.judges + 1
   local in_world = 0
   local view = V._deps.view()
   -- the near rule once per judge: a still camera with a frustum, V-1112's own distances
   local still = V.near and V._has_frustum(cam, view) and V._still(cam) or false
   -- slow motion (Codex G-1523): the same rule with the wider margins
   local moving = (not still) and V.near and V.near_move and V._has_frustum(cam, view) and V._slow(cam) or false
   local hold_m, wake_m = V.NEAR_HOLD, V.NEAR_WAKE
   if moving then hold_m, wake_m = V.MOVE_HOLD, V.MOVE_WAKE end
   local near, hide, show = view.SCREEN_NEAR or 48, view.SCREEN_HIDE or 1.6, view.SCREEN_SHOW or 1.4
   local near_held = 0
   local tick = V._deps.now()
   _each(function(c)
      if not _in_world(c) then
         V._release(c)
         return
      end
      in_world = in_world + 1
      local px, py, pz = _pos(c, tick)
      if not px then
         V._release(c)
         return
      end
      local dx, dy, dz = px - cam.x, py - cam.y, pz - cam.z
      local seen = V._in_view(cam, dx, dy, dz, c.held, view)
      if seen and (still or moving) and _small(c) and V._near_out(cam, dx, dy, dz, c.held, near, hide, show, hold_m, wake_m) then
         seen = false
         near_held = near_held + 1
      end
      if seen then
         V._release(c)
      else
         V._hold(c)
      end
   end)
   _c.in_world = in_world
   _c.near_held = near_held
   _c.near_still = still and 1 or 0
   _c.near_moving = moving and 1 or 0
   if moving then
      _c.move_judges = _c.move_judges + 1
      _c.move_held = _c.move_held + near_held
   end
end

-- list: the entity list to walk (radiant:game_loaded passes the shared one, V-1622); a fresh one otherwise
function V.scan(list)
   for _, e in pairs(list or V._deps.all()) do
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
   else
      _release_all()
   end
end

-- Switched off for a multiplayer session. The game never switches the module on again after that (the harness can,
-- and V.set(true) then walks the world again), and the poll no longer goes through the candidates, so they are
-- forgotten here: a figure that dies later is not kept by this table (with its effect manager) until the VM ends.
-- Only an entry that has its stock list and never faulted goes; one that is still held or was left alone after a
-- fault (skip) keeps its record, as before. V.set(false) alone keeps every candidate: the harness reads them after
-- a switch-off in single player.
function V._mp_off()
   V.set(false)
   local n = 0
   for id, c in pairs(_cand) do
      -- a release that failed is tried again at every poll of the session (G-1471)
      if c.stuck and c.e:is_valid() then _unstick(c) end
      if c.held or c.skip then n = n + 1 else _cand[id] = nil end
   end
   _c.candidates = n
end

-- whether the client's camera reports are wanted, and wanted often (asked by V-1112's on_camera)
function V.wants_camera()
   return _on
end

local function _camera()
   local view = V._deps.view()
   local cam = view.camera()
   if not cam or V._deps.realtime() - cam.at > V.STALE_S or not V._has_frustum(cam, view) then return nil end
   return cam
end

-- V-1473: every connected player's fresh camera with its frustum, or nil (then nothing may be held)
function V._union()
   local view = V._deps.view()
   local cams = type(view.cameras) == 'function' and view.cameras()
   if type(cams) ~= 'table' then return nil end
   local ok, players = pcall(V._deps.players)
   if not ok or type(players) ~= 'table' or #players == 0 then return nil end
   local now, out = V._deps.realtime(), {}
   for _, pid in ipairs(players) do
      local cam = cams[pid]
      if not cam or now - cam.at > V.STALE_S or not V._has_frustum(cam, view) then return nil end
      out[#out + 1] = cam
   end
   return out
end

-- V-1473: a figure is shown when any of the cameras sees it (V-1112's screen rule; no near rule in a session)
function V.judge_union(cams)
   _c.judges = _c.judges + 1
   _c.union_judges = (_c.union_judges or 0) + 1
   local in_world = 0
   local view = V._deps.view()
   local tick = V._deps.now()
   _each(function(c)
      if not _in_world(c) then
         V._release(c)
         return
      end
      in_world = in_world + 1
      local px, py, pz = _pos(c, tick)
      if not px then
         V._release(c)
         return
      end
      local seen = false
      for _, cam in ipairs(cams) do
         if V._in_view(cam, px - cam.x, py - cam.y, pz - cam.z, c.held, view) then seen = true; break end
      end
      if seen then V._release(c) else V._hold(c) end
   end)
   _c.in_world = in_world
   _c.near_held = 0
   _c.near_still = 0
end

local function _poll_union()
   local cams = V._union()
   if not cams then
      if _c.held > 0 then
         _c.union_stale = (_c.union_stale or 0) + 1
         _release_all()
      end
      return
   end
   V.judge_union(cams)
end

-- MP first: a multiplayer session gets every stock list back and keeps it (V-1473 off), or is judged against every
-- player's camera (V-1473 on)
function V.poll()
   _polls = _polls + 1
   if _on and _polls % V.PRUNE_POLLS == 0 then V._prune() end
   if not MPGate.latched() and V.MP_UNION and V._deps.is_mp() then
      if _on then _poll_union() end
      return
   end
   if MPGate.latched() or V._deps.is_mp() then
      if _on then _c.mp = _c.mp + 1 end
      V._mp_off()
      return
   end
   if not _on then return end
   local cam = _camera()
   if not cam then
      if _c.held > 0 then
         _c.stale = _c.stale + 1
         _release_all()
      end
      return
   end
   _judged_at = cam.at
   V.judge(cam)
end

-- a new camera report (called by V-1112's on_camera): judged at once, so a figure coming into view does not wait for
-- the poll
function V.on_camera()
   if not _on or MPGate.latched() then return end
   if V.MP_UNION and V._deps.is_mp() then
      _poll_union()
      return
   end
   local cam = _camera()
   -- every report is a motion step, also one that reaches the server in the frame of the one before (not judged then)
   if cam and V.near and V.near_move then V._slow(cam) end
   if cam and cam.at ~= _judged_at then
      _judged_at = cam.at
      V.judge(cam)
   end
end

-- inside radiant:save: stock lists for the serializer; the next judging holds them again
function V.on_save()
   if not _on or _c.held == 0 then return end
   _c.saves = _c.saves + 1
   _release_all()
   _judged_at = nil
end

function V.on_post_create(ev)
   if _on then pcall(V._consider, ev and ev.entity) end
end

-- a loaded game brings its entities without post_create
function V.on_game_loaded()
   if _on and not MPGate.latched() then V.scan(LoadPhase.load_entities(V._deps.all)) end
end

function V.state()
   return { on = _on and 1 or 0, armed = _armed and 1 or 0, wrapped = _cls and 1 or 0, candidates = _c.candidates,
            in_world = _c.in_world, held = _c.held, holds = _c.holds, releases = _c.releases, taken = _c.taken,
            put_back = _c.put_back, judges = _c.judges, unknown = _c.unknown, stale = _c.stale, saves = _c.saves,
            faults = _c.faults, delivered = _c.delivered, left_in_list = _c.left_in_list, deferred = _c.deferred,
            interp = V.interp and 1 or 0, interp_off = _c.interp_off, interp_back = _c.interp_back,
            interp_held = _c.interp_held, interp_delivered = _c.interp_delivered }
end
-- the candidate table (read by tools/cells/v1473union.ps1)
function V._candidates() return _cand end

function V.peek(id)
   local c = _cand[id]
   if not c then return nil end
   return { held = c.held == true, skip = c.skip == true, interp = c.interp == true }
end
function V.each_candidate(fn)
   for id, c in pairs(_cand) do fn(id, c.e, c.held == true) end
end
function V.active() return _on end

function V._reset()
   _on, _installed, _armed, _cls, _cand, _by_mgr, _judged_at, _polls = false, false, false, nil, {}, {}, nil, 0
   _mv = nil
   for k in pairs(_c) do _c[k] = 0 end
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v1119_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v1119_fix', true) == false then
      log:always('PATCH v1119_fix SKIPPED (kill switch mods.aoc.v1119_fix=false)')
      return
   end
   -- the hold effect must resolve, and the camera must be V-1112's with its frustum fields
   local ok_fx, fx = pcall(radiant.resources.load_json, V.HOLD, true, false)
   local view = V._deps.view()
   if not ok_fx or type(fx) ~= 'table' or next(fx.tracks or {}) ~= nil then
      log:always('PATCH v1119_fix SKIPPED (unknown shape: the effect %s must load and have no tracks)', V.HOLD)
      return
   end
   if type(view) ~= 'table' or type(view.camera) ~= 'function' or type(view.want_camera) ~= 'function' or type(view.on_report) ~= 'function' then
      log:always('PATCH v1119_fix SKIPPED (unknown shape: the camera of patches/v1112_algaesway)')
      return
   end
   _armed = true
   view.want_camera('v1119', V.wants_camera)
   view.on_report('v1119', function() pcall(V.on_camera) end)
   -- opt-in in RC1 (CR-928): its two-player game leg could not join a second client on the test PC (the join is refused
   -- before authentication with every AOC patch off too), so it is not on by default without that proof
   V.MP_UNION = radiant.util.get_config('v1473_fix', false) == true
   -- a session that opens: everything is shown until every connected player has reported a camera (V-1473), or the
   -- module stops for the session (V-1473 off)
   pcall(function() MPGate.subscribe('v1119', function()
      if V.MP_UNION and not MPGate.latched() then pcall(_release_all) else pcall(V._mp_off) end
   end) end)
   require('lib.post_create').add('v1119', function(ev) pcall(V.on_post_create, ev) end)
   radiant.events.listen(radiant, 'radiant:save', function() pcall(V.on_save) end)
   radiant.events.listen(radiant, 'radiant:game_loaded', function() pcall(V.on_game_loaded) end)
   V._deps.interval('aoc v1119 poll', V.POLL_MS, function() pcall(V.poll) end)
   V.interp = false   -- V-1545 withdrawn (0.99.9 hotfix)
   pcall(function() V.set(not (MPGate.latched() or (V._deps.is_mp() and not V.MP_UNION)), not LoadPhase.fired()) end)
   pcall(function() require('lib.perf_counters').register('v1119', _c) end)
   log:always('PATCH v1119_fix INSTALLED (figures outside the view keep their effects out of the list the clients animate; candidates=%d)', _c.candidates)
   log:always('PATCH v1473_fix %s', V.MP_UNION and 'INSTALLED (in a multiplayer session a figure is held only when no connected player\'s camera sees it)'
      or 'SKIPPED (default off until it is tested with two players; mods.aoc.v1473_fix=true opts in: a multiplayer session shows every figure, as the game)')
   V.defer = radiant.util.get_config('v1119_defer', true) ~= false
   log:always('PATCH v1119_defer %s', V.defer and 'INSTALLED (a held figure\'s new single-animation effect is not made until it is put back)'
      or 'SKIPPED (diagnosis bit mods.aoc.v1119_defer=false: made and taken out at once)')
   V.near = radiant.util.get_config('v1119_near', true) ~= false
   log:always('PATCH v1119_near %s', V.near and 'INSTALLED (with the camera still, a figure near it but well outside the view is held too)'
      or 'SKIPPED (diagnosis bit mods.aoc.v1119_near=false: everything within 48 blocks of the camera is shown)')
   V.near_move = radiant.util.get_config('v1119_nearmove', true) ~= false
   log:always('PATCH v1119_nearmove %s', (V.near and V.near_move) and 'INSTALLED (with the camera moving slowly and evenly, a figure near it but well outside the view is held too, with wider margins)'
      or 'SKIPPED (diagnosis bit mods.aoc.v1119_nearmove=false or the near rule off: a moving camera shows everything within 48 blocks)')
   log:always('PATCH v1545_fix SKIPPED (withdrawn in the 0.99.9 hotfix: a figure that came back into view was drawn at its old place)')
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file c041c26f
