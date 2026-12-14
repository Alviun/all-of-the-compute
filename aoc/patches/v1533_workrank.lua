--[[
   V-1533 Work priorities: ranks 1-5 for the five work orders (haul, mine, gather, build, job), for the whole town and
   per hearthling (gate v1533_fix, default on; kill switch mods.aoc.v1533_fix=false; server, with and without ACE).

   Rank 3 is the game's own order. A hearthling whose effective ranks are all equal keeps the game's AI untouched, so a
   town where nobody sets a number behaves exactly as without this module (Alviun 2026-12-06: «det som är default idag
   ska korelieras med nya systemet så alla beter sig exakt som vanligt, vi bara möjliggör mer»).

   Storage, in fields the game and ACE never read (a save stays loadable without AOC):
     population faction _sv.aoc_work_ranks       { <order> = rank } for the town (absent = 3)
     population faction _sv.aoc_work_ranks_view  the player's view switch in the Citizens list
     stonehearth:work_order _sv.aoc_ranks        { <order> = rank } a hearthling's own ranks (absent = the town's)
   Both datastores are already traced by the Citizens list (citizens.js:16-32, :363-378), so the view sees changes
   without a new channel. Effective rank of an order: own, else the town's, else 3.
]]

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1533'))
local _installed = false
local _c = { town_sets = 0, own_sets = 0, view_sets = 0, refused = 0, applied = 0, copies = 0, faults = 0, delivered = 0 }
V.counters = _c
V._cell_active = false

V.ORDERS = { 'haul', 'mine', 'gather', 'build', 'job' }
V.IS_ORDER = { haul = true, mine = true, gather = true, build = true, job = true }
V.NORMAL, V.MIN, V.MAX = 3, 1, 5

-- listeners for a changed rank: fn(player_id, entity_or_nil) -- nil entity = the town's ranks changed
V._on_change = {}

local function _rank(v)
   v = tonumber(v)
   if v == nil then return nil end
   v = math.floor(v)
   if v < V.MIN or v > V.MAX then return nil end
   return v
end
V._rank = _rank

function V.population(player_id)
   return player_id and stonehearth.population:get_population(player_id) or nil
end

function V.town_ranks(player_id)
   local pop = V.population(player_id)
   local t = pop and pop._sv and pop._sv.aoc_work_ranks
   return type(t) == 'table' and t or nil
end

function V.view_on(player_id)
   local pop = V.population(player_id)
   return pop and pop._sv and pop._sv.aoc_work_ranks_view == true or false
end

function V.own_ranks(entity)
   local wo = entity and entity:is_valid() and entity:get_component('stonehearth:work_order')
   local t = wo and wo._sv and wo._sv.aoc_ranks
   return type(t) == 'table' and t or nil
end

-- the effective rank of every order for a hearthling: own, else the town's, else 3
function V.effective(entity, player_id)
   local own = V.own_ranks(entity) or {}
   local town = V.town_ranks(player_id or radiant.entities.get_player_id(entity)) or {}
   local out = {}
   for _, o in ipairs(V.ORDERS) do
      out[o] = _rank(own[o]) or _rank(town[o]) or V.NORMAL
   end
   return out
end

local function _notify(player_id, entity)
   for _, fn in pairs(V._on_change) do
      pcall(fn, player_id, entity)
   end
end

function V.set_town(player_id, order, rank)
   if not V.IS_ORDER[order] then _c.refused = _c.refused + 1; return false, 'unknown work order' end
   local pop = V.population(player_id)
   if not pop then _c.refused = _c.refused + 1; return false, 'no population' end
   rank = _rank(rank)
   local t = pop._sv.aoc_work_ranks or {}
   local new = (rank ~= nil and rank ~= V.NORMAL) and rank or nil
   if t[order] == new then return true end   -- unchanged: nothing to save or apply (Codex G-1421)
   t[order] = new
   pop._sv.aoc_work_ranks = next(t) and t or nil
   pop.__saved_variables:mark_changed()
   _c.town_sets = _c.town_sets + 1
   _notify(player_id, nil)
   return true
end

