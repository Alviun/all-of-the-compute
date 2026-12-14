--[[
   V-776 still default poses (kill switch v776_fix, default on since 2026-11-10; a multiplayer session keeps the
   engine's own effects). Fix and control cells c302 (cells_fix_20261110_194903 13/13, cells_control_20261110_195714
   5/5): held fixtures carry only the hold effect and look pixel-identical, stock state inside radiant:save, the
   default back when a fixture leaves the world or another effect starts. Two earlier methods failed, see the end.

   The client poses every entity that has an animation in its list on every frame, seen or not, moving or not
   (0x180bc1200 -> 0x180bc52d0 -> 0x180bc1630 -> 0x180742d70 -> 0x180741510; skipped only for an empty list or a
   paused clock). A door, shelf, crate or rack carries a default effect whose only track is an animation in which
   every frame is the same pose, so the pose it already stands in is computed again each frame (Ottoman 2026-11-10,
   c292/c294/c296: about 300 static entities with an animation effect, 0.9-1.2 ms of an 8.3 ms frame with all of
   them off).

   Method (every step read off the engine in the probe c300, cells_fix_20261110_191019): once the default effect has
   stood alone for SETTLE_POLLS polls, the server adds AOC's effect without tracks (aoc:effects:still_hold) to the
   entity's effect_list. With a second effect in the list the engine takes its own default off (EffectList
   bookkeeping 0x180ada060, default_effect_id cleared); the bones keep the pose and the hold effect has nothing to
   animate. When the hold effect is removed and nothing else runs, the engine starts the default again by itself.
   While an entity is held, a fast poll (FAST_MS) looks for a second effect next to the hold (a door opening, a
   crafter's work effect): the hold is then taken off at once, so that the engine brings the default back the moment
   that effect ends, as in the stock game, and the slow polls hold the entity again afterwards. An effect that both
   starts and ends between two fast polls is not seen; the entity then keeps that effect's last pose.

   A render entity is never made for a held entity on purpose: an entity that leaves the world (picked up to be
   moved) loses the hold at the next fast poll, so it comes back with its default effect and the client poses it as
   in the stock game; and a multiplayer session is not held at all (a joining client makes its render entities from
   whatever the lists hold), whatever mods.aoc.mp_all_fixes says. As a second line, an entity without
   effect_list.initial_pose_animation gets the default effect's animation written into that field through
   load_from_json with the unchanged default (c300: the default effect keeps its id): by the binary the client's
   RenderEffectList constructor applies that animation once (0x180be67f0 -> 0x180bc14b0 -> 0x180742d70), as stock
   doors name their closed pose there. That it shows in the game is not verified (c301: the shelf, crate and rack
   look the same with no pose applied at all). An entity that names another initial pose is left alone.

   A save never holds the change: inside radiant:save (fired synchronously before the native serializer, see V-862)
   every held entity loses the hold effect (the engine starts its default) and gets its own initial pose back; the
   next game loop holds them again.

   Only entities without an AI component, and only when the entity's own JSON names the default effect, that effect
   has one animation track and nothing else, and every frame of the animation equals the first.

   Methods that failed in the game, not to be tried again:
     c297   remove_effect on the default effect: the list is empty, but default_effect_id stays set and the engine
            never starts a default again until two effects have been in the list at once (c300 P1, D1).
     c297b  load_from_json with an empty default and then with the default named again: the second call starts the
            default at once (c300 P2), so nothing is held.
]]

local MPGate = require 'lib.mp_gate'
local LoadPhase = require 'lib.load_phase'

local V776 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v776'))

V776.HOLD = 'aoc:effects:still_hold'
V776.POLL_MS = 10000
V776.FAST_MS = 1000
V776.SETTLE_POLLS = 2   -- slow polls the default effect must have stood alone before the entity is held
V776.EPS = 1e-6

