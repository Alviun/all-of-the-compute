--[[
   V-856 Pasture animals out of view rest (gate v856_fix, default on; kill switch mods.aoc.v856_fix=false; server; a
   multiplayer session keeps every animal as the game has it). Alviun 2026-12-13: on by default unless it is very
   noticeable.

   Cost. A player's pasture animals run the game's idle loop all the time, seen or not: one or two breaths, then an idle
   effect or a short wander, about one loop per animal and second. In a town with about a hundred and twenty pasture
   animals (Rhekholm, 2026-12-13, tools/probe_lua/idle_census.lua) they made 60 % of every idle loop of the server;
   working at the far end of that town, 119 of 119 stood out of view (tools/cells/idleview.ps1).

   Method, V-1140's for wild animals: the camera the client reports for V-1112 is read here too, and an animal in view
   (V1112.view_rule, the screen rule V-1119 and V-1140 use) lives as the game has it. Every other animal the human
   players' pastures track (Town:get_pasture_animals) gets one more AI action, aoc:actions:v856:rest, a top-level action
   that suspends its AI. Its priority is 0.06: a rest at 0.02 or 0.04 left the idle loop running and 0.06 stopped it
   (2026-12-14, cells_fix_20261214_060937: 2 253 and 2 476 idle loops out of view in 30 s against 119), so it must sit
   over MIN_REST (0.05). It stays below following a shepherd who leads the animal (follow_shepherd_action.lua 0.1),
   fighting (0.5), leaving the world (0.6), compelled behaviour such as eating, grazing and sleeping (0.7) and dying;
   a conversation (solo_conversation_task_group.lua 0.05-0.3) takes over when the animal wants one with a utility over
   0.04, so only the faintest wishes to talk wait (an animal's social satisfaction is read by nothing else). The install
   reads those priorities from the live action classes and stays off when they are not in that order.

   Following a shepherd. In the game a running action gave way to a higher one only with a margin: a rest at 0.06
   stopped the idle loop (0) but the shepherd's follow action (0.1) did not take a resting animal over
   (cells_fix_20261214_062920: the animal stood still where the control's walked 16 blocks to the one it followed). So
   the module listens to each candidate's own follow event (stonehearth:shepherded_animal_follow_status_change, the one
   shepherded_animal_component.lua:172-179 triggers when a shepherd collects or releases it): an animal asked to follow
   is woken at once and does not rest while it follows. Compelled behaviour (0.7), fighting (0.5), leaving the world
   (0.6) and dying stand far enough above the rest. Coming into view the action is removed and the idle loop goes
   on. A resting animal does everything but its idle loop: it is not seen breathing, looking around or wandering a few
   steps where nobody looks. Pets are not pasture animals and are not touched.

   Without a camera report for STALE_S seconds every animal is woken. Nothing is saved: the action lives in the AI's
   action index only, and a loaded game starts every animal awake.

   V.in_view_rest (nil unless V-1610's player option sets it, patches/v1610_farrest.lua): asked for an animal in view,
   true rests it there too, playing its looping idle_breathe effect so it is seen breathing; the effect is stopped
   when the animal wakes, leaves view or is let go.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v856'))

V.ACTION = 'aoc:actions:v856:rest'
V.PRIORITY = 0.06
-- the rest must sit over this to stop the idle loop (measured, see above)
V.MIN_REST = 0.05
V.POLL_MS = 1000
V.REFRESH_POLLS = 5
V.STALE_S = 30
-- the live top-level actions the rest action must sit below ...
V.ABOVE = {
   follow_shepherd = 'stonehearth.ai.actions.pasture_animal.follow_shepherd_action',
   combat = 'stonehearth.ai.actions.combat.combat_action',
   depart = 'stonehearth.ai.actions.dispatchers.depart_world_dispatcher_action',
   compelled = 'stonehearth.ai.actions.dispatchers.compelled_behavior_dispatcher_action',
   death = 'stonehearth.ai.actions.death_action',
}
-- ... and above this one
V.BELOW = { idle = 'stonehearth.ai.actions.idle_top_action' }

local _installed, _armed, _on = false, false, false
local _cand = {}        -- entity id -> { e, ai, resting }
local _polls = 0
local _force = nil      -- harness: 'all' rests every pasture animal whatever the camera
local _c = { candidates = 0, resting = 0, rests = 0, wakes = 0, follow_wakes = 0, judges = 0, stale = 0, left = 0, faults = 0, mp = 0, delivered = 0,
             view_rests = 0, breaths = 0, breath_stops = 0 }
V.counters = _c
V._cell_active = false

V._deps = {
   interval = function(name, ms, fn) return radiant.set_realtime_interval(name, ms, fn) end,
   realtime = function() return radiant.get_realtime() end,
   location = function(e) return radiant.entities.get_world_grid_location(e) end,
   players = function() return stonehearth.player:get_non_npc_players() end,
   town = function(player_id) return stonehearth.town:get_town(player_id) end,
   view = function()
      local V1112 = require 'patches.v1112_algaesway'   -- not a tail call: env.lua resolves the mod from this frame
      return V1112
   end,
   listen = function(e, event, fn) return radiant.events.listen(e, event, fn) end,
   is_mp = function() return MPGate.is_mp_now() end,
   run_effect = function(e, name) return radiant.effects.run_effect(e, name) end,
   -- whether the animal follows a shepherd now (its pasture tag's shepherded_animal component)
   following = function(e)
      local eq = e:get_component('stonehearth:equipment')
      local tag = eq and eq:has_item_type('stonehearth:pasture_equipment:tag')
      local sa = tag and tag:get_component('stonehearth:shepherded_animal')
      return sa ~= nil and sa:get_following() == true
   end,
}

local function _receipt()
   if V._cell_active or _c.delivered ~= 0 then return end
   _c.delivered = 1
   pcall(function() log:always('V856 DELIVERED #1 a pasture animal out of view rests') end)
end

local function _rest(c, in_view)
   if c.resting then return end
   c.ai:add_action(V.ACTION)
   c.resting = true
   _c.resting = _c.resting + 1
   _c.rests = _c.rests + 1
   if not in_view then _receipt() end
end

-- V-1610: the looping breath of an animal resting in view, on or off
local function _breathe(c, on)
   if on then
      if c.breath then return end
      local ok, fx = pcall(V._deps.run_effect, c.e, 'idle_breathe')
      if ok and fx then
         pcall(function() fx:set_cleanup_on_finish(false) end)
         c.breath = fx
         _c.breaths = _c.breaths + 1
      end
   elseif c.breath then
      local fx = c.breath
      c.breath = nil
      _c.breath_stops = _c.breath_stops + 1
      pcall(function() fx:stop() end)
   end
end

local function _wake(c)
   _breathe(c, false)
   if not c.resting then return end
   c.resting = false
   _c.resting = _c.resting - 1
   _c.wakes = _c.wakes + 1
   c.ai:remove_action(V.ACTION)
end

local function _drop(id, c)
   _breathe(c, false)
   if c.resting then
      if not pcall(_wake, c) and c.resting then c.resting = false; _c.resting = _c.resting - 1; _c.faults = _c.faults + 1 end
   end
   local h = c.follow_listener
   c.follow_listener = nil
   if h then pcall(function() h:destroy() end) end
   _cand[id] = nil
end

-- the animal's own follow event: asked to follow, it wakes at once and does not rest while it follows
function V._on_follow(c, args)
   c.following = type(args) == 'table' and args.should_follow == true
   if c.following and c.resting then
      if pcall(_wake, c) then _c.follow_wakes = _c.follow_wakes + 1 else _c.faults = _c.faults + 1 end
   end
end

local function _wake_all()
   for _, c in pairs(_cand) do
      if c.resting and not pcall(_wake, c) then _c.faults = _c.faults + 1 end
   end
end

-- the candidates follow the pastures: new animals come in, animals that left a pasture are woken and let go
function V.refresh()
   local seen = {}
   for player_id in pairs(V._deps.players()) do
      local town = V._deps.town(player_id)
      if town and type(town.get_pasture_animals) == 'function' then
         local ok, animals = pcall(town.get_pasture_animals, town)
         if ok and type(animals) == 'table' then
            for _, e in pairs(animals) do
               if e and e:is_valid() then
                  local id = e:get_id()
                  seen[id] = true
                  if not _cand[id] then
                     local ai = e:get_component('stonehearth:ai')
                     if ai then
                        local c = { e = e, ai = ai, resting = false, following = V._deps.following(e) }
                        c.follow_listener = V._deps.listen(e, 'stonehearth:shepherded_animal_follow_status_change', function(args)
                           V._on_follow(c, args)
                        end)
                        _cand[id] = c
                     end
                  end
               end
            end
         end
      end
   end
   local n = 0
   for id, c in pairs(_cand) do
      if not seen[id] or not c.e:is_valid() then
         _c.left = _c.left + 1
         _drop(id, c)
      else
         n = n + 1
      end
   end
   _c.candidates = n
end

local function _in_world(c)
   if c.mob == nil then c.mob = c.e:get_component('mob') or false end
   return c.mob and c.mob:get_parent() ~= nil
end

-- in view (or out of the world): as the game has it; every other pasture animal rests
function V.judge(cam, near)
   _c.judges = _c.judges + 1
   for _, c in pairs(_cand) do
      local ok = pcall(function()
         if not c.e:is_valid() then return end
         if not _in_world(c) or c.following then _wake(c) return end
         if _force == 'all' then _rest(c) return end
         local p = V._deps.location(c.e)
         if not p then _wake(c) return end
         if near(p.x - cam.x, p.y - cam.y, p.z - cam.z, cam.fx, cam.fy, cam.fz, c.resting) then
            local far = V.in_view_rest
            if far and far(c, p, cam) then
               if not c.resting then _c.view_rests = _c.view_rests + 1 end
               _rest(c, true)
               _breathe(c, true)
            else
               _wake(c)
            end
         else
            _breathe(c, false)
            _rest(c)
         end
      end)
      if not ok then _c.faults = _c.faults + 1 end
   end
end

-- whether the client's camera reports are wanted (asked by V-1112's on_camera)
function V.wants_camera()
   return _on and next(_cand) ~= nil
end

-- MP first: a multiplayer session wakes every animal and keeps it awake. With mods.aoc.mp_all_fixes (default on) MP
-- never latches, so the open session is asked as well: the camera is whichever client reported last (G-1570).
function V.poll()
   _polls = _polls + 1
   if MPGate.latched() or V._deps.is_mp() then
      if _on then
         _c.mp = _c.mp + 1
         _wake_all()
         _on = false
      end
      return
   end
   if not _on then return end
   if _polls % V.REFRESH_POLLS == 1 then V.refresh() end
   if next(_cand) == nil then return end
   if _force == 'all' then V.judge(nil, nil) return end
   local view = V._deps.view()
   local cam = view.camera()
   if not cam or V._deps.realtime() - cam.at > V.STALE_S then
      if _c.resting > 0 then
         _c.stale = _c.stale + 1
         _wake_all()
      end
      return
   end
   V.judge(cam, view.view_rule and view.view_rule(cam) or view._near)
end

-- harness: every pasture animal resting whatever the camera ('all'), or the camera rule again (nil)
function V.force(mode)
   _force = mode == 'all' and 'all' or nil
   if not _force then _wake_all() end
end

function V.set(on)
   _on = on == true
   if not _on then _wake_all() end
end

function V.state()
   return { on = _on and 1 or 0, armed = _armed and 1 or 0, candidates = _c.candidates, resting = _c.resting,
            rests = _c.rests, wakes = _c.wakes, follow_wakes = _c.follow_wakes, judges = _c.judges, stale = _c.stale, left = _c.left,
            faults = _c.faults, mp = _c.mp, delivered = _c.delivered, forced = _force and 1 or 0 }
end
-- V-1610: how many animals breathe in view now
function V.breathing()
   local n = 0
   for _, c in pairs(_cand) do if c.breath then n = n + 1 end end
   return n
end
function V.peek(id)
   local c = _cand[id]
   return c and { resting = c.resting == true } or nil
end
function V.each_candidate(fn)
   for id, c in pairs(_cand) do fn(id, c.e, c.resting == true) end
end

function V._reset()
   for id, c in pairs(_cand) do pcall(_drop, id, c) end
   _on, _armed, _installed, _cand, _polls, _force = false, false, false, {}, 0, nil
   for k in pairs(_c) do _c[k] = 0 end
end

-- the low end of a live top-level action's priority (a number or a {low, high} range), or nil
function V._priority(path)
   local ok, m = pcall(radiant.mods.require, path)
   if not ok or type(m) ~= 'table' then return nil end
   m = m._base_action or m._task_group_class or m
   local p = m.priority
   if type(p) == 'table' then p = p[1] end
   return type(p) == 'number' and p or nil
end

-- nil when the rest action sits where it must among the live top-level actions, else what is out of place
function V._order_fault(rest)
   for name, path in pairs(V.ABOVE) do
      local p = V._priority(path)
      if not p or not (p > rest) then return string.format('%s is not above the rest action (%s)', name, tostring(p)) end
   end
   for name, path in pairs(V.BELOW) do
      local p = V._priority(path)
      if not p or not (p < rest) then return string.format('%s is not below the rest action (%s)', name, tostring(p)) end
   end
   if not (rest > V.MIN_REST) then return string.format('the rest action (%s) is not over %s, where the idle loop goes on', tostring(rest), tostring(V.MIN_REST)) end
   return nil
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v856_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v856_fix', true) == false then
      log:always('PATCH v856_fix SKIPPED (kill switch mods.aoc.v856_fix=false)')
      return
   end
   local ok_action, action = pcall(radiant.mods.load_script, V.ACTION)
   local AIComponent = radiant.mods.require('stonehearth.components.ai.ai_component')
   if not ok_action or type(action) ~= 'table' or action.does ~= 'stonehearth:top' or action.priority ~= V.PRIORITY
      or type(AIComponent) ~= 'table' or type(AIComponent.add_action) ~= 'function' or type(AIComponent.remove_action) ~= 'function' then
      log:always('PATCH v856_fix SKIPPED (unknown shape: the rest action or AIComponent add_action/remove_action)')
      return
   end
   local fault = V._order_fault(V.PRIORITY)
   if fault then
      log:always('PATCH v856_fix SKIPPED (unknown shape: %s)', fault)
      return
   end
   local view = V._deps.view()
   if type(view) ~= 'table' or type(view.camera) ~= 'function' or type(view._near) ~= 'function' or type(view.want_camera) ~= 'function' then
      log:always('PATCH v856_fix SKIPPED (unknown shape: the camera of patches/v1112_algaesway)')
      return
   end
   if type(stonehearth.town) ~= 'table' or type(stonehearth.player) ~= 'table' then
      log:always('PATCH v856_fix SKIPPED (unknown shape: the town or player service)')
      return
   end
   _armed = true
   view.want_camera('v856', V.wants_camera)
   pcall(function() MPGate.subscribe('v856', function() pcall(V.set, false) end) end)
   V._deps.interval('aoc v856 poll', V.POLL_MS, function() pcall(V.poll) end)
   _on = not (MPGate.latched() or V._deps.is_mp())
   pcall(function() require('lib.perf_counters').register('v856', _c) end)
   log:always('PATCH v856_fix INSTALLED (pasture animals out of view rest; an animal a shepherd asks to follow wakes at once; eating, grazing, sleeping, fighting, dying and conversations they want go first; pets are not touched; a multiplayer session keeps the game\'s idle)')
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 8619d077
