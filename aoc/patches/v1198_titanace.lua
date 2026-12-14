--[[
   Two ACE errors in the Titan Gary campaign from the voluntary diagnostics (2026-11-17), each ended with its own kill
   switch (default on; ACE only: the base game's own bodies have neither fault):

   V-1198 v1198_fix  stonehearth_ace/monkey_patches/ace_tentacle_trap_spawn_script.lua:24 "attempt to call upvalue
          'WeightedSet' (a nil value)": ACE's copy of the campaign's tentacle trap start (:15-55) keeps the base game's
          line `require 'lib.algorithms.weighted_set'` (:1), which from ACE's folder names a file ACE does not have, so
          the upvalue is nil and every tentacle trap encounter dies at its first line of work (and the arc waits for a
          tentacle kill that cannot come). The upvalue cannot be set from the sandbox, so the start runs here: ACE's
          body line for line with the weighted set the base game's file loads (stonehearth/lib/algorithms/
          weighted_set.lua). Pinned: an ACE that fixes its file keeps its own body.
   V-1199 v1199_fix  stonehearth_ace/monkey_patches/ace_party_component.lua:115 "attempt to index field
          '_stop_patrolling_timers' (a nil value)": ACE's destroy (:9-16) clears the patrol timer table and then runs
          the base game's destroy, which removes every member first (party_component.lua:49-54); each removal reaches
          ACE's remove_member (:46-49) and unregister_patroller (:114-132), which reads the cleared table. The error ends
          the destroy before the party's task group, its place in the unit controller and its lease listener are let
          go, and the campaign's destroy_units_of_faction loop (:5-11) stops there with the faction's other units still
          alive. Guard outside the pinned ACE body: with the table gone, the body runs with an empty one for that call
          (the member still leaves the patrol list) and the table is cleared again after it.
]]

local MPGate = require 'lib.mp_gate'

local G = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1198'))

local _installed = false
local _c = { tentacle_starts = 0, tentacle_spawned = 0, tentacle_no_set = 0, party_guards = 0, faults = 0,
             delivered_tentacle = 0, delivered_party = 0 }
G.counters = _c
G._cell_active = false

G.PIN_TENTACLE = { 'stonehearth_ace/monkey_patches/ace_tentacle_trap_spawn_script.lua', 15, 55, 'f7cc3baf:2556' }
G.PIN_UNREGISTER = { 'stonehearth_ace/monkey_patches/ace_party_component.lua', 114, 132, '373beb85:869' }
G.TENTACLE_SCRIPT = 'stonehearth.data.gm.campaigns.titan_gary.arcs.trigger.titan_gary.encounters.tentacle_trap_spawn_script'

G._deps = {
   body_hash = function(fn) return require('patches.thought_icon_guard').body_hash(fn) end,
   weighted_set = function() return radiant.mods.require('stonehearth.lib.algorithms.weighted_set') end,
   rng = function() return _radiant.math.get_default_rng() end,
}

