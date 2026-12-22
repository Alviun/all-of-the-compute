--[[
   V-1116 Fish out of view rest (kill switch v1116_fix, default on; engaged per save, see below; a multiplayer
   session keeps every fish as the game has it).

   ACE's fish (adults and fry) are animated, swim about and think all the time, seen or not: the client poses every
   entity that has an animation in its effect list on every frame (R-776), 0.51 ms of a 6.77 ms frame for the 87 fish
   of New Sumter (hmove 2026-11-13), and their AI picks a new idle effect or a few steps of wandering every few
   seconds. Players hardly ever deal with a fish.

   Method: the camera the client reports for V-1112 (patches/v1112_camera.lua) is read here too. A fish in view lives
   as the game has it: on the screen by V-1112's screen rule (V1112.view_rule, the rule V-1119 uses, however far away;
   since 2026-12-06), or, for a report without the frustum, within V-1112's cone (RADIUS blocks and a wide cone around
   the view direction, or ALWAYS blocks whatever the direction, with the same wider limits to leave). Every other fish gets one more AI action,
   aoc:actions:v1116:rest: a top-level action above idle and below dying that suspends its AI, the way the game's own
   be_away_from_town action does for a citizen that has left the map. Its idle effects end the stock way (the idle
   action is stopped), so its effect list is empty, the client no longer poses it, and it stays where it is. Coming
   into view the action is removed and the game's idle goes on by itself.

   What a resting fish still does: it grows, lays roe, ages and dies on its component timers (evolve, renewable
   resource node), it suffocates out of water (its buff; dying outranks the rest action) and it is drawn where it
   stands. What it does not do: swim about unseen.

   Only a fish the game has measured in its water rests (V-1506, kill switch v1506_fix; B4NTO 2026-11-30: fish with
   hurt hearts under water in a brand new game). ACE reads a fish's water again only when the fish moves: its water
   signal is a mobile one, and the swimming service's in_water buff, which heals it and bars the suffocating buff,
   comes from its location trace. A fish created before its lake's water (a new world) is measured out of water, gets
   the suffocating buff (aquatic_object_component.lua:112-131) and loses it at its first swim. A fish that rested from
   the start never swam and suffocated under water. So a fish that carries the suffocating buff, or whose aquatic
   component does not say in_the_water, stays awake (and a resting one that comes to is woken) until the game has it
   right; anything unreadable counts as not measured.

   Engaged per save: always on the Archipelago biome, otherwise once the world holds MIN fish with an AI
   (mods.aoc.v1116_min, default 10) and until it holds fewer than four fifths of that. Without a camera report for
   STALE_S seconds every fish is woken. Nothing is saved: the action lives in the AI's action index only, and a
   loaded game starts every fish awake.

   The action is added and removed with AIComponent:add_action / remove_action, not with stonehearth.ai:inject_ai:
   the injector's destroy adds a stonehearth:observers component, which ACE removes from fish on purpose.

   Only entities whose uri begins with one of PREFIXES and that have an AI component (roe has none).
]]

local MPGate = require 'lib.mp_gate'
local LoadPhase = require 'lib.load_phase'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1116'))

V.PREFIXES = { 'stonehearth_ace:fish:' }
V.ACTION = 'aoc:actions:v1116:rest'
V.MIN = 10
V.OFF_SHARE = 0.8
V.POLL_MS = 1000
V.SLOW_POLLS = 10
V.STALE_S = 30

local _installed = false
local _armed = false
local _on = false
local _engaged = false
local _force = nil      -- harness: 'all' rests every fish whatever the camera
local _cand = {}        -- entity id -> { e, id, ai, resting, x, y, z }
local _polls = 0
local _c = { scans = 0, candidates = 0, in_world = 0, engaged = 0, resting = 0, rests = 0, wakes = 0, judges = 0,
             stale = 0, faults = 0, delivered = 0, mp = 0, unsettled = 0 }
V.counters = _c
V._cell_active = false
V._settle_check = true   -- V-1506; mods.aoc.v1506_fix=false at install gives the rule before it

