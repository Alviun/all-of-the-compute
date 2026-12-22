--[[
   V-1140 Wild animals out of view rest (kill switch v1140_fix, default on; engaged per save, see below; a
   multiplayer session keeps every animal as the game has it). Alviun 2026-11-14: wild animals out of view rest, like the fish.

   The wild animals of a map (stock mixins/critter/critter.json: owner 'animals') think all the time, seen or not:
   their AI plays an idle effect, picks the next one or wanders a few steps, every few seconds. On their own AI
   threads that was 4.6 % (Ottoman) and 2.9 % (New Sumter) of the server thread's work, more than the town's people
   on theirs (research/SERVER_THREAD_CEILING_2026-11-14.md).

   Method, the one V-1116 uses for fish: the camera the client reports for V-1112 (patches/v1112_camera.lua) is read
   here too. An animal in view lives as the game has it: on the screen by V-1112's screen rule (V1112.view_rule, the
   rule V-1119 uses; since 2026-12-06, after Vyrael saw animals frozen in plain view beyond the cone's 128 blocks), or
   by the cone when a report carries no frustum. Every other wild animal gets one more AI
   action, aoc:actions:v1140:rest, a top-level action that suspends its AI. Its priority (0.3) is above idle (0) and
   free time (0.05-0.1) and below everything that must not wait: fleeing and fighting (0.5; the sensors and the
   avoid_threatening_entities observer work without the AI), leaving the world (0.6), compelled behaviour such as
   eating and sleeping (0.7) and dying (1.0). The install reads those priorities from the live action classes and
   stays off when they are not in that order. Coming into view the action is removed and the game's idle goes on.

   What a resting animal still does: it flees and fights, eats and sleeps, leaves the world and dies as before, and
   it is drawn where it stands. What it does not do: play idle animations and wander where nobody sees it.

   Who is a wild animal: an entity with an AI whose owner is 'animals' or 'forest' (the forest's animals, added
   2026-12-14 for V-856's follow-up: ambient threats whose raids and attacks run in combat, above the rest), read again
   at every poll. The animals a
   trapping ground makes for its traps get the owner 'critters' (trapping_grounds_component.lua:577-578) and a trap
   catches only that owner (bait_trap_component.lua:151-162); pasture animals and pets belong to their town. None of
   them is touched, and an animal whose owner changes is woken and let go.

   Unlike a fish, a resting animal can move (a higher action runs while the rest action is installed), so its place
   is read at every poll.

   Engaged per save: once the world holds MIN wild animals (mods.aoc.v1140_min, default 10) and until it holds fewer
   than four fifths of that. Without a camera report for STALE_S seconds every animal is woken. Nothing is saved: the
   action lives in the AI's action index only, and a loaded game starts every animal awake.
]]

local MPGate = require 'lib.mp_gate'
local LoadPhase = require 'lib.load_phase'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1140'))

V.OWNER = 'animals'
-- the owners that rest out of view: the map's wild animals and, since the V-856 follow-up (2026-12-14), the forest's
-- animals (ambient threats such as bears, wolves, cougars and alligators): their raids and attacks run in the combat
-- activity (combat_action 0.5, the combat party task group 0.5-0.8), above the rest action
V.OWNERS = { animals = true, forest = true }
V.ACTION = 'aoc:actions:v1140:rest'
V.PRIORITY = 0.3
V.MIN = 10
V.OFF_SHARE = 0.8
V.POLL_MS = 1000
V.SLOW_POLLS = 10
V.STALE_S = 30
-- the live top-level actions the rest action must sit between: below these ...
V.ABOVE = {
   combat = 'stonehearth.ai.actions.combat.combat_action',
   compelled = 'stonehearth.ai.actions.dispatchers.compelled_behavior_dispatcher_action',
   death = 'stonehearth.ai.actions.death_action',
}
-- ... and above this one
V.BELOW = { idle = 'stonehearth.ai.actions.idle_top_action' }

local _installed = false
local _armed = false
local _on = false
local _engaged = false
local _force = nil      -- harness: 'all' rests every wild animal whatever the camera
local _cand = {}        -- entity id -> { e, id, ai, resting }
local _polls = 0
local _c = { scans = 0, candidates = 0, in_world = 0, engaged = 0, resting = 0, rests = 0, wakes = 0, judges = 0,
             stale = 0, faults = 0, delivered = 0, mp = 0, owner_changed = 0 }
V.counters = _c
V._cell_active = false

V._deps = {
   all = function() return _radiant.sim.get_all_entities() end,
   interval = function(name, ms, fn) return radiant.set_realtime_interval(name, ms, fn) end,
   realtime = function() return radiant.get_realtime() end,
   location = function(e) return radiant.entities.get_world_grid_location(e) end,
   owner = function(e) return radiant.entities.get_player_id(e) end,
   min = function() return radiant.util.get_config('v1140_min', V.MIN) end,
   is_mp = function() return MPGate.is_mp_now() end,
   view = function()
      local V1112 = require 'patches.v1112_algaesway'   -- not a tail call: env.lua resolves the mod from this frame
      return V1112
   end,
}

function V._consider(e)
   if not (e and e:is_valid()) then return end
   local id = e:get_id()
   if _cand[id] ~= nil then return end
   if not V.OWNERS[V._deps.owner(e)] then return end
   local ai = e:get_component('stonehearth:ai')
   if not ai then return end
   _cand[id] = { e = e, id = id, ai = ai, resting = false }
   _c.candidates = _c.candidates + 1
end

local function _in_world(c)
   if c.mob == nil then c.mob = c.e:get_component('mob') or false end
   return c.mob and c.mob:get_parent() ~= nil
end

local function _receipt()
   if V._cell_active or _c.delivered ~= 0 then return end
   _c.delivered = 1
   pcall(function() log:always('V1140 DELIVERED #1 a wild animal out of view rests') end)
end

local function _rest(c)
   if c.resting then return end
   c.ai:add_action(V.ACTION)
   c.resting = true
   _c.resting = _c.resting + 1
   _c.rests = _c.rests + 1
   _receipt()
end

local function _wake(c)
   if not c.resting then return end
   c.resting = false
   _c.resting = _c.resting - 1
   _c.wakes = _c.wakes + 1
   c.ai:remove_action(V.ACTION)
end

local function _drop(id, c)
   if c.resting then pcall(_wake, c) end
   if c.resting then c.resting = false; _c.resting = _c.resting - 1 end
   _cand[id] = nil
end

local function _each(fn)
   for id, c in pairs(_cand) do
      if not c.e:is_valid() then
         if c.resting then _c.resting = _c.resting - 1 end
         _cand[id] = nil
      elseif not c.skip then
         if not pcall(fn, c, id) then
            -- an AI this module does not know: woken if it can be, then left alone
            _c.faults = _c.faults + 1
            pcall(_wake, c)
            c.skip = true
         end
      end
   end
end

local function _wake_all()
   _each(_wake)
end

-- an animal in view (or out of the world) lives as the game has it; every other wild animal rests. One whose owner
-- is no longer 'animals' (a trap's animal, a tamed one) is woken and let go.
function V.judge(cam, near)
   _c.judges = _c.judges + 1
   local in_world = 0
   _each(function(c, id)
      if not V.OWNERS[V._deps.owner(c.e)] then
         _c.owner_changed = _c.owner_changed + 1
         _drop(id, c)
         return
      end
      if not _in_world(c) then
         _wake(c)
         return
      end
      in_world = in_world + 1
      if _force == 'all' then
         _rest(c)
         return
      end
      local p = V._deps.location(c.e)
      if not p then _wake(c) return end
      if near(p.x - cam.x, p.y - cam.y, p.z - cam.z, cam.fx, cam.fy, cam.fz, c.resting) then
         _wake(c)
      else
         _rest(c)
      end
   end)
   _c.in_world = in_world
end

local function _count()
   local n = 0
   for id, c in pairs(_cand) do
      if c.e:is_valid() then
         n = n + 1
      else
         if c.resting then _c.resting = _c.resting - 1 end
         _cand[id] = nil
      end
   end
   _c.candidates = n
   return n
end

-- from MIN wild animals and until fewer than OFF_SHARE of it
function V._should_engage(n, engaged)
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
   if not on then _wake_all() end
end

-- list: the entity list to walk (radiant:game_loaded passes the shared one, V-1622); a fresh one otherwise
function V.scan(list)
   _c.scans = _c.scans + 1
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
      _set_engaged(V._should_engage(_count(), false))
   else
      _set_engaged(false)
   end
end

-- Switched off for a multiplayer session. The game never switches the module on again after that (the harness can,
-- and V.set(true) then walks the world again), and the poll no longer goes through the candidates, so they are
-- forgotten here: an animal that dies later is not kept by this table until the VM ends. Only an entry that is awake
-- and never faulted goes; one that still rests or whose wake failed (skip) keeps its record, as before.
-- V.set(false) alone keeps every candidate: the harness reads them after a switch-off in single player.
function V._mp_off()
   V.set(false)
   local n = 0
   for id, c in pairs(_cand) do
      if c.resting or c.skip then n = n + 1 else _cand[id] = nil end
   end
   _c.candidates = n
end

-- whether the client's camera reports are wanted (asked by V-1112's on_camera)
function V.wants_camera()
   return _on and _engaged
end

-- MP first: a multiplayer session wakes every animal and keeps it awake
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
   if _force == 'all' then
      V.judge(nil, nil)
      return
   end
   local view = V._deps.view()
   local cam = view.camera()
   if not cam or V._deps.realtime() - cam.at > V.STALE_S then
      if _c.resting > 0 then
         _c.stale = _c.stale + 1
         _wake_all()
      end
      return
   end
   -- the screen when the report carries the frustum, the cone otherwise (V1112.view_rule; 2026-12-06: the cone
   -- stopped at 128 blocks and a zoomed-out camera showed resting animals standing frozen)
   V.judge(cam, view.view_rule and view.view_rule(cam) or view._near)
end

function V.on_post_create(ev)
   if _on then pcall(V._consider, ev and ev.entity) end
end

-- a loaded game brings its entities without post_create
function V.on_game_loaded()
   if _on and not MPGate.latched() then
      V.scan(LoadPhase.load_entities(V._deps.all))
      _set_engaged(V._should_engage(_count(), _engaged))
   end
end

-- harness: every wild animal resting whatever the camera ('all'), or the camera rule again (nil)
function V.force(mode)
   _force = mode == 'all' and 'all' or nil
   if not _force then _wake_all() end
end

function V.state()
   return { on = _on and 1 or 0, armed = _armed and 1 or 0, engaged = _engaged and 1 or 0, candidates = _c.candidates,
            in_world = _c.in_world, resting = _c.resting, rests = _c.rests, wakes = _c.wakes, judges = _c.judges,
            stale = _c.stale, faults = _c.faults, delivered = _c.delivered, forced = _force and 1 or 0,
            owner_changed = _c.owner_changed }
end
function V.peek(id)
   local c = _cand[id]
   if not c then return nil end
   return { resting = c.resting == true, skip = c.skip == true }
end
function V.each_candidate(fn)
   for id, c in pairs(_cand) do fn(id, c.e, c.resting == true) end
end
function V.active() return _on end
function V.armed() return _armed end

function V._reset()
   _on, _engaged, _cand, _polls, _installed, _armed, _force = false, false, {}, 0, false, false, nil
   for k in pairs(_c) do _c[k] = 0 end
end

-- the priority of a live top-level action class, or nil
local function _priority(path)
   local ok, m = pcall(radiant.mods.require, path)
   if not ok or type(m) ~= 'table' then return nil end
   m = m._base_action or m
   return type(m.priority) == 'number' and m.priority or nil
end

-- nil when the rest action sits where it must among the live top-level actions, else what is out of place
function V._order_fault(rest)
   for name, path in pairs(V.ABOVE) do
      local p = _priority(path)
      if not p or not (p > rest) then return string.format('%s is not above the rest action (%s)', name, tostring(p)) end
   end
   for name, path in pairs(V.BELOW) do
      local p = _priority(path)
      if not p or not (p < rest) then return string.format('%s is not below the rest action (%s)', name, tostring(p)) end
   end
   return nil
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v1140_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v1140_fix', true) == false then
      log:always('PATCH v1140_fix SKIPPED (kill switch mods.aoc.v1140_fix=false)')
      return
   end
   -- the action must resolve, and the AI must take and give back an action by uri
   local ok_action, action = pcall(radiant.mods.load_script, V.ACTION)
   local AIComponent = radiant.mods.require('stonehearth.components.ai.ai_component')
   if not ok_action or type(action) ~= 'table' or action.does ~= 'stonehearth:top' or action.priority ~= V.PRIORITY
      or type(AIComponent) ~= 'table' or type(AIComponent.add_action) ~= 'function' or type(AIComponent.remove_action) ~= 'function' then
      log:always('PATCH v1140_fix SKIPPED (unknown shape: the rest action or AIComponent add_action/remove_action)')
      return
   end
   local fault = V._order_fault(V.PRIORITY)
   if fault then
      log:always('PATCH v1140_fix SKIPPED (unknown shape: %s)', fault)
      return
   end
   local view = V._deps.view()
   if type(view) ~= 'table' or type(view.camera) ~= 'function' or type(view._near) ~= 'function' or type(view.want_camera) ~= 'function' then
      log:always('PATCH v1140_fix SKIPPED (unknown shape: the camera of patches/v1112_algaesway)')
      return
   end
   _armed = true
   view.want_camera('v1140', V.wants_camera)
   pcall(function() MPGate.subscribe('v1140', function() pcall(V._mp_off) end) end)
   require('lib.post_create').add('v1140', function(ev) pcall(V.on_post_create, ev) end)
   radiant.events.listen(radiant, 'radiant:game_loaded', function() pcall(V.on_game_loaded) end)
   V._deps.interval('aoc v1140 poll', V.POLL_MS, function() pcall(V.poll) end)
   pcall(function() V.set(not (MPGate.latched() or V._deps.is_mp()), not LoadPhase.fired()) end)
   pcall(function() require('lib.perf_counters').register('v1140', _c) end)
   log:always('PATCH v1140_fix INSTALLED (wild animals out of view rest, in saves with enough of them; fleeing, eating, sleeping and dying go first; candidates=%d engaged=%d)', _c.candidates, _c.engaged)
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file fe3720c3
