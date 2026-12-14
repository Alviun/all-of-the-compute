--[[
   Read-only census for four performance IDs whose next gate is a figure from a real town (gate perf1201_census,
   default off; test sessions only, lib/test_modules). Each part wraps the live method outermost, calls it unchanged
   and counts around it; one PERF1201 row a minute with the totals since install.
     V-1479  AceCraftOrder:conditions_fulfilled, "maintain" orders (ace_craft_order.lua:550-599): calls, items the
             loop walks, microseconds, and the calls a pre-check could skip (stock count + being made below the target,
             counted outside the timed call).
     V-1476  radiant.entities.output_items (ACE ace_entities.lua): calls with no items and no spawns, and their time.
     V-1456  AceFarmerFieldComponent:_update_effective_humidity_level: level changes, the ones between two levels
             without puddles (the full puddle sweep), plots swept, and time.
     V-1388  FindBestReachableEntityByType:_set_result (after V-599): publications, and the ones that publish again the
             same item and rating while the action is already ready (the same pair republished in one readiness).
     V-1494  WaitForTownInventorySpace (stock wait_for_town_inventory_space_action.lua): listeners alive per inventory
             (highest overlap), start/stop pairs and fullness dispatches.
]]
local P = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('perf1201'))
local _installed = false
local now_us = function() return require('lib.clock_us').now_us() end
local _c = {
   cf_calls = 0, cf_us = 0, cf_items = 0, cf_skippable = 0, cf_skippable_us = 0, cf_skippable_items = 0,
   out_calls = 0, out_empty = 0, out_empty_us = 0, out_us = 0,
   hum_calls = 0, hum_changes = 0, hum_sweeps = 0, hum_plots = 0, hum_sweep_us = 0, hum_us = 0,
   fb_calls = 0, fb_same = 0, fb_ready_other = 0, path_starts = 0, path_aborted = 0, path_restart_same = 0, path_restart_2s = 0, path_restart_jobs = 0, path_restart_steps = 0, path_done = 0, cal_dead_dropped = 0, cal_dead_reset = 0, cal_fires = 0,
   inv_starts = 0, inv_stops = 0, inv_dispatch = 0, inv_live = 0, inv_max_one = 0, inv_inventories = 0, inv_start_us = 0, inv_stop_us = 0,
}
P.counters = _c
local _live = {}   -- inventory -> live waiters