function V.set_own(player_id, entity, order, rank)
   if not V.IS_ORDER[order] then _c.refused = _c.refused + 1; return false, 'unknown work order' end
   if not (entity and entity:is_valid()) or radiant.entities.get_player_id(entity) ~= player_id then
      _c.refused = _c.refused + 1
      return false, 'not a citizen of this player'
   end
   local wo = entity:get_component('stonehearth:work_order')
   if not wo then _c.refused = _c.refused + 1; return false, 'no work orders' end
   rank = _rank(rank)
   local t = wo._sv.aoc_ranks or {}
   if t[order] == rank then return true end   -- unchanged: nothing to save or apply
   t[order] = rank
   wo._sv.aoc_ranks = next(t) and t or nil
   wo.__saved_variables:mark_changed()
   _c.own_sets = _c.own_sets + 1
   _notify(player_id, entity)
   return true
end

function V.reset_own(player_id, entity)
   if not (entity and entity:is_valid()) or radiant.entities.get_player_id(entity) ~= player_id then
      _c.refused = _c.refused + 1
      return false, 'not a citizen of this player'
   end
   local wo = entity:get_component('stonehearth:work_order')
   if wo and wo._sv.aoc_ranks ~= nil then
      wo._sv.aoc_ranks = nil
      wo.__saved_variables:mark_changed()
      _c.own_sets = _c.own_sets + 1
      _notify(player_id, entity)
   end
   return true
end

function V.set_view(player_id, on)
   local pop = V.population(player_id)
   if not pop then _c.refused = _c.refused + 1; return false, 'no population' end
   pop._sv.aoc_work_ranks_view = (on == true) or nil
   pop.__saved_variables:mark_changed()
   _c.view_sets = _c.view_sets + 1
   return true
end

