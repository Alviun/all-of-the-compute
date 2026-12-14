--[[
   V-846 (gate v846_fix, default on, kill switch mods.aoc.v846_fix=false; SP-only via lib.mp_gate; gameplay change
   approved by Alviun 2026-10-27: "ja ditt förslag är bra"). The idle AI cost 7.7 % of Ottoman's server thread, nearly
   all of it wild animals: deer ran the idle loop (idle_top_action.lua:9 -> idle_action.lua:18: one or two breaths, then
   'stonehearth:idle:bored', usually a wander within 5 blocks) up to 100 times a real minute at speed 4.

   Fix: a wild animal far from every citizen idles less often. Two of every three idle loops become BREATHS breaths in
   place (one stock 'stonehearth:run_effect' of idle_breathe with times = BREATHS: one action, one effect at a time, so
   the animal keeps breathing and its timing follows the animation clock like the stock loop); every third loop is the
   stock loop, so the animal still wanders now and then. Any higher-priority activity (fleeing, eating, fighting, a
   hunter) preempts idle exactly as before. A first form held one breath for 10 calendar minutes ('run_effect_timed');
   the calendar runs far faster than animations (about 1.4 real s at speed 4 in the harness), so it saved little.
   Wild: not owned by a player population (none, or an NPC one), not a citizen, no job. Far: more than FAR blocks from
   every citizen of every player population, from positions refreshed at most every REFRESH_MS of real time. Pets,
   livestock, anything owned by a player and anything near a town run the stock idle loop.

   V-1593 (gate v1593_fix, default on, kill switch mods.aoc.v1593_fix=false; multiplayer too: nothing seen changes). The
   stock loop runs each breath as ai:execute('stonehearth:idle:breathe'), a whole AI frame whose only action
   (idle_breathe_action.lua:8-10) runs ai:execute('stonehearth:run_effect', { effect = 'idle_breathe' }): one frame more
   per breath for every figure in idle, about 270 breaths a second in a town with a hundred pasture animals (Rhekholm,
   2026-12-13). Every branch of the wrapper above that runs the stock loop runs instead a copy of idle_action.lua:18-45
   (span and body hash pinned) with that run_effect in place of the breath frame, two breaths as one run_effect with
   times = 2 (Codex G-1449 #2): the same random draw, status text, dismount and idle:bored, the same effects in the same
   order, one frame less per breath and one more for a pair. It is used only while the
   breath action is the game's own (idle_breathe_action.lua:8-10 pinned, and the idle pack's key
   'stonehearth:actions:idle_breathe_action' resolves to that file); otherwise the stock body runs. With v846_fix=false
   the wrapper is installed for V-1593 alone. Other callers of the breath (admire fire, Hestia, formation walks, ACE's
   drop carrying) are not touched.
]]

local MPGate = require 'lib.mp_gate'

local V846 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v846'))
local _installed = false
local _c = { far = 0, near = 0, owned = 0, stock_turns = 0, waits = 0, faults = 0, mp = 0, delivered = 0, direct = 0, direct_delivered = 0, pairs = 0 }
V846.counters = _c
V846.FAR = 64
V846.BREATHS = 4          -- breaths in place on a far animal's quiet loop (the stock loop takes one or two, then wanders)
V846.EVERY = 3            -- every EVERY-th loop of a far animal runs the stock body
V846.REFRESH_MS = 5000
V846.MAX_TRACKED = 1024   -- turn counters kept before the ids of destroyed entities are dropped

V846.PIN_RUN = { 'stonehearth/ai/actions/idle_action.lua', 18, 45, '229de7e1:1303' }
V846.PIN_BREATHE = { 'stonehearth/ai/actions/idle_breathe_action.lua', 8, 10, '11633d14:234' }
V846.BREATHE_KEY = 'stonehearth:actions:idle_breathe_action'
local _on846, _direct = true, false
local _rng = _radiant.math.get_default_rng()

local _pos, _pos_at = {}, nil
-- Keyed by entity id: the game hands Idle.run a new Entity userdata on every call, so an object-keyed counter never
-- reached EVERY and no far animal took a stock turn (V-863: v846_stock_turns 0 in every 0.93 run).
local _turn, _tracked, _limit = {}, 0, nil

V846._deps = {
   now_ms = function() return radiant.get_realtime() * 1000 end,
   location = function(e) return radiant.entities.get_world_grid_location(e) end,
   population = function(pid) return stonehearth.population:get_population(pid) end,
   all_populations = function() return stonehearth.population:get_all_populations() end,
   entity = function(id) return radiant.entities.get_entity(id) end,
}