local _installed = false
local _armed = false   -- installed past the kill switch
local _on = false
local _cand = {}      -- entity id -> { e, el, v, seen, held, hold, changed, pose0, skip }
local _held = {}      -- entity id -> the same record, for the entities that carry the hold effect
local _verdict = {}   -- uri | animation table -> false, or { default = effect name, anim = animation file }
local _still = {}     -- animation path -> every frame equals the first
local _c = { scans = 0, scanned = 0, judged = 0, candidates = 0, strips = 0, restores = 0, releases = 0,
             left_world = 0, pose_sets = 0, saves = 0, polls = 0, fast_polls = 0, held = 0, skipped = 0, faults = 0,
             delivered = 0, mp = 0 }
V776.counters = _c

V776._deps = {
   all = function() return _radiant.sim.get_all_entities() end,
   next_loop = function(name, fn) return radiant.on_game_loop_once(name, fn) end,
   interval = function(name, ms, fn) return radiant.set_realtime_interval(name, ms, fn) end,
   now = function() return radiant.gamestate.now() end,
   component_data = function(uri, key) return radiant.entities.get_component_data(uri, key) end,
   load_json = function(path) return radiant.resources.load_json(path, true, false) end,
   -- frame lists are read once per animation and not kept in radiant's Lua cache
   load_frames = function(path) return radiant.resources.load_json(path, false, false) end,
   animation_table = function(e) return radiant.entities.get_animation_table(e) end,
   -- a multiplayer session now (remote connections enabled or the game open to remote players); unreadable = yes
   is_mp = function() return MPGate.is_mp_now() end,
}

local function _eq(a, b)
   local ta = type(a)
   if ta ~= type(b) then return false end
   if ta == 'number' then return math.abs(a - b) <= V776.EPS end
   if ta ~= 'table' then return a == b end
   for k, v in pairs(a) do
      if not _eq(v, b[k]) then return false end
   end
   for k in pairs(b) do
      if a[k] == nil then return false end
   end
   return true
end

-- true when every frame holds the same bones with the same values as the first
function V776._frames_still(frames)
   if type(frames) ~= 'table' or type(frames[1]) ~= 'table' then return false end
   for i = 2, #frames do
      if not _eq(frames[1], frames[i]) then return false end
   end
   return true
end

local function _judge(uri, e)
   local data = V776._deps.component_data(uri, 'effect_list')
   local default = type(data) == 'table' and data.default
   if type(default) ~= 'string' or default == '' then return false end
   local effect = V776._deps.load_json(default)
   if type(effect) ~= 'table' or type(effect.tracks) ~= 'table' then return false end
   local anim, tracks = nil, 0
   for _, info in pairs(effect.tracks) do
      tracks = tracks + 1
      if type(info) ~= 'table' or info.type ~= 'animation_effect' then return false end
      anim = info.animation
   end
   if tracks ~= 1 or type(anim) ~= 'string' or anim == '' then return false end
   local pose = data.initial_pose_animation
   if pose ~= nil and pose ~= '' and pose ~= anim then return false end
   local table_name = V776._deps.animation_table(e)
   local table_json = type(table_name) == 'string' and table_name ~= '' and V776._deps.load_json(table_name)
   local root = type(table_json) == 'table' and table_json.animation_root
   if type(root) ~= 'string' or root == '' then return false end
   local path = root .. '/' .. anim
   local still = _still[path]
   if still == nil then
      local ok, json = pcall(V776._deps.load_frames, path)
      still = ok and type(json) == 'table' and V776._frames_still(json.frames) or false
      _still[path] = still
   end
   if not still then return false end
   return { default = default, anim = anim }
end
-- the same judgement for V-1544's building-plan copies on the client (patches/v1544_plancopies.lua)
V776.judge = _judge

local function _consider(e)
   if not (e and e:is_valid()) then return end
   local id = e:get_id()
   if _cand[id] ~= nil then return end
   local el = e:get_component('effect_list')
   if not el or e:get_component('stonehearth:ai') then return end
   local uri = e:get_uri()
   if type(uri) ~= 'string' or uri == '' then return end
   local key = uri .. '|' .. tostring(V776._deps.animation_table(e))
   local v = _verdict[key]
   if v == nil then
      local ok, r = pcall(_judge, uri, e)
      if not ok then _c.faults = _c.faults + 1 end
      v = ok and r or false
      _verdict[key] = v
      _c.judged = _c.judged + 1
   end
   if not v then return end
   _cand[id] = { e = e, el = el, v = v, id = id, seen = 0 }
   _c.candidates = _c.candidates + 1