-- ---- the AI ---------------------------------------------------------------------------------------------------------
-- A town task group gives each worker one action table (TaskGroup._task_group_action, task_group.lua:20-32); the engine
-- reads its priority once, from the instance the table's instantiate_action returns, when the action is added
-- (research/work_priority_engine_check_20261206.json). A hearthling whose present ranked work orders do not all carry
-- the same number gets, per ranked group, its own table under 'stonehearth:work' with the priority of its band: the
-- band of its rank, and inside it the group's place on today's scale, so equal numbers keep the game's order. Work in
-- simple labor (gather, mine, clearing) and ACE's restocking at the top level are placed on the work scale through
-- their dispatchers' ranges. The game's own TaskGroup methods (add_worker, remove_worker, _check_work_order, whatever
-- AOC layer runs them: V-310, V-591/V-060) do every add and remove: for the length of their call the group's
-- _task_group_action is the table that hearthling should get. Uniform ranks give the group's own table.
V.BANDS = { { 0.81, 1.00 }, { 0.61, 0.80 }, { 0.41, 0.60 }, { 0.21, 0.40 }, { 0.01, 0.20 } }
local _cur = setmetatable({}, { __mode = 'k' })      -- group -> { [entity id] = the table added to that hearthling's AI }
local _own = setmetatable({}, { __mode = 'k' })      -- group -> { [entity id] = that hearthling's own table }
local _swap = setmetatable({}, { __mode = 'k' })     -- group -> { depth, outer } while one of our calls swaps its table
local _labor = { 0, 0.15 }                           -- the simple-labor dispatcher's range (ACE; stock 0.08)
local _work = { 0.1, 0.2 }                           -- the work dispatcher's range at the top level

-- the dispatcher ranges read at install (tests set them to play both the game's and ACE's)
function V._set_dispatcher_ranges(labor, work)
   if labor then _labor = labor end
   if work then _work = work end
end

local function _range(p)
   if type(p) == 'number' then return p, p end
   if type(p) == 'table' and type(p[1]) == 'number' and type(p[2]) == 'number' then return p[1], p[2] end
   return nil
end
V._range = _range

-- the group's own table now: read fresh (another mod may replace it later), except while one of our own calls has it
-- swapped, when the table from before the outermost swap is the group's (Codex G-1421)
local function _group_action(G)
   local s = _swap[G]
   if s then return s.outer end
   return rawget(G, '_task_group_action')
end

-- the group's place on the work scale today (0..1), or nil when it is not ranked
function V.global_range(G)
   local cls = G._task_group_class
   local tag = G._work_order_tag
   if not (cls and V.IS_ORDER[tag]) then return nil end
   local lo, hi = _range(cls.priority)
   if lo == nil then return nil end
   if cls.does == 'stonehearth:work' then return lo, hi end
   if cls.does == 'stonehearth:simple_labor' then
      return _labor[1] + (_labor[2] - _labor[1]) * lo, _labor[1] + (_labor[2] - _labor[1]) * hi
   end
   if cls.does == 'stonehearth:top' then
      local function f(x) return math.max(0, math.min(1, (x - _work[1]) / (_work[2] - _work[1]))) end
      return f(lo), f(hi)
   end
   return nil
end

function V.band_priority(rank, lo, hi)
   local b = V.BANDS[rank] or V.BANDS[V.NORMAL]
   local w = b[2] - b[1]
   return { b[1] + w * lo, b[1] + w * hi }
end

local function _town_groups(entity)
   local town = stonehearth.town:get_town(radiant.entities.get_player_id(entity))
   return town and rawget(town, '_task_groups') or nil
end

-- whether a hearthling's present ranked work orders (plus one about to be added) carry different numbers
function V.customized(entity, extra_tag)
   local groups = _town_groups(entity)
   if not groups then return false end
   local eff = V.effective(entity)
   local id = entity:get_id()
   local seen
   local function note(tag)
      local r = eff[tag]
      if r == nil then return false end
      if seen == nil then seen = r; return false end
      return r ~= seen
   end
   if extra_tag and V.IS_ORDER[extra_tag] and note(extra_tag) then return true end
   for _, G in pairs(groups) do
      if G._workers and G._workers[id] and not (G._disabled_workers and G._disabled_workers[id]) and V.global_range(G) then
         if note(G._work_order_tag) then return true end
      end
   end
   return false
end

-- the table a hearthling should get from a ranked group: the group's own, or its own copy at its band
function V.wanted(G, entity, customized)
   local A = _group_action(G)
   if not customized then return A end
   local lo, hi = V.global_range(G)
   if lo == nil then return A end
   local rank = V.effective(entity)[G._work_order_tag] or V.NORMAL
   local p = V.band_priority(rank, lo, hi)
   local per = _own[G]
   if not per then per = {}; _own[G] = per end
   local id = entity:get_id()
   local c = per[id]
   if not c or c._base ~= A then
      c = { name = A.name, does = 'stonehearth:work', args = A.args, sunk_cost_boost = A.sunk_cost_boost, _aoc_v1533_own = true,
            _base = A }
      c.instantiate_action = function(_, ent, debug_route, parent_node)
         local inst = A.instantiate_action(A, ent, debug_route, parent_node)
         inst.priority = c.priority
         inst.does = c.does
         return inst
      end
      per[id] = c
      _c.copies = _c.copies + 1
   end
   -- a band of zero width is a fixed priority: the game's TaskGroupAction sets a utility only for a range
   -- (task_group_action.lua:84-91,232-235), and the engine refuses it for a range of zero width ("Tried to call
   -- SetUtility() on an action with HasDynamicUtility() == false", thousands of log lines per ranked town). That is
   -- every group with a fixed priority, and without ACE every group under the game's fixed simple-labor dispatcher
   -- (0.08), whose whole branch competes at one value in the game too.
   if type(G._task_group_class.priority) ~= 'table' or p[2] - p[1] < 1e-9 then
      c.priority = p[1]
      c._key = string.format('%.4f', p[1])
   else
      c.priority = p
      c._key = string.format('%.4f,%.4f', p[1], p[2])
   end
   return c
end

local function _cur_of(G, id)
   local t = _cur[G]
   return t and t[id] or nil
end
local function _set_cur(G, id, c)
   local t = _cur[G]
   if not t then t = {}; _cur[G] = t end
   t[id] = c
end

local function _pack(...) return { n = select('#', ...), ... } end
-- run one of the game's TaskGroup methods with the group's action table swapped for the length of the call
local function _with(G, ctor, fn, ...)
   local before = rawget(G, '_task_group_action')
   local s = _swap[G]
   if not s then s = { depth = 0, outer = before }; _swap[G] = s end
   s.depth = s.depth + 1
   G._task_group_action = ctor
   local r = _pack(pcall(fn, ...))
   G._task_group_action = before
   s.depth = s.depth - 1
   if s.depth == 0 then _swap[G] = nil end
   if not r[1] then error(r[2], 0) end
   return unpack(r, 2, r.n)
end

-- re-applies wait in one queue, at most PER_LOOP hearthlings per game loop, each with its ranks as they are then (a
-- town-wide change spreads over a few loops instead of every citizen re-thinking in one; Codex G-1421)
V.PER_LOOP = 4
-- explicit head and tail: the drained front slots are nil, so the length operator is no end marker (Codex G-1422)
local _pending, _queue, _head, _tail, _armed = {}, {}, 1, 0, false
local _arm
local function _drain()
   _armed = false
   local n = 0
   while n < V.PER_LOOP and _head <= _tail do
      local id = _queue[_head]
      _queue[_head] = nil
      _head = _head + 1
      local e = _pending[id]
      _pending[id] = nil
      if e and e:is_valid() then
         n = n + 1
         local ok = pcall(V.reapply, e)
         if not ok then _c.faults = _c.faults + 1 end
      end
   end
   if _head > _tail then _queue, _head, _tail = {}, 1, 0 else _arm() end
end
_arm = function()
   if _armed then return end
   _armed = true
   radiant.on_game_loop_once('aoc v1533 reapply', _drain)
end
function V.schedule(entity)
   if V.off or not (entity and entity:is_valid()) then return end
   local id = entity:get_id()
   if _pending[id] then _pending[id] = entity; return end
   _pending[id] = entity
   _tail = _tail + 1
   _queue[_tail] = id
   _arm()
end
V.queued = function() return _tail - _head + 1 end
V.pending_count = function() local k = 0; for _ in pairs(_pending) do k = k + 1 end; return k end
-- a hearthling's cached own copy for a group (tests and diagnostics)
V._own_of = function(G, id) local per = _own[G]; return per and per[id] or nil end

-- bring every ranked group of one hearthling to the table it should have; only differences are removed and added
function V.reapply(entity)
   if V.off then return end
   local groups = _town_groups(entity)
   if not groups then return end
   local ai = entity:get_component('stonehearth:ai')
   if not ai then return end
   local id = entity:get_id()
   local cust = V.customized(entity)
   for _, G in pairs(groups) do
      if G._workers and G._workers[id] and not (G._disabled_workers and G._disabled_workers[id]) and V.global_range(G) then
         local A = _group_action(G)
         local rec = _cur_of(G, id)
         local cur = rec or A
         local want = V.wanted(G, entity, cust)
         -- a hearthling on a game table that should stay on one keeps whatever the game gave it
         local own_now = rec ~= nil and rec._aoc_v1533_own == true
         if (want ~= A or own_now) and (want ~= cur or (want ~= A and want._applied ~= want._key)) then
            ai:remove_custom_action(cur)
            ai:add_custom_action(want)
            _set_cur(G, id, want)
            if want ~= A then want._applied = want._key end
            _c.applied = _c.applied + 1
            if want ~= A and not V._cell_active and _c.delivered == 0 then
               _c.delivered = 1
               log:always('V1533 DELIVERED #1 a hearthling with unequal work priorities took its own order of work')
            end
         end
      end
   end
end

-- how many of a hearthling's groups hold its own table right now (cells and diagnostics)
function V.own_count(entity)
   local id = entity and entity:get_id()
   local n = 0
   for _, t in pairs(_cur) do if t[id] and t[id]._aoc_v1533_own then n = n + 1 end end
   return n
end

function V._wrap_task_group(TG)
   if rawget(TG, '_aoc_v1533') then error('already patched', 0) end
   for _, k in ipairs({ 'add_worker', 'remove_worker', '_check_work_order' }) do
      if type(TG[k]) ~= 'function' then error('TaskGroup.' .. k .. ' missing', 0) end
   end
   local old_add, old_remove, old_check = TG.add_worker, TG.remove_worker, TG._check_work_order
   TG.add_worker = function(self, worker)
      if not (V.global_range(self) and worker and worker:is_valid()) or (self._workers and self._workers[worker:get_id()]) then
         return old_add(self, worker)
      end
      local id = worker:get_id()
      local A = _group_action(self)
      local want = V.wanted(self, worker, V.customized(worker, self._work_order_tag))
      _set_cur(self, id, want)
      local r = _pack(_with(self, want, old_add, self, worker))
      if self._disabled_workers and self._disabled_workers[id] then _set_cur(self, id, nil)
      elseif want ~= A then want._applied = want._key end
      V.schedule(worker)
      return unpack(r, 1, r.n)
   end
   TG.remove_worker = function(self, worker)
      if not (V.global_range(self) and worker and worker:is_valid()) then return old_remove(self, worker) end
      local id = worker:get_id()
      local cur = _cur_of(self, id) or _group_action(self)
      _set_cur(self, id, nil)
      local r = _pack(_with(self, cur, old_remove, self, worker))
      local per = _own[self]
      if per then per[id] = nil end   -- the worker left: its own copy goes too (Codex G-1421)
      V.schedule(worker)
      return unpack(r, 1, r.n)
   end
   TG._check_work_order = function(self, worker)
      if not (V.global_range(self) and worker and worker:is_valid() and self._workers and self._workers[worker:get_id()]) then
         return old_check(self, worker)
      end
      local id = worker:get_id()
      local A = _group_action(self)
      local enabled = not (self._disabled_workers and self._disabled_workers[id])
      -- enabled now: the game may remove what is there; disabled now: it may add what should be there
      local use = enabled and (_cur_of(self, id) or A) or V.wanted(self, worker, V.customized(worker, self._work_order_tag))
      local r = _pack(_with(self, use, old_check, self, worker))
      if self._disabled_workers and self._disabled_workers[id] then
         _set_cur(self, id, nil)
      else
         _set_cur(self, id, use)
         if use ~= A then use._applied = use._key end
      end
      V.schedule(worker)
      return unpack(r, 1, r.n)
   end
   TG._aoc_v1533 = true
end

local function _all_citizens(fn)
   for _, pop in pairs(stonehearth.population:get_all_populations() or {}) do
      local cits = pop.get_citizens and pop:get_citizens()
      if cits then for _, c in cits:each() do fn(c) end end
   end
end

function V._on_change_ai(player_id, entity)
   if entity then V.schedule(entity); return end
   local pop = V.population(player_id)
   local cits = pop and pop:get_citizens()
   if cits then for _, c in cits:each() do V.schedule(c) end end
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1533_fix', true) == false then
      V.off = true
      log:always('PATCH v1533_fix SKIPPED (kill switch mods.aoc.v1533_fix=false)')
      return
   end
   local ok, err = pcall(function()
      local L = radiant.mods.require('stonehearth.ai.actions.dispatchers.human_simple_labor_dispatcher_action')
      local lo, hi = _range(L and L.priority)
      if lo then _labor = { lo, hi } end
      local W = radiant.mods.require('stonehearth.ai.actions.dispatchers.human_work_dispatcher_action')
      local wlo, whi = _range(W and W.priority)
      if wlo and whi > wlo then _work = { wlo, whi } end
      V._wrap_task_group(radiant.mods.require('stonehearth.services.server.tasks.task_group'))
   end)
   if not ok then
      V.off = true
      log:always('PATCH v1533_fix SKIPPED (%s)', tostring(err))
      return
   end
   V._on_change.ai = V._on_change_ai
   radiant.events.listen_once(radiant, 'radiant:game_loaded', function() _all_citizens(V.schedule) end)
   pcall(function() require('lib.perf_counters').register('v1533', _c) end)
   log:always('PATCH v1533_fix INSTALLED (work priorities: ranks per town and per hearthling, 3 = the game\'s order; '
      .. 'simple labor %.2f-%.2f, work dispatcher %.2f-%.2f)', _labor[1], _labor[2], _work[1], _work[2])
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 4e1aba48
