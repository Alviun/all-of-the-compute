--[[
   V-1107 A started hauling trip is finished before an errand of the other kind takes the hearthling (Alviun 2026-11-11:
   "ja om inget annat förstörs eller försämras"). PARKED, default off (CR-343); mods.aoc.v1107_fix=true opts in.
   Server, MPGate first, ACE only.

   Why parked (Sumter stress-test save, four twelve-minute windows with the rule against four without, c356-c364):
   give-ups fell from 45 to 24 a window (ranges apart), but the blocks walked on unfinished errands only from 21.1 to
   18.4 % (ranges overlap), and the input-bin errands finished fell from 30 to 25 a window, their items from 77 to 65
   (ranges overlap; the direction this rule's mechanism predicts, since the game ranks input bins above storage on
   purpose: restock_task_group.lua priorities {0.5, 1} against {0, 0.8}). The condition was that nothing else gets
   worse. Most of the unfinished walking that is left has other causes: errands cancelled by a storage that filled
   while the hauler was under way, and crafters called to their own work.

   Measured (Sumter stress-test save, speed 1, c356-c358, CR-342): 20-24 % of the blocks walked on hauling errands went
   to errands that were not finished. A hearthling has two ExecuteRestockErrand actions, one per restock director
   (RESTOCK: storage; INPUT_BIN: the crafters' input bins), each with priority {0, 1} and the errand's rating as its
   utility (execute_restock_errand_action.lua:9, :126). A better rated errand of the other director therefore takes a
   hearthling that is already running one: of 20 errands started within 5 s of a given-up one, 16 were the other
   director's, and all 7 after a walk of 50 blocks or more. Items already in the backpack are then dropped on the ground
   when the next errand starts (drop_backpack_contents_on_ground) and need a new errand.

   The rule: while a hearthling runs a started errand of one director (the director still lists it with this executor
   and no lease), its action of the other director takes no errand to consider: _try_take_errand answers false, as it
   does when no errand fits, so that action keeps listening for errand_available and holds no lease and no consider
   timeout (a held-back think output would let the consider timeout fail the errand, :106-110). When the running errand
   stops -- finished, cancelled or given up -- the waiting action is asked again at the next game loop.

   Only while the trip moves: a running errand can stand still (a step that waits), and in stock the other kind's errand
   taking the hearthling is what ends such a stand (c359, the first form: two workers stood about five minutes under
   'restock' where they slept in the control). A trip whose hearthling has not moved 2 blocks for STALL_MS game
   milliseconds therefore no longer keeps the other kind away.

   Not changed: which errand an idle hearthling takes, the errand's own steps, and what else may interrupt a hauler (a
   need, its own craft, combat). An errand of the other kind waits for at most the rest of one moving trip.

   Seam: pass-through wrappers on the live ExecuteRestockErrand _try_take_errand, start and stop, installed last (R275,
   V-564 and V-852 pin and wrap the same class before it). No body is replaced.
]]

local MPGate = require 'lib.mp_gate'

local V1107 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1107'))
local _installed = false
local _on = false
local _c = { takes = 0, blocked = 0, stalled = 0, woken = 0, took_after_wake = 0, started = 0, stale = 0, mp = 0, err = 0, delivered = 0 }
V1107.counters = _c
V1107._cell_active = false
V1107.WAKE_MS = 1
-- game milliseconds a trip may stand still and still keep the other kind away: ten game minutes, about five seconds
-- at normal speed; a pickup or a drop-off takes one or two
V1107.STALL_MS = 600000

local _running = {}   -- entity id -> { d = director, id = errand id, x, z, t }: its started errand and where it last moved
local _blocked = {}   -- entity id -> { [action instance] = { ai, entity, director, player } } (weak keys)
local _wake_pending = {}

-- whether the entity is running a started errand of a director other than d
local function _busy_elsewhere(entity, d)
   local id = entity:get_id()
   local run = _running[id]
   if not run then return false end
   local e = run.d._errands and run.d._errands[run.id]
   if not (e and e.executor == entity and e.lease_expiry == nil) then
      -- the errand ended without this module seeing its stop
      _running[id] = nil
      _c.stale = _c.stale + 1
      return false
   end
   if run.d == d then return false end
   -- only while the trip moves
   local loc = radiant.entities.get_world_grid_location(entity)
   local now = radiant.gamestate.now()
   if loc then
      if not run.x or math.abs(loc.x - run.x) + math.abs(loc.z - run.z) >= 2 then
         run.x, run.z, run.t = loc.x, loc.z, now
      elseif now - run.t > V1107.STALL_MS then
         _c.stalled = _c.stalled + 1
         return false
      end
   end
   return true
end