local function _src(fn)
   local d = debug.getinfo(fn, 'S')
   return tostring(d.source or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower(), d
end

local function _pinned(fn, pin)
   if type(fn) ~= 'function' then return false, 'missing' end
   local src, d = _src(fn)
   local h = G._deps.body_hash(fn)
   if src:sub(-#pin[1]) == pin[1] and d.linedefined == pin[2] and d.lastlinedefined == pin[3] and h == pin[4] then return true end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(h)
end

local function _row(...)
   local args = { ... }
   pcall(function() log:always(unpack(args)) end)
end

------------------------------------------------------------------------------------------------------------ V-1198
local MAX_TRIES_TO_SPAWN = 10
local SNARED_BUFF = 'stonehearth:buffs:tentacle_snared'

-- ACE's start (ace_tentacle_trap_spawn_script.lua:15-55), with the weighted set and the default rng passed in
function G.tentacle_start(self, ctx, data, WeightedSet, rng)
   self._sv.ctx = ctx

   --don't bother trying to spawn for a disconnected player
   if not stonehearth.presence:is_player_connected(ctx.player_id) then
      return
   end

   local population = stonehearth.population:get_population(ctx.player_id)
   local citizens = WeightedSet(rng)
   local town_center = stonehearth.town:get_town(ctx.player_id):get_landing_location()
   for _, citizen in population:get_citizens():each() do
      if ((not data.excluded_role or not citizen:get_component('stonehearth:job'):get_roles()[data.excluded_role])
          and not radiant.entities.has_buff(citizen, SNARED_BUFF)) then
         local distance = radiant.entities.distance_between(citizen, town_center)
         citizens:add(citizen, distance * distance)
      end
   end

   local tries_remaining = MAX_TRIES_TO_SPAWN
   while tries_remaining > 0 and not citizens:is_empty() do
      local citizen = citizens:choose_random()
      citizens:remove(citizen)

      local location = radiant.entities.get_world_location(citizen)
      if location then
         self._sv.target = citizen
         radiant.entities.add_buff(self._sv.target, SNARED_BUFF)

         self._sv.tentacle = radiant.entities.create_entity(data.uri, { owner = data.enemy_player_id })
         self._sv.tentacle:add_component('mob'):turn_to(rng:get_int(0,3)*90)
         radiant.entities.add_buff(self._sv.tentacle, 'stonehearth_ace:buffs:invulnerability')
         radiant.terrain.place_entity_at_exact_location(self._sv.tentacle, location)
         ctx[data.ctx_registration_variable] = self._sv.tentacle

         _c.tentacle_spawned = _c.tentacle_spawned + 1
         self:_start_state('spawning')
         return
      end
      tries_remaining = tries_remaining - 1
   end
end

function G.wrap_tentacle(orig)
   return function(self, ctx, data)
      if MPGate.latched() then return orig(self, ctx, data) end
      local okw, WeightedSet = pcall(G._deps.weighted_set)
      if not okw or WeightedSet == nil then
         _c.tentacle_no_set = _c.tentacle_no_set + 1
         return orig(self, ctx, data)
      end
      _c.tentacle_starts = _c.tentacle_starts + 1
      if not G._cell_active and _c.delivered_tentacle == 0 then
         _c.delivered_tentacle = 1
         _row('V1198 DELIVERED #1 a tentacle trap encounter started with the weighted set ACE\'s copy could not load, instead of an error at ace_tentacle_trap_spawn_script.lua:24')
      end
      return G.tentacle_start(self, ctx, data, WeightedSet, G._deps.rng())
   end
end

function G.install_tentacle(C)
   assert(type(C) == 'table' and rawget(C, '_aoc_v1198') == nil, 'class missing or already patched')
   local orig = C.start
   local ok, why = _pinned(orig, G.PIN_TENTACLE)
   assert(ok, 'the tentacle trap start is not the pinned ACE body: ' .. tostring(why))
   assert(type(C._start_state) == 'function', 'the tentacle trap script has no _start_state')
   rawset(C, '_aoc_v1198', true)
   C.start = G.wrap_tentacle(orig)
end

------------------------------------------------------------------------------------------------------------ V-1199
function G.wrap_unregister(orig)
   return function(self, id, ...)
      if self._stop_patrolling_timers == nil and not MPGate.latched() then
         _c.party_guards = _c.party_guards + 1
         if not G._cell_active and _c.delivered_party == 0 then
            _c.delivered_party = 1
            _row('V1199 DELIVERED #1 a party destroyed with members in it let them go, instead of an error at ace_party_component.lua:115 that stopped the destroy')
         end
         self._stop_patrolling_timers = {}
         local ok, err = pcall(orig, self, id, ...)
         self._stop_patrolling_timers = nil
         if not ok then error(err, 0) end
         return
      end
      return orig(self, id, ...)
   end
end

function G.install_unregister(C)
   assert(type(C) == 'table' and rawget(C, '_aoc_v1199') == nil, 'class missing or already patched')
   local orig = C.unregister_patroller
   local ok, why = _pinned(orig, G.PIN_UNREGISTER)
   assert(ok, 'unregister_patroller is not the pinned ACE body: ' .. tostring(why))
   rawset(C, '_aoc_v1199', true)
   C.unregister_patroller = G.wrap_unregister(orig)
end

------------------------------------------------------------------------------------------------------------ install
local function _one(key, what, fn)
   if radiant.util.get_config(key, true) == false then
      log:always('PATCH %s SKIPPED (kill switch mods.aoc.%s=false)', key, key)
      return
   end
   local ok, err = pcall(fn)
   if ok then
      log:always('PATCH %s INSTALLED (%s)', key, what)
   else
      log:always('PATCH %s SKIPPED err=%s', key, tostring(err))
   end
end

function G.state()
   local s = {}
   for k, v in pairs(_c) do s[k] = v end
   return s
end

function G._reset()
   _installed = false
   for k in pairs(_c) do _c[k] = 0 end
end

function G.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v1198_fix SKIPPED (patches disabled -- baseline mode)')
      log:always('PATCH v1199_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   _one('v1198_fix', 'the tentacle trap of the Titan Gary campaign starts with the weighted set ACE\'s copy could not load', function()
      G.install_tentacle(radiant.mods.require(G.TENTACLE_SCRIPT))
   end)
   _one('v1199_fix', 'a party destroyed with members in it lets them go instead of an error that stops the destroy', function()
      G.install_unregister(radiant.mods.require('stonehearth.components.party.party_component'))
   end)
   pcall(function() require('lib.perf_counters').register('v1198', _c) end)
end

return G
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 4b626daa
