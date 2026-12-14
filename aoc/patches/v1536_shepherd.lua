--[[
   V-1536 Shepherds tend their animals first (player toggle shepherd_animals_first, default OFF: ACE's shepherd; kill
   switch v1536_fix; server, with ACE). Alviun 2026-12-07: «sheperd aldrig hämtar djur» -> «gör sheperd fixen mer flexibel
   så den jobbar så bra och effektivt som möjligt och inte struntar i saker».

   ACE makes the shepherd a crafter: its crafting task group is a fixed 0.81, while ACE's herding group spans
   {0.24, 0.82} (herding_task_group.lua). The engine maps a group's utility u linearly into its range
   (SetUtility, FUN_180f71c50: min + (max - min) * u), so of the herding tasks only feeding (1.0 -> 0.82) beats any
   craft order; fetching animals for a pasture below its minimum and shearing/milking (0.0 -> 0.24), strays and
   bringing a trailing animal home (0.5 -> 0.53) and an ordered slaughter (0.9 -> 0.76) wait as long as one craft
   order can be worked. New Sumter 2026-12-07: six pastures under their minimum, 0 animals in three game days, with and
   without AOC (cells_fix_20261207_111431, cells_fix_20261207_112734).

   With the toggle on:
   1. TaskGroupAction:get_composed_utility (task_group_action.lua:221-230, wrapped, not copied) lifts the herding
      group's utility, while one of the town's pastures is below its minimum or the shepherd leads an animal, to
      LO + (1 - LO) * u, where LO puts u = 0 just above the town's crafting group
      (effective 0.811..0.82 with ACE's numbers; below cheesemaking and transform at 0.83). The herding tasks keep
      their order among themselves; a group with nothing due is not ready, so all other time stays crafting; the
      running craft step is not interrupted (its sunk-cost bonus). The same lift inside a V-1533 band keeps herding
      just above crafting of the same rank; different ranks stay the player's order. Once every pasture has its
      minimum and he leads no animal, ACE's order is back: crafting first, strays and shearing in his spare time. A
      first form lifted herding always: over nine game days on New Sumter his crafting fell to 1-3 % of his waking
      time as the herds grew (cells_fix_20261207_160814: 44 claims of 19 animals, leading home half his waking time).
      The pastures are read from a weak registry the pasture component's activate fills (one scan of the world seeds
      it when this installs after a load). The lift for a pasture below its minimum holds once per FETCH_EVERY game
      seconds per shepherd (Alviun 2026-12-07, «Tak: 1 hämtning/dygn»): with it always on, each fetch cost him about
      six game hours and his crafting was 9 % of his waking time over nine days (cells_fix_20261207_164622, 12
      animals). A tame (ClaimAnimalForPasture:run, wrapped: the animal had no pasture tag before and has one after)
      starts the pause; leading an animal home stays lifted. In the pause he fetches only in his spare time, as ACE.
   2. CreateAnimalForPasture:start_thinking (create_animal_for_pasture.lua:22-33, pinned replica): the game rolls
      can_find_animal_in_world() and, on a failed roll, sends the shepherd out to a decoy and back. With the toggle a
      failed roll sends him nowhere: the action keeps thinking (he crafts) and rolls again after one game hour, the
      game's own retry time for a failed search (:73). The roll, its chance and its bookkeeping are the game's.
   3. FindStrayAnimal:start_thinking (find_stray_animal_action.lua:15-24, pinned replica): a pasture checks its animals
      every 6 game hours and makes a stray task for each one outside its region at that moment; the game's action goes
      for it even if it has walked back in. New Sumter with 1+2 on (cells_fix_20261207_125822): 21 claims of 7 animals
      (one 4 times), 13 of 21 released just outside the fence and all 21 inside by themselves later, 3 claims of an
      animal already inside, crafting 4 % of his time. With the toggle a stray is fetched once it has been seen
      outside its pasture (the region and height band of the stray check) for STRAY_OUT game seconds; an animal that
      walked back in is left alone; while his animals-first fetching is due (a pasture below its minimum, his fetch
      pause over) strays wait for it. While it waits the action keeps thinking and looks again every STRAY_CHECK.
   4. LeaveAnimalInPasture:run (leave_animal_in_pasture_action.lua:11-27, wrapped): the game's return walks the
      shepherd to the pasture centre and releases the animal wherever it is (the game's own TODO before the release:
      "add an action here to wait for the sheep to get to us?"); a trailing animal follows at 0.1 and stops to eat
      or sleep on the way. New Sumter with 1-3 on (cells_fix_20261207_133343): the shepherd stood inside the pasture
      at all 12 releases, the animal on average 67 and at most 410 blocks away; 12 claims of 3 animals. With the
      toggle he waits there, looking around (the effect the return already plays), until the animal is inside its
      pasture or within ARRIVE blocks of him, for at most WAIT game seconds; then the game's release. With 2 hours,
      4 of 11 waits ended with the animal there (cells_fix_20261207_140629, one sheep fetched 6 times): the wait is
      short, and an animal he led home is no stray for STRAY_COOLDOWN, so one animal that will not stay in its
      pasture costs him one trip a day, not his day.
   MPGate.latched() first everywhere. Off, or the kill switch: the game's and ACE's behaviour.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1536'))
local _installed = false
local _c = { lifted = 0, no_room = 0, rolls_failed = 0, rolls_retried = 0, found_after_wait = 0, delegated_mp = 0,
             strays_ready = 0, strays_waiting = 0, strays_back_inside = 0, release_waits = 0, release_arrived = 0,
             release_timed_out = 0, release_wait_s = 0, not_needed = 0, registered = 0, strays_behind_fetching = 0, tames = 0, cell_events = 0, delivered = 0 }
V.counters = _c
V._cell_active = false

V.CRAFTING_URI = 'stonehearth:task_groups:crafting'
V.MARGIN = 0.1          -- share of the gap between crafting and the top of the herding range kept below u = 0
V.RETRY = '1h'
V.STRAY_OUT = 2 * 3600   -- game seconds an animal must have been seen outside its pasture before he goes for it
V.STRAY_CHECK = '30m'
V.WAIT = 30 * 60         -- game seconds the shepherd waits at the pasture for the animal he leads
V.STRAY_COOLDOWN = 24 * 3600   -- after he led an animal home it is no stray for this long
V.FETCH_EVERY = 24 * 3600      -- animals-first fetching at most once per this many game seconds per shepherd
V.ARRIVE = 4             -- blocks from the shepherd that count as arrived (or inside its pasture)
local TGA_PATH = 'stonehearth.services.server.tasks.task_group_action'
local CA_PATH = 'stonehearth.ai.actions.create_animal_for_pasture'
local FS_PATH = 'stonehearth.ai.actions.find_stray_animal_action'
local LA_PATH = 'stonehearth.ai.actions.leave_animal_in_pasture_action'
local PINS = {
   composed = { 'task_group_action.lua', 221, 230, '6a7b1cf6:447' },
   think = { 'create_animal_for_pasture.lua', 22, 33, 'fad46673:521' },
   stray = { 'find_stray_animal_action.lua', 15, 24, 'e5054813:627' },
   leave = { 'leave_animal_in_pasture_action.lua', 11, 27, '4bbc5546:1127' },
}
V.PINS = PINS

-- the toggle; read live, so the host's setting applies at once
V.on = function() return radiant.util.get_global_config('mods.aoc.shepherd_animals_first', false) == true end
local _on_override = nil   -- tests
function V._set_on(v) _on_override = v end
local function _on()
   if _on_override ~= nil then return _on_override end
   return V.on()
end

function V.body_hash(fn)
   if type(fn) ~= 'function' or type(string.dump) ~= 'function' then return nil, 'no dump' end
   local ok, d = pcall(require('lib.body_dump').dump, fn)
   if not ok or type(d) ~= 'string' or #d < 21 then return nil, 'dump failed' end
   local sizet = d:byte(9)
   if sizet ~= 4 and sizet ~= 8 then return nil, 'unexpected size_t ' .. tostring(sizet) end
   local len = 0
   for k = sizet, 1, -1 do len = len * 256 + d:byte(12 + k) end
   local body = d:sub(12 + sizet + len + 1)
   if #body == 0 then return nil, 'empty body' end
   local h = 5381
   for k = 1, #body do h = (h * 33 + body:byte(k)) % 4294967296 end
   return string.format('%08x:%d', h, #body)
end

local function _basename(short_src)
   local s = tostring(short_src):gsub('\\', '/')
   return (s:match('([^/]+)%.lua$') or s) .. '.lua'
end

local function _pin(fn, name)
   local p = PINS[name]
   assert(type(fn) == 'function', name .. ' missing')
   local d = debug.getinfo(fn, 'S')
   assert(_basename(d.short_src) == p[1] and d.linedefined == p[2] and d.lastlinedefined == p[3],
      name .. ' drifted: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   local h, why = V.body_hash(fn)
   assert(h == p[4], name .. ' body differs: read ' .. tostring(h or why) .. ' pinned ' .. tostring(p[4]))
end

local function _receipt(what)
   if V._cell_active then
      _c.cell_events = _c.cell_events + 1
   elseif _c.delivered == 0 then
      _c.delivered = 1
      pcall(function() log:always('V1536 DELIVERED #1 %s', what) end)
   end
end

-- ACE's herding group: the class every town's herding group shares (name, activity and work order as ACE declares)
local function _is_herding(cls)
   return type(cls) == 'table' and rawget(cls, 'name') == 'herding' and cls.does == 'stonehearth:work'
end
V._is_herding = _is_herding

-- LO for a herding range {lo, hi} against a crafting priority: u = 0 lands MARGIN of the way from crafting to hi
function V.lift_floor(lo, hi, craft)
   if type(lo) ~= 'number' or type(hi) ~= 'number' or type(craft) ~= 'number' then return nil end
   if not (hi > lo and craft >= lo and craft < hi) then return nil end
   local target = craft + (hi - craft) * V.MARGIN
   return (target - lo) / (hi - lo)
end

-- pastures: component -> true, filled by ShepherdPastureComponent:activate (weak: a destroyed pasture goes with GC)
local _pastures = setmetatable({}, { __mode = 'k' })
local _seeded = false
V._pastures = _pastures
local function _seed()
   if _seeded then return end
   _seeded = true
   pcall(function()
      for _, e in pairs(_radiant.sim.get_all_entities()) do
         if e and e:is_valid() and e:get_uri() == 'stonehearth:shepherd:shepherd_pasture' then
            local pc = e:get_component('stonehearth:shepherd_pasture')
            if pc then _pastures[pc] = true end
         end
      end
   end)
end

-- whether one of the player's pastures is below its minimum (the test the game's collect action uses); read at most
-- once a game minute per player (every herding utility update asks)
local _need_cache = {}
V._need_cache = _need_cache
function V.needs_animals(player_id)
   local now = stonehearth.calendar:get_elapsed_time()
   local c = _need_cache[player_id or '']
   if c and now - c.t < 60 then return c.v end
   local v = V._needs_animals(player_id)
   _need_cache[player_id or ''] = { t = now, v = v }
   return v
end
function V._needs_animals(player_id)
   if not next(_pastures) then _seed() end
   for pc, _ in pairs(_pastures) do
      local ok, below = pcall(function()
         local e = pc._entity
         if not (e and e:is_valid()) or radiant.entities.get_player_id(e) ~= player_id then return false end
         return pc:get_num_animals() < pc:get_min_animals()
      end)
      if ok and below then return true end
   end
   return false
end

-- shepherd id -> game time of his last tame (transient: a load allows one fetch at once)
local _last_tame = {}
V._last_tame = _last_tame
function V.fetch_due(entity)
   local ok, id = pcall(function() return entity:get_id() end)
   if not ok then return true end
   local t = _last_tame[id]
   return t == nil or stonehearth.calendar:get_elapsed_time() - t >= V.FETCH_EVERY
end

-- whether the shepherd leads an animal now
function V.leading(entity)
   local ok, n = pcall(function()
      local _, num = entity:get_component('stonehearth:job'):get_curr_job_controller():get_trailing_animals()
      return num or 0
   end)
   return ok and n > 0
end

local _floor = setmetatable({}, { __mode = 'k' })   -- herding class -> LO, or false when there is no room
local function _floor_for(cls, entity)
   local f = _floor[cls]
   if f ~= nil then return f end
   f = false
   pcall(function()
      local lo, hi = cls.priority[1], cls.priority[2]
      local town = stonehearth.town:get_town(radiant.entities.get_player_id(entity))
      local G = town and town:get_task_group(V.CRAFTING_URI)
      local craft = G and G:get_task_group_class().priority
      f = V.lift_floor(lo, hi, craft) or false
   end)
   if f == false then
      _c.no_room = _c.no_room + 1
      pcall(function() log:always('V1536 herding not lifted: no crafting group below the herding range for this town') end)
   end
   _floor[cls] = f
   return f
end

function V._wrap_composed(TGA)
   assert(rawget(TGA, '_aoc_v1536') == nil, 'already patched')
   local old = rawget(TGA, 'get_composed_utility')
   V.orig_composed = old
   TGA._aoc_v1536 = true
   TGA.get_composed_utility = function(self)
      local u = old(self)
      -- every group's utility passes here: the class test first, the setting only for herding
      local tg = self._task_group
      local cls = tg and tg._task_group_class
      if not _is_herding(cls) or type(u) ~= 'number' or MPGate.latched() or not _on() then return u end
      local f = _floor_for(cls, self._entity)
      if not f then return u end
      local ent = self._entity
      if not (V.leading(ent) or (V.fetch_due(ent) and V.needs_animals(radiant.entities.get_player_id(ent)))) then
         _c.not_needed = _c.not_needed + 1
         return u
      end
      _c.lifted = _c.lifted + 1
      _receipt('a shepherd\'s animal work was ranked just above crafting (shepherd_animals_first on)')
      return f + (1 - f) * math.max(0, math.min(1, u))
   end
end

function V._wrap_think(CA)
   assert(rawget(CA, '_aoc_v1536') == nil, 'already patched')
   local old = rawget(CA, 'start_thinking')
   V.orig_think = old
   CA._aoc_v1536 = true

   local function wait(self, shepherd_class)
      self._spawn_timer = stonehearth.calendar:set_timer('AOC v1536 find roll', V.RETRY, function()
         self._spawn_timer = nil
         if not self._ai then return end
         _c.rolls_retried = _c.rolls_retried + 1
         if shepherd_class:can_find_animal_in_world() then
            _c.found_after_wait = _c.found_after_wait + 1
            self._spawn_real_animal = true
            self:_find_spawn_location()
         else
            _c.rolls_failed = _c.rolls_failed + 1
            wait(self, shepherd_class)
         end
      end)
   end
   V._wait = wait

   -- stock create_animal_for_pasture.lua:22-33; only the failed roll differs (no decoy trip, a new roll later)
   CA.start_thinking = function(self, ai, entity, args)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return old(self, ai, entity, args)
      end
      if not _on() then return old(self, ai, entity, args) end
      self._ai = ai
      self._entity = entity
      self._args = args
      self._using_decoy = false

      local shepherd_class = self._entity:get_component('stonehearth:job'):get_curr_job_controller()
      -- true if the shepherd should be successful finding a real animal
      self._spawn_real_animal = shepherd_class:can_find_animal_in_world()

      if self._spawn_real_animal then
         self:_find_spawn_location()
         return
      end
      _c.rolls_failed = _c.rolls_failed + 1
      _receipt('a shepherd\'s failed find roll waited for the next roll instead of a trip to nothing (shepherd_animals_first on)')
      wait(self, shepherd_class)
   end
end

-- whether a pasture animal stands outside its pasture: the region and height band ACE's stray check uses
-- (ace_shepherd_pasture_component.lua:865-874); nil when it cannot be read (no proof either way)
function V.outside(animal, pasture)
   local ok, r = pcall(function()
      local at = radiant.entities.get_world_grid_location(animal)
      local base = radiant.entities.get_world_grid_location(pasture)
      if not (at and base) then return nil end
      local region = pasture:add_component('region_collision_shape'):get_region():get()
      return not region:translated(base):extruded('y', 10, 10):contains(at)
   end)
   if ok then return r end
   return nil
end

local _first_out = {}   -- animal id -> game time first seen outside (transient; a load starts afresh)
local _led_home = {}    -- animal id -> game time he released it at its pasture (transient)
V._led_home = _led_home
local function _now() return stonehearth.calendar:get_elapsed_time() end
V._first_out = _first_out

-- the stray rule: ready once seen outside for STRAY_OUT; seen inside clears the clock; unknown keeps the game's way
function V.stray_ready(animal, pasture, shepherd)
   local id = animal:get_id()
   -- while a pasture of the town still needs animals, fetching comes first (herding is lifted for it, and the
   -- game's order inside herding puts strays at 0.5 above fetching at 0.0); strays wait for full pastures
   local ok_p, pid = pcall(radiant.entities.get_player_id, pasture)
   if ok_p and pid and (shepherd == nil or V.fetch_due(shepherd)) and V.needs_animals(pid) then
      _c.strays_behind_fetching = _c.strays_behind_fetching + 1
      return false
   end
   local led = _led_home[id]
   if led and _now() - led < V.STRAY_COOLDOWN then return false end
   local out = V.outside(animal, pasture)
   if out == nil then return true end
   if not out then
      if _first_out[id] then _c.strays_back_inside = _c.strays_back_inside + 1 end
      _first_out[id] = nil
      return false
   end
   local t = _first_out[id]
   if not t then
      t = _now()
      _first_out[id] = t
   end
   return _now() - t >= V.STRAY_OUT
end

function V._wrap_stray(FS)
   assert(rawget(FS, '_aoc_v1536') == nil, 'already patched')
   local old = rawget(FS, 'start_thinking')
   local old_stop = rawget(FS, 'stop_thinking')
   V.orig_stray = old
   FS._aoc_v1536 = true

   local function look(self, ai, args)
      self._aoc_v1536_timer = nil
      if self._aoc_v1536_ai ~= ai then return end
      if V.stray_ready(args.animal, args.pasture, self._aoc_v1536_ent) then
         self._aoc_v1536_ai = nil
         _c.strays_ready = _c.strays_ready + 1
         ai:set_think_output()
         return
      end
      _c.strays_waiting = _c.strays_waiting + 1
      self._aoc_v1536_timer = stonehearth.calendar:set_timer('AOC v1536 stray look', V.STRAY_CHECK, function()
         look(self, ai, args)
      end)
   end

   -- stock find_stray_animal_action.lua:15-24; only the last step differs (the stray rule before the output)
   FS.start_thinking = function(self, ai, entity, args)
      if MPGate.latched() or not _on() then return old(self, ai, entity, args) end
      local equipment_component = args.animal:add_component('stonehearth:equipment')
      local pasture_collar = equipment_component:has_item_type('stonehearth:pasture_equipment:tag')
      if pasture_collar then
         local shepherded_animal_component = pasture_collar:get_component('stonehearth:shepherded_animal')
         if shepherded_animal_component:can_follow() then
            self._aoc_v1536_ai = ai
            self._aoc_v1536_ent = entity
            look(self, ai, args)
         end
      end
   end

   FS.stop_thinking = function(self, ai, entity, args)
      self._aoc_v1536_ai = nil
      if self._aoc_v1536_timer then
         self._aoc_v1536_timer:destroy()
         self._aoc_v1536_timer = nil
      end
      if old_stop then return old_stop(self, ai, entity, args) end
   end
end

-- the animal is home: inside its pasture, or within ARRIVE blocks of the shepherd who stands there
function V.arrived(animal, shepherd)
   if not animal:is_valid() then return true end
   local ok, r = pcall(function()
      local collar = animal:get_component('stonehearth:equipment'):has_item_type('stonehearth:pasture_equipment:tag')
      local pasture = collar:get_component('stonehearth:shepherded_animal'):get_pasture()
      if V.outside(animal, pasture) == false then return true end
      local a = radiant.entities.get_world_grid_location(animal)
      local b = radiant.entities.get_world_grid_location(shepherd)
      if not (a and b) then return true end
      return math.abs(a.x - b.x) + math.abs(a.z - b.z) <= V.ARRIVE
   end)
   return not ok or r
end

function V._wrap_leave(LA)
   assert(rawget(LA, '_aoc_v1536') == nil, 'already patched')
   local old = rawget(LA, 'run')
   V.orig_leave = old
   LA._aoc_v1536 = true
   LA.run = function(self, ai, entity, args)
      if MPGate.latched() or not _on() then return old(self, ai, entity, args) end
      local animal = args.animal
      if animal and not V.arrived(animal, entity) then
         _c.release_waits = _c.release_waits + 1
         local t0 = _now()
         while not V.arrived(animal, entity) and _now() - t0 < V.WAIT do
            ai:execute('stonehearth:run_effect', { effect = 'idle_look_around' })
         end
         _c.release_wait_s = _c.release_wait_s + (_now() - t0)
         if V.arrived(animal, entity) then _c.release_arrived = _c.release_arrived + 1
         else _c.release_timed_out = _c.release_timed_out + 1 end
      end
      if animal and animal:is_valid() then _led_home[animal:get_id()] = _now() end
      return old(self, ai, entity, args)
   end
end

-- a tame starts the shepherd's fetch pause: the animal had no pasture tag before the game's claim and has one after
local function _tagged(animal)
   local ok, r = pcall(function()
      local eq = animal:get_component('stonehearth:equipment')
      return eq ~= nil and eq:has_item_type('stonehearth:pasture_equipment:tag') ~= nil
   end)
   return ok and r
end
function V._wrap_claim(CL)
   assert(rawget(CL, '_aoc_v1536') == nil, 'already patched')
   local old = rawget(CL, 'run')
   assert(type(old) == 'function', 'claim run missing')
   CL._aoc_v1536 = true
   CL.run = function(self, ai, entity, args)
      local before = args and args.animal and _tagged(args.animal)
      local r = { old(self, ai, entity, args) }
      if before == false and args.animal and _tagged(args.animal) then
         pcall(function() _last_tame[entity:get_id()] = stonehearth.calendar:get_elapsed_time() end)
         _c.tames = _c.tames + 1
      end
      return unpack(r)
   end
end

function V._wrap_pasture(P)
   assert(rawget(P, '_aoc_v1536') == nil, 'already patched')
   local old = rawget(P, 'activate')
   assert(type(old) == 'function', 'pasture activate missing')
   P._aoc_v1536 = true
   P.activate = function(self, ...)
      _pastures[self] = true
      _c.registered = _c.registered + 1
      return old(self, ...)
   end
end

local function _install()
   local TGA = radiant.mods.require(TGA_PATH)
   local CA = radiant.mods.require(CA_PATH)
   local LA = radiant.mods.require(LA_PATH)
   assert(type(LA) == 'table', 'release action class missing')
   _pin(rawget(LA, 'run'), 'leave')
   local factory = radiant.mods.require(FS_PATH)
   local FS = type(factory) == 'table' and rawget(factory, '_base_action')
   assert(type(TGA) == 'table' and type(CA) == 'table' and type(FS) == 'table', 'task group action, create animal or stray class missing')
   _pin(rawget(TGA, 'get_composed_utility'), 'composed')
   _pin(rawget(CA, 'start_thinking'), 'think')
   _pin(rawget(FS, 'start_thinking'), 'stray')
   assert(rawget(FS, 'stop_thinking') == nil, 'stray action has a stop_thinking now')
   assert(type(rawget(CA, '_find_spawn_location')) == 'function' and type(rawget(CA, 'stop_thinking')) == 'function',
      'create animal helpers missing')
   local P = radiant.mods.require('stonehearth.components.shepherd_pasture.shepherd_pasture_component')
   assert(type(P) == 'table', 'pasture component missing')
   local CL = radiant.mods.require('stonehearth.ai.actions.claim_animal_for_pasture')
   assert(type(CL) == 'table', 'claim action class missing')
   V._wrap_pasture(P)
   V._wrap_claim(CL)
   V._wrap_composed(TGA)
   V._wrap_think(CA)
   V._wrap_stray(FS)
   V._wrap_leave(LA)
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v1536_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v1536_fix', true) == false then
      log:always('PATCH v1536_fix SKIPPED (kill switch mods.aoc.v1536_fix=false)')
      return
   end
   if rawget(_G, 'stonehearth_ace') == nil then
      log:always('PATCH v1536_fix SKIPPED (ACE not present: the game\'s shepherd does not craft)')
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v1536_fix %s', ok and ('INSTALLED (shepherds tend their animals first: toggle shepherd_animals_first '
      .. tostring(V.on()) .. '; animal work just above crafting while he leads an animal or a pasture is below its minimum (one fetch a day), a failed find roll waits for the next instead of a trip, a stray is fetched once it has stayed out, he waits at the pasture for the animal he leads; MP delegates)')
      or ('SKIPPED err=' .. tostring(err)))
   if ok then pcall(function() require('lib.perf_counters').register('v1536', _c) end) end
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file b7a0a168