local function _wake(id)
   local waiting = _blocked[id]
   if not waiting or next(waiting) == nil or _wake_pending[id] then return end
   _wake_pending[id] = true
   radiant.set_realtime_timer('aoc v1107 ask the waiting haul action again', V1107.WAKE_MS, function()
      _wake_pending[id] = nil
      local list = {}
      for inst, w in pairs(waiting) do list[#list + 1] = { inst, w } end
      for _, iw in ipairs(list) do
         local inst, w = iw[1], iw[2]
         waiting[inst] = nil
         -- still waiting for an errand (stock destroys the listener when it takes one or stops thinking)
         if rawget(inst, '_errand_created_listener') ~= nil and w.entity:is_valid() then
            _c.woken = _c.woken + 1
            local ok, took = pcall(function() return inst:_try_take_errand(w.ai, w.entity, w.d, w.player) end)
            if not ok then
               _c.err = _c.err + 1
            elseif took then
               _c.took_after_wake = _c.took_after_wake + 1
            end
         end
      end
   end)
end

local function _receipt()
   if _c.delivered ~= 0 or V1107._cell_active then return end
   _c.delivered = 1
   pcall(function() log:always('V1107 DELIVERED #1 a hearthling on a started hauling trip did not take an errand of the other kind until the trip ended') end)
end

function V1107._make(A)
   local o_take, o_start, o_stop = A._try_take_errand, A.start, A.stop
   local W = {}

   W._try_take_errand = function(self, ai, entity, restock_director, work_player_id, maybe_errand_id)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return o_take(self, ai, entity, restock_director, work_player_id, maybe_errand_id)
      end
      _c.takes = _c.takes + 1
      local ok, busy = pcall(_busy_elsewhere, entity, restock_director)
      if not ok then
         _c.err = _c.err + 1
      elseif busy then
         local id = entity:get_id()
         local waiting = _blocked[id]
         if not waiting then
            waiting = setmetatable({}, { __mode = 'k' })
            _blocked[id] = waiting
         end
         waiting[self] = { ai = ai, entity = entity, d = restock_director, player = work_player_id }
         _c.blocked = _c.blocked + 1
         _receipt()
         return false
      end
      return o_take(self, ai, entity, restock_director, work_player_id, maybe_errand_id)
   end

   W.start = function(self, ai, entity, args)
      local r = o_start(self, ai, entity, args)
      if not MPGate.latched() then
         local d, id = rawget(self, '_restock_director'), rawget(self, '_errand_id')
         if rawget(self, '_started') and d and id ~= nil and entity and entity:is_valid() then
            local loc = radiant.entities.get_world_grid_location(entity)
            _running[entity:get_id()] = { d = d, id = id, x = loc and loc.x, z = loc and loc.z, t = radiant.gamestate.now() }
            _c.started = _c.started + 1
         end
      end
      return r
   end

   W.stop = function(self, ai, entity, args)
      local id = entity and entity:is_valid() and entity:get_id() or nil
      local run = id and _running[id]
      local mine = run and run.d == rawget(self, '_restock_director') and run.id == rawget(self, '_errand_id')
      local r = o_stop(self, ai, entity, args)
      if mine then
         _running[id] = nil
         local ok = pcall(_wake, id)
         if not ok then _c.err = _c.err + 1 end
      end
      return r
   end
   return W
end

function V1107.state()
   local running, waiting = 0, 0
   for _ in pairs(_running) do running = running + 1 end
   for _, w in pairs(_blocked) do for _ in pairs(w) do waiting = waiting + 1 end end
   return { on = _on, running = running, waiting = waiting }
end

function V1107.row(tag)
   local s = V1107.state()
   return string.format('V1107HAUL %s on=%s takes=%d blocked=%d stalled=%d woken=%d took_after_wake=%d started=%d stale=%d running=%d waiting=%d mp=%d err=%d',
      tag, tostring(_on), _c.takes, _c.blocked, _c.stalled, _c.woken, _c.took_after_wake, _c.started, _c.stale, s.running, s.waiting, _c.mp, _c.err)
end

local function _install()
   local factory = radiant.mods.require('stonehearth.ai.actions.execute_restock_errand_action')
   assert(type(factory) == 'table', 'execute_restock_errand_action missing')
   local A = rawget(factory, '_base_action')
   assert(type(A) == 'table' and A.does == 'stonehearth:execute_restock_errand', 'not the ExecuteRestockErrand compound')
   assert(rawget(A, '_aoc_v1107') == nil, 'already wrapped')
   for _, k in ipairs({ '_try_take_errand', 'start', 'stop' }) do
      assert(type(A[k]) == 'function', k .. ' missing')
   end
   local W = V1107._make(A)
   rawset(A, '_aoc_v1107', true)
   A._try_take_errand, A.start, A.stop = W._try_take_errand, W.start, W.stop
end

function V1107.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   local sw = radiant.util.get_config('v1107_fix', false)
   if sw ~= true then
      log:always('PATCH v1107_fix SKIPPED (default off; parked: fewer give-ups, but no clear gain in hauling walk and fewer input-bin deliveries in its windows; mods.aoc.v1107_fix=true opts in)')
      return
   end
   local ok, err = pcall(_install)
   _on = ok
   log:always('PATCH v1107_fix %s', ok and 'INSTALLED (a started hauling trip is finished before an errand of the other restock director takes the hearthling; MP keeps stock)'
      or ('SKIPPED err=' .. tostring(err)))
   if not ok then return end
   pcall(function() require('lib.perf_counters').register('v1107', _c) end)
   if radiant.util.get_config('benchmark', false) == true then
      radiant.events.listen_once(radiant, 'aoc:benchmark:complete', function()
         pcall(function() log:always('%s', V1107.row('FINAL')) end)
      end)
   end
end

V1107._running, V1107._blocked = _running, _blocked
V1107._set = function(on) _on = on == true end

return V1107
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 71c1ef8b