end

-- true when the entity's list holds one effect and it has this name
local function _sole(c, name)
   if c.el:num_effects() ~= 1 then return false end
   for _, eff in c.el:each_effect() do
      return eff:get_name() == name
   end
   return false
end

local function _skip(c)
   c.skip = true
   _c.skipped = _c.skipped + 1
end

-- in the world: its mob has a parent
local function _in_world(c)
   if c.mob == nil then c.mob = c.e:get_component('mob') or false end
   return c.mob and c.mob:get_parent() ~= nil
end

-- the hold effect off: with nothing else in the list the engine starts its default again
local function _release(c)
   local hold = c.hold
   c.hold, c.held = nil, false
   _held[c.id] = nil
   if hold then c.el:remove_effect(hold) end
end

-- the entity's own initial pose back in the field (the default is named unchanged, so no effect is touched)
local function _unpose(c)
   if c.changed then
      c.changed = false
      c.el:load_from_json({ default = c.v.default, initial_pose_animation = c.pose0 or '' })
   end
end

local function _restore(c)
   if c.held then _c.restores = _c.restores + 1 end
   _release(c)
   _unpose(c)
   c.seen = 0
end

local function _strip(c)
   if not _sole(c, c.v.default) then return false end
   local el = c.el
   if not c.changed then
      local cur = el:get_initial_pose_animation() or ''
      if cur ~= '' and cur ~= c.v.anim then _skip(c); return false end
      if cur == '' then
         c.pose0, c.changed = '', true
         _c.pose_sets = _c.pose_sets + 1
         el:load_from_json({ default = c.v.default, initial_pose_animation = c.v.anim })
         if el:get_initial_pose_animation() ~= c.v.anim or not _sole(c, c.v.default) then
            -- a shape this module does not know: the field goes back and the entity is left alone
            pcall(_unpose, c)
            _c.faults = _c.faults + 1
            _skip(c)
            return false
         end
      end
   end
   c.hold = el:add_effect(V776.HOLD, V776._deps.now())
   if not _sole(c, V776.HOLD) then
      -- the engine kept the other effect: it was not its default (another owner's effect of the same name). The hold
      -- goes again and the polls count from the start.
      _release(c)
      c.seen = 0
      return false
   end
   c.held, c.seen = true, 0
   _held[c.id] = c
   _c.strips = _c.strips + 1
   if _c.delivered == 0 then
      _c.delivered = 1
      pcall(function() log:always('V776 DELIVERED #1 a still default pose is no longer computed every frame') end)
   end
   return true
end

-- a held entity: alone with the hold effect and in the world it stays; out of the world, or with a second effect,
-- the hold goes (the engine brings the default back at once, or when that effect ends); without the hold the record
-- is just cleared
local function _check_held(c, exact)
   if not _in_world(c) then
      _c.left_world = _c.left_world + 1
      _release(c)
      c.seen = 0
      return
   end
   local n = c.el:num_effects()
   if n == 1 and (not exact or _sole(c, V776.HOLD)) then return end
   if n >= 2 then
      _c.releases = _c.releases + 1
      _release(c)
   else
      c.hold, c.held = nil, false
      _held[c.id] = nil
   end
   c.seen = 0
end

local function _visit(c)
   if c.held then
      _check_held(c, true)
   elseif _sole(c, c.v.default) and _in_world(c) then
      c.seen = c.seen + 1
      if c.seen >= V776.SETTLE_POLLS then _strip(c) end
   else
      c.seen = 0
   end
end

local function _fault(c)
   _c.faults = _c.faults + 1
   -- stock state as far as it can be reached, then the entity is left alone
   pcall(_restore, c)
   _skip(c)
end

local function _each(fn)
   for id, c in pairs(_cand) do
      if not c.e:is_valid() then
         _cand[id], _held[id] = nil, nil
      elseif not c.skip then
         if not pcall(fn, c) then _fault(c) end
      end
   end
end

local function _count_held()
   local n = 0
   for _ in pairs(_held) do n = n + 1 end
   _c.held = n
end

function V776.scan()
   _c.scans = _c.scans + 1
   for _, e in pairs(V776._deps.all()) do
      _c.scanned = _c.scanned + 1
      pcall(_consider, e)
   end
end

-- no_scan: the install passes it while radiant:game_loaded is still to come; that handler walks the loaded world
-- (lib/load_phase), so the world is not walked twice in a load
function V776.set(on, no_scan)
   on = on == true
   if on == _on then return end
   _on = on
   if on then
      if not no_scan then V776.scan() end
   else
      _each(_restore)
      _held = {}
      _c.held = 0
   end
end

-- MP first: a multiplayer session gets every default effect back and keeps it
function V776.poll()
   _c.polls = _c.polls + 1
   if MPGate.latched() or V776._deps.is_mp() then
      if _on then _c.mp = _c.mp + 1 end
      V776.set(false)
      return
   end
   if not _on then return end
   _each(_visit)
   _count_held()
end

-- the held entities only: one native read each
function V776.fast()
   if not _on or next(_held) == nil then return end
   _c.fast_polls = _c.fast_polls + 1
   for id, c in pairs(_held) do
      if not c.e:is_valid() then
         _cand[id], _held[id] = nil, nil
      elseif not pcall(_check_held, c, false) then
         _fault(c)
      end
   end
end

-- inside radiant:save: stock state for the serializer, held again on the next loop
function V776.on_save()
   if not _on then return end
   _c.saves = _c.saves + 1
   local back = {}
   _each(function(c)
      if c.held then back[#back + 1] = c end
      if c.held or c.changed then _restore(c) end
   end)
   _count_held()
   if #back == 0 then return end
   V776._deps.next_loop('aoc v776 after save', function()
      if not _on or MPGate.latched() then return end
      for _, c in ipairs(back) do
         if c.e:is_valid() and not c.skip and not c.held then
            if not pcall(_strip, c) then _fault(c) end
         end
      end
      _count_held()
   end)
end

function V776.on_post_create(ev)
   if _on then pcall(_consider, ev and ev.entity) end
end

-- a loaded game brings its entities without post_create
function V776.on_game_loaded()
   if _on and not MPGate.latched() then V776.scan() end
end

-- harness: the module's view of one entity
function V776.peek(id)
   local c = _cand[id]
   if not c then return nil end
   return { seen = c.seen, held = c.held == true, pose_set = c.changed == true, skip = c.skip == true, anim = c.v.anim }
end

function V776.active() return _on end
function V776.armed() return _armed end

function V776._reset()
   _on, _cand, _held, _verdict, _still, _installed, _armed = false, {}, {}, {}, {}, false, false
   for k in pairs(_c) do _c[k] = 0 end
end

function V776.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v776_fix', true) == false then
      log:always('PATCH v776_fix SKIPPED (kill switch mods.aoc.v776_fix=false)')
      return
   end
   _armed = true
   pcall(function() MPGate.subscribe('v776', function() pcall(V776.set, false) end) end)
   require('lib.post_create').add('v776', function(ev) pcall(V776.on_post_create, ev) end)
   radiant.events.listen(radiant, 'radiant:save', function() pcall(V776.on_save) end)
   radiant.events.listen(radiant, 'radiant:game_loaded', function() pcall(V776.on_game_loaded) end)
   V776._deps.interval('aoc v776 poll', V776.POLL_MS, function() pcall(V776.poll) end)
   V776._deps.interval('aoc v776 fast', V776.FAST_MS, function() pcall(V776.fast) end)
   pcall(function() V776.set(not (MPGate.latched() or V776._deps.is_mp()), not LoadPhase.fired()) end)
   pcall(function() require('lib.perf_counters').register('v776', _c) end)
   log:always('PATCH v776_fix INSTALLED (still default poses of doors, shelves and other fixtures leave the per-frame animation list; candidates=%d)', _c.candidates)
end

return V776
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 363154bb
