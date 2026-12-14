--[[
   Idle census (gate mods.aoc.idle_census, default OFF; server; read-only diagnostic for the V-778 report
   "hearthlings go idle a lot despite items to restock and active mining zones"). It arms itself when this file loads,
   independent of mods.aoc.patches_enabled, so the same census runs with AOC's patches on and off.

   Every SAMPLE_MS of real time:
   - Every citizen of every non-NPC population: the AI component's status text key (stock idle_action.lua:20 sets
     'stonehearth:ai.actions.status_text.idle'; '' is the activate default, nil means no AI), job alias and idle run.
     IDLECENSUS ROW / FINAL keep the earlier aggregate shape.
   - Per player and restock director type (RESTOCK, INPUT_BIN; its own _get_max_errands): live errands by state as
     take_errand_to_consider (:147) and try_start_errand (:214) leave them -- running (executor, no lease), considered
     (lease not expired), lapsed (executor, lease over, not started), open -- samples at the cap, errands that vanished
     finished (finish_errand :283 fires no event) or canceled (errand_canceled seen for the id), the planned item count
     of finished errands, offers, give-up re-offers, starts and cancels. IDLECENSUS DIR rows.
   - Per eligible citizen (a member of the town's restock task group, not disabled), when idle, where it waits:
       consider_path   holds a not started errand and its pathfinder has an A* destination at that errand's item or
                       the item's container
       consider_search holds a not started errand and searches A* destinations elsewhere
       consider_none   holds a not started errand with no A* search at all
       search          holds no errand, searches A* destinations
       backpack        holds no errand, no search, items in its backpack
       none            none of the above
     plus no-AI/blank status, work player differing from the town, and mining task group membership/disabled; an idle
     enabled mining member is checked against the open mining zones (topology-connected, live dig search): MINING row.
     A consider that ends is classified by what follows (run, canceled, lost to another executor or given up, errand
     finished) with its duration. IDLECENSUS WAIT and CONSIDER rows; up to DESCRIBE_MAX IDLECENSUS STUCK rows for
     idle eligible citizens holding one consider for at least STUCK_SAMPLES samples.
   - The idle eligible citizen's own RESTOCK think (waiting for 'errand_available', holding, started, stopped) from
     pass-through observers on the live ExecuteRestockErrand class, bound at the first sample: RESTOCKTHINK row.
   Three counting listeners per director (destroyed at FINAL). Nothing is written to any entity or service; the reads
   include the directors' _get_max_errands (town task-group sizes) and the pathfinder component's search tables.
]]

local IC = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('idlecensus'))
local IDLE = 'stonehearth:ai.actions.status_text.idle'
local SAMPLE_MS, ROW_EVERY, LONG_RUN, MAX_SAMPLES, TOP_KEYS = 5000, 12, 6, 720, 8
local STUCK_SAMPLES, DESCRIBE_MAX = 6, 10
local RESTOCK_TG, MINING_TG = 'stonehearth:task_groups:restock', 'stonehearth:task_groups:mining'

local _c = { samples = 0, cit = 0, idle = 0, long_runs = 0, err = 0, idle_worker = 0, idle_worker_restock = 0,
             idle_worker_mining = 0, restock_queue_samples = 0, mining_open_samples = 0, mining_full_samples = 0 }
local _w = { eligible = 0, idle = 0, consider_path = 0, consider_search = 0, consider_none = 0, search = 0, backpack = 0,
             none = 0, held_run_idle = 0, blank = 0, no_ai = 0, work_player_other = 0, mining_member = 0, mining_disabled = 0,
             idle_restock_work = 0, idle_any_search = 0, idle_no_search = 0 }
local _k = { ended = 0, to_run = 0, to_canceled = 0, to_lost = 0, to_finished = 0, to_unknown = 0,
             d_le1 = 0, d_le6 = 0, d_le54 = 0, d_gt54 = 0 }   -- consider durations in samples (5 s, 30 s, 270 s)
