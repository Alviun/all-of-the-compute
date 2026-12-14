--[[
   V-485 hand-off census for the cell (harness only). Not in the install lists and without a gate of its own: the
   cell drives v485_start / v485_state / v485_stop (aoc:drive_v1960, behind mods.aoc.drive_rpc) arm it, read it and
   take it away again. Nothing here runs in ordinary play and nothing is repaired: V-485 has no fix.

   Finding: a crafter who collects several ingredients from ONE container gets one `collect_ingredient` task per
   ingredient unit (ACE ace_collect_ingredients_orchestrator.lua:116-168: create, wait, destroy, create the next).
   Between two of them the crafter has no crafting task. The player saw the crafter walk off and come back.

   What is measured, per crafter, on the three Task slots every task goes through (task.lua __action_try_start
   290-328, __action_completed 330-337, __action_stopped 347-371; whatever body is live is called exactly once with
   the same arguments and results):
     - a collect_ingredient action stops: time, place, whether it completed, whether it was the order's last unit;
     - the FIRST task of any activity the same crafter then starts successfully closes that hand-off: its
       activity, the game and real time in between, and how far the crafter got from the place of the stop while
       no task ran (sampled every game loop, with the AI's status keys seen meanwhile).
   A hand-off counts for the staged container when the pick-up before it and the pick-up after it both happened at
   that container. The 500 ms status probe of craftgap_diag is not used here.

   Fixture (v485_start): next to the village carpenter's workbench one container (a stockpile, a crate or ACE's
   embark wagon) with oak logs, and one `make` order for the wood-only carpenter recipe with the most units, moved
   to the head of the order list.
]]

local M = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v485'))

M.ACTIVITY = 'stonehearth:collect_ingredient'
M.NEAR = 3        -- a stop this close to the container's footprint is a pick-up from it
M.WALK_OFF = 2    -- further than this from the place of the stop, with no task running, is the player's pattern
M.ROW_CAP = 30
M.PLAYER = 'player_1'
M.LOG = 'stonehearth:resources:wood:oak_log'
M.CONTAINERS = {
   stockpile = { w = 4, h = 3 },
   crate = { uri = 'stonehearth:containers:large_crate', w = 5, h = 5 },
   wagon = { uri = 'stonehearth_ace:containers:embark_wagon', w = 7, h = 7 },
}

local S = nil   -- the armed census; nil when it is not armed

local function _pack(...)
   return { n = select('#', ...), ... }
end

local function _now()
   local rt, gt = 0, 0
   pcall(function() rt = radiant.get_realtime() * 1000 end)
   pcall(function() gt = radiant.gamestate.now() end)
   return rt, gt
end

local function _pos(e)
   local ok, p = pcall(function() return radiant.entities.get_world_grid_location(e) end)
   return ok and p or nil
end

local function _dist(a, b)
   if not a or not b then return -1 end
   local dx, dy, dz = a.x - b.x, a.y - b.y, a.z - b.z
   return math.sqrt(dx * dx + dy * dy + dz * dz)
end

-- distance from p to the staged container's footprint (0 inside it); -1 without a fixture or a place
local function _to_fixture(p)
   local fx = S and S.fixture
   if not fx or not fx.lo or not p then return -1 end
   local dx = math.max(0, fx.lo.x - p.x, p.x - fx.hi.x)
   local dz = math.max(0, fx.lo.z - p.z, p.z - fx.hi.z)
   return math.sqrt(dx * dx + dz * dz)
end

local function _short(key)
   return (tostring(key or ''):gsub('^stonehearth:ai%.actions%.status_text%.', ''))
end

