
local V275 = {}

local _alarm_on = false
local _alog = require('lib.quiet_log').wrap(radiant.log.create_logger('v275alarm'))
local _ac = { fires = 0, fire_consider = 0, fire_run = 0,
              fire_stopped = 0, fire_stale_id = 0 }

local function _install_alarm_wraps(cls, log)
   local old_stop = cls.stop_thinking
   assert(type(old_stop) == 'function', 'stop_thinking saknas')
   cls.stop_thinking = function(self, ai, entity, args)
      self._sperf275a_stopped = true
      return old_stop(self, ai, entity, args)
   end
   local done = false
   local interval = nil
   interval = radiant.set_realtime_interval('v275 alarmcensus', 60000, function()
      if done then
         return
      end
      local sp = rawget(_G, 'aoc')
      local finished = sp and sp.benchmark_done == true
      log:always('V275ALARMCENSUS %s fires=%d consider=%d run=%d stopped=%d stale_id=%d',
         finished and 'FINAL' or 'SUMMARY',
         _ac.fires, _ac.fire_consider, _ac.fire_run, _ac.fire_stopped, _ac.fire_stale_id)
      if finished then
         done = true
         if interval then
            interval:destroy()
            interval = nil
         end
      end
   end)
end

local _installed = false
local _c = { errands_taken = 0, timers_set = 0 }
V275.counters = _c