local _jobs = {}     -- job alias -> { n, idle }
local _keys = {}     -- status key -> citizen-samples
local _jobkeys = {}  -- job alias -> status key -> citizen-samples (where each job's time goes)
-- crafters (2026-11-04, Alviun "få ner idle tid ... pga onödiga timrar"): per crafter sample, where an idle crafter
-- stands -- no orders, every order stuck (ACE waits RECONSIDER_ORDERS_COOLDOWN 30m+5m, constants.json:632, and does not
-- clear stuck orders on inventory changes, ace_craft_order_list.lua:818-819), searching an ingredient (the 45m+5m
-- SEARCH_FOR_INGREDIENTS_TIMEOUT interval runs, crafter_component.lua:174-183) -- and whether a stuck order already has
-- its ingredients (the wait is then only the timer)
local _cr = { samples = 0, idle = 0, idle_no_orders = 0, idle_all_stuck = 0, idle_some_stuck = 0, idle_searching = 0,
              idle_stuck_ready = 0, stuck_timer = 0, periodic_timer = 0, searching = 0, stuck_orders = 0, ready_checks = 0,
              ready_errors = 0,
              -- an idle crafter's best order (ace_craft_order_list.lua:759-791 picks the first order whose conditions hold
              -- and whose cached craftable is not false): ready (conditions hold, ingredients present, not stuck, cache
              -- not false: work it does not take), stale (cache says false, ingredients present: V-133's cache),
              -- missing (conditions hold, ingredients absent), satisfied (no order's conditions hold)
              idle_ready = 0, idle_stale = 0, idle_missing = 0, idle_satisfied = 0, idle_not_mine = 0, order_checks = 0,
              order_errors = 0,
              -- V-966: an idle crafter with a ready order by its orchestrator's state (suspended waiting for an order,
              -- holding a current order, other, orchestrator not found)
              ready_waiting = 0, ready_has_order = 0, ready_other = 0, ready_no_orch = 0,
              -- an idle crafter holding its current order, by the task its orchestrators wait on
              phase_collect = 0, phase_craft = 0, phase_drop = 0, phase_between = 0 }
local READY_CHECKS_PER_SAMPLE = 6
local ORDER_CHECKS_PER_SAMPLE = 40
-- idle eligible citizens and the restock errands they could take now (take_errand_to_consider's own lease test and
-- _are_reachable, restock_director.lua:146-160; _is_errand_valid is skipped because it fails errands): an idle worker
-- waits only for 'errand_available' (execute_restock_errand_action.lua:64-75), and a consider lease that runs out
-- (:184, 1 s) fires no event
local _tk = { checked = 0, idle_takeable = 0, idle_takeable_lapsed = 0, takeable = 0, lapsed = 0, reach_checks = 0,
              reach_errors = 0, budget = 0 }
local REACH_CHECKS_PER_SAMPLE = 80
-- idle eligible mining members against the open mining zones: topology-connected to one, and whether the citizen has a
-- live 'find mine to work in' item search (dig_action.lua:53-55 via pathfinder_component :157-203)
-- all_*: a positive control for the search reads over every eligible enabled mining member, idle or not
local _mn = { checked = 0, with_open = 0, connected = 0, mine_search = 0, mine_search_connected = 0,
              no_search_connected = 0, other_search = 0, if_search = 0, checks = 0, errors = 0, budget = 0,
              all_checked = 0, all_mine = 0, all_pf_other = 0, all_if = 0, all_none = 0 }
local MINE_CHECKS_PER_SAMPLE = 80
local _run = setmetatable({}, { __mode = 'k' })        -- citizen -> consecutive idle samples
local _dirs = {}                                       -- 'player/type' -> per-director counters
local _live = setmetatable({}, { __mode = 'k' })       -- director -> { key, prev = { [errand] = id }, canceled = {}, offered = {}, listeners }
local _held = {}                                       -- citizen id -> { errand, d, since } while it holds a not started errand
local _described, _n_described = {}, 0                -- citizen id -> true
local _armed, _done, _interval = false, false, nil
IC.counters = _c

local function _count(t)
   local n = 0
   for _ in pairs(t or {}) do n = n + 1 end
   return n
end

local function _short(s)
   s = tostring(s or 'none')
   return (s:gsub('^stonehearth:ai%.actions%.status_text%.', ''):gsub('^stonehearth:jobs:', ''))
end

local function _where(ent)
   local ok, s = pcall(function()
      local loc = radiant.entities.get_world_grid_location(ent)
      if loc then return string.format('%d,%d,%d', loc.x, loc.y, loc.z) end
      return 'not_in_world'
   end)
   return ok and s or 'err'
end

local function _dir(key)
   local D = _dirs[key]
   if not D then
      D = { samples = 0, errands = 0, maxe = 0, at_cap = 0, running = 0, considered = 0, lapsed = 0, open = 0,
            finished = 0, canceled = 0, planned_items = 0, offered = 0, reoffered = 0, started = 0, ev_canceled = 0,
            queued = 0, failed = 0, recon = 0 }
      _dirs[key] = D
   end
   return D
end

local function _watch(d, key)
   local L = _live[d]
   if L then return L end
   local D = _dir(key)
   L = { key = key, prev = {}, canceled = {}, offered = {}, outcome = setmetatable({}, { __mode = 'k' }) }
   L.listeners = {
      radiant.events.listen(d, 'stonehearth:restock:errand_available', function(errand_id)
         D.offered = D.offered + 1
         if L.offered[errand_id] then D.reoffered = D.reoffered + 1 else L.offered[errand_id] = true end
      end),
      radiant.events.listen(d, 'stonehearth:restock:errand_started', function() D.started = D.started + 1 end),
      radiant.events.listen(d, 'stonehearth:restock:errand_canceled', function(errand_id)
         D.ev_canceled = D.ev_canceled + 1
         L.canceled[errand_id] = true
      end),
   }
   _live[d] = L
   return L
end

local function _unwatch()
   for d, L in pairs(_live) do
      for _, l in ipairs(L.listeners or {}) do pcall(function() l:destroy() end) end
      _live[d] = nil
   end
end

-- One director at one sample: errand states, cap, and the errands that vanished since the previous sample.
local function _sample_director(d, key, executors, now)
   local L = _watch(d, key)
   local D = _dir(key)
   D.samples = D.samples + 1
   local cur, n = {}, 0
   for id, e in pairs(d._errands or {}) do
      cur[e] = id
      n = n + 1
      local ex = e.executor
      if ex and e.lease_expiry == nil then
         D.running = D.running + 1
      elseif ex and e.lease_expiry > now then
         D.considered = D.considered + 1
      elseif ex then
         D.lapsed = D.lapsed + 1
      else
         D.open = D.open + 1
      end
      if ex and ex:is_valid() then
         executors[ex:get_id()] = { errand = e, d = d, started = (e.lease_expiry == nil) }
      end
   end
   for e, id in pairs(L.prev) do
      if cur[e] == nil then
         if L.canceled[id] then
            D.canceled = D.canceled + 1
            L.outcome[e] = 'canceled'
         else
            D.finished = D.finished + 1
            D.planned_items = D.planned_items + 1 + #(e.extra_items or {})
            L.outcome[e] = 'finished'
         end
      end
   end
   L.prev = cur
   L.canceled = {}
   D.errands = D.errands + n
   local okm, maxe = pcall(function() return d:_get_max_errands() end)
   if okm and type(maxe) == 'number' then
      D.maxe = D.maxe + maxe
      if n >= maxe then D.at_cap = D.at_cap + 1 end
   end
   local hq, q = d._restockable_high_quality_items_queue, d._restockable_items_queue
   D.queued = D.queued + (hq and hq:get_size() or 0) + (q and q:get_size() or 0)
   D.failed = D.failed + _count(d._failed_items)
   D.recon = D.recon + _count(d._reconsidering_items)
   return n > 0 or (hq and hq:get_size() > 0) or (q and q:get_size() > 0) or next(d._failed_items or {}) ~= nil
end

-- The player's restock work and mining zones, read without calling anything that sweeps or mutates.
local function _work(player_id)
   local w = { restock_work = false, restock_queue = false, mining_open = 0, mining_full = 0, executors = {}, open_zones = {} }
   local inv = stonehearth.inventory and stonehearth.inventory:get_inventory(player_id)
   local types = stonehearth.constants.inventory.restock_director and stonehearth.constants.inventory.restock_director.types
   local now = radiant.gamestate.now()
   for tname, tval in pairs(types or {}) do
      local d = inv and inv._restock_directors and inv._restock_directors[tval]
      if d then
         local busy = _sample_director(d, player_id .. '/' .. tname, w.executors, now)
         if tname == 'RESTOCK' then
            w.restock_dir = d
            w.restock_work = busy and true or false
            local hq, q = d._restockable_high_quality_items_queue, d._restockable_items_queue
            w.restock_queue = (hq and hq:get_size() > 0) or (q and q:get_size() > 0) or false
         end
      end
   end
   local town = stonehearth.town and stonehearth.town:get_town(player_id)
   w.town = town
   local zones = town and town.get_mining_zones and town:get_mining_zones()
   for _, z in pairs(zones or {}) do
      local mz = z and z:is_valid() and z:get_component('stonehearth:mining_zone')
      local dest = z and z:is_valid() and z:get_component('destination')
      if mz and dest and mz._sv and mz._sv.enabled then
         local reg = dest:get_region()
         local area = reg and reg:get():get_area() or 0
         local wp = mz._worker_permits
         local held = _count(wp and wp._work_permits)
         if area > 0 then
            if wp and wp._max_workers and held >= wp._max_workers then
               w.mining_full = w.mining_full + 1
            else
               w.mining_open = w.mining_open + 1
               w.open_zones[#w.open_zones + 1] = z
            end
         end
      end
   end
   return w
end

-- A* destinations the citizen's pathfinder component is searching (id -> true).
-- The pathfinder component's searches: stock tables or AOC V-130's structural ones (v130_wins.lua:598-628 A* in
-- _sperf_astar_pf[loc][managed]; :642-671 and :700-721 IPF/BFS in _sperf_ipf_searches / _sperf_bfs_searches
-- [filter][loc][lease]). Both are read: with AOC on, the stock tables stay empty.
local function _each_astar(pf, fn)
   if not pf then return end
   for _, s in pairs(rawget(pf, '_astar_pathfinders') or {}) do fn(s) end
   for _, by_m in pairs(rawget(pf, '_sperf_astar_pf') or {}) do
      for _, s in pairs(by_m) do fn(s) end
   end
end

local function _each_item_search(pf, fn)
   if not pf then return end
   for _, s in pairs(rawget(pf, '_item_searches') or {}) do fn(s) end
   for _, s in pairs(rawget(pf, '_bfs_searches') or {}) do fn(s) end
   for _, key in ipairs({ '_sperf_ipf_searches', '_sperf_bfs_searches' }) do
      for _, by_loc in pairs(rawget(pf, key) or {}) do
         for _, by_lease in pairs(by_loc) do
            for _, s in pairs(by_lease) do fn(s) end
         end
      end
   end
end

local function _astar_destinations(e)
   local dst = {}
   _each_astar(e:get_component('stonehearth:pathfinder'), function(search)
      for id in pairs(search._destinations or {}) do dst[id] = true end
   end)
   return dst
end

local function _stuck_row(e, h, cls, dst)
   if _described[e:get_id()] or _n_described >= DESCRIBE_MAX then return end
   _described[e:get_id()] = true
   _n_described = _n_described + 1
   local ok, err = pcall(function()
      local errand = h.errand
      local item, storage = errand.main_item, errand.storage
      local valid = item and item:is_valid()
      local inv = valid and stonehearth.inventory:get_inventory(item:get_player_id())
      local cont = inv and inv:container_for(item)
      local ids = {}
      for id in pairs(dst) do ids[#ids + 1] = tostring(id) end
      log:always('IDLECENSUS STUCK %s citizen=%s at=%s samples=%d director=%s errand=%s item=%s %s at=%s container=%s at=%s storage=%s at=%s astar=[%s]',
         cls, tostring(e:get_id()), _where(e), _c.samples - h.since, tostring(_live[h.d] and _live[h.d].key), tostring(errand.id),
         valid and item:get_uri() or 'invalid', valid and tostring(item:get_id()) or '-', valid and _where(item) or '-',
         cont and tostring(cont:get_id()) or '-', cont and _where(cont) or '-',
         storage and storage:is_valid() and tostring(storage:get_id()) or 'invalid', storage and storage:is_valid() and _where(storage) or '-',
         table.concat(ids, ','))
   end)
   if not ok then log:always('IDLECENSUS STUCK describe failed: %s', tostring(err)) end
end

-- What followed a consider the citizen held at the previous sample.
local function _consider_ended(h, now_held)
   if now_held and now_held.errand == h.errand and not now_held.started then
      return false   -- still considering the same errand
   end
   _k.ended = _k.ended + 1
   if now_held and now_held.errand == h.errand and now_held.started then
      _k.to_run = _k.to_run + 1
   else
      local L = _live[h.d]
      local live = false
      for _, e in pairs(h.d._errands or {}) do if rawequal(e, h.errand) then live = true break end end
      local outcome = L and L.outcome[h.errand]
      if live then
         _k.to_lost = _k.to_lost + 1   -- given up, or another executor took it over
      elseif outcome == 'canceled' then
         _k.to_canceled = _k.to_canceled + 1
      elseif outcome == 'finished' then
         _k.to_finished = _k.to_finished + 1
      else
         _k.to_unknown = _k.to_unknown + 1
      end
   end
   local dur = _c.samples - h.since
   if dur <= 1 then _k.d_le1 = _k.d_le1 + 1 elseif dur <= 6 then _k.d_le6 = _k.d_le6 + 1
   elseif dur <= 54 then _k.d_le54 = _k.d_le54 + 1 else _k.d_gt54 = _k.d_gt54 + 1 end
   return true
end

-- V-966: the crafter's orchestrator from the town's orchestrator threads (town.lua:464-494; read-only).
-- ace_craft_items_orchestrator.lua:168-183 suspends with _waiting_for_order set when get_next_order returns nil.
local function _orchestrator_for(player_id, e)
   local town = stonehearth.town and stonehearth.town:get_town(player_id)
   for _, list in pairs(town and town._thread_orchestrators or {}) do
      for _, o in ipairs(list) do
         if o._crafter == e then return o end
      end
   end
end

-- the task the crafter's orchestrators wait on: CraftItems' craft_item / place_crafted_item_in_world or
-- CollectIngredients' collect_ingredient (craft_items_orchestrator.lua:99-115, 317-322; ace_collect_ingredients
-- _orchestrator.lua:143-155); 'between' when none holds one
local PHASES = { ['stonehearth:collect_ingredient'] = 'collect', ['stonehearth:craft_item'] = 'craft',
                 ['stonehearth:place_crafted_item_in_world'] = 'drop' }
local function _crafter_phase(player_id, e)
   local town = stonehearth.town and stonehearth.town:get_town(player_id)
   for _, list in pairs(town and town._thread_orchestrators or {}) do
      local mine = false
      for _, o in ipairs(list) do if o._crafter == e then mine = true break end end
      if mine then
         for i = #list, 1, -1 do
            local t = list[i]._task
            local p = t and PHASES[tostring(t._activity)]
            if p then return p end
         end
         return 'between'
      end
   end
   return 'between'
end

-- one crafter citizen sample (read-only: rawget on the order list's tables, the crafter's timer field, has_ingredients)
local function _crafter_sample(e, player_id, is_idle, budget)
   local cc = e:get_component('stonehearth:crafter')
   if not cc then return budget end
   _cr.samples = _cr.samples + 1
   local searching = rawget(cc, '_missing_ingredient_timer') ~= nil
   if searching then _cr.searching = _cr.searching + 1 end
   local jc = e:get_component('stonehearth:job')
   local uri = jc and jc.get_job_uri and jc:get_job_uri()
   local info = uri and stonehearth.job and stonehearth.job:get_job_info(player_id, uri)
   local list = info and info.get_order_list and info:get_order_list()
   if not list then return budget end
   local stuck = rawget(list, '_stuck_orders') or {}
   local n_stuck = _count(stuck)
   _cr.stuck_orders = _cr.stuck_orders + n_stuck
   if rawget(list, '_stuck_timer') then _cr.stuck_timer = _cr.stuck_timer + 1 end
   if rawget(list, '_periodic_stuck_timer') then _cr.periodic_timer = _cr.periodic_timer + 1 end
   if not is_idle then return budget end
   _cr.idle = _cr.idle + 1
   local sv = rawget(list, '_sv') or {}
   local n_orders = #(sv.orders or {}) + #(sv.secondary_orders or {})
   if n_orders == 0 then
      _cr.idle_no_orders = _cr.idle_no_orders + 1
   elseif n_stuck >= n_orders then
      _cr.idle_all_stuck = _cr.idle_all_stuck + 1
   elseif n_stuck > 0 then
      _cr.idle_some_stuck = _cr.idle_some_stuck + 1
   end
   if searching then _cr.idle_searching = _cr.idle_searching + 1 end
   -- classify the idle crafter's orders (read-only: conditions_fulfilled, has_ingredients, the cached craftable).
   -- ACE's should_execute_order is NOT asked: through _has_valid_workshop it reserves fuel for the crafter
   -- (ace_craft_order.lua:473-548; Codex G-1270), which a census must never do. 'not_mine' is therefore no longer
   -- reported (always 0 from 2026-11-05); an order for another crafter classifies like any other.
   if n_orders > 0 and _cr.order_budget > 0 then
      local craftable = rawget(list, '_craftable_orders') or {}
      local best = 'satisfied'
      local rank = { satisfied = 0, not_mine = 0.5, missing = 1, stale = 2, ready = 3 }
      for _, arr in ipairs({ sv.orders or {}, sv.secondary_orders or {} }) do
         for _, order in ipairs(arr) do
            if _cr.order_budget <= 0 or best == 'ready' then break end
            _cr.order_budget = _cr.order_budget - 1
            _cr.order_checks = _cr.order_checks + 1
            local ok, cls = pcall(function()
               if not order:conditions_fulfilled() then return 'satisfied' end
               local oid = order:get_id()
               local has = order:has_ingredients()
               if not has then return 'missing' end
               if craftable[oid] == false then return 'stale' end
               if stuck[oid] then return 'missing' end
               return 'ready'
            end)
            if not ok then _cr.order_errors = _cr.order_errors + 1
            elseif rank[cls] > rank[best] then best = cls end
         end
      end
      _cr['idle_' .. best] = _cr['idle_' .. best] + 1
      if best == 'ready' then
         local okq, o = pcall(_orchestrator_for, player_id, e)
         if not okq or not o then _cr.ready_no_orch = _cr.ready_no_orch + 1
         elseif o._waiting_for_order then _cr.ready_waiting = _cr.ready_waiting + 1
         elseif cc:get_current_order() then
            _cr.ready_has_order = _cr.ready_has_order + 1
            local okp, ph = pcall(_crafter_phase, player_id, e)
            ph = okp and ph or 'between'
            _cr['phase_' .. ph] = _cr['phase_' .. ph] + 1
         else _cr.ready_other = _cr.ready_other + 1 end
      end
   end
   if n_stuck > 0 and budget > 0 then
      local ready = false
      for _, arr in ipairs({ sv.orders or {}, sv.secondary_orders or {} }) do
         for _, order in ipairs(arr) do
            if budget <= 0 or ready then break end
            local oid = order.get_id and order:get_id()
            if oid and stuck[oid] then
               budget = budget - 1
               _cr.ready_checks = _cr.ready_checks + 1
               local ok, has = pcall(function() return order:has_ingredients() end)
               if not ok then _cr.ready_errors = _cr.ready_errors + 1 elseif has then ready = true end
            end
         end
      end
      if ready then _cr.idle_stuck_ready = _cr.idle_stuck_ready + 1 end
   end
   return budget
end

IC._crafter_sample, IC.crafter_counters = _crafter_sample, _cr

-- one idle eligible citizen: the errands it could take now (read-only)
local function _takeable_sample(dir, e, now)
   if not dir or _tk.budget <= 0 then return end
   _tk.checked = _tk.checked + 1
   local any, any_lapsed = false, false
   for _, errand in pairs(rawget(dir, '_errands') or {}) do
      if _tk.budget <= 0 then break end
      local leased = errand.executor and errand.executor ~= e and (not errand.lease_expiry or errand.lease_expiry > now)
      if not leased and errand.main_item and errand.main_item:is_valid() then
         _tk.budget = _tk.budget - 1
         _tk.reach_checks = _tk.reach_checks + 1
         local ok, reach = pcall(function() return dir:_are_reachable(errand.main_item, e) end)
         if not ok then
            _tk.reach_errors = _tk.reach_errors + 1
         elseif reach then
            any = true
            _tk.takeable = _tk.takeable + 1
            if errand.executor and errand.lease_expiry and errand.lease_expiry <= now then
               any_lapsed = true
               _tk.lapsed = _tk.lapsed + 1
            end
         end
      end
   end
   if any then _tk.idle_takeable = _tk.idle_takeable + 1 end
   if any_lapsed then _tk.idle_takeable_lapsed = _tk.idle_takeable_lapsed + 1 end
   return any, any_lapsed
end
IC._takeable_sample, IC.takeable_counters = _takeable_sample, _tk

-- each idle eligible citizen's own RESTOCK think: ACE's ExecuteRestockErrand (execute_restock_errand_action.lua) takes an
-- errand at start_thinking (:64) or waits for the director's next 'errand_available' (:66-75); a take inside that
-- listener (:71) ends the wait. Pass-through observers on the live class (whichever owner is live: R275, V-852), bound at
-- the first sample, after every install, so no owner pin sees them; per action instance (one per director type_id).
-- Ended waits by how they ended (a take in the listener or a re-think) and how long they lasted.
local _rt = { bound = 0, bind_err = 0, unseen = 0, waiting = 0, holding = 0, started = 0, stopped = 0,
              waiting_takeable = 0, waiting_listener = 0, w_lt5s = 0, w_lt30s = 0, w_ge30s = 0,
              takes = 0, take_fails = 0, retry_fails = 0, waits_taken = 0, waits_rethought = 0,
              wt_le1s = 0, wt_le5s = 0, wt_le30s = 0, wt_gt30s = 0, wt_ms = 0, faults = 0 }
local _ri = setmetatable({}, { __mode = 'k' })   -- action instance -> { dir, state, since }
-- citizen id -> { [action instance] = true }; by id, because the action's entity and the population's citizen are
-- different userdata wrappers of the same entity (c125: every idle sample unseen when keyed by the object)
local _re = {}

local function _rt_set(inst, entity, state, dir_name)
   local r = _ri[inst]
   if not r then
      r = {}
      _ri[inst] = r
      local id = entity:get_id()
      local per = _re[id]
      if not per then per = setmetatable({}, { __mode = 'k' }); _re[id] = per end
      per[inst] = true
   end
   if dir_name then r.dir = dir_name end
   local now = radiant.gamestate.now()
   if r.state == 'waiting' and state ~= 'waiting' then
      local d = now - (r.since or now)
      if state == 'holding' then _rt.waits_taken = _rt.waits_taken + 1 else _rt.waits_rethought = _rt.waits_rethought + 1 end
      _rt.wt_ms = _rt.wt_ms + d
      if d <= 1000 then _rt.wt_le1s = _rt.wt_le1s + 1 elseif d <= 5000 then _rt.wt_le5s = _rt.wt_le5s + 1
      elseif d <= 30000 then _rt.wt_le30s = _rt.wt_le30s + 1 else _rt.wt_gt30s = _rt.wt_gt30s + 1 end
   end
   if r.state ~= state then r.state = state; r.since = now end
end

local function _rt_bind(cls)
   for _, k in ipairs({ '_try_take_errand', 'start', 'stop_thinking', 'stop' }) do
      assert(type(cls[k]) == 'function', k .. ' missing')
   end
   local o_take, o_start, o_think_stop, o_stop = cls._try_take_errand, cls.start, cls.stop_thinking, cls.stop
   rawset(cls, '_try_take_errand', function(self, ai, entity, restock_director, ...)
      local took = o_take(self, ai, entity, restock_director, ...)
      if not pcall(function()
         local r = _ri[self]
         if took then _rt.takes = _rt.takes + 1
         elseif r and r.state == 'waiting' then _rt.retry_fails = _rt.retry_fails + 1
         else _rt.take_fails = _rt.take_fails + 1 end
         _rt_set(self, entity, took and 'holding' or 'waiting', rawget(restock_director, '_director_name'))
      end) then _rt.faults = _rt.faults + 1 end
      return took
   end)
   rawset(cls, 'start', function(self, ai, entity, ...)
      if not pcall(_rt_set, self, entity, 'started') then _rt.faults = _rt.faults + 1 end
      return o_start(self, ai, entity, ...)
   end)
   rawset(cls, 'stop_thinking', function(self, ai, entity, ...)
      if not pcall(function()
         local r = _ri[self]
         if r and r.state ~= 'started' then _rt_set(self, entity, 'stopped') end
      end) then _rt.faults = _rt.faults + 1 end
      return o_think_stop(self, ai, entity, ...)
   end)
   rawset(cls, 'stop', function(self, ai, entity, ...)
      if not pcall(function() if _ri[self] then _rt_set(self, entity, 'stopped') end end) then _rt.faults = _rt.faults + 1 end
      return o_stop(self, ai, entity, ...)
   end)
end

local function _rt_bind_live()
   if _rt.bound ~= 0 or _rt.bind_err ~= 0 then return end
   local ok, err = pcall(function()
      local F = radiant.mods.require('stonehearth.ai.actions.execute_restock_errand_action')
      local A = type(F) == 'table' and rawget(F, '_base_action') or nil
      assert(type(A) == 'table', 'ExecuteRestockErrand class missing')
      _rt_bind(A)
   end)
   if ok then _rt.bound = 1 else _rt.bind_err = 1; log:always('IDLECENSUS restock think observer not bound: %s', tostring(err)) end
end

-- an idle eligible citizen's RESTOCK action instance at this sample, with the takeable result of the same sample
local function _rt_sample(e, takeable)
   local inst, r
   for i in pairs(_re[e:get_id()] or {}) do
      local x = _ri[i]
      if x and x.dir == 'RESTOCK' then inst, r = i, x break end
   end
   local st = r and r.state or 'unseen'
   _rt[st] = _rt[st] + 1
   if st == 'waiting' then
      if takeable then _rt.waiting_takeable = _rt.waiting_takeable + 1 end
      if rawget(inst, '_errand_created_listener') ~= nil then _rt.waiting_listener = _rt.waiting_listener + 1 end
      local age = radiant.gamestate.now() - (r.since or 0)
      if age < 5000 then _rt.w_lt5s = _rt.w_lt5s + 1 elseif age < 30000 then _rt.w_lt30s = _rt.w_lt30s + 1
      else _rt.w_ge30s = _rt.w_ge30s + 1 end
   end
end
IC._rt_bind, IC._rt_sample, IC.restock_think_counters = _rt_bind, _rt_sample, _rt

-- the citizen's live pathfinder searches: (mining dig searches, other searches including A*)
local function _searches(e)
   local mine, other = 0, 0
   local pf = e:get_component('stonehearth:pathfinder')
   _each_item_search(pf, function(s)
      if type(s) == 'table' and tostring(rawget(s, '_description') or ''):find('find mine to work in', 1, true) then
         mine = mine + 1
      else
         other = other + 1
      end
   end)
   _each_astar(pf, function() other = other + 1 end)
   return mine, other
end

-- the citizen's item_finder searches (stock _item_searches or V-130 k6a _sperf_searches, as v424_cell.lua:54-67)
local function _if_searches(e)
   local n = 0
   local ic = e:get_component('stonehearth:item_finder')
   if ic then
      for _ in pairs(rawget(ic, '_item_searches') or {}) do n = n + 1 end
      for _, byloc in pairs(rawget(ic, '_sperf_searches') or {}) do
         for _, byflags in pairs(byloc) do for _ in pairs(byflags) do n = n + 1 end end
      end
   end
   return n
end

-- positive control: one eligible enabled mining member, idle or not
local function _search_control(e)
   local m, o = _searches(e)
   local f = _if_searches(e)
   _mn.all_checked = _mn.all_checked + 1
   if m > 0 then _mn.all_mine = _mn.all_mine + 1 end
   if o > 0 then _mn.all_pf_other = _mn.all_pf_other + 1 end
   if f > 0 then _mn.all_if = _mn.all_if + 1 end
   if m + o + f == 0 then _mn.all_none = _mn.all_none + 1 end
end

-- one idle eligible mining member against the player's open mining zones (read-only)
local function _mining_sample(e, zones)
   _mn.checked = _mn.checked + 1
   if not zones or #zones == 0 then return end
   _mn.with_open = _mn.with_open + 1
   local connected = false
   for _, z in ipairs(zones) do
      if _mn.budget <= 0 then break end
      _mn.budget = _mn.budget - 1
      _mn.checks = _mn.checks + 1
      local ok, c = pcall(_radiant.sim.topology.are_connected, e, z)
      if not ok then _mn.errors = _mn.errors + 1 elseif c then connected = true; break end
   end
   local mine, other = _searches(e)
   if connected then _mn.connected = _mn.connected + 1 end
   if mine > 0 then
      _mn.mine_search = _mn.mine_search + 1
      if connected then _mn.mine_search_connected = _mn.mine_search_connected + 1 end
   elseif connected then
      _mn.no_search_connected = _mn.no_search_connected + 1
   end
   if other > 0 then _mn.other_search = _mn.other_search + 1 end
   if _if_searches(e) > 0 then _mn.if_search = _mn.if_search + 1 end
end
IC._mining_sample, IC._search_control, IC.mining_counters = _mining_sample, _search_control, _mn

local function _sample()
   local pops = stonehearth.population and stonehearth.population:get_non_npc_populations() or nil
   if type(pops) ~= 'table' then return false end
   _rt_bind_live()
   local seen = 0
   local ready_budget = READY_CHECKS_PER_SAMPLE
   _cr.order_budget = ORDER_CHECKS_PER_SAMPLE
   _tk.budget = REACH_CHECKS_PER_SAMPLE
   _mn.budget = MINE_CHECKS_PER_SAMPLE
   for player_id, pop in pairs(pops) do
      local okw, w = pcall(_work, player_id)
      if not okw then w = nil; _c.err = _c.err + 1; if _c.err <= 3 then log:always('IDLECENSUS work error: %s', tostring(w)) end end
      if w then
         if w.restock_queue then _c.restock_queue_samples = _c.restock_queue_samples + 1 end
         if w.mining_open > 0 then _c.mining_open_samples = _c.mining_open_samples + 1 end
         if w.mining_full > 0 then _c.mining_full_samples = _c.mining_full_samples + 1 end
      end
      local tg, mg
      if w and w.town then
         pcall(function() tg = w.town:get_task_group(RESTOCK_TG) end)
         pcall(function() mg = w.town:get_task_group(MINING_TG) end)
      end
      local tg_workers = tg and tg:get_workers() or {}
      local tg_disabled = tg and tg:get_disabled_workers() or {}
      local cits = pop and pop.get_citizens and pop:get_citizens()
      if cits then
         for _, e in cits:each() do
            if e and e:is_valid() then
               seen = seen + 1
               local id = e:get_id()
               local ai = e:get_component('stonehearth:ai')
               local key = ai and ai._sv and ai._sv.status_text_key or nil
               local jc = e:get_component('stonehearth:job')
               local job = _short(jc and jc.get_job_uri and jc:get_job_uri() or nil)
               local J = _jobs[job]
               if not J then J = { n = 0, idle = 0 }; _jobs[job] = J end
               J.n = J.n + 1
               _keys[_short(key)] = (_keys[_short(key)] or 0) + 1
               local JK = _jobkeys[player_id .. '/' .. job]
               if not JK then JK = {}; _jobkeys[player_id .. '/' .. job] = JK end
               JK[_short(key)] = (JK[_short(key)] or 0) + 1
               _c.cit = _c.cit + 1
               local is_idle = key == IDLE
               local okc, nb = pcall(_crafter_sample, e, player_id, is_idle, ready_budget)
               if okc then ready_budget = nb else _c.err = _c.err + 1 end
               if is_idle then
                  _c.idle = _c.idle + 1
                  J.idle = J.idle + 1
                  if job == 'worker' then
                     _c.idle_worker = _c.idle_worker + 1
                     if w and w.restock_queue then _c.idle_worker_restock = _c.idle_worker_restock + 1 end
                     if w and w.mining_open > 0 then _c.idle_worker_mining = _c.idle_worker_mining + 1 end
                  end
                  local r = (_run[e] or 0) + 1
                  _run[e] = r
                  if r == LONG_RUN then _c.long_runs = _c.long_runs + 1 end
               else
                  _run[e] = nil
               end

               -- eligible citizens: where the idle ones wait
               local now_held = w and w.executors[id] or nil
               local h = _held[id]
               if h and _consider_ended(h, now_held) then _held[id] = nil; h = nil end
               if now_held and not now_held.started and not h then
                  _held[id] = { errand = now_held.errand, d = now_held.d, since = _c.samples }
                  h = _held[id]
               end
               if tg_workers[id] and not tg_disabled[id] then
                  _w.eligible = _w.eligible + 1
                  if not ai then _w.no_ai = _w.no_ai + 1 elseif key == '' or key == nil then _w.blank = _w.blank + 1 end
                  local okp, wp = pcall(radiant.entities.get_work_player_id, e)
                  if okp and wp ~= player_id then _w.work_player_other = _w.work_player_other + 1 end
                  local mining_ok = false
                  if mg and mg:get_workers()[id] then
                     _w.mining_member = _w.mining_member + 1
                     if mg:get_disabled_workers()[id] then _w.mining_disabled = _w.mining_disabled + 1 else mining_ok = true end
                  end
                  if mining_ok then
                     local okc2 = pcall(_search_control, e)
                     if not okc2 then _c.err = _c.err + 1 end
                  end
                  if is_idle and mining_ok and w then
                     local okm = pcall(_mining_sample, e, w.open_zones)
                     if not okm then _c.err = _c.err + 1 end
                  end
                  if is_idle then
                     _w.idle = _w.idle + 1
                     if w and w.restock_work then _w.idle_restock_work = _w.idle_restock_work + 1 end
                     local tany
                     if w and w.restock_dir and not now_held then
                        local okt, a = pcall(_takeable_sample, w.restock_dir, e, radiant.gamestate.now())
                        if not okt then _c.err = _c.err + 1 else tany = a end
                     end
                     if _rt.bound == 1 and not pcall(_rt_sample, e, tany) then _c.err = _c.err + 1 end
                     local dst = _astar_destinations(e)
                     local cls
                     if now_held and now_held.started then
                        cls = 'held_run'
                        _w.held_run_idle = _w.held_run_idle + 1
                     elseif now_held then
                        local item = now_held.errand.main_item
                        local item_id = item and item:is_valid() and item:get_id()
                        local cont_id
                        pcall(function()
                           local c = stonehearth.inventory:get_inventory(player_id):container_for(item)
                           cont_id = c and c:get_id()
                        end)
                        if (item_id and dst[item_id]) or (cont_id and dst[cont_id]) then cls = 'consider_path'
                        elseif next(dst) then cls = 'consider_search'
                        else cls = 'consider_none' end
                        _w[cls] = _w[cls] + 1
                        if h and _c.samples - h.since >= STUCK_SAMPLES then _stuck_row(e, h, cls, dst) end
                     elseif next(dst) then
                        cls = 'search'; _w.search = _w.search + 1
                     else
                        local bp = e:get_component('stonehearth:storage')
                        if bp and not bp:is_empty() then cls = 'backpack'; _w.backpack = _w.backpack + 1
                        else cls = 'none'; _w.none = _w.none + 1 end
                     end
                     -- any live search at all (pathfinder or item_finder): thinking about something vs nothing to think about
                     local oks, sm, so = pcall(_searches, e)
                     local okf, sf = pcall(_if_searches, e)
                     if oks and okf and (sm + so + sf) > 0 then _w.idle_any_search = _w.idle_any_search + 1
                     else _w.idle_no_search = _w.idle_no_search + 1 end
                  end
               end
            end
         end
      end
   end
   return seen > 0
end

local function _row(kind)
   local jobs = {}
   for j, v in pairs(_jobs) do jobs[#jobs + 1] = { j = j, n = v.n, idle = v.idle } end
   table.sort(jobs, function(a, b) return a.n > b.n end)
   local jp = {}
   for i = 1, math.min(#jobs, 8) do jp[#jp + 1] = string.format('%s=%d/%d', jobs[i].j, jobs[i].idle, jobs[i].n) end
   local keys = {}
   for k, n in pairs(_keys) do keys[#keys + 1] = { k = k, n = n } end
   table.sort(keys, function(a, b) return a.n > b.n end)
   local kp = {}
   for i = 1, math.min(#keys, TOP_KEYS) do kp[#kp + 1] = keys[i].k .. '=' .. keys[i].n end
   local share = _c.cit > 0 and (_c.idle / _c.cit) or 0
   -- after the first row: every stress-save census had 15 idle samples in its first minute (the AIs starting after the
   -- load), so the whole-window share mixes that one-off warm-up into the steady share; awake excludes sleep_in_bed
   local sleep = _keys['sleep_in_bed'] or 0
   if not _c.w0 then _c.w0 = { cit = _c.cit, idle = _c.idle, sleep = sleep } end
   local w0 = _c.w0
   local s_all, s_awake = _c.cit - w0.cit, (_c.cit - w0.cit) - (sleep - w0.sleep)
   log:always('IDLECENSUS %s samples=%d citizen_samples=%d idle=%d idle_share=%.4f long_idle_runs=%d idle_worker=%d idle_worker_with_restock_queue=%d idle_worker_with_open_mining=%d samples_restock_queue=%d samples_mining_open=%d samples_mining_full=%d jobs[idle/n] %s keys %s after_row1[idle=%d all=%d awake=%d share=%.4f awake_share=%.4f] err=%d',
      kind, _c.samples, _c.cit, _c.idle, share, _c.long_runs, _c.idle_worker, _c.idle_worker_restock, _c.idle_worker_mining,
      _c.restock_queue_samples, _c.mining_open_samples, _c.mining_full_samples, table.concat(jp, ' '), table.concat(kp, ' '),
      _c.idle - w0.idle, s_all, s_awake, s_all > 0 and (_c.idle - w0.idle) / s_all or 0,
      s_awake > 0 and (_c.idle - w0.idle) / s_awake or 0, _c.err)
   local names = {}
   for key in pairs(_dirs) do names[#names + 1] = key end
   table.sort(names)
   for _, key in ipairs(names) do
      local D = _dirs[key]
      local s = math.max(D.samples, 1)
      log:always('IDLECENSUS DIR %s %s samples=%d errands_avg=%.2f max_avg=%.2f at_cap=%d running=%d considered=%d lapsed=%d open=%d finished=%d canceled=%d planned_items_finished=%d offered=%d reoffered=%d started=%d ev_canceled=%d queued_avg=%.1f failed_avg=%.1f reconsidering_avg=%.1f',
         kind, key, D.samples, D.errands / s, D.maxe / s, D.at_cap, D.running, D.considered, D.lapsed, D.open, D.finished,
         D.canceled, D.planned_items, D.offered, D.reoffered, D.started, D.ev_canceled, D.queued / s, D.failed / s, D.recon / s)
   end
   log:always('IDLECENSUS WAIT %s eligible_samples=%d idle=%d idle_with_restock_work=%d consider_path=%d consider_search=%d consider_none=%d held_run=%d search=%d backpack=%d none=%d blank=%d no_ai=%d work_player_other=%d mining_member=%d mining_disabled=%d idle_any_search=%d idle_no_search=%d',
      kind, _w.eligible, _w.idle, _w.idle_restock_work, _w.consider_path, _w.consider_search, _w.consider_none, _w.held_run_idle,
      _w.search, _w.backpack, _w.none, _w.blank, _w.no_ai, _w.work_player_other, _w.mining_member, _w.mining_disabled,
      _w.idle_any_search, _w.idle_no_search)
   log:always('IDLECENSUS CONSIDER %s ended=%d to_run=%d to_canceled=%d to_lost=%d to_finished=%d to_unknown=%d dur_le5s=%d dur_le30s=%d dur_le270s=%d dur_gt270s=%d',
      kind, _k.ended, _k.to_run, _k.to_canceled, _k.to_lost, _k.to_finished, _k.to_unknown, _k.d_le1, _k.d_le6, _k.d_le54, _k.d_gt54)
   log:always('IDLECENSUS CRAFTER %s samples=%d idle=%d idle_no_orders=%d idle_all_stuck=%d idle_some_stuck=%d idle_searching=%d idle_stuck_ready=%d stuck_timer=%d periodic_timer=%d searching=%d stuck_orders=%d ready_checks=%d ready_errors=%d best[ready=%d stale=%d missing=%d not_mine=%d satisfied=%d] order_checks=%d order_errors=%d ready_orch[waiting=%d has_order=%d other=%d none=%d] has_order_phase[collect=%d craft=%d drop=%d between=%d]',
      kind, _cr.samples, _cr.idle, _cr.idle_no_orders, _cr.idle_all_stuck, _cr.idle_some_stuck, _cr.idle_searching,
      _cr.idle_stuck_ready, _cr.stuck_timer, _cr.periodic_timer, _cr.searching, _cr.stuck_orders, _cr.ready_checks, _cr.ready_errors,
      _cr.idle_ready, _cr.idle_stale, _cr.idle_missing, _cr.idle_not_mine, _cr.idle_satisfied, _cr.order_checks, _cr.order_errors,
      _cr.ready_waiting, _cr.ready_has_order, _cr.ready_other, _cr.ready_no_orch,
      _cr.phase_collect, _cr.phase_craft, _cr.phase_drop, _cr.phase_between)
   local v965 = 'v965=none'
   pcall(function()
      local m = require 'patches.v965_leasewake'
      local c = m and m.counters
      if c then
         v965 = string.format('v965=[leases=%d wakes=%d started=%d given_up=%d gone=%d refreshed=%d held_back=%d faults=%d]',
            c.leases, c.wakes, c.started, c.given_up, c.gone, c.refreshed, c.held_back, c.faults)
      end
   end)
   log:always('IDLECENSUS TAKEABLE %s idle_checked=%d idle_with_takeable=%d idle_with_lapsed_takeable=%d takeable=%d lapsed=%d reach_checks=%d reach_errors=%d %s',
      kind, _tk.checked, _tk.idle_takeable, _tk.idle_takeable_lapsed, _tk.takeable, _tk.lapsed, _tk.reach_checks, _tk.reach_errors, v965)
   log:always('IDLECENSUS RESTOCKTHINK %s bound=%d bind_err=%d idle[unseen=%d waiting=%d holding=%d started=%d stopped=%d] waiting[takeable=%d listener=%d lt5s=%d lt30s=%d ge30s=%d] takes=%d take_fails=%d retry_fails=%d waits_ended[taken=%d rethought=%d le1s=%d le5s=%d le30s=%d gt30s=%d total_ms=%d] faults=%d',
      kind, _rt.bound, _rt.bind_err, _rt.unseen, _rt.waiting, _rt.holding, _rt.started, _rt.stopped, _rt.waiting_takeable,
      _rt.waiting_listener, _rt.w_lt5s, _rt.w_lt30s, _rt.w_ge30s, _rt.takes, _rt.take_fails, _rt.retry_fails, _rt.waits_taken,
      _rt.waits_rethought, _rt.wt_le1s, _rt.wt_le5s, _rt.wt_le30s, _rt.wt_gt30s, _rt.wt_ms, _rt.faults)
   log:always('IDLECENSUS MINING %s idle_checked=%d with_open_zone=%d connected=%d mine_search=%d mine_search_connected=%d no_search_connected=%d other_search=%d if_search=%d checks=%d errors=%d all[checked=%d mine=%d pf_other=%d if=%d none=%d]',
      kind, _mn.checked, _mn.with_open, _mn.connected, _mn.mine_search, _mn.mine_search_connected, _mn.no_search_connected,
      _mn.other_search, _mn.if_search, _mn.checks, _mn.errors, _mn.all_checked, _mn.all_mine, _mn.all_pf_other, _mn.all_if,
      _mn.all_none)
   local jobs2 = {}
   for j in pairs(_jobkeys) do jobs2[#jobs2 + 1] = j end
   table.sort(jobs2)
   for _, j in ipairs(jobs2) do
      local ks, tot = {}, 0
      for k, n in pairs(_jobkeys[j]) do ks[#ks + 1] = { k = k, n = n }; tot = tot + n end
      table.sort(ks, function(a, b) if a.n ~= b.n then return a.n > b.n end return a.k < b.k end)
      local kp = {}
      for i = 1, math.min(#ks, 6) do kp[#kp + 1] = ks[i].k .. '=' .. ks[i].n end
      log:always('IDLECENSUS JOB %s %s n=%d %s', kind, j, tot, table.concat(kp, ' '))
   end
end

-- ---------------------------------------------------------------- movement (2026-11-11, Alviun: the hearthlings' whole
-- idle time on the stress test save). The status text says 'idle' under 1 % of the time; standing time under any other
-- status was not seen. Once a real second: every citizen's status key against how far it moved since the last second
-- (same cell, under 2 blocks, 2 or more), whether a standing citizen carries something, and the samples inside a stand
-- of LONG_STILL seconds or more at one cell under one status. Per status key and per job. Reads only.
local MOVE_MS, LONG_STILL = 1000, 10
local _mv, _mvjob, _mvlast = {}, {}, {}
local _mvc = { samples = 0, err = 0 }
local _mv_interval = nil

local function _mv_cell(tb, key)
   local v = tb[key]
   if not v then
      v = { n = 0, d0 = 0, d1 = 0, dm = 0, carry0 = 0, long = 0 }
      tb[key] = v
   end
   return v
end

-- A hearthling that has stood STAND_S seconds at one cell under a hauling status, described once (at most
-- STAND_ROWS rows): what it holds, its posture and parent, its restock errands as the directors list them, and
-- V-1107's own record of it.
local STAND_S, STAND_ROWS = 30, 10
local _stand_done, _stand_n = {}, 0
local STAND_KEYS = { restock = true, collect_ingredient = true, move_item_to_storage = true, collect_building_material = true }

local function _stand_row(e, player_id, key, loc)
   local id = e:get_id()
   if _stand_done[id] or _stand_n >= STAND_ROWS then return end
   _stand_done[id] = true
   _stand_n = _stand_n + 1
   local parts = {}
   local function add(k, f)
      local ok, v = pcall(f)
      parts[#parts + 1] = k .. '=' .. tostring(ok and v or 'err')
   end
   add('carrying', function() local c = radiant.entities.get_carrying(e); return c and c:get_uri() or 'no' end)
   add('backpack_empty', function() local bp = e:get_component('stonehearth:storage'); return bp and bp:is_empty() end)
   add('posture', function() return radiant.entities.get_posture(e) end)
   add('parent', function() local m = e:get_component('mob'); local par = m and m:get_parent(); return par and par:is_valid() and (par:get_uri() ~= '' and par:get_uri() or ('entity_' .. par:get_id())) or 'none' end)
   add('sleepiness', function() local r = e:get_component('stonehearth:expendable_resources'); return r and string.format('%.0f', r:get_value('sleepiness') or -1) end)
   add('errands', function()
      local out = {}
      local inv = stonehearth.inventory:get_inventory(player_id)
      for tname, tval in pairs(stonehearth.constants.inventory.restock_director.types) do
         local d = inv._restock_directors and inv._restock_directors[tval]
         for eid, er in pairs(d and d._errands or {}) do
            if er.executor == e then
               out[#out + 1] = string.format('%s:%s:%s:item_%s:storage_%s', tname, tostring(eid), er.lease_expiry == nil and 'started' or 'considered',
                  (er.main_item and er.main_item:is_valid()) and _where(er.main_item) or 'gone', (er.storage and er.storage:is_valid()) and _where(er.storage) or 'gone')
            end
         end
      end
      return #out > 0 and table.concat(out, ',') or 'none'
   end)
   add('v1107', function()
      local V = require 'patches.v1107_haultrip'
      local run, blk = V._running[id], V._blocked[id]
      local nb = 0
      for _ in pairs(blk or {}) do nb = nb + 1 end
      return string.format('running_%s/blocked_%d', run and tostring(run.id) or 'no', nb)
   end)
   log:always('IDLECENSUS HAULSTAND citizen=%d job=%s status=%s at=%d,%d,%d %s', id,
      _short((e:get_component('stonehearth:job') or {}).get_job_uri and e:get_component('stonehearth:job'):get_job_uri() or nil), key, loc.x, loc.y, loc.z,
      table.concat(parts, ' '))
end

local function _mv_sample()
   local pops = stonehearth.population and stonehearth.population:get_non_npc_populations() or nil
   if type(pops) ~= 'table' then return end
   local any = false
   for player_id, pop in pairs(pops) do
      local cits = pop and pop.get_citizens and pop:get_citizens()
      if cits then
         for _, e in cits:each() do
            if e and e:is_valid() then
               any = true
               local id = e:get_id()
               local ai = e:get_component('stonehearth:ai')
               local key = _short(ai and ai._sv and ai._sv.status_text_key or nil)
               local loc = radiant.entities.get_world_grid_location(e)
               local last = _mvlast[id]
               if loc and last then
                  local dx, dz = loc.x - last.x, loc.z - last.z
                  local d2 = dx * dx + dz * dz
                  local jc = e:get_component('stonehearth:job')
                  local jt = _mvjob[player_id .. '/' .. _short(jc and jc.get_job_uri and jc:get_job_uri() or nil)]
                  if not jt then
                     jt = {}
                     _mvjob[player_id .. '/' .. _short(jc and jc.get_job_uri and jc:get_job_uri() or nil)] = jt
                  end
                  local a, b = _mv_cell(_mv, key), _mv_cell(jt, key)
                  a.n, b.n = a.n + 1, b.n + 1
                  if d2 == 0 then
                     a.d0, b.d0 = a.d0 + 1, b.d0 + 1
                     if radiant.entities.get_carrying(e) then a.carry0, b.carry0 = a.carry0 + 1, b.carry0 + 1 end
                     last.run = (key == last.key) and last.run + 1 or 1
                     -- the whole stand counts once it reaches LONG_STILL
                     local add = last.run == LONG_STILL and LONG_STILL or (last.run > LONG_STILL and 1 or 0)
                     if add > 0 then a.long, b.long = a.long + add, b.long + add end
                     if last.run == STAND_S and STAND_KEYS[key] then pcall(_stand_row, e, player_id, key, loc) end
                  else
                     if d2 < 4 then a.d1, b.d1 = a.d1 + 1, b.d1 + 1 else a.dm, b.dm = a.dm + 1, b.dm + 1 end
                     last.run = 0
                  end
                  last.x, last.z, last.key = loc.x, loc.z, key
               elseif loc then
                  _mvlast[id] = { x = loc.x, z = loc.z, key = key, run = 0 }
               end
            end
         end
      end
   end
   if any then _mvc.samples = _mvc.samples + 1 end
end

local function _mv_line(tb, top)
   local ks = {}
   for k, v in pairs(tb) do ks[#ks + 1] = { k = k, v = v } end
   table.sort(ks, function(x, y) if x.v.n ~= y.v.n then return x.v.n > y.v.n end return x.k < y.k end)
   local parts, n = {}, 0
   for i = 1, #ks do
      local v = ks[i].v
      n = n + v.n
      if i <= top then parts[#parts + 1] = string.format('%s=%d/%d/%d/%d/%d/%d', ks[i].k, v.n, v.d0, v.d1, v.dm, v.carry0, v.long) end
   end
   return n, table.concat(parts, ' ')
end

local function _mv_rows(kind)
   if _mvc.samples == 0 then return end
   local n, line = _mv_line(_mv, 48)
   log:always('IDLECENSUS MOVE %s samples=%d citizen_samples=%d err=%d long_s=%d [key=n/same_cell/under_2/moved/standing_carrying/in_long_stand] %s',
      kind, _mvc.samples, n, _mvc.err, LONG_STILL, line)
   local jobs = {}
   for j in pairs(_mvjob) do jobs[#jobs + 1] = j end
   table.sort(jobs)
   for _, j in ipairs(jobs) do
      local jn, jl = _mv_line(_mvjob[j], 14)
      log:always('IDLECENSUS JOBMOVE %s %s n=%d %s', kind, j, jn, jl)
   end
end

IC._mv_sample, IC._mv_rows, IC._mv_tables = _mv_sample, _mv_rows, function() return _mv, _mvjob, _mvc end

-- ---------------------------------------------------------------- hauling walks (2026-11-11, Alviun: was any of the
-- carrying unnecessary?). The movement rows show haulers moving, not whether the trip was needed: on Sumter 79 restock
-- errands finished and 115 were cancelled in twelve minutes. Once a real second, per restock director: every started
-- errand (an executor, no lease) is followed by its hearthling's steps until the errand is gone from the director --
-- finished, or cancelled when the director's errand_canceled named it -- or is no longer this hearthling's started
-- errand (dropped). Per outcome: errands, blocks walked, seconds, how many had something in the hands or the backpack
-- at some point, and the walk's length in four classes. Reads only; one counting listener per director.
local _hw = { act = {}, dirs = {}, out = {}, samples = 0, err = 0,
              -- part 2 (c356: 37 of 149 started errands were dropped, 8 cancelled): what the hearthling does AFTER_S
              -- seconds after a dropped or cancelled errand (its status key), where a dropped errand went, and the
              -- status keys of the walks that were 50 blocks or more
              pend = {}, after = {}, went = {}, after_far = {},
              -- part 3 (c357: 11 started errands cancelled after 290 blocks each, 10 with items in hand): who calls
              -- the director's _on_errand_failed for a started errand (the three innermost callers outside this file),
              -- and at that moment: does its hearthling hold anything, is it within 3 blocks of the storage, is the
              -- storage full. A pass-through field on the director instance, removed at FINAL.
              cancel = {},
              -- part 4: the errand a hearthling starts within REDO_S seconds of dropping one: the same errand again, another
              -- of the same director, or one of the other director (RESTOCK against INPUT_BIN: two actions whose
              -- priority follows the errand's rating, so a better rated errand of the other kind takes a running one)
              lastdrop = {}, redo = {} }
local AFTER_S, REDO_S = 2, 5

local function _hw_callers()
   local out, n = {}, 0
   for file, line in debug.traceback('', 3):gmatch('([%w_%.]+%.lua):(%d+)') do
      if file ~= 'idle_census.lua' then
         n = n + 1
         out[n] = file:gsub('%.lua$', '') .. ':' .. line
         if n == 3 then break end
      end
   end
   return table.concat(out, '<')
end

local function _hw_on_failed(d, errand_id)
   local e = (d._errands or {})[errand_id]
   local ex = e and e.executor
   if not (ex and e.lease_expiry == nil and ex:is_valid()) then return end   -- only started errands
   local who = _hw_callers()
   local c = _hw.cancel[who]
   if not c then
      c = { n = 0, holding = 0, at_storage = 0, full = 0, blocks = 0 }
      _hw.cancel[who] = c
   end
   c.n = c.n + 1
   local bp = ex:get_component('stonehearth:storage')
   if radiant.entities.get_carrying(ex) or (bp and not bp:is_empty()) then c.holding = c.holding + 1 end
   local st = e.storage
   if st and st:is_valid() then
      local a, b = radiant.entities.get_world_grid_location(ex), radiant.entities.get_world_grid_location(st)
      if a and b and math.abs(a.x - b.x) <= 3 and math.abs(a.z - b.z) <= 3 then c.at_storage = c.at_storage + 1 end
      local sc = st:get_component('stonehearth:storage')
      if sc and sc.is_full and sc:is_full() then c.full = c.full + 1 end
   end
   local rec = _hw.act[ex:get_id()]
   if rec and rec.id == errand_id then c.blocks = c.blocks + rec.dist end
end
local HW_CLASSES = { 5, 20, 50 }

local function _hw_out(key, what)
   local t = _hw.out[key]
   if not t then
      t = {}
      _hw.out[key] = t
   end
   local o = t[what]
   if not o then
      o = { n = 0, blocks = 0, s = 0, carried = 0, c1 = 0, c2 = 0, c3 = 0, c4 = 0 }
      t[what] = o
   end
   return o
end

local function _hw_bump(t, a, b)
   local x = t[a]
   if not x then
      x = {}
      t[a] = x
   end
   x[b] = (x[b] or 0) + 1
end

local function _hw_end(rec, what)
   if what ~= 'finished' then
      -- where the errand is now: gone, open again, another hearthling's, or back in this one's consideration
      local e = (rec.d._errands or {})[rec.id]
      local state = 'gone'
      if e then
         local ex = e.executor
         if not ex then state = 'open'
         elseif rec.ex and ex == rec.ex then state = (e.lease_expiry ~= nil) and 'reconsidered' or 'own'
         else state = 'other_hearthling' end
      end
      _hw_bump(_hw.went, what, state)
      if what == 'dropped' and rec.ex and rec.ex:is_valid() then
         _hw.lastdrop[rec.ex:get_id()] = { at = _hw.samples, key = rec.key, id = rec.id, far = rec.dist >= HW_CLASSES[3] }
      end
      _hw.pend[#_hw.pend + 1] = { ex = rec.ex, what = what, at = _hw.samples, far = rec.dist >= HW_CLASSES[3] }
   end
   local o = _hw_out(rec.key, what)
   o.n, o.blocks, o.s = o.n + 1, o.blocks + rec.dist, o.s + rec.s
   if rec.carried then o.carried = o.carried + 1 end
   if rec.dist < HW_CLASSES[1] then o.c1 = o.c1 + 1
   elseif rec.dist < HW_CLASSES[2] then o.c2 = o.c2 + 1
   elseif rec.dist < HW_CLASSES[3] then o.c3 = o.c3 + 1
   else o.c4 = o.c4 + 1 end
end

local function _hw_director(d, key)
   local W = _hw.dirs[d]
   if not W then
      W = { canceled = {} }
      W.listener = radiant.events.listen(d, 'stonehearth:restock:errand_canceled', function(errand_id)
         if errand_id ~= nil then W.canceled[errand_id] = true end
      end)
      local o_failed = d._on_errand_failed
      if type(o_failed) == 'function' and rawget(d, '_on_errand_failed') == nil then
         rawset(d, '_on_errand_failed', function(self, errand_id)
            if not pcall(_hw_on_failed, self, errand_id) then _hw.err = _hw.err + 1 end
            return o_failed(self, errand_id)
         end)
         W.wrapped = true
      end
      _hw.dirs[d] = W
   end
   local running = {}   -- executor id -> errand id
   for id, e in pairs(d._errands or {}) do
      local ex = e.executor
      if ex and e.lease_expiry == nil and ex:is_valid() then
         local cid = ex:get_id()
         running[cid] = id
         local rec = _hw.act[cid]
         if rec and (rec.d ~= d or rec.id ~= id) then
            -- it started another errand before this one was seen gone
            _hw_end(rec, (_hw.dirs[rec.d] and _hw.dirs[rec.d].canceled[rec.id]) and 'canceled' or ((rec.d._errands or {})[rec.id] and 'dropped' or 'finished'))
            rec = nil
         end
         local loc = radiant.entities.get_world_grid_location(ex)
         if not rec then
            rec = { d = d, id = id, key = key, dist = 0, s = 0, carried = false, x = loc and loc.x, z = loc and loc.z, ex = ex }
            local ld = _hw.lastdrop[cid]
            if ld then
               _hw.lastdrop[cid] = nil
               if _hw.samples - ld.at <= REDO_S then
                  local how = (ld.key == key) and ((ld.id == id) and 'same_errand' or 'same_director') or 'other_director'
                  _hw.redo[how] = (_hw.redo[how] or 0) + 1
                  if ld.far then _hw.redo['far_' .. how] = (_hw.redo['far_' .. how] or 0) + 1 end
               end
            end
            _hw.act[cid] = rec
         elseif loc then
            if rec.x then
               local dx, dz = loc.x - rec.x, loc.z - rec.z
               rec.dist = rec.dist + math.sqrt(dx * dx + dz * dz)
            end
            rec.x, rec.z = loc.x, loc.z
            rec.s = rec.s + 1
         end
         if not rec.carried then
            local bp = ex:get_component('stonehearth:storage')
            if radiant.entities.get_carrying(ex) or (bp and not bp:is_empty()) then rec.carried = true end
         end
      end
   end
   -- the started errands of this director that are no longer running for their hearthling
   for cid, rec in pairs(_hw.act) do
      if rec.d == d and running[cid] ~= rec.id then
         local what
         if W.canceled[rec.id] then what = 'canceled'
         elseif (d._errands or {})[rec.id] then what = 'dropped'
         else what = 'finished' end
         _hw_end(rec, what)
         _hw.act[cid] = nil
      end
   end
   -- a cancel is kept only until the errand is gone
   for id in pairs(W.canceled) do
      if not (d._errands or {})[id] then W.canceled[id] = nil end
   end
end

local function _hw_sample()
   local types = stonehearth.constants and stonehearth.constants.inventory and stonehearth.constants.inventory.restock_director
      and stonehearth.constants.inventory.restock_director.types
   local pops = stonehearth.population and stonehearth.population:get_non_npc_populations() or nil
   if type(pops) ~= 'table' or type(types) ~= 'table' then return end
   for player_id in pairs(pops) do
      local inv = stonehearth.inventory and stonehearth.inventory:get_inventory(player_id)
      for tname, tval in pairs(types) do
         local d = inv and inv._restock_directors and inv._restock_directors[tval]
         if d then _hw_director(d, player_id .. '/' .. tname) end
      end
   end
   _hw.samples = _hw.samples + 1
   -- what the hearthlings of dropped and cancelled errands do now
   for i = #_hw.pend, 1, -1 do
      local q = _hw.pend[i]
      if _hw.samples - q.at >= AFTER_S then
         local key = 'gone'
         if q.ex and q.ex:is_valid() then
            local ai = q.ex:get_component('stonehearth:ai')
            key = _short(ai and ai._sv and ai._sv.status_text_key or nil):match('([^%.:]+)$') or 'none'
         end
         _hw_bump(_hw.after, q.what, key)
         if q.far then _hw_bump(_hw.after_far, q.what, key) end
         table.remove(_hw.pend, i)
      end
   end
end

local function _hw_kv(t)
   local ks = {}
   for k, n in pairs(t or {}) do ks[#ks + 1] = { k = k, n = n } end
   table.sort(ks, function(a, b) if a.n ~= b.n then return a.n > b.n end return a.k < b.k end)
   local parts = {}
   for i = 1, math.min(#ks, 14) do parts[#parts + 1] = ks[i].k .. '=' .. ks[i].n end
   return table.concat(parts, ' ')
end

local function _hw_rows(kind)
   if _hw.samples == 0 then return end
   local keys = {}
   for k in pairs(_hw.out) do keys[#keys + 1] = k end
   table.sort(keys)
   local active = 0
   for _ in pairs(_hw.act) do active = active + 1 end
   for _, k in ipairs(keys) do
      local parts = {}
      for _, what in ipairs({ 'finished', 'canceled', 'dropped' }) do
         local o = _hw.out[k][what] or { n = 0, blocks = 0, s = 0, carried = 0, c1 = 0, c2 = 0, c3 = 0, c4 = 0 }
         parts[#parts + 1] = string.format('%s[n=%d blocks=%.0f s=%d carried=%d walk_lt5=%d lt20=%d lt50=%d ge50=%d]',
            what, o.n, o.blocks, o.s, o.carried, o.c1, o.c2, o.c3, o.c4)
      end
      log:always('IDLECENSUS HAULWALK %s %s samples=%d err=%d active=%d %s', kind, k, _hw.samples, _hw.err, active, table.concat(parts, ' '))
   end
   log:always('IDLECENSUS HAULAFTER %s after_s=%d dropped_went[%s] canceled_went[%s] dropped_next[%s] canceled_next[%s] dropped_far_next[%s] canceled_far_next[%s] pending=%d',
      kind, AFTER_S, _hw_kv(_hw.went.dropped), _hw_kv(_hw.went.canceled), _hw_kv(_hw.after.dropped), _hw_kv(_hw.after.canceled),
      _hw_kv(_hw.after_far.dropped), _hw_kv(_hw.after_far.canceled), #_hw.pend)
   local who = {}
   for k in pairs(_hw.cancel) do who[#who + 1] = k end
   table.sort(who, function(a, b) return _hw.cancel[a].n > _hw.cancel[b].n end)
   local parts = {}
   for i = 1, math.min(#who, 8) do
      local c = _hw.cancel[who[i]]
      parts[#parts + 1] = string.format('%s[n=%d holding=%d at_storage=%d storage_full=%d blocks=%.0f]', who[i], c.n, c.holding, c.at_storage, c.full, c.blocks)
   end
   log:always('IDLECENSUS HAULCANCEL %s started_errands_cancelled_by %s', kind, table.concat(parts, ' '))
   log:always('IDLECENSUS HAULREDO %s within_s=%d started_after_a_drop[%s]', kind, REDO_S, _hw_kv(_hw.redo))
end

local function _hw_unwatch()
   for d, W in pairs(_hw.dirs) do
      pcall(function() W.listener:destroy() end)
      if W.wrapped then rawset(d, '_on_errand_failed', nil) end
      _hw.dirs[d] = nil
   end
end
IC._hw_sample, IC._hw_rows, IC._hw_state = _hw_sample, _hw_rows, _hw

local function _tick()
   if _done then return end
   local ok, live = pcall(_sample)
   if not ok then
      _c.err = _c.err + 1
      if _c.err <= 3 then log:always('IDLECENSUS sample error: %s', tostring(live)) end
      return
   end
   if not live then return end   -- no citizens yet (loading)
   _c.samples = _c.samples + 1
   local sp = rawget(_G, 'aoc')
   local finished = (type(sp) == 'table' and sp.benchmark_done == true) or _c.samples >= MAX_SAMPLES
   if finished then
      _done = true
      _row('FINAL')
      pcall(_mv_rows, 'FINAL')
      pcall(_hw_rows, 'FINAL')
      pcall(_hw_unwatch)
      _unwatch()
      if _interval then _interval:destroy(); _interval = nil end
      if _mv_interval then _mv_interval:destroy(); _mv_interval = nil end
   elseif _c.samples % ROW_EVERY == 0 then
      _row('ROW')
      pcall(_mv_rows, 'ROW')
      pcall(_hw_rows, 'ROW')
   end
end

function IC.arm()
   if _armed then return end
   _armed = true
   if radiant.util.get_config('idle_census', false) ~= true then return end
   log:always('IDLECENSUS ARMED (read-only; sample %d ms; master patches_enabled=%s; v275_fix=%s)', SAMPLE_MS,
      tostring(radiant.util.get_config('patches_enabled', true)), tostring(radiant.util.get_config('v275_fix', true)))
   _interval = radiant.set_realtime_interval('aoc idle census', SAMPLE_MS, _tick)
   _mv_interval = radiant.set_realtime_interval('aoc idle census movement', MOVE_MS, function()
      if _done then return end
      local ok, err = pcall(_mv_sample)
      if not ok then
         _mvc.err = _mvc.err + 1
         if _mvc.err <= 3 then log:always('IDLECENSUS movement error: %s', tostring(err)) end
      end
      local okh, errh = pcall(_hw_sample)
      if not okh then
         _hw.err = _hw.err + 1
         if _hw.err <= 3 then log:always('IDLECENSUS hauling walk error: %s', tostring(errh)) end
      end
   end)
end

-- install() for the module table; the census arms on load regardless of the master switch
function IC.install(ctx)
   if ctx == 'server' then IC.arm() end
end

if radiant.is_server then
   radiant.events.listen_once(radiant, 'radiant:required_loaded', function() IC.arm() end)
end

return IC
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 6a554797