local function _median(t)
   if #t == 0 then return -1 end
   local s = {}
   for i, v in ipairs(t) do s[i] = v end
   table.sort(s)
   return s[math.floor((#s + 1) / 2)]
end

-- The hand-off is complete once the next pick-up's place is known (the same crafter's next collect stop) or the
-- crafter started something else.
local function _settle(h, next_stop)
   local c = S.c
   if not (h.completed and not h.last) then return end   -- only between two units of one order
   c.handoffs = c.handoffs + 1
   local same = h.at_fixture and h.next_collect and next_stop ~= nil and next_stop.completed and next_stop.at_fixture
   local other = h.at_fixture and not h.next_collect
   if not (same or other) then return end
   -- both pick-ups at the container, or the crafter left the container's ingredient run for another task
   c.same = c.same + 1
   S.workers[h.worker] = true
   if h.next_collect then c.same_next_collect = c.same_next_collect + 1 else c.same_other_task = c.same_other_task + 1 end
   if h.excursion > M.WALK_OFF then c.same_walk_off = c.same_walk_off + 1 end
   if h.excursion > c.same_max_excursion then c.same_max_excursion = h.excursion end
   S.gaps[#S.gaps + 1] = h.gap_game
end

local function _on_stop(task, action)
   if rawget(task, '_activity') ~= M.ACTIVITY then return end
   local e = action:get_entity()
   local id = e:get_id()
   local rt, gt = _now()
   local p = _pos(e)
   local last = false
   local args = rawget(task, '_args')
   if type(args) == 'table' and type(args.ingredient_list) == 'table' and type(args.ingredient_list.completed) == 'function' then
      last = args.ingredient_list:completed() == true
   end
   local rec = { worker = id, entity = e, rt = rt, gt = gt, pos = p, completed = S.done[action] == true, last = last,
                 task_id = rawget(task, '_id'), max_dist = 0, seen = {}, seen_n = 0, trail = '', at_fixture = false }
   local d = _to_fixture(p)
   rec.at_fixture = d >= 0 and d <= M.NEAR
   S.done[action] = nil
   S.c.stops = S.c.stops + 1
   if rec.completed then S.c.completed = S.c.completed + 1 else S.c.interrupted = S.c.interrupted + 1 end
   local pending = S.pending[id]
   if pending then
      S.pending[id] = nil
      _settle(pending, rec)
   end
   S.open[id] = rec
end

local function _on_start(task, action)
   local e = action:get_entity()
   local id = e:get_id()
   local rec = S.open[id]
   if not rec then return end
   S.open[id] = nil
   local rt, gt = _now()
   local moved = _dist(_pos(e), rec.pos)
   local activity = tostring(rawget(task, '_activity'))
   local h = { worker = id, completed = rec.completed, last = rec.last, at_fixture = rec.at_fixture, next_activity = activity,
               next_collect = activity == M.ACTIVITY, gap_game = gt - rec.gt, gap_rt = rt - rec.rt, moved = moved,
               excursion = math.max(rec.max_dist, moved), trail = rec.trail }
   S.c.bound = S.c.bound + 1
   if not h.next_collect then S.c.bound_other = S.c.bound_other + 1 end
   if S.rows < M.ROW_CAP then
      S.rows = S.rows + 1
      log:always('V485 HANDOFF #%d worker=%d completed=%d last=%d at_container=%d next=%s gap_game_ms=%d gap_rt_ms=%d moved=%.1f excursion=%.1f seen=[%s]',
         S.c.bound, id, h.completed and 1 or 0, h.last and 1 or 0, h.at_fixture and 1 or 0, activity, h.gap_game, h.gap_rt, moved, h.excursion, h.trail)
   end
   if h.next_collect then
      S.pending[id] = h          -- settled at this collect's own stop, where its pick-up place is known
   else
      _settle(h, nil)
   end
end

-- every game loop, for the crafters between two tasks: how far from the place of the stop, and what the AI says
local function _tick()
   if not S then return end
   for _, rec in pairs(S.open) do
      pcall(function()
         local d = _dist(_pos(rec.entity), rec.pos)
         if d > rec.max_dist then rec.max_dist = d end
         local ai = rec.entity:get_component('stonehearth:ai')
         local key = _short(ai and ai:get_status_text_key())
         if not rec.seen[key] and rec.seen_n < 4 then
            rec.seen[key] = true
            rec.seen_n = rec.seen_n + 1
            rec.trail = rec.trail == '' and key or (rec.trail .. '>' .. key)
         end
      end)
   end
end
M._tick = _tick

local function _observe(fn, task, action)
   local ok = pcall(fn, task, action)
   if not ok and S then S.c.err = S.c.err + 1 end
end

-- Observers on the three Task slots. Each calls the body it found exactly once; armed or not, arguments and results
-- pass through unchanged.
function M.arm(Task)
   assert(S == nil, 'the census is already armed')
   Task = Task or radiant.mods.require('stonehearth.services.server.tasks.task')
   assert(type(Task) == 'table', 'Task class missing')
   local o_start, o_done, o_stop = Task.__action_try_start, Task.__action_completed, Task.__action_stopped
   assert(type(o_start) == 'function' and type(o_done) == 'function' and type(o_stop) == 'function', 'a Task slot is missing')
   local mine = {}
   mine.start = function(self, action, worker, ...)
      local r = _pack(o_start(self, action, worker, ...))
      if S and r[1] == true then _observe(_on_start, self, action) end
      return unpack(r, 1, r.n)
   end
   mine.done = function(self, action, ...)
      if S and rawget(self, '_activity') == M.ACTIVITY then S.done[action] = true end
      return o_done(self, action, ...)
   end
   mine.stop = function(self, action, worker, ...)
      -- before the body: it may complete the task and let the orchestrator make the next one
      if S then _observe(_on_stop, self, action) end
      return o_stop(self, action, worker, ...)
   end
   S = { Task = Task, old = { start = o_start, done = o_done, stop = o_stop }, mine = mine,
         had = { start = rawget(Task, '__action_try_start'), done = rawget(Task, '__action_completed'), stop = rawget(Task, '__action_stopped') },
         open = {}, pending = {}, done = setmetatable({}, { __mode = 'k' }), workers = {}, gaps = {}, rows = 0,
         c = { stops = 0, completed = 0, interrupted = 0, bound = 0, bound_other = 0, handoffs = 0, same = 0, same_next_collect = 0,
               same_other_task = 0, same_walk_off = 0, same_max_excursion = 0, err = 0 } }
   Task.__action_try_start, Task.__action_completed, Task.__action_stopped = mine.start, mine.done, mine.stop
   local okl, l = pcall(function() return radiant.events.listen(radiant, 'radiant:gameloop', _tick) end)
   S.listener = okl and l or nil
   return S
end

-- Puts back exactly what each slot held, when the observer is still what the slot holds. Returns the number of
-- slots put back (3 when nothing wrapped it meanwhile); an observer left in place is inert once S is nil.
function M.disarm()
   if not S then return 0 end
   local Task, n = S.Task, 0
   local slots = { { '__action_try_start', 'start' }, { '__action_completed', 'done' }, { '__action_stopped', 'stop' } }
   for _, s in ipairs(slots) do
      if Task[s[1]] == S.mine[s[2]] then
         rawset(Task, s[1], S.had[s[2]])
         n = n + 1
      end
   end
   if S.listener then pcall(function() S.listener:destroy() end) end
   S = nil
   return n
end

function M.armed()
   return S ~= nil
end

-- ---- fixture ---------------------------------------------------------------------------------------------------------
local function _carpenters()
   local list = {}
   local town = stonehearth.town:get_town(M.PLAYER)
   for _, citizen in town:get_citizens():each() do
      if citizen and citizen:is_valid() then
         local job = citizen:get_component('stonehearth:job')
         if job and job:get_job_uri() == 'stonehearth:jobs:carpenter' and citizen:get_component('stonehearth:crafter') then
            list[#list + 1] = citizen
         end
      end
   end
   return list
end

local function _workbench()
   for _, entity in pairs(_radiant.sim.get_all_entities()) do
      if entity and entity:is_valid() and entity:get_uri() == 'stonehearth:carpenter:workbench'
         and radiant.entities.get_world_grid_location(entity) then
         return entity
      end
   end
   return nil
end

-- A w x h block of level ground with nothing on it, searched outwards from o.
local function _free_block(o, w, h)
   local Point3, Cube3 = _radiant.csg.Point3, _radiant.csg.Cube3
   local root_id = radiant.entities.get_root_entity():get_id()
   for r = 3, 24 do
      for dx = -r, r do
         for dz = -r, r do
            if math.max(math.abs(dx), math.abs(dz)) == r then
               local ok, base = pcall(function()
                  local b = radiant.terrain.get_point_on_terrain(Point3(o.x + dx, o.y, o.z + dz))
                  if not b then return nil end
                  for i = 0, w - 1, math.max(1, w - 1) do
                     for j = 0, h - 1, math.max(1, h - 1) do
                        local p = radiant.terrain.get_point_on_terrain(Point3(b.x + i, b.y, b.z + j))
                        if not p or p.y ~= b.y then return nil end
                     end
                  end
                  local found = radiant.terrain.get_entities_in_cube(Cube3(Point3(b.x, b.y, b.z), Point3(b.x + w, b.y + 1, b.z + h)))
                  for _, e in pairs(found) do
                     if e and e:is_valid() and e:get_id() ~= root_id then return nil end
                  end
                  return b
               end)
               if ok and base then return base end
            end
         end
      end
   end
   return nil
end

-- the wood-only recipe the carpenter may make now with the most ingredient units (two at least)
local function _recipe(ji, level)
   local best, best_units
   for _, cat in pairs(ji:get_recipe_list() or {}) do
      for _, r in pairs(cat.recipes or {}) do
         local rr = r.recipe or r
         local ok = type(rr.produces) == 'table' and rr.produces[1] and (rr.level_requirement or 0) <= level
            and type(rr.ingredients) == 'table' and #rr.ingredients > 0 and not rr.manual_unlock and not rr.is_auto_craft
         local units = 0
         for _, ing in ipairs(rr.ingredients or {}) do
            if ing.material ~= 'wood resource' then ok = false end
            units = units + (tonumber(ing.count) or 0)
         end
         if ok and units >= 2 and units <= 6 then
            if not best or units > best_units or (units == best_units and tostring(rr.recipe_name) < tostring(best.recipe_name)) then
               best, best_units = rr, units
            end
         end
      end
   end
   return best, best_units
end

local function _log_item()
   local e = radiant.entities.create_entity(M.LOG, { owner = M.PLAYER })
   local forms = e:get_component('stonehearth:entity_forms')
   return forms and forms:get_iconic_entity() or e
end

function M.start(arg)
   arg = type(arg) == 'table' and arg or {}
   local kind = tostring(arg.container or 'stockpile')
   local spec = M.CONTAINERS[kind]
   assert(spec, 'unknown container ' .. kind)
   assert(S == nil, 'a V-485 run is already armed; v485_stop first')
   local out = { container = kind, armed_n = 0, crafters_n = 0, bench_n = 0, logs_n = 0, units = 0, order_n = 0, head_n = 0, bench_dist = -1 }
   M.arm()
   out.armed_n = 1
   local fx = { kind = kind, logs = {} }
   S.fixture = fx
   local ok, err = pcall(function()
      local Point3 = _radiant.csg.Point3
      local inv = stonehearth.inventory:get_inventory(M.PLAYER)
      local crafters = _carpenters()
      out.crafters_n = #crafters
      assert(#crafters > 0, 'no carpenter in the town')
      local bench = _workbench()
      assert(bench, 'no placed carpenter workbench')
      out.bench_n = 1
      local at = radiant.entities.get_world_grid_location(bench)
      local base = _free_block(at, spec.w, spec.h)
      assert(base, 'no free level block near the workbench')
      local want = tonumber(arg.logs) or 12
      if kind == 'stockpile' then
         fx.entity = inv:create_stockpile(base, { x = spec.w, y = spec.h })
         fx.lo, fx.hi = Point3(base.x, base.y, base.z), Point3(base.x + spec.w - 1, base.y, base.z + spec.h - 1)
         for i = 0, math.min(want, spec.w * spec.h) - 1 do
            local w = _log_item()
            fx.logs[#fx.logs + 1] = w
            radiant.terrain.place_entity_at_exact_location(w, Point3(base.x + (i % spec.w), base.y, base.z + math.floor(i / spec.w)))
         end
      else
         local centre = Point3(base.x + math.floor(spec.w / 2), base.y, base.z + math.floor(spec.h / 2))
         fx.entity = radiant.entities.create_entity(spec.uri, { owner = M.PLAYER })
         radiant.terrain.place_entity(fx.entity, centre, { force_iconic = false })
         local half = math.floor(spec.w / 2) - 1
         fx.lo, fx.hi = Point3(centre.x - half, centre.y, centre.z - half), Point3(centre.x + half, centre.y, centre.z + half)
         local storage = fx.entity:get_component('stonehearth:storage')
         assert(storage, kind .. ' has no storage component')
         for _ = 1, want do
            local w = _log_item()
            fx.logs[#fx.logs + 1] = w
            if not storage:add_item(w) then break end
         end
      end
      for _, w in ipairs(fx.logs) do
         if w:is_valid() and inv:container_for(w) == fx.entity then out.logs_n = out.logs_n + 1 end
      end
      out.bench_dist = math.floor(_dist(at, fx.lo) + 0.5)
      local ji = stonehearth.job:get_job_info(M.PLAYER, 'stonehearth:jobs:carpenter')
      local level = crafters[1]:get_component('stonehearth:job'):get_current_job_level()
      local recipe, units = _recipe(ji, tonumber(level) or 0)
      assert(recipe, 'no wood-only carpenter recipe with two to six units at job level ' .. tostring(level))
      out.units, out.recipe = units, tostring(recipe.recipe_name)
      local ol = ji:get_order_list()
      local order = ol:add_order(M.PLAYER, recipe, { type = 'make', amount = tonumber(arg.orders) or 6 })
      assert(type(order) == 'table' or type(order) == 'userdata', 'add_order gave no order')
      fx.order_list, fx.order_id = ol, order:get_id()
      out.order_n = 1
      pcall(function() ol:change_order_position(1, fx.order_id) end)
      local i = ol:find_index_of(fx.order_id)
      out.head_n = i == 1 and 1 or 0
   end)
   if not ok then out.err = tostring(err):gsub('[\r\n]+', ' '):sub(-200) end
   log:always('V485 START container=%s armed=%d crafters=%d logs=%d units=%d recipe=%s order=%d head=%d bench_dist=%d err=[%s]',
      kind, out.armed_n, out.crafters_n, out.logs_n, out.units, tostring(out.recipe), out.order_n, out.head_n, out.bench_dist, tostring(out.err or ''))
   return out
end

function M.state()
   if not S then return { armed_n = 0 } end
   local c = S.c
   local out = { armed_n = 1, container = S.fixture and S.fixture.kind or '' }
   for k, v in pairs(c) do out[k] = v end
   out.same_max_excursion = math.floor(c.same_max_excursion * 10 + 0.5) / 10
   out.workers = 0
   for _ in pairs(S.workers) do out.workers = out.workers + 1 end
   out.open = 0
   for _ in pairs(S.open) do out.open = out.open + 1 end
   out.gap_median = _median(S.gaps)
   out.gap_max = -1
   for _, g in ipairs(S.gaps) do if g > out.gap_max then out.gap_max = g end end
   out.logs_left = 0
   local fx = S.fixture
   if fx then
      for _, w in ipairs(fx.logs) do
         if w:is_valid() then out.logs_left = out.logs_left + 1 end
      end
   end
   return out
end

function M.stop()
   local out = M.state()
   local fx = S and S.fixture
   out.removed_n, out.held_n, out.left_n = 0, 0, 0
   if fx then
      -- the order goes the way a player deletes it; a log the crafter already took stays his (the craft uses it up)
      pcall(function() if fx.order_list and fx.order_id then fx.order_list:remove_order(fx.order_id) end end)
      local inv = stonehearth.inventory:get_inventory(M.PLAYER)
      for _, w in ipairs(fx.logs) do
         pcall(function()
            if w:is_valid() and fx.entity and inv:container_for(w) == fx.entity then radiant.entities.destroy_entity(w) end
         end)
      end
      pcall(function() if fx.entity and fx.entity:is_valid() then radiant.entities.destroy_entity(fx.entity) end end)
      for _, w in ipairs(fx.logs) do
         if w:is_valid() then out.held_n = out.held_n + 1 else out.removed_n = out.removed_n + 1 end
      end
      if fx.entity and fx.entity:is_valid() then out.left_n = 1 end
   end
   out.restored = M.disarm()
   out.armed_after_n = S and 1 or 0
   log:always('V485 STOP container=%s same=%d next_collect=%d other_task=%d walk_off=%d max_excursion=%.1f gap_median=%d gap_max=%d handoffs=%d completed=%d interrupted=%d workers=%d restored=%d left=%d err=%d',
      tostring(out.container), out.same or 0, out.same_next_collect or 0, out.same_other_task or 0, out.same_walk_off or 0,
      out.same_max_excursion or 0, out.gap_median or -1, out.gap_max or -1, out.handoffs or 0, out.completed or 0, out.interrupted or 0,
      out.workers or 0, out.restored, out.left_n, out.err or 0)
   return out
end

return M
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file cae2d6c8
