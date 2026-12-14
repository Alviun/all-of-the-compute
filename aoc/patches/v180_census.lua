--[[
   V-180 census (gate mods.aoc.v180_census, default OFF; harness only, read-only).
   The finding's first phase (G-749 closure): instrument BOTH combat-idle movement
   branches without takeover. Shuffle (combat_idle_shuffle_action.lua, radiant.class
   returned directly; ACE overrides only _no_shuffle) picks a 1.5-block sidestep and
   runs go_toward_location; leash return (combat_idle_move_to_leash_action.lua,
   compound factory -> _base_action) walks to the leash centre with priority 0.6.
   Neither tests the target's distance or the defender's active melee assaults.
   Per run this wrapper records entity/target, grid distance to the target, the
   target's assault contexts on the ENTITY (count / active / melee within melee
   range), global_attack_recovery cooldown and outside-leash, and counts the
   finding's case: a shuffle run while a valid active melee assault is already
   within the defender's melee range. Bounded detail rows; nothing is changed.
]]

local V180 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v180census'))
local _installed = false
local _c = { shuffle_thinks = 0, shuffle_ready = 0, shuffle_runs = 0, shuffle_with_active_melee = 0,
             leash_updates = 0, leash_ready = 0, leash_runs = 0, leash_with_active_melee = 0,
             dist_sum_x10 = 0, cooldown_runs = 0, rows = 0, err = 0 }
V180.counters = _c
local MAX_ROWS = 24

local function _grid_dist(a, b)
   local la = radiant.entities.get_world_grid_location(a)
   local lb = radiant.entities.get_world_grid_location(b)
   if not la or not lb then return -1 end
   return math.max(math.abs(la.x - lb.x), math.abs(la.z - lb.z))
end

-- Assault contexts recorded on the entity (combat_state_component:150-181): total,
-- still active, and active melee ones whose attacker stands within 2 blocks.
local function _assaults(entity)
   local n, active, melee_near = 0, 0, 0
   local cs = stonehearth.combat:get_combat_state(entity)
   local events = cs and cs:get_assault_events() or {}
   for _, ctx in pairs(events) do
      n = n + 1
      if ctx.assault_active ~= false then
         active = active + 1
         local atk = ctx.attacker
         if atk and atk:is_valid() and ctx.attack_method == 'melee' and _grid_dist(entity, atk) <= 2 then
            melee_near = melee_near + 1
         end
      end
   end
   return n, active, melee_near
end

local function _facts(entity, target)
   local f = { dist = -1, n = 0, active = 0, melee_near = 0, cooldown = false, outside = false }
   pcall(function()
      if target and target:is_valid() then f.dist = _grid_dist(entity, target) end
      f.n, f.active, f.melee_near = _assaults(entity)
      f.cooldown = stonehearth.combat:in_cooldown(entity, 'global_attack_recovery') == true
      f.outside = stonehearth.combat:is_entity_outside_leash(entity) == true
   end)
   return f
end

local _case_rows = 0
local MAX_CASE_ROWS = 24

local function _row(branch, entity, target, f, dest)
   -- a run beside an active melee assault is the finding's case: it gets its own row budget, with owner and positions
   local case = f.melee_near > 0
   if case then
      if _case_rows >= MAX_CASE_ROWS then return end
      _case_rows = _case_rows + 1
   else
      if _c.rows >= MAX_ROWS then return end
      _c.rows = _c.rows + 1
   end
   local extra = ''
   if case then
      pcall(function()
         extra = string.format(' CASE player=%s at=%s dest=%s', tostring(radiant.entities.get_player_id(entity)),
                               tostring(radiant.entities.get_world_grid_location(entity)), tostring(dest))
      end)
   end
   log:always('V180CENSUS run branch=%s entity=%d target=%s dist=%d assaults=%d active=%d melee_near=%d cooldown=%s outside_leash=%s%s',
      branch, entity:get_id(), tostring(target and target:is_valid() and target:get_id() or -1), f.dist, f.n, f.active, f.melee_near, tostring(f.cooldown), tostring(f.outside), extra)
end

