--[[
   V-1107 A hauler that will soon eat or drink takes no long restock errand (form (a), CR-778; default off until the
   measurement, mods.aoc.v1107_fix=true opts in; server, MPGate first, ACE only). This form replaces the earlier rule
   (CR-343: a started trip held off the other director's errands), which did not get more done (CR-407, CR-721).

   Why (CR-724, Ottoman 1794837264619, 10 min): of the A* steps spent on restock errands that were given up, food and
   drink took 3.03 of 5.42 million (56 %): long trips a hauler starts and then leaves for a meal. Switching to the other
   storage kind took 1.70 million (31 %); building, crafting and sleep interrupt many errands but cost almost no steps.

   The rule: while ACE's ExecuteRestockErrand:_try_take_errand (execute_restock_errand_action.lua:79-142) asks the
   restock director for an errand to consider, a hauler whose hunger or thirst score is within MARGIN of the level at
   which it eats or drinks now (ConsumptionComponent get_hunger_score/get_min_hunger_to_eat_now, ACE's
   get_thirst_score/get_min_thirst_to_drink_now, the same comparison eat_action.lua and drink_action.lua make) is not
   offered errands whose trip is longer than TRIP blocks (hauler to item plus item to storage). For that one call the
   director's _are_reachable answers false for them, so they are skipped as unreachable ones are: no lease, no event,
   nobody else is kept from them. Shorter errands are offered as before; a hauler that is not near a need sees no
   change; the needs themselves and when they win are the game's.

   Seam: a pass-through wrapper on the live ExecuteRestockErrand _try_take_errand, installed last (R275, V-564 and
   V-852 pin and wrap the same class before it); the director's _are_reachable is swapped on the instance only inside
   that call and put back after it (also on an error). No body is replaced.
]]

local MPGate = require 'lib.mp_gate'

local V1107 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1107'))
local _installed = false
local _on = false
local _c = { takes = 0, near_need = 0, skipped = 0, took_short = 0, took_none = 0, blocked = 0, stalled = 0, woken = 0,
             took_after_wake = 0, started = 0, stale = 0, mp = 0, err = 0, delivered = 0 }
V1107.counters = _c
V1107._cell_active = false
V1107.TRIP = 50        -- blocks, hauler to item plus item to storage (CR-343 saw every dropped errand at 50 or more)
V1107.MARGIN = 0.05    -- score units below the eat-now / drink-now level that count as "soon"

-- kept for the idle census and the cell reader (the earlier form's per-hearthling tables; empty in this form)
local _running, _blocked = {}, {}

local function near_need(entity)
   local c = entity:get_component('stonehearth:consumption')
   if not c then return false end
   local ok, near = pcall(function()
      if c.get_hunger_score and c.get_min_hunger_to_eat_now
         and c:get_hunger_score() >= c:get_min_hunger_to_eat_now() - V1107.MARGIN then return true end
      if c.get_thirst_score and c.get_min_thirst_to_drink_now
         and c:get_thirst_score() >= c:get_min_thirst_to_drink_now() - V1107.MARGIN then return true end
      return false
   end)
   if not ok then _c.err = _c.err + 1 end
   return ok and near or false
end
V1107._near_need = near_need

local function loc_of(e)
   if not (e and e:is_valid()) then return nil end
   local inv = stonehearth.inventory:get_inventory(e)
   local box = inv and inv:container_for(e)
   return radiant.entities.get_world_grid_location(box or e)
end

-- the items of the director's errands whose trip from `where` is longer than TRIP
local function long_items(director, where)
   local out = {}
   local errands = rawget(director, '_errands')
   if type(errands) ~= 'table' or not where then return out end
   local lim = V1107.TRIP
   for _, errand in pairs(errands) do
      local item, storage = errand.main_item, errand.storage
      local il, sl = loc_of(item), storage and storage:is_valid() and radiant.entities.get_world_grid_location(storage)
      if il and sl and where:distance_to(il) + il:distance_to(sl) > lim then out[item] = true end
   end
   return out
end
V1107._long_items = long_items

function V1107._make(A)
   local old_take = A._try_take_errand
   local W = {}
   W._try_take_errand = function(self, ai, entity, restock_director, work_player_id, maybe_errand_id)
      if not _on or MPGate.latched() then
         if _on then _c.mp = _c.mp + 1 end
         return old_take(self, ai, entity, restock_director, work_player_id, maybe_errand_id)
      end
      _c.takes = _c.takes + 1
      if not (restock_director and entity and entity:is_valid() and near_need(entity)) then
         return old_take(self, ai, entity, restock_director, work_player_id, maybe_errand_id)
      end
      _c.near_need = _c.near_need + 1
      local far = long_items(restock_director, radiant.entities.get_world_grid_location(entity))
      if next(far) == nil then
         return old_take(self, ai, entity, restock_director, work_player_id, maybe_errand_id)
      end
      local had = rawget(restock_director, '_are_reachable')
      local reach = restock_director._are_reachable
      rawset(restock_director, '_are_reachable', function(d, item, who)
         if who == entity and far[item] then
            _c.skipped = _c.skipped + 1
            return false
         end
         return reach(d, item, who)
      end)
      local res = { pcall(old_take, self, ai, entity, restock_director, work_player_id, maybe_errand_id) }
      rawset(restock_director, '_are_reachable', had)
      if not res[1] then error(res[2], 0) end
      if res[2] then _c.took_short = _c.took_short + 1 else _c.took_none = _c.took_none + 1 end
      if not V1107._cell_active and _c.delivered == 0 and _c.skipped > 0 then
         _c.delivered = 1
         log:always('V1107 DELIVERED #1 a hauler about to eat or drink was not offered a long restock errand')
      end
      return unpack(res, 2, table.maxn(res))
   end
   return W
end

function V1107.state()
   return { on = _on, running = 0, waiting = 0 }
end

function V1107.row(tag)
   return string.format('V1107HAUL %s on=%s takes=%d near_need=%d skipped=%d took_short=%d took_none=%d mp=%d err=%d',
      tag, tostring(_on), _c.takes, _c.near_need, _c.skipped, _c.took_short, _c.took_none, _c.mp, _c.err)
end

local function _install()
   local factory = radiant.mods.require('stonehearth.ai.actions.execute_restock_errand_action')
   assert(type(factory) == 'table', 'execute_restock_errand_action missing')
   local A = rawget(factory, '_base_action')
   assert(type(A) == 'table' and A.does == 'stonehearth:execute_restock_errand', 'not the ExecuteRestockErrand compound')
   assert(rawget(A, '_aoc_v1107') == nil, 'already wrapped')
   assert(type(A._try_take_errand) == 'function', '_try_take_errand missing')
   local W = V1107._make(A)
   rawset(A, '_aoc_v1107', true)
   A._try_take_errand = W._try_take_errand
end

function V1107.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   local sw = radiant.util.get_config('v1107_fix', false)
   if sw ~= true then
      log:always('PATCH v1107_fix SKIPPED (default off until measured; mods.aoc.v1107_fix=true opts in)')
      return
   end
   local ok, err = pcall(_install)
   _on = ok
   log:always('PATCH v1107_fix %s', ok and 'INSTALLED (a hauler about to eat or drink is not offered restock errands over 50 blocks; MP keeps ACE\'s)'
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