local function _craft()
   local CO = radiant.mods.require('stonehearth.components.workshop.craft_order')
   assert(type(CO) == 'table' and type(CO.conditions_fulfilled) == 'function', 'CraftOrder.conditions_fulfilled missing')
   local orig = CO.conditions_fulfilled
   CO.conditions_fulfilled = function(self, crafter, ...)
      local cond = self._sv and self._sv.condition
      if not (cond and cond.type == 'maintain') then return orig(self, crafter, ...) end
      local t0 = now_us()
      local r = orig(self, crafter, ...)
      local dt = now_us() - t0
      pcall(function()
         _c.cf_calls = _c.cf_calls + 1
         _c.cf_us = _c.cf_us + dt
         local making = self._sv.curr_crafter_count or 0
         if crafter and self:has_current_crafter(crafter) then making = making - 1 end
         making = making * (self._num_primary_product_per_craft or 1)
         local uris = { self:_get_primary_product_uri(self._recipe.produces) }
         if self._recipe.ace_smart_crafter_consider_as and #self._recipe.ace_smart_crafter_consider_as > 0 then
            uris[#uris + 1] = self:_get_primary_product_uri(self._recipe.ace_smart_crafter_consider_as)
         end
         local n = 0
         for _, uri in ipairs(uris) do
            local d = self._inventory:get_items_of_type(uri)
            if d and d.items then for _ in pairs(d.items) do n = n + 1 end end
         end
         _c.cf_items = _c.cf_items + n
         if making < cond.at_least and making + n < cond.at_least then
            _c.cf_skippable = _c.cf_skippable + 1
            _c.cf_skippable_us = _c.cf_skippable_us + dt
            _c.cf_skippable_items = _c.cf_skippable_items + n
         end
      end)
      return r
   end
end

local function _output()
   local E = radiant.entities
   assert(type(E.output_items) == 'function', 'radiant.entities.output_items missing')
   local orig = E.output_items
   E.output_items = function(uris, origin, min_radius, max_radius, options, ...)
      local empty = type(uris) == 'table' and next(uris) == nil and not (type(options) == 'table' and type(options.spawns) == 'table' and next(options.spawns) ~= nil)
      local t0 = now_us()
      local a, b, c = orig(uris, origin, min_radius, max_radius, options, ...)
      local dt = now_us() - t0
      _c.out_calls = _c.out_calls + 1
      _c.out_us = _c.out_us + dt
      if empty then _c.out_empty = _c.out_empty + 1; _c.out_empty_us = _c.out_empty_us + dt end
      return a, b, c
   end
end

local function _humidity()
   local F = radiant.mods.require('stonehearth.components.farmer_field.farmer_field_component')
   assert(type(F) == 'table' and type(F._update_effective_humidity_level) == 'function', 'FarmerField._update_effective_humidity_level missing')
   local orig = F._update_effective_humidity_level
   local EXTRA = stonehearth.constants.farming.water_levels.EXTRA
   F._update_effective_humidity_level = function(self, ...)
      local before = self._sv and self._sv.effective_humidity_level
      local t0 = now_us()
      local r = orig(self, ...)
      local dt = now_us() - t0
      pcall(function()
         _c.hum_calls = _c.hum_calls + 1
         _c.hum_us = _c.hum_us + dt
         local after = self._sv.effective_humidity_level
         if after ~= before then
            _c.hum_changes = _c.hum_changes + 1
            if after ~= EXTRA and before ~= EXTRA then
               _c.hum_sweeps = _c.hum_sweeps + 1
               _c.hum_sweep_us = _c.hum_sweep_us + dt
               for _, row in pairs(self._sv.contents or {}) do for _ in pairs(row) do _c.hum_plots = _c.hum_plots + 1 end end
            end
         end
      end)
      return r
   end
end

local function _inventory()
   -- the table the AI service holds (load_script by alias, as the V-1420 diagnostics did for goto_sleep)
   local W = radiant.mods.load_script('stonehearth:actions:wait_for_town_inventory_space')
   if type(W) == 'table' and rawget(W, '_base_action') then W = rawget(W, '_base_action') end
   assert(type(W) == 'table' and type(W.start_thinking) == 'function' and type(W.stop_thinking) == 'function', 'WaitForTownInventorySpace missing')
   local st, sp, on = W.start_thinking, W.stop_thinking, W._on_inventory_fullness_changed
   W.start_thinking = function(self, ...)
      local t0 = now_us()
      local r = st(self, ...)
      _c.inv_start_us = _c.inv_start_us + (now_us() - t0)
      pcall(function()
         _c.inv_starts = _c.inv_starts + 1
         local inv = self._inventory_listener and self._inventory
         if inv and not rawget(self, '_perf1201_inv') then
            rawset(self, '_perf1201_inv', inv)
            if not _live[inv] then _live[inv] = 0; _c.inv_inventories = _c.inv_inventories + 1 end
            _live[inv] = _live[inv] + 1
            _c.inv_live = _c.inv_live + 1
            if _live[inv] > _c.inv_max_one then _c.inv_max_one = _live[inv] end
         end
      end)
      return r
   end
   W.stop_thinking = function(self, ...)
      pcall(function()
         _c.inv_stops = _c.inv_stops + 1
         local inv = rawget(self, '_perf1201_inv')
         if inv then
            rawset(self, '_perf1201_inv', nil)
            _live[inv] = math.max(0, (_live[inv] or 1) - 1)
            _c.inv_live = math.max(0, _c.inv_live - 1)
         end
      end)
      local t0 = now_us()
      local r = sp(self, ...)
      _c.inv_stop_us = _c.inv_stop_us + (now_us() - t0)
      return r
   end
   if type(on) == 'function' then
      W._on_inventory_fullness_changed = function(self, ...)
         _c.inv_dispatch = _c.inv_dispatch + 1
         return on(self, ...)
      end
   end
end

local function _findbest()
   local FB = radiant.mods.require('stonehearth.ai.actions.find_best_reachable_entity_by_type')
   assert(type(FB) == 'table' and type(FB._set_result) == 'function', 'FindBest._set_result missing')
   local orig = FB._set_result
   local LAST = setmetatable({}, { __mode = 'k' })
   FB._set_result = function(self, item, rating, ...)
      pcall(function()
         _c.fb_calls = _c.fb_calls + 1
         if self._ready then
            local l = LAST[self]
            if l and l.item == item and l.rating == rating then _c.fb_same = _c.fb_same + 1 else _c.fb_ready_other = _c.fb_ready_other + 1 end
         end
      end)
      local r = orig(self, item, rating, ...)
      pcall(function()
         if self._ready and self._result == item then LAST[self] = { item = item, rating = rating } end
      end)
      return r
   end
end

-- V-1388's price: the path search to an entity (stock find_path_to_reachable_entity) that is stopped while its search
-- still runs, and started again for the same hearthling and the same destination in the same game tick
local LAST_STOP = {}
-- V-1107 «varför avbryts de» (Alviun 2026-12-01): why a started restock errand ended unfinished. The director struck it
-- (_on_errand_failed while the errand was open, by the calling path: another hearthling found it invalid in
-- take_errand_to_consider, mark_errand_failed (an item no longer to be stored, or a consider timeout), or the storage's
-- fullness listener), or the AI stopped it with the errand still standing; for those, the first activity of the
-- hearthling one game tick later. Per cause: errands, their A* steps, and how many carried the item when they stopped.
local WHY = {}       -- cause -> { n, steps, carrying }
local NEXT = {}      -- activity after an interruption -> n
local NEXT_N = 0
local NEXT_OTHER, NEXT_OTHER_N = {}, 0
local NEXTSTEPS, NEXTCARRY = {}, {}   -- per class: the A* steps of the stopped errands, and how many carried the item   -- the first activity sets classed 'other'
local BYERR = setmetatable({}, { __mode = 'k' })   -- director -> { errand id -> entity id }
local FAILLINE = {}  -- linedefined of an unknown calling path -> n   -- entity id -> { steps, tick } of the last native A* job stopped for it (V-1388's price)
local function _paths()
   local F = radiant.mods.load_script('stonehearth:actions:find_path_to_reachable_entity')
   if type(F) == 'table' and rawget(F, '_base_action') then F = rawget(F, '_base_action') end
   assert(type(F) == 'table' and type(F.start_thinking) == 'function' and type(F.stop_thinking) == 'function', 'FindPathToReachableEntity missing')
   local st, sp = F.start_thinking, F.stop_thinking
   -- keyed by entity id: the action receives a new userdata wrapper for the same entity on every call, so a table keyed
   -- by the wrapper never finds the earlier search (the first two runs of this census counted 0 restarts that way)
   local LAST = {}   -- entity id -> { dest id, tick } of its last aborted search
   F.start_thinking = function(self, ai, entity, args, ...)
      pcall(function()
         _c.path_starts = _c.path_starts + 1
         local l = LAST[entity:get_id()]
         local d = args and args.destination
         if l and d and d.get_id and l.dest == d:get_id() then
            local dt = radiant.gamestate.now() - l.tick
            if dt == 0 then
               _c.path_restart_same = _c.path_restart_same + 1
               local ls = LAST_STOP[entity:get_id()]
               if ls and ls.tick == l.tick then
                  _c.path_restart_jobs = _c.path_restart_jobs + 1
                  _c.path_restart_steps = _c.path_restart_steps + ls.steps
               end
            end
            if dt >= 0 and dt <= 2000 then _c.path_restart_2s = _c.path_restart_2s + 1 end
         end
      end)
      return st(self, ai, entity, args, ...)
   end
   F.stop_thinking = function(self, ai, entity, args, ...)
      pcall(function()
         if rawget(self, '_pathfinder') and self._destination and self._destination.get_id then
            _c.path_aborted = _c.path_aborted + 1
            LAST[entity:get_id()] = { dest = self._destination:get_id(), tick = radiant.gamestate.now() }
         elseif rawget(self, '_ready') then
            _c.path_done = _c.path_done + 1
         end
      end)
      return sp(self, ai, entity, args, ...)
   end
end

-- V-1420's question: the dead alarms the calendar lets go (popped dead from the future heap, or left out of the past
-- list at midnight); each is a controller whose datastore nothing in Lua holds any more
local function _calendar()
   local CS = radiant.mods.require('stonehearth.services.server.calendar.calendar_service')
   assert(type(CS) == 'table' and type(CS._fire_alarms) == 'function' and type(CS._reset_all_alarms) == 'function', 'calendar methods missing')
   local fire, reset = CS._fire_alarms, CS._reset_all_alarms
   CS._fire_alarms = function(self, ...)
      pcall(function()
         -- every entry due now is popped by this call: read them in place (the heap is not touched)
         local now = self._sv.seconds_today
         local h = self._sv._future_alarms
         for i = 1, h.size do
            local e = h._heap[i]
            if e and e.value <= now and e.data then
               if e.data:is_dead() then _c.cal_dead_dropped = _c.cal_dead_dropped + 1 else _c.cal_fires = _c.cal_fires + 1 end
            end
         end
      end)
      return fire(self, ...)
   end
   CS._reset_all_alarms = function(self, ...)
      pcall(function()
         for _, a in pairs(self._sv._past_alarms or {}) do if a:is_dead() then _c.cal_dead_reset = _c.cal_dead_reset + 1 end end
      end)
      return reset(self, ...)
   end
end

-- V-1107 on the server thread: the native A* work done for each started restock errand, by how the errand ended. A
-- started errand (ACE ExecuteRestockErrand:start) is open per hearthling (by id) until its stop; it finished when the
-- director's finish_errand ran for that hearthling and errand in between, else it was given up. Every native A* job
-- the pathfinder component stops (AStarSearch:_stop_pathfinder, its last destination removed, solved or not) books its
-- own step count (get_progress() 'steps:', read before the stock body destroys it, as astar_census.lua does) to the
-- total and to the hearthling's open errand, if any.
local H = { open = {}, fin = 0, unfin = 0, fin_steps = 0, unfin_steps = 0, fin_jobs = 0, unfin_jobs = 0,
            steps = 0, jobs = 0, parse_miss = 0, sample = '',
            fin_in = 0, unfin_in = 0, fin_st = 0, unfin_st = 0 }   -- by the errand's storage: input crate or any other
local function _haul()
   local F = radiant.mods.require('stonehearth.ai.actions.execute_restock_errand_action')
   local A = type(F) == 'table' and rawget(F, '_base_action') or nil
   local RD = radiant.mods.require('stonehearth.services.server.inventory.restock_director')
   local AS = radiant.mods.require('stonehearth.components.pathfinder.astar_search')
   assert(type(A) == 'table' and type(A.start) == 'function' and type(A.stop) == 'function', 'ExecuteRestockErrand missing')
   assert(type(RD) == 'table' and type(RD.finish_errand) == 'function', 'RestockDirector.finish_errand missing')
   local o_stop = type(AS) == 'table' and rawget(AS, '_stop_pathfinder')
   assert(type(o_stop) == 'function', 'AStarSearch._stop_pathfinder missing')
   local a_start, a_stop, o_finish = A.start, A.stop, RD.finish_errand
   A.start = function(self, ai, entity, args, ...)
      local r = a_start(self, ai, entity, args, ...)
      pcall(function()
         if self._started and self._errand_id then
            local kind = 'st'
            pcall(function()
               local e = self._restock_director._errands[self._errand_id]
               local sc = e and e.storage and e.storage:get_component('stonehearth:storage')
               if sc and sc:get_type() == 'input_crate' then kind = 'in' end
            end)
            H.open[entity:get_id()] = { errand = self._errand_id, steps = 0, jobs = 0, done = false, kind = kind }
            local d = self._restock_director
            BYERR[d] = BYERR[d] or {}
            BYERR[d][self._errand_id] = entity:get_id()
         end
      end)
      return r
   end
   local o_failed = RD._on_errand_failed
   assert(type(o_failed) == 'function', 'RestockDirector._on_errand_failed missing')
   -- the calling path by the source span it sits in (consider_errand and the fullness listener are closures inside
   -- take_errand_to_consider and _on_storage_added)
   local function span(f)
      local d = type(f) == 'function' and debug.getinfo(f, 'S')
      return d and { src = d.source, a = d.linedefined, b = d.lastlinedefined } or nil
   end
   local SPANS = { invalid = span(RD.take_errand_to_consider), marked = span(RD.mark_errand_failed), storage_full = span(RD._on_storage_added) }
   RD._on_errand_failed = function(self, errand_id, ...)
      local caller = debug.getinfo(2, 'S')
      pcall(function()
         local m = BYERR[self]
         local eid = m and m[errand_id]
         local o = eid and H.open[eid]
         if o and o.errand == errand_id and not o.cause then
            for cause, sp in pairs(SPANS) do
               if caller and caller.source == sp.src and caller.linedefined >= sp.a and caller.linedefined <= sp.b then o.cause = cause end
            end
            if not o.cause then
               o.cause = 'struck_other'
               local key = tostring(caller and caller.short_src or '?'):gsub('^.*/', '') .. ':' .. tostring(caller and caller.linedefined)
               FAILLINE[key] = (FAILLINE[key] or 0) + 1
            end
         end
      end)
      return o_failed(self, errand_id, ...)
   end
   RD.finish_errand = function(self, entity, errand_id, ...)
      pcall(function()
         local o = H.open[entity:get_id()]
         if o and o.errand == errand_id then o.done = true end
      end)
      return o_finish(self, entity, errand_id, ...)
   end
   A.stop = function(self, ai, entity, args, ...)
      pcall(function()
         local id = entity:get_id()
         local o = H.open[id]
         if o then
            H.open[id] = nil
            local f = (o.done and 'fin_' or 'unfin_') .. o.kind
            H[f] = H[f] + 1
            if o.done then
               H.fin, H.fin_steps, H.fin_jobs = H.fin + 1, H.fin_steps + o.steps, H.fin_jobs + o.jobs
            else
               H.unfin, H.unfin_steps, H.unfin_jobs = H.unfin + 1, H.unfin_steps + o.steps, H.unfin_jobs + o.jobs
               local cause = o.cause or 'ai_stopped'
               local w = WHY[cause] or { n = 0, steps = 0, carrying = 0 }
               WHY[cause] = w
               w.n, w.steps = w.n + 1, w.steps + o.steps
               if radiant.entities.get_carrying(entity) then w.carrying = w.carrying + 1 end
               if cause == 'ai_stopped' and NEXT_N < 50000 then
                  NEXT_N = NEXT_N + 1
                  local eid, kind0, st0, carry0 = entity:get_id(), o.kind, o.steps, radiant.entities.get_carrying(entity) and 1 or 0
                  radiant.set_realtime_timer('aoc perf1201 haul next', 1, function()
                     pcall(function()
                        if not entity:is_valid() then NEXT['gone'] = (NEXT['gone'] or 0) + 1; return end
                        -- a new errand already started: the hearthling switched errands (same or other storage kind)
                        local o2 = H.open[eid]
                        local k
                        if o2 then
                           k = (o2.kind == kind0) and 'another_errand_same_kind' or 'another_errand_other_kind'
                        else
                           local set, all = {}, {}
                           for name in pairs(entity:get_component('stonehearth:ai'):get_active_activities() or {}) do
                              name = tostring(name)
                              set[name] = true
                              all[#all + 1] = name
                           end
                           local function has(pat)
                              for _, n in ipairs(all) do if n:find(pat, 1, true) then return true end end
                              return false
                           end
                           if has('restock') then k = 'restock_thinking'
                           elseif has(':eat') or has('drink') or has('food') then k = 'eat_drink'
                           elseif has('sleep') or has('bed') then k = 'sleep'
                           elseif has('fabricate') or has('build') or has('ladder') or has('construct') then k = 'build'
                           elseif has('craft') or has('collect_ingredient') then k = 'craft'
                           elseif has('chase') or has('combat') or has('attack') or has('flee') then k = 'chase_combat'
                           elseif has('harvest') or has('farm') or has('plant') or has('till') then k = 'farm_harvest'
                           elseif has('mine') or has('dig') then k = 'mine'
                           elseif has('drop_carrying') then k = 'drop_carrying'
                           elseif has('social') or has('conversation') or has('celebrat') then k = 'social'
                           else
                              table.sort(all)
                              k = 'other'
                              if NEXT_OTHER_N < 8 then NEXT_OTHER_N = NEXT_OTHER_N + 1; NEXT_OTHER[#NEXT_OTHER + 1] = table.concat(all, ',') end
                           end
                        end
                        NEXT[k] = (NEXT[k] or 0) + 1
                        NEXTSTEPS[k] = (NEXTSTEPS[k] or 0) + st0
                        NEXTCARRY[k] = (NEXTCARRY[k] or 0) + carry0
                     end)
                  end)
               end
            end
         end
      end)
      return a_stop(self, ai, entity, args, ...)
   end
   rawset(AS, '_stop_pathfinder', function(self, ...)
      pcall(function()
         local pf = rawget(self, '_pathfinder')
         if not pf then return end
         local raw = tostring(pf:get_progress())
         local st = tonumber(raw:match('steps:%s*(%d+)'))
         if not st then H.parse_miss = H.parse_miss + 1; if H.sample == '' then H.sample = raw:sub(1, 120) end; return end
         H.jobs, H.steps = H.jobs + 1, H.steps + st
         local e = rawget(self, '_entity')
         if e and e:is_valid() then LAST_STOP[e:get_id()] = { steps = st, tick = radiant.gamestate.now() } end
         local o = e and e:is_valid() and H.open[e:get_id()]
         if o then o.steps, o.jobs = o.steps + st, o.jobs + 1 end
      end)
      return o_stop(self, ...)
   end)
end

-- the haul totals so far, for a cell that splits a session into blocks (tools/cells/haulab.ps1)
function P.haul_state()
   local open = 0
   for _ in pairs(H.open) do open = open + 1 end
   return { fin = H.fin, unfin = H.unfin, fin_steps = H.fin_steps, unfin_steps = H.unfin_steps, steps = H.steps, jobs = H.jobs,
            open = open, restart_same = _c.path_restart_same, restart_steps = _c.path_restart_steps,
            fin_in = H.fin_in, unfin_in = H.unfin_in, fin_st = H.fin_st, unfin_st = H.unfin_st }
end

local function _top(t, n)
   local ks = {}
   for k, v in pairs(t) do ks[#ks + 1] = { k = k, v = type(v) == 'table' and v.n or v } end
   table.sort(ks, function(a, b) return a.v > b.v end)
   local parts = {}
   for i = 1, math.min(n, #ks) do parts[#parts + 1] = ks[i].k .. '=' .. ks[i].v end
   return table.concat(parts, ' ')
end

local function _why_row()
   local parts = {}
   for cause, w in pairs(WHY) do parts[#parts + 1] = string.format('%s[n=%d steps=%d carrying=%d]', cause, w.n, w.steps, w.carrying) end
   table.sort(parts)
   log:always('PERF1201 HAULWHY %s | next_after_ai_stop: %s | struck_by: %s', table.concat(parts, ' '), _top(NEXT, 12), _top(FAILLINE, 6))
   local sp = {}
   for k, v in pairs(NEXT) do sp[#sp + 1] = string.format('%s[n=%d steps=%d carrying=%d]', k, v, NEXTSTEPS[k] or 0, NEXTCARRY[k] or 0) end
   table.sort(sp)
   log:always('PERF1201 HAULNEXT %s', table.concat(sp, ' '))
   if #NEXT_OTHER > 0 then log:always('PERF1201 HAULOTHER %s', table.concat(NEXT_OTHER, ' || '):sub(1, 1500)) end
end
P._why = function() return WHY, NEXT, FAILLINE end

local function _haul_row()
   local open = 0
   for _ in pairs(H.open) do open = open + 1 end
   log:always('PERF1201 RESTART same_tick=%d with_a_stopped_job=%d steps_thrown_away=%d astar_steps=%d', _c.path_restart_same, _c.path_restart_jobs, _c.path_restart_steps, H.steps)
   log:always('PERF1201 HAUL errands_finished=%d errands_given_up=%d steps_finished=%d steps_given_up=%d jobs_finished=%d jobs_given_up=%d open=%d astar_jobs=%d astar_steps=%d parse_miss=%d sample=[%s]',
      H.fin, H.unfin, H.fin_steps, H.unfin_steps, H.fin_jobs, H.unfin_jobs, open, H.jobs, H.steps, H.parse_miss, H.sample)
end

local function _row()
   log:always('PERF1201 cf_calls=%d cf_ms=%.1f cf_items=%d cf_skippable=%d cf_skippable_ms=%.1f cf_skippable_items=%d ' ..
      'out_calls=%d out_ms=%.1f out_empty=%d out_empty_ms=%.2f hum_calls=%d hum_ms=%.2f hum_changes=%d hum_sweeps=%d hum_plots=%d hum_sweep_ms=%.2f ' ..
      'fb_calls=%d fb_same=%d fb_ready_other=%d path_starts=%d path_aborted=%d path_restart_same=%d path_restart_2s=%d path_done=%d cal_fires=%d cal_dead_dropped=%d cal_dead_reset=%d inv_starts=%d inv_stops=%d inv_dispatch=%d inv_live=%d inv_max_one=%d inv_inventories=%d inv_start_ms=%.1f inv_stop_ms=%.1f',
      _c.cf_calls, _c.cf_us / 1000, _c.cf_items, _c.cf_skippable, _c.cf_skippable_us / 1000, _c.cf_skippable_items,
      _c.out_calls, _c.out_us / 1000, _c.out_empty, _c.out_empty_us / 1000, _c.hum_calls, _c.hum_us / 1000, _c.hum_changes, _c.hum_sweeps,
      _c.hum_plots, _c.hum_sweep_us / 1000, _c.fb_calls, _c.fb_same, _c.fb_ready_other, _c.path_starts, _c.path_aborted, _c.path_restart_same, _c.path_restart_2s, _c.path_done, _c.cal_fires, _c.cal_dead_dropped, _c.cal_dead_reset, _c.inv_starts, _c.inv_stops, _c.inv_dispatch, _c.inv_live, _c.inv_max_one, _c.inv_inventories, _c.inv_start_us / 1000, _c.inv_stop_us / 1000)
   _haul_row()
   _why_row()
end
P._row = _row

function P.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('perf1201_census', false) ~= true then return end
   local parts = {}
   for name, fn in pairs({ craft = _craft, output = _output, humidity = _humidity, inventory = _inventory, findbest = _findbest, paths = _paths, calendar = _calendar, haul = _haul }) do
      local ok, err = pcall(fn)
      parts[#parts + 1] = name .. '=' .. (ok and 'on' or ('SKIPPED ' .. tostring(err)))
   end
   table.sort(parts)
   log:always('PATCH perf1201_census INSTALLED (read-only: V-1479, V-1476, V-1456, V-1494, V-1388, V-1420, V-1107; %s)', table.concat(parts, ' '))
   radiant.set_realtime_interval('aoc perf1201 census', 60000, function() pcall(_row) end)
end

return P
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file f048fc7c