-- Destination height against the entity (the ledge carrier, 2026-11-02): get_standable_point can move the 1.5-block
-- sidestep up a wall or down off an edge. Counted per side, with a bounded row per big move.
_c.dy_big_player, _c.dy_big_npc, _c.drop_player, _c.rise_player = 0, 0, 0, 0
local _dy_rows = 0
local function _dy(entity, dest)
   pcall(function()
      local at = radiant.entities.get_world_grid_location(entity)
      if not (at and dest) then return end
      local dy = dest.y - at.y
      if math.abs(dy) < 2 then return end
      local player = radiant.entities.get_player_id(entity) == 'player_1'
      if player then
         _c.dy_big_player = _c.dy_big_player + 1
         if dy < 0 then _c.drop_player = _c.drop_player + 1 else _c.rise_player = _c.rise_player + 1 end
      else
         _c.dy_big_npc = _c.dy_big_npc + 1
      end
      if _dy_rows < 24 then
         _dy_rows = _dy_rows + 1
         log:always('V180CENSUS dy entity=%d player=%s at=%s dest=%s dy=%d', entity:get_id(),
            tostring(radiant.entities.get_player_id(entity)), tostring(at), tostring(dest), dy)
      end
   end)
end
V180.dy = _dy

-- The same height test at the moment the destination is chosen (start_thinking): a unit moved between think and run
-- cannot turn a level destination into a big one. Counted only when this think stored a new destination object. The
-- unit's level at that moment is kept per action instance, and a run of a destination chosen 2+ blocks off that level
-- is counted (ran_big_*): the unit is sent off its level by the sidestep.
_c.think_big_player, _c.think_big_npc, _c.ran_big_player, _c.ran_big_npc = 0, 0, 0, 0
local _think_y = setmetatable({}, { __mode = 'k' })   -- action instance -> the unit's grid y when it chose
local function _think_dy(action, entity, dest)
   _think_y[action] = nil
   pcall(function()
      local at = radiant.entities.get_world_grid_location(entity)
      if not (at and dest) then return end
      _think_y[action] = at.y
      if math.abs(dest.y - at.y) < 2 then return end
      if radiant.entities.get_player_id(entity) == 'player_1' then
         _c.think_big_player = _c.think_big_player + 1
      else
         _c.think_big_npc = _c.think_big_npc + 1
      end
   end)
end
local function _ran(action, entity)
   pcall(function()
      local ty, dest = _think_y[action], rawget(action, '_destination')
      if not (ty and dest) or math.abs(dest.y - ty) < 2 then return end
      if radiant.entities.get_player_id(entity) == 'player_1' then
         _c.ran_big_player = _c.ran_big_player + 1
      else
         _c.ran_big_npc = _c.ran_big_npc + 1
      end
   end)