V._deps = {
   all = function() return _radiant.sim.get_all_entities() end,
   interval = function(name, ms, fn) return radiant.set_realtime_interval(name, ms, fn) end,
   realtime = function() return radiant.get_realtime() end,
   location = function(e) return radiant.entities.get_world_grid_location(e) end,
   biome = function() return stonehearth.world_generation:get_biome_alias() end,
   min = function() return radiant.util.get_config('v1116_min', V.MIN) end,
   is_mp = function() return MPGate.is_mp_now() end,
   -- V-1506: the game has measured this fish in its water (no suffocating buff, the aquatic component's own flag)
   settled = function(e)
      if radiant.entities.has_buff(e, 'stonehearth_ace:buffs:suffocating') then return false end
      local aq = e:get_component('stonehearth_ace:aquatic_object')
      local sv = aq and aq._sv
      return type(sv) == 'table' and sv.in_the_water == true
   end,
   view = function()
      local V1112 = require 'patches.v1112_algaesway'   -- not a tail call: env.lua resolves the mod from this frame
      return V1112
   end,
}

local function _prefixed(uri)
   for _, p in ipairs(V.PREFIXES) do
      if uri:sub(1, #p) == p then return true end
   end
   return false
end

function V._consider(e)
   if not (e and e:is_valid()) then return end
   local uri = e:get_uri()
   if type(uri) ~= 'string' or not _prefixed(uri) then return end
   local id = e:get_id()
   if _cand[id] ~= nil then return end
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
   pcall(function() log:always('V1116 DELIVERED #1 a fish out of view rests') end)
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
   c.x = nil
   c.ai:remove_action(V.ACTION)
end

local function _each(fn)
   for id, c in pairs(_cand) do
      if not c.e:is_valid() then
         if c.resting then _c.resting = _c.resting - 1 end
         _cand[id] = nil
      elseif not c.skip then
         if not pcall(fn, c) then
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

-- a fish in view (or out of the world) lives as the game has it; every other fish rests. A resting fish does not
-- move, so its place is read once; a fish that is awake is read every time.
function V.judge(cam, near)
   _c.judges = _c.judges + 1
   local in_world = 0
   _each(function(c)
      if not _in_world(c) then
         _wake(c)
         return
      end
      in_world = in_world + 1
      if _force == 'all' then
         _rest(c)
         return
      end
      if not (c.resting and c.x) then
         local p = V._deps.location(c.e)
         if not p then _wake(c) return end
         c.x, c.y, c.z = p.x, p.y, p.z
      end
      if near(c.x - cam.x, c.y - cam.y, c.z - cam.z, cam.fx, cam.fy, cam.fz, c.resting) then
         _wake(c)
      elseif V._settle_check then
         local ok, settled = pcall(V._deps.settled, c.e)
         if ok and settled then
            _rest(c)
         else
            _c.unsettled = _c.unsettled + 1
            _wake(c)
         end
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

-- always on the Archipelago biome; otherwise from MIN fish and until fewer than OFF_SHARE of it
function V._should_engage(n, engaged)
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
-- forgotten here: a fish that dies later is not kept by this table until the VM ends. Only an entry that is awake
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

-- MP first: a multiplayer session wakes every fish and keeps it awake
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

-- harness: every fish resting whatever the camera ('all'), or the camera rule again (nil)
function V.force(mode)
   _force = mode == 'all' and 'all' or nil
   if not _force then _wake_all() end
end

function V.state()
   return { on = _on and 1 or 0, armed = _armed and 1 or 0, engaged = _engaged and 1 or 0, candidates = _c.candidates,
            in_world = _c.in_world, resting = _c.resting, rests = _c.rests, wakes = _c.wakes, judges = _c.judges,
            stale = _c.stale, faults = _c.faults, delivered = _c.delivered, forced = _force and 1 or 0 }
end
function V.peek(id)
   local c = _cand[id]
   if not c then return nil end
   return { resting = c.resting == true, skip = c.skip == true, x = c.x, y = c.y, z = c.z }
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

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v1116_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v1116_fix', true) == false then
      log:always('PATCH v1116_fix SKIPPED (kill switch mods.aoc.v1116_fix=false)')
      return
   end
   -- the action must resolve, and the AI must take and give back an action by uri
   local ok_action, action = pcall(radiant.mods.load_script, V.ACTION)
   local AIComponent = radiant.mods.require('stonehearth.components.ai.ai_component')
   if not ok_action or type(action) ~= 'table' or action.does ~= 'stonehearth:top'
      or type(AIComponent) ~= 'table' or type(AIComponent.add_action) ~= 'function' or type(AIComponent.remove_action) ~= 'function' then
      log:always('PATCH v1116_fix SKIPPED (unknown shape: the rest action or AIComponent add_action/remove_action)')
      return
   end
   local view = V._deps.view()
   if type(view) ~= 'table' or type(view.camera) ~= 'function' or type(view._near) ~= 'function' or type(view.want_camera) ~= 'function' then
      log:always('PATCH v1116_fix SKIPPED (unknown shape: the camera of patches/v1112_algaesway)')
      return
   end
   _armed = true
   -- not a tail call: get_config names the mod from this frame
   local settle = radiant.util.get_config('v1506_fix', true)
   V._settle_check = settle ~= false
   log:always('PATCH v1506_fix %s', V._settle_check and 'INSTALLED (a fish rests only once the game has measured it in its water)'
      or 'SKIPPED (kill switch mods.aoc.v1506_fix=false: every fish out of view rests)')
   view.want_camera('v1116', V.wants_camera)
   pcall(function() MPGate.subscribe('v1116', function() pcall(V._mp_off) end) end)
   require('lib.post_create').add('v1116', function(ev) pcall(V.on_post_create, ev) end)
   radiant.events.listen(radiant, 'radiant:game_loaded', function() pcall(V.on_game_loaded) end)
   V._deps.interval('aoc v1116 poll', V.POLL_MS, function() pcall(V.poll) end)
   pcall(function() V.set(not (MPGate.latched() or V._deps.is_mp()), not LoadPhase.fired()) end)
   pcall(function() require('lib.perf_counters').register('v1116', _c) end)
   log:always('PATCH v1116_fix INSTALLED (fish out of view rest, in saves with enough of them or on the Archipelago biome; candidates=%d engaged=%d)', _c.candidates, _c.engaged)
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 31c7bd1f