-- V-564 extends this producer through ONE hook, bound once at its install and pinned here by full normalized source
-- and span: the ELSEIF after the far branch turns the reserved total into the additional-item cap. Unbound, the
-- replica below behaves exactly as before.
local _near_cap = nil
local NEAR_CAP_PIN = { 'aoc/patches/v564_nearcap.lua', 36, 60 }
function V275._bind_near_cap(fn)
   assert(_near_cap == nil, 'near cap already bound')
   assert(type(fn) == 'function', 'near cap missing')
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or ''):gsub('^@', ''):gsub('\\', '/'):lower()
   assert(src:sub(-#NEAR_CAP_PIN[1]) == NEAR_CAP_PIN[1] and d.linedefined == NEAR_CAP_PIN[2] and d.lastlinedefined == NEAR_CAP_PIN[3],
      'foreign near cap: ' .. src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   _near_cap = fn
   return true
end

local function _get_class()
   local factory = radiant.mods.require('stonehearth.ai.actions.execute_restock_errand_action')
   assert(type(factory) == 'table' or type(factory) == 'userdata', 'errand-factory saknas')
   local cls = factory._base_action
   assert(type(cls) == 'table', 'factory._base_action saknas (compound-formen ändrad)')
   return cls
end

local _no_fill_backpack_predicate = function() return true end

local function make_fill_backpack_predicate(player_id, bin)
   if not radiant.entities.exists(bin) then
      return _no_fill_backpack_predicate
   end

   local storage = bin:get_component('stonehearth:storage')
   if storage:get_type() == 'input_crate' then
      local content_valid_function = storage:get_filter_function()
      local inventory = stonehearth.inventory:get_inventory(player_id)
      local exists = radiant.entities.exists
      local priority = storage:get_input_bin_priority()
      return stonehearth.ai:filter_from_key('item_for_input_bin', player_id .. ';' .. priority .. ';' .. storage:get_filter_key(), function(item)
         if not exists(item) then  -- Ignore invalid handles from legacy state.
            return false
         end

         local source = inventory:container_for(item)
         if source then
            local source_storage = source:get_component('stonehearth:storage')
            if source_storage:get_type() == 'input_crate' and source_storage:get_input_bin_priority() >= priority then
               -- A changed or removed filter may move its items to other input bins.
               if source_storage:passes(item) then
                  return false
               end
            end
         end

         return content_valid_function(item)
      end)
   end

   return _no_fill_backpack_predicate
end

local function _install(cls)
   local d = debug.getinfo(cls._try_take_errand, 'S')
   assert(d.short_src:find('execute_restock_errand_action', 1, true)
      and d.linedefined == 79 and d.lastlinedefined == 142,
      '_try_take_errand moved/wrapped: ' .. tostring(d.short_src)
      .. '@' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   assert(type(stonehearth.constants.inventory.restock_director.MAX_CONSIDER_DURATION_MS) == 'number',
      'MAX_CONSIDER_DURATION_MS saknas')
   V275._stock_take = cls._try_take_errand

   cls._try_take_errand = function(self, ai, entity, restock_director, work_player_id, maybe_errand_id)
      local errand_id, errand, score = restock_director:take_errand_to_consider(entity, maybe_errand_id)
      if not errand_id then
         return false
      end

      _c.errands_taken = _c.errands_taken + 1
      self._started = false
      self._restock_director = restock_director
      self._errand_id = errand_id

      if self._errand_created_listener then
         self._errand_created_listener:destroy()
         self._errand_created_listener = nil
      end

      self._errand_canceled_reject_listener = radiant.events.listen(restock_director, 'stonehearth:restock:errand_canceled', function(errand_id)
            if self._errand_id == errand_id then
               ai:reject()
            end
         end)
      self._errand_started_reject_listener = radiant.events.listen(restock_director, 'stonehearth:restock:errand_started', function(errand_id, starting_entity)
            if self._errand_id == errand_id and starting_entity ~= entity then
               -- Someone else successfully started it.
               ai:reject()
            end
         end)

      _c.timers_set = _c.timers_set + 1
      if _alarm_on then
         self._sperf275a_g0 = radiant.gamestate.now()
         self._sperf275a_stopped = nil
      end
      self._errand_timeout_timer = stonehearth.calendar:set_timer('errand consider timeout', stonehearth.calendar:realtime_to_game_seconds(stonehearth.constants.inventory.restock_director.MAX_CONSIDER_DURATION_MS, true), function()
            if _alarm_on then
               _ac.fires = _ac.fires + 1
               local phase = 'consider'
               if self._sperf275a_stopped then
                  phase = 'stopped'
                  _ac.fire_stopped = _ac.fire_stopped + 1
               elseif self._started then
                  phase = 'run'
                  _ac.fire_run = _ac.fire_run + 1
               else
                  _ac.fire_consider = _ac.fire_consider + 1
               end
               local same_id = (self._errand_id == errand_id)
               if not same_id then
                  _ac.fire_stale_id = _ac.fire_stale_id + 1
               end
               local age = self._sperf275a_g0
                  and (radiant.gamestate.now() - self._sperf275a_g0) / 1000.0 or -1
               _alog:always('V275ALARM fire phase=%s same_id=%s age_gs=%.1f errand=%s',
                  phase, tostring(same_id), age, tostring(errand_id))
            end
            restock_director:mark_errand_failed(errand_id)  -- The ensuing cancel event will cause a reject().
         end)

      -- Do not cap items arriving from distant storage.
-- Items arriving from outside town should be dropped in town for restocking.
      -- also, by the time they bring them into town, there might be extra space in the destination storage
-- Cap nearby fuel and input-bin hauling to avoid excessive work.
      local max_items = errand.storage_space_lease.quantity
      local inventory = stonehearth.inventory:get_inventory(errand.main_item)
      local container = inventory and inventory:container_for(errand.main_item)
      local main_item_location = container and radiant.entities.get_world_grid_location(container) or radiant.entities.get_world_grid_location(errand.main_item)
      local storage_location = radiant.entities.get_world_grid_location(errand.storage)
      local min_distance_sq = stonehearth.constants.inventory.MAX_IGNORE_MAX_ITEMS_DISTANCE * stonehearth.constants.inventory.MAX_IGNORE_MAX_ITEMS_DISTANCE
      if main_item_location and storage_location and main_item_location:distance_to_squared(storage_location) >= min_distance_sq then
         max_items = stonehearth.constants.inventory.restock_director.MAX_EXTRA_ITEMS
         if _near_cap ~= nil then _near_cap(entity, errand_id, nil) end   -- V-564: a far errand retires the worker's armed receipt
      elseif _near_cap ~= nil and main_item_location and storage_location then
         max_items = _near_cap(entity, errand_id, max_items, errand, restock_director)   -- V-564
      end

      ai:set_utility(score)
      ai:set_think_output({
         errand_id = errand_id,
         restock_director = restock_director,
         filter_fn = errand.filter_fn,
         storage = errand.storage,
         main_item = errand.main_item,
         extra_items = errand.extra_items,
         max_items = max_items,
         owner_player_id = work_player_id,
         fill_backpack_filter_fn = make_fill_backpack_predicate(work_player_id, errand.storage),
      })

      ai:set_debug_progress('executing errand ' .. errand_id)

      return true
   end
end

local _census = { success_g = {}, success_r = {}, rejects = 0, takes = 0,
                  reject_ge_30g = 0, cap = 4096 }

local function _pct(arr, p)
   if #arr == 0 then return -1 end
   local s = {}
   for i = 1, #arr do s[i] = arr[i] end
   table.sort(s)
   local idx = math.max(1, math.ceil(#s * p))
   return s[idx]
end

local function _install_census(cls, log)
   local old_take = cls._try_take_errand
   local old_start = cls.start
   local old_stop_thinking = cls.stop_thinking
   assert(type(old_take) == 'function' and type(old_start) == 'function'
      and type(old_stop_thinking) == 'function', 'errand-metoder saknas')

   cls._try_take_errand = function(self, ai, entity, restock_director, work_player_id, maybe_errand_id)
      local r = old_take(self, ai, entity, restock_director, work_player_id, maybe_errand_id)
      if r == true then
         _census.takes = _census.takes + 1
         self._sperf275_g0 = radiant.gamestate.now()
         self._sperf275_r0 = radiant.get_realtime and radiant.get_realtime() or nil
      end
      return r
   end
   local function close(self, kind)
      if self._sperf275_g0 == nil then
         return
      end
      local gs = (radiant.gamestate.now() - self._sperf275_g0) / 1000.0
      local rs = nil
      if self._sperf275_r0 ~= nil and radiant.get_realtime then
         rs = radiant.get_realtime() - self._sperf275_r0
      end
      self._sperf275_g0 = nil
      self._sperf275_r0 = nil
      if kind == 'success' then
         if #_census.success_g < _census.cap then
            _census.success_g[#_census.success_g + 1] = gs
            if rs ~= nil then
               _census.success_r[#_census.success_r + 1] = rs
            end
         end
      else
         _census.rejects = _census.rejects + 1
         if gs >= 30000 then
            _census.reject_ge_30g = _census.reject_ge_30g + 1   -- Stock timeout threshold.
         end
      end
   end
   cls.start = function(self, ai, entity, args)
      close(self, 'success')
      return old_start(self, ai, entity, args)
   end
   cls.stop_thinking = function(self, ai, entity, args)
      close(self, 'reject')
      return old_stop_thinking(self, ai, entity, args)
   end

   local done = false
   local interval = nil
   interval = radiant.set_realtime_interval('v275 census', 60000, function()
      if done then
         return
      end
      local sp = rawget(_G, 'aoc')
      local finished = sp and sp.benchmark_done == true
      log:always('V275CENSUS %s takes=%d success=%d rejects=%d reject_ge_30gs=%d gs_p50=%.1f gs_p95=%.1f gs_p99=%.1f gs_max=%.1f rs_p95=%.2f',
         finished and 'FINAL' or 'SUMMARY',
         _census.takes, #_census.success_g, _census.rejects, _census.reject_ge_30g,
         _pct(_census.success_g, 0.50), _pct(_census.success_g, 0.95),
         _pct(_census.success_g, 0.99), _pct(_census.success_g, 1.0),
         _pct(_census.success_r, 0.95))
      if finished then
         done = true
         if interval then
            interval:destroy()
            interval = nil
         end
      end
   end)
end

-- ==== Cell ================================================================
local function _mk_entity(id)
   return { get_id = function() return id end,
            is_valid = function() return true end,
            get_player_id = function() return 'aoc_cell' end,
            get_component = function() return nil end }
end

local function _run_cell(k)
   local cls = _get_class()
   local stock = V275._stock_take
   if not stock then
      return
   end
   local MS = stonehearth.constants.inventory.restock_director.MAX_CONSIDER_DURATION_MS

   local saved_sa = stonehearth.calendar.set_timer
   local saved_loc = radiant.entities.get_world_grid_location
   local saved_listen = radiant.events.listen
   local ok, err = pcall(function()
      local timers = {}
      stonehearth.calendar.set_timer = function(_, reason, duration, fn)
         timers[#timers + 1] = { reason = reason, duration = duration }
         return { destroy = function() end }
      end
      radiant.entities.get_world_grid_location = function() return nil end
      local listens = {}
      radiant.events.listen = function(obj, event, fn)
         listens[#listens + 1] = event
         return { destroy = function() end }
      end

      local storage_comp = { get_type = function() return 'public' end }
      local storage_e = { is_valid = function() return true end,
                          get_component = function(_, name)
                             if name == 'stonehearth:storage' then
                                return storage_comp
                             end
                          end }
      local errand = {
         storage_space_lease = { quantity = 3 },
         filter_fn = function() return true end,
         storage = storage_e,
         main_item = _mk_entity(7),
         extra_items = {},
      }
      local function mk_director(give)
         return { take_errand_to_consider = function()
                     if give then
                        return 42, errand, 0.5
                     end
                     return nil
                  end,
                  mark_errand_failed = function() end }
      end
      local function mk_ai(out)
         return { set_utility = function(_, u) out.utility = u end,
                  set_think_output = function(_, t) out.output = t end,
                  set_debug_progress = function() end,
                  reject = function() end }
      end

      local function run(body, give)
         local f = setmetatable({}, { __index = cls })
         if body then
            f._try_take_errand = body
         end
         local out = {}
         timers = {}
         listens = {}
         local r = f:_try_take_errand(mk_ai(out), _mk_entity(1), mk_director(give), 'p1')
         return { r = r, out = out, timers = timers, listens = listens, f = f }
      end

      local rP = run(nil, true)
      local rS = run(stock, true)
      local want = stonehearth.calendar:realtime_to_game_seconds(MS, true)
      k.timer_unit = (#rP.timers == 1 and #rS.timers == 1
         and rP.timers[1].reason == 'errand consider timeout'
         and rS.timers[1].reason == 'errand consider timeout'
         and rP.timers[1].duration == want
         and rS.timers[1].duration == MS) and 1 or 0

      local function mk_mutant(dur)
         return function(self, ai, entity, rd, wp, mid)
            stonehearth.calendar:set_timer('errand consider timeout', dur, function() end)
            return true
         end
      end
      local function unit_ok(r)
         return #r.timers == 1 and r.timers[1].duration == want
      end
      local rM1 = run(mk_mutant(MS / 1000), true)
      local rM2 = run(mk_mutant(MS), true)
      k.mutant_units = ((not unit_ok(rM1)) and (not unit_ok(rM2))
         and unit_ok(rP)) and 1 or 0
      k.control_seen = k.mutant_units

      local oP, oS = rP.out.output, rS.out.output
      k.take_parity = (rP.r == true and rS.r == true
         and rP.out.utility == rS.out.utility
         and oP ~= nil and oS ~= nil
         and oP.errand_id == oS.errand_id
         and oP.max_items == oS.max_items
         and rawequal(oP.storage, oS.storage)
         and rawequal(oP.main_item, oS.main_item)
         and oP.owner_player_id == oS.owner_player_id
         and type(oP.fill_backpack_filter_fn) == 'function'
         and type(oS.fill_backpack_filter_fn) == 'function'
         and table.concat(rP.listens, ',') == table.concat(rS.listens, ',')
         and rP.f._errand_id == rS.f._errand_id) and 1 or 0

      local nP = run(nil, false)
      local nS = run(stock, false)
      k.no_errand = (nP.r == false and nS.r == false
         and #nP.timers == 0 and #nS.timers == 0
         and #nP.listens == 0 and #nS.listens == 0) and 1 or 0
   end)
   stonehearth.calendar.set_timer = saved_sa
   radiant.entities.get_world_grid_location = saved_loc
   radiant.events.listen = saved_listen
   if not ok then
      error(err, 0)
   end
end

function V275.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v275'))
   if rawget(_G, 'stonehearth_ace') == nil then
      log:always('PATCH v275_fix SKIPPED (ACE absent)')
      return
   end

   if radiant.util.get_config('v275_census', false) == true
      and radiant.util.get_config('v275_fix', true) ~= true then
      local okc, errc = pcall(function()
         _install_census(_get_class(), log)
      end)
      log:always('PATCH v275_census %s%s',
         okc and 'INSTALLED (stock consider-duration census)' or 'SKIPPED',
         okc and '' or (' err=' .. tostring(errc)))
   end

   if radiant.util.get_config('v275_alarmcensus', false) == true
      and radiant.util.get_config('v275_fix', true) ~= true then
      _alarm_on = true
      local oka, erra = pcall(function()
         local cls = _get_class()
         _install(cls)
         _install_alarm_wraps(cls, log)
      end)
      log:always('PATCH v275_alarmcensus %s%s',
         oka and 'INSTALLED (SACRIFICIAL: fix + fasbokforing av timerfires)' or 'SKIPPED',
         oka and '' or (' err=' .. tostring(erra)))
   end

   if radiant.util.get_config('v275_fix', true) == true then
      local ok, err = pcall(function()
         _install(_get_class())
      end)
      log:always('PATCH v275_fix %s%s',
         ok and 'INSTALLED (errand consider timeout in real seconds)' or 'SKIPPED',
         ok and '' or (' err=' .. tostring(err)))
   else
      log:always('PATCH v275_fix SKIPPED (kill switch)')
   end

   if radiant.util.get_config('v275_cell', false) == true then
      local nonce = tostring(radiant.util.get_config('v275_nonce', 'none'))
      radiant.set_realtime_timer('v275 cell start', 25000, function()
         local k = { timer_unit = -1, mutant_units = -1, take_parity = -1,
                     no_errand = -1, control_seen = -1, err = 0 }
         local okc, errc = pcall(_run_cell, k)
         if not okc then
            k.err = k.err + 1
            log:always('V275CELL korfel: %s', tostring(errc))
         end
         log:always('V275CELL RESULT nonce=%s schema=3 timer_unit=%d mutant_units=%d take_parity=%d no_errand=%d control_seen=%d err=%d',
            nonce, k.timer_unit, k.mutant_units, k.take_parity, k.no_errand, k.control_seen, k.err)
      end)
   end
end

return V275
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 527c782e