end
-- the last sidestep run of an entity a cell watches: where it stood and where it was sent
V180.last_run = {}
-- Where a finished sidestep run left a watched entity: runs that returned, by destination kind (big = chosen 2+ blocks
-- off the unit's level, level = the rest), and how many ended below the level the unit started on (1+ and 2+ blocks).
_c.done_big, _c.below_big, _c.below2_big, _c.done_level, _c.below_level, _c.below2_level = 0, 0, 0, 0, 0, 0
local _ended_rows = 0
local function _ended(entity, from, big, dest)
   pcall(function()
      local k = big and 'big' or 'level'
      _c['done_' .. k] = _c['done_' .. k] + 1
      local at = radiant.entities.get_world_grid_location(entity)
      if not at or at.y >= from.y then return end
      _c['below_' .. k] = _c['below_' .. k] + 1
      if from.y - at.y >= 2 then _c['below2_' .. k] = _c['below2_' .. k] + 1 end
      if _ended_rows < 16 then
         _ended_rows = _ended_rows + 1
         log:always('V180CENSUS ended entity=%d kind=%s from=%s dest=%s end=%s', entity:get_id(), k, tostring(from), tostring(dest), tostring(at))
      end
   end)
end

-- Movement attribution (c40, 2026-11-02: with the sidestep guard on, footmen still left the ledge mid-fight): for the
-- entities a cell puts in V180.watch, every follow_path whose finish lies 2+ blocks below the entity is counted, and a
-- bounded row names the action files on the coroutine's stack (the actions that executed this path).
V180.watch = {}
_c.fp_drop = 0
local _fp_rows = 0
local function _fp_check(entity, args)
   if not V180.watch[entity:get_id()] or not (args and args.path) then return end
   local at = radiant.entities.get_world_grid_location(entity)
   local fin = args.path:get_finish_point()
   if not (at and fin and fin.y < at.y - 1) then return end
   _c.fp_drop = _c.fp_drop + 1
   if _fp_rows >= 16 then return end
   _fp_rows = _fp_rows + 1
   local acts = {}
   for line in debug.traceback('', 2):gmatch('[^\n]+') do
      local f = line:match('([%w_]+)%.lua:%d+')
      if f and f:find('action', 1, true) and acts[#acts] ~= f then acts[#acts + 1] = f end
   end
   log:always('V180CENSUS fpdrop entity=%d at=%s fin=%s len=%.1f chain=%s', entity:get_id(), tostring(at), tostring(fin),
      args.path:get_distance(), table.concat(acts, '<'))
end

local function _install()
   local S = radiant.mods.require('stonehearth.ai.actions.combat.combat_idle_shuffle_action')
   assert(type(S) == 'table' and type(S.start_thinking) == 'function' and type(S.run) == 'function', 'CombatIdleShuffle bodies missing')
   assert(rawget(S, '_aoc_v180') == nil, 'already censused (shuffle)')
   local LF = radiant.mods.require('stonehearth.ai.actions.combat.combat_idle_move_to_leash_action')
   local L = type(LF) == 'table' and rawget(LF, '_base_action') or nil
   assert(type(L) == 'table' and type(L._update_think_output) == 'function', 'CombatIdleMoveToLeash base action missing')
   assert(rawget(L, '_aoc_v180') == nil, 'already censused (leash)')
   local function src(fn) local d = debug.getinfo(fn, 'S'); return tostring(d.short_src) .. ':' .. tostring(d.linedefined) end
   V180.sources = { shuffle_think = src(S.start_thinking), shuffle_run = src(S.run), leash_update = src(L._update_think_output) }
   S._aoc_v180, L._aoc_v180 = true, true

   local old_s_think, old_s_run = S.start_thinking, S.run
   S.start_thinking = function(self, ai, entity, args)
      _c.shuffle_thinks = _c.shuffle_thinks + 1
      local before = rawget(self, '_destination')
      local r = old_s_think(self, ai, entity, args)
      if self._destination then _c.shuffle_ready = _c.shuffle_ready + 1 end
      local chosen = rawget(self, '_destination')
      if chosen == nil then
         _think_y[self] = nil
      elseif not rawequal(chosen, before) then
         _think_dy(self, entity, chosen)
      end
      return r
   end
   S.run = function(self, ai, entity, args)
      _c.shuffle_runs = _c.shuffle_runs + 1
      local f = _facts(entity, args and args.target)
      if f.dist >= 0 then _c.dist_sum_x10 = _c.dist_sum_x10 + f.dist * 10 end
      if f.cooldown then _c.cooldown_runs = _c.cooldown_runs + 1 end
      if f.melee_near > 0 then _c.shuffle_with_active_melee = _c.shuffle_with_active_melee + 1 end
      _row('shuffle', entity, args and args.target, f, self._destination)
      _dy(entity, self._destination)
      _ran(self, entity)
      local from, dest, big = nil, nil, false
      if V180.watch[entity:get_id()] then
         pcall(function()
            local at = radiant.entities.get_world_grid_location(entity)
            local ty = _think_y[self]
            dest = rawget(self, '_destination')
            big = ty ~= nil and dest ~= nil and math.abs(dest.y - ty) >= 2
            V180.last_run[entity:get_id()] = { at = at, dest = dest }
            from = at
         end)
      end
      if not from then
         return old_s_run(self, ai, entity, args)
      end
      -- a watched unit: the original runs unprotected (it yields; stock run returns nothing), then its end is read
      old_s_run(self, ai, entity, args)
      _ended(entity, from, big, dest)
   end

   local FP = radiant.mods.require('stonehearth.ai.actions.follow_path_action')
   if type(FP) == 'table' and type(FP.run) == 'function' and rawget(FP, '_aoc_v180fp') == nil then
      FP._aoc_v180fp = true
      local old_fp = FP.run
      FP.run = function(self, ai, entity, args)
         if next(V180.watch) ~= nil then
            local ok = pcall(_fp_check, entity, args)
            if not ok then _c.err = _c.err + 1 end
         end
         return old_fp(self, ai, entity, args)
      end
      V180.sources.follow_path = src(old_fp)
   end

   local old_l_update = L._update_think_output
   L._update_think_output = function(self, ai, entity, args)
      _c.leash_updates = _c.leash_updates + 1
      local r = old_l_update(self, ai, entity, args)
      if self._ready then _c.leash_ready = _c.leash_ready + 1 end
      return r
   end
   -- The compound's run is the goto; the base action has no run body of its own, so
   -- count the ready->run edge through start (present on compound base actions).
   if type(L.start) == 'function' then
      local old_l_start = L.start
      L.start = function(self, ai, entity, args)
         _c.leash_runs = _c.leash_runs + 1
         local f = _facts(entity, args and args.target)
         if f.melee_near > 0 then _c.leash_with_active_melee = _c.leash_with_active_melee + 1 end
         _row('leash', entity, args and args.target, f)
         return old_l_start(self, ai, entity, args)
      end
   else
      L.start = function(self, ai, entity, args)
         _c.leash_runs = _c.leash_runs + 1
         local f = _facts(entity, args and args.target)
         if f.melee_near > 0 then _c.leash_with_active_melee = _c.leash_with_active_melee + 1 end
         _row('leash', entity, args and args.target, f)
      end
   end
end

local function _summary(tag, t)
   log:always('V180CENSUS %s t=%d shuffle_thinks=%d shuffle_ready=%d shuffle_runs=%d shuffle_with_active_melee=%d leash_updates=%d leash_ready=%d leash_runs=%d leash_with_active_melee=%d dist_sum_x10=%d cooldown_runs=%d rows=%d err=%d',
      tag, t, _c.shuffle_thinks, _c.shuffle_ready, _c.shuffle_runs, _c.shuffle_with_active_melee, _c.leash_updates, _c.leash_ready, _c.leash_runs, _c.leash_with_active_melee, _c.dist_sum_x10, _c.cooldown_runs, _c.rows, _c.err)
   log:always('V180CENSUS DY %s dy_big_player=%d drop_player=%d rise_player=%d dy_big_npc=%d think_big_player=%d think_big_npc=%d ran_big_player=%d ran_big_npc=%d',
      tag, _c.dy_big_player, _c.drop_player, _c.rise_player, _c.dy_big_npc, _c.think_big_player, _c.think_big_npc, _c.ran_big_player, _c.ran_big_npc)
end

local function _now_us()
   local host = rawget(_G, '_host')
   if host and type(host.get_realtime_us) == 'function' then return host:get_realtime_us() end
   return radiant.get_realtime() * 1000000
end

function V180.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v180_census', false) ~= true then
      log:always('PATCH v180_census SKIPPED (default off)')
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v180_census %s', ok and ('INSTALLED (combat-idle shuffle/leash instrumentation; bodies shuffle_think=' .. V180.sources.shuffle_think .. ' shuffle_run=' .. V180.sources.shuffle_run .. ' leash_update=' .. V180.sources.leash_update .. ')') or ('SKIPPED err=' .. tostring(err)))
   if not ok then return end
   local t0 = _now_us()
   local iv
   iv = radiant.set_realtime_interval('aoc v180 census summary', 30000, function()
      _summary('SUMMARY', math.floor((_now_us() - t0) / 1000000))
   end)
   radiant.events.listen_once(radiant, 'aoc:benchmark:complete', function()
      _summary('FINAL', math.floor((_now_us() - t0) / 1000000))
      if iv then iv:destroy(); iv = nil end
   end)
end

return V180
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file ed76ce52