-- keep the counters of entities that still exist; a live set above half the limit raises the limit
local function _prune()
   local live, n = {}, 0
   for id, turn in pairs(_turn) do
      local e = V846._deps.entity(id)
      if e and e:is_valid() then live[id], n = turn, n + 1 end
   end
   _turn, _tracked = live, n
   if 2 * n > _limit then _limit = 2 * n end
end
function V846._reset_turns() _turn, _tracked, _limit = {}, 0, nil end
function V846._tracked() return _tracked, _limit end

-- every player (non-NPC) citizen's grid position, refreshed at most every REFRESH_MS
local function _citizen_positions()
   local deps = V846._deps
   local now = deps.now_ms()
   if _pos_at and now - _pos_at < V846.REFRESH_MS then return _pos end
   local out = {}
   for _, pop in pairs(deps.all_populations()) do
      if not pop:is_npc() then
         for _, c in pop:get_citizens():each() do
            local p = c:is_valid() and deps.location(c)
            if p then out[#out + 1] = p end
         end
      end
   end
   _pos, _pos_at = out, now
   return out
end
V846._citizen_positions = _citizen_positions
function V846._reset_positions() _pos, _pos_at = {}, nil end

-- 'far' for a wild animal far from every citizen, otherwise the reason it keeps the stock loop
local function _classify(entity)
   local deps = V846._deps
   local pop = deps.population(entity:get_player_id())
   if pop and not pop:is_npc() then return 'owned' end
   if pop and pop:is_citizen(entity) then return 'owned' end
   if entity:get_component('stonehearth:job') then return 'owned' end
   local p = deps.location(entity)
   if not p then return 'near' end
   local far2 = V846.FAR * V846.FAR
   for _, q in ipairs(_citizen_positions()) do
      local dx, dz = p.x - q.x, p.z - q.z
      if dx * dx + dz * dz <= far2 then return 'near' end
   end
   return 'far'
end
V846._classify = _classify

-- V-1593: a copy of idle_action.lua:18-45 (Idle:run) with each breath's run_effect (idle_breathe_action.lua:9) run in
-- place of the 'stonehearth:idle:breathe' frame
function V846._direct_run(self, ai, entity, args)
   if args.set_status_text then
      ai:set_status_text_key('stonehearth:ai.actions.status_text.idle')
   end

   local delay = _rng:get_int(1, 2)

   -- the breaths in one run_effect: it starts, waits for and stops each effect in turn (run_effect_action.lua:63-109),
   -- the same effects as one action per breath, one frame less for two (Codex G-1449 #2)
   if delay > 1 then
      _c.pairs = _c.pairs + 1
      ai:execute('stonehearth:run_effect', { effect = 'idle_breathe', times = delay })
   else
      ai:execute('stonehearth:run_effect', { effect = 'idle_breathe' })
   end

   local parent = radiant.entities.get_parent(entity)
   if parent ~= radiant.entities.get_root_entity() then
      local mount_component = parent and parent:get_component('stonehearth:mount')
      local user = mount_component and mount_component:get_user()
      if entity == user then
         radiant.log.write('mount component', 1, '%s auto dismounting from %s', entity, parent)
         mount_component:dismount()
      end
   end

   ai:execute('stonehearth:idle:bored', {
         hold_position = args.hold_position
      })
end

function V846._wrap(orig)
   -- the stock loop, through V-1593's copy while it is on
   local function stock(self, ai, entity, args, ...)
      if _direct then
         _c.direct = _c.direct + 1
         if _c.direct_delivered == 0 and not V846._cell_active then
            _c.direct_delivered = 1
            pcall(function() log:always('V1593 DELIVERED #1 an idle loop breathed without an extra AI frame') end)
         end
         return V846._direct_run(self, ai, entity, args)
      end
      return orig(self, ai, entity, args, ...)
   end
   return function(self, ai, entity, args, ...)
      if not _on846 then
         return stock(self, ai, entity, args, ...)
      end
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return stock(self, ai, entity, args, ...)
      end
      local ok, kind = pcall(_classify, entity)
      if not ok then
         _c.faults = _c.faults + 1
         return stock(self, ai, entity, args, ...)
      end
      if kind ~= 'far' then
         _c[kind] = _c[kind] + 1
         return stock(self, ai, entity, args, ...)
      end
      _c.far = _c.far + 1
      local id = entity:get_id()
      if _turn[id] == nil then
         _limit = _limit or V846.MAX_TRACKED
         if _tracked >= _limit and not pcall(_prune) then _limit = 2 * _limit end
         _tracked = _tracked + 1
      end
      local n = (_turn[id] or 0) + 1
      _turn[id] = n
      if n % V846.EVERY == 0 then
         _c.stock_turns = _c.stock_turns + 1
         return stock(self, ai, entity, args, ...)
      end
      _c.waits = _c.waits + 1
      if _c.delivered == 0 then
         _c.delivered = 1
         pcall(function() log:always('V846 DELIVERED #1 a wild animal far from every citizen breathed in place instead of a full idle loop (%s)', tostring(entity:get_uri())) end)
      end
      if args and args.set_status_text then
         ai:set_status_text_key('stonehearth:ai.actions.status_text.idle')
      end
      ai:execute('stonehearth:run_effect', { effect = 'idle_breathe', times = V846.BREATHS })
   end
end

V846._cell_active = false

-- why V-1593's copy cannot be used, or nil: Idle.run is pinned by span and body hash, the breath action by its body,
-- and the idle pack's breath key must resolve to the game's own file
function V846._direct_fault(run)
   local TIG = require('patches.thought_icon_guard')
   local ok, why = TIG._matches(run, V846.PIN_RUN)
   if not ok then return 'Idle.run ' .. tostring(why) end
   local B = radiant.mods.require('stonehearth.ai.actions.idle_breathe_action')
   if type(B) ~= 'table' or B.does ~= 'stonehearth:idle:breathe' then return 'the breath action is not the stock one' end
   local okb, whyb = TIG._matches(rawget(B, 'run'), V846.PIN_BREATHE)
   if not okb then return 'IdleBreatheAction.run ' .. tostring(whyb) end
   local okp, path = pcall(radiant.resources.convert_to_canonical_path, V846.BREATHE_KEY)
   if not okp or type(path) ~= 'string' or not path:gsub('\\', '/'):find('stonehearth/ai/actions/idle_breathe_action.lua', 1, true) then
      return 'the breath key resolves to ' .. tostring(path)
   end
   return nil
end

local function _install(on846, on1593)
   local Idle = radiant.mods.require('stonehearth.ai.actions.idle_action')
   assert(type(Idle) == 'table', 'Idle action missing')
   assert(rawget(Idle, '_aoc_v846') == nil, 'already patched')
   local run = rawget(Idle, 'run')
   assert(type(run) == 'function', 'Idle.run missing')
   local d = debug.getinfo(run, 'S')
   assert(tostring(d.source):gsub('\\', '/'):find('ai/actions/idle_action', 1, true) and d.linedefined == 18 and d.lastlinedefined == 45,
      'Idle.run is not the stock body: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined))
   local effect = radiant.mods.require('stonehearth.ai.actions.run_effect_action')
   assert(type(effect) == 'table' and effect.does == 'stonehearth:run_effect' and type(effect.args) == 'table'
      and type(effect.args.times) == 'table', 'run_effect has no times argument')
   local fault = on1593 and V846._direct_fault(run) or nil
   if not on846 and (not on1593 or fault) then return fault end
   _on846 = on846
   _direct = on1593 and fault == nil
   rawset(Idle, '_aoc_v846', true)
   rawset(Idle, 'run', V846._wrap(run))
   return fault
end

function V846.state()
   return { on846 = _on846 and 1 or 0, direct_on = _direct and 1 or 0, direct = _c.direct, pairs = _c.pairs, far = _c.far, near = _c.near,
            owned = _c.owned, waits = _c.waits, stock_turns = _c.stock_turns, mp = _c.mp, faults = _c.faults }
end

function V846.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   local on846 = radiant.util.get_config('v846_fix', true) ~= false
   local on1593 = radiant.util.get_config('v1593_fix', true) ~= false
   if not on846 then log:always('PATCH v846_fix SKIPPED (kill switch mods.aoc.v846_fix=false)') end
   if not on1593 then log:always('PATCH v1593_fix SKIPPED (kill switch mods.aoc.v1593_fix=false)') end
   if not on846 and not on1593 then return end
   local ok, res = pcall(_install, on846, on1593)
   if not ok then
      if on846 then log:always('PATCH v846_fix SKIPPED (fault: %s)', tostring(res)) end
      if on1593 then log:always('PATCH v1593_fix SKIPPED (fault: %s)', tostring(res)) end
      return
   end
   pcall(function() require('lib.perf_counters').register('v846', _c) end)
   if on846 then
      log:always('PATCH v846_fix INSTALLED (wild animals more than %d blocks from every citizen breathe %d times in place on two of three idle loops; MP keeps stock)', V846.FAR, V846.BREATHS)
   end
   if on1593 then
      if res == nil then
         log:always('PATCH v1593_fix INSTALLED (the idle loop runs each breath\'s effect without an extra AI frame; the same draws, effects and order)')
      else
         log:always('PATCH v1593_fix SKIPPED (%s)', tostring(res))
      end
   end
end

return V846
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 71cda3bf
