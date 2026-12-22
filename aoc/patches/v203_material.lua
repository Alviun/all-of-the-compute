
local V203 = {}
V203.c = { ready_checks = 0, stale = 0, updates = 0 }
-- V-1296 (addendum under v203_fix, CR-880): one walk of the registrations per check. The sum of every registration is
-- what get_banked_resource_count calls "prebanked", and readiness is cost - (sum - the asker's own) > 0. Counts are
-- whole stacks, so the order of the sum does not change the answer. v1296_merge=false (diagnosis) keeps two walks.
V203.v1296 = true
V203.c1296 = { reused = 0, delivered = 0 }
local PIN_BANKED = { 'ace_building.lua', 104, 116, '76e8620f:613' }

local _installed = false
local MIN_BANKED = 50
local MAX_BANKED = 250

local function _install()
   assert(rawget(_G, 'stonehearth_ace'), 'ACE not present')
   local info = radiant.resources.load_json('/stonehearth_ace/version.json')
   assert(info and require('lib.ace_version').known(info.version, 'v203_material'), require('lib.ace_version').why('v203_material'))

   local B = radiant.mods.require('stonehearth.components.building2.building')
   assert(type(B) == 'table', 'Building saknas')
   assert(rawget(B, 'sperf_v203_has_remaining_material') == nil, 'method already added')
   local dg = debug.getinfo(B.get_remaining_resource_cost, 'S')
   assert(dg.short_src:find('ace_building', 1, true)
      and dg.linedefined == 123 and dg.lastlinedefined == 149,
      'get_remaining_resource_cost moved/wrapped: ' .. tostring(dg.short_src)
      .. '@' .. tostring(dg.linedefined) .. '-' .. tostring(dg.lastlinedefined))
   local db = debug.getinfo(B.get_banked_resource_count, 'S')
   assert(db.short_src:find('ace_building', 1, true)
      and db.linedefined == 104 and db.lastlinedefined == 116,
      'get_banked_resource_count moved: ' .. tostring(db.linedefined))
   local banked_fn = B.get_banked_resource_count
   local banked_pinned = require('patches.thought_icon_guard').body_hash(banked_fn) == PIN_BANKED[4]
   V203._banked_pinned = banked_pinned
   -- the bank and the registration sum as ACE's getter returns them, read directly when the building has that getter
   local function banked_and_sum(building_comp, material, total)
      if total ~= nil and V203.v1296 and banked_pinned and building_comp.get_banked_resource_count == banked_fn then
         local c = V203.c1296
         c.reused = c.reused + 1
         if c.delivered == 0 and not V203._cell_active and V203._log then
            c.delivered = 1
            pcall(function() V203._log:always('V1296 DELIVERED #1 a ready material check read the reservations once (%s)', tostring(material)) end)
         end
         local deposit = building_comp._sv._banked_resources[material]
         return (deposit and deposit.count or 0), total
      end
      return building_comp:get_banked_resource_count(material)
   end
   assert(type(B.currently_building) == 'function', 'currently_building saknas')
   assert(type(B.get_resource_delivery_entity) == 'function', 'deliveryentityn saknas')

   local factory = radiant.mods.require('stonehearth_ace.ai.actions.fabrication.collect_building_material')
   assert(type(factory) == 'table', 'CollectBuildingMaterial-factory saknas')
   local Action = factory._base_action
   assert(type(Action) == 'table', '_base_action saknas')
   assert(Action.does == 'stonehearth_ace:collect_building_material',
      'does avviker: ' .. tostring(Action.does))
   assert(rawget(Action, '_sperf_v203') == nil, 'action already patched')
   local ds = debug.getinfo(Action.start_thinking, 'S')
   assert(ds.short_src:find('collect_building_material', 1, true)
      and ds.linedefined == 22 and ds.lastlinedefined == 54,
      'start_thinking moved/wrapped: ' .. tostring(ds.short_src)
      .. '@' .. tostring(ds.linedefined) .. '-' .. tostring(ds.lastlinedefined))

   -- V-1296: readiness and the sum of every registration in one walk; nothing to deliver -> false, no walk
   B.sperf_v203_material_state = function(self, material, entity_id)
      local remaining = self._sv.resource_cost
      local cost = remaining and remaining[material]
      if cost == nil then
         return false, nil
      end
      local registered = self._registered_materials_to_be_banked
         and self._registered_materials_to_be_banked[material]
      local total = 0
      if registered then
         for _, reg_amt in pairs(registered) do
            total = total + reg_amt
         end
         if entity_id ~= nil then
            return cost - total + (registered[entity_id] or 0) > 0, total
         end
      end
      return cost - total > 0, total
   end

   B.sperf_v203_has_remaining_material = function(self, material, entity_id)
      local remaining = self._sv.resource_cost
      local cost = remaining and remaining[material]
      if cost == nil then
         return false
      end
      local amount = cost
      local registered = self._registered_materials_to_be_banked
         and self._registered_materials_to_be_banked[material]
      if registered then
         for id, reg_amt in pairs(registered) do
            if id ~= entity_id then
               amount = amount - reg_amt
            end
         end
      end
      return amount > 0
   end

   B._sperf_v203 = true
   Action._sperf_v203 = true

   Action.start_thinking = function(self, ai, entity, args)
      local material = args.material
      local building = args.building
      local work_player_id = radiant.entities.get_work_player_id(entity)
      local building_comp = building:get_component('stonehearth:build2:building')
      local ready = false
      local entity_id = entity and entity:get_id()

      local bank_range = MAX_BANKED - MIN_BANKED
      local last_utility = nil

      local check_fn = function()
         local now_ready = building_comp:currently_building()
         local total
         if now_ready then
            if V203.v1296 then
               now_ready, total = building_comp:sperf_v203_material_state(material, entity_id)
            else
               now_ready = building_comp:sperf_v203_has_remaining_material(material, entity_id)
            end
         end
         if now_ready ~= ready then
            ready = now_ready
            if ready then
               -- also set the priority based on how many resources of that type are already banked
               local banked, prebanked = banked_and_sum(building_comp, material, total)
               local banked_pos = math.min(MAX_BANKED, math.max(MIN_BANKED, banked + prebanked)) - MIN_BANKED
               last_utility = 1 - (banked_pos / bank_range)
               ai:set_utility(last_utility)
               ai:set_think_output({
                  owner_player_id = work_player_id,
                  resource_delivery_entity = building_comp:get_resource_delivery_entity(),
               })
            else
               ai:clear_think_output()
            end
         elseif ready and (V203.v1051_fix or V203.v1051_census) then
            -- V-1051: a reservation or bank change that keeps the action ready still changes its rating
            local banked, prebanked = banked_and_sum(building_comp, material, total)
            local banked_pos = math.min(MAX_BANKED, math.max(MIN_BANKED, banked + prebanked)) - MIN_BANKED
            local u = 1 - (banked_pos / bank_range)
            V203.c.ready_checks = V203.c.ready_checks + 1
            if u ~= last_utility then
               V203.c.stale = V203.c.stale + 1
               if V203.v1051_fix then
                  local was = last_utility
                  last_utility = u
                  ai:set_utility(u)
                  V203.c.updates = V203.c.updates + 1
                  if V203.c.delivered == 0 and not V203._cell_active and V203._log then
                     V203.c.delivered = 1
                     pcall(function() V203._log:always('V1051 DELIVERED #1 a ready collector of %s was re-rated after the bank or the reservations changed (%.2f -> %.2f)', tostring(material), was or -1, u) end)
                  end
               end
            end
         end
      end
      check_fn()

      self._building_costs_changed_listener = radiant.events.listen(building, 'stonehearth:build2:costs_changed', check_fn)
      self._building_resumed_listener = radiant.events.listen(building, 'stonehearth_ace:building_resumed', check_fn)
   end
end

-- ==== V-1474: the drop-off registration asks for one material ============
-- ACE's RegisterBuildingMaterialDropOff (register_building_material_drop_off.lua, the same in 0.9.6.21b to 0.9.6.22b)
-- builds the whole remaining-cost map in start_thinking (:13-19) and start (:21-29) and reads one material of it.
-- Both bodies keep their two checks over sperf_v203_has_remaining_material, which is that map's answer for one
-- material (cost minus the other workers' registrations > 0; an empty cost has no material). A building whose
-- get_remaining_resource_cost is not ACE's or whose resource_cost is not a table, and MP, run stock's.
V203.c1474 = { think = 0, start = 0, stock = 0, mp = 0, delivered = 0 }
V203._cell_active = false
V203._deps = { body_hash = function(fn) return require('patches.thought_icon_guard').body_hash(fn) end }
local PIN_COST = { 'ace_building.lua', 123, 149, 'a8d00380:939' }
local PIN_THINK = { 'register_building_material_drop_off.lua', 13, 19, '2c5a8058:488' }
local PIN_START = { 'register_building_material_drop_off.lua', 21, 29, 'd128af2d:624' }

local function _pinned(fn, pin, name)
   assert(type(fn) == 'function', name .. ' missing')
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   local h = V203._deps.body_hash(fn)
   assert(src:sub(-#pin[1]) == pin[1] and d.linedefined == pin[2] and d.lastlinedefined == pin[3] and h == pin[4],
      name .. ' differs: ' .. src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(h))
   return fn
end

function V203._install_dropoff(log)
   local B = radiant.mods.require('stonehearth.components.building2.building')
   assert(type(B) == 'table' and type(B.sperf_v203_has_remaining_material) == 'function', 'V-203 helper missing')
   local Drop = radiant.mods.require('stonehearth_ace.ai.actions.fabrication.register_building_material_drop_off')
   assert(type(Drop) == 'table' and Drop.does == 'stonehearth_ace:register_building_material_drop_off', 'drop-off action missing')
   assert(rawget(Drop, '_aoc_v1474') == nil, 'already patched')
   local cost_fn = _pinned(B.get_remaining_resource_cost, PIN_COST, 'get_remaining_resource_cost')
   local stock_think = _pinned(rawget(Drop, 'start_thinking'), PIN_THINK, 'start_thinking')
   local stock_start = _pinned(rawget(Drop, 'start'), PIN_START, 'start')
   local MPGate = require 'lib.mp_gate'
   local c = V203.c1474

   -- true when the one-material answer is the map's: ACE's getter on this building and a cost table it can walk
   local function narrow(building)
      if building.get_remaining_resource_cost ~= cost_fn then return false end
      local sv = building._sv
      return sv ~= nil and type(sv.resource_cost) == 'table'
   end

   rawset(Drop, '_aoc_v1474', true)
   rawset(Drop, 'start_thinking', function(self, ai, entity, args)
      if MPGate.latched() then
         c.mp = c.mp + 1
         return stock_think(self, ai, entity, args)
      end
      local building = args.building:get_component('stonehearth:build2:building')
      if not building then return end
      if not narrow(building) then
         c.stock = c.stock + 1
         return stock_think(self, ai, entity, args)
      end
      c.think = c.think + 1
      if building:sperf_v203_has_remaining_material(args.material, entity and entity:get_id()) then
         ai:set_think_output({})
      end
   end)
   rawset(Drop, 'start', function(self, ai, entity, args)
      if MPGate.latched() then
         c.mp = c.mp + 1
         return stock_start(self, ai, entity, args)
      end
      local building = args.building:get_component('stonehearth:build2:building')
      if building and not narrow(building) then
         c.stock = c.stock + 1
         return stock_start(self, ai, entity, args)
      end
      c.start = c.start + 1
      if building and building:sperf_v203_has_remaining_material(args.material, entity and entity:get_id()) then
         building:register_material_to_be_banked(entity, args.material, args.item)
         if c.delivered == 0 and not V203._cell_active then
            c.delivered = 1
            pcall(function() log:always('V1474 DELIVERED #1 a worker registered %s for a building with the one-material check', tostring(args.material)) end)
         end
      else
         ai:abort('no more building or resource needed')
      end
   end)
   pcall(function() require('lib.perf_counters').register('v1474', c) end)
end

-- ==== Cell ================================================================
local function _run_cell(k)
   local B = radiant.mods.require('stonehearth.components.building2.building')
   local factory = radiant.mods.require('stonehearth_ace.ai.actions.fabrication.collect_building_material')
   local Action = factory._base_action
   assert(rawget(Action, '_sperf_v203') == true, 'v203_fix ej installerad')

   local function mk_building(cost, registered, currently)
      local scans = 0
      local bc = setmetatable({
         _sv = { resource_cost = cost, _banked_resources = {} },
         _registered_materials_to_be_banked = registered or {},
         currently_building = function() return currently end,
         get_resource_delivery_entity = function() return 'delivery_probe' end,
      }, { __index = B })
      local old_grc = bc.get_remaining_resource_cost
      bc.get_remaining_resource_cost = function(self, e)
         scans = scans + 1
         return old_grc(self, e)
      end
      return bc, function() return scans end
   end

   local cases = {
      { cost = { wood = 10 }, reg = {}, mat = 'wood', eid = 1 },
      { cost = { wood = 10 }, reg = { wood = { [1] = 4, [2] = 6 } }, mat = 'wood', eid = 99 },
      { cost = { wood = 10 }, reg = { wood = { [1] = 4, [2] = 6 } }, mat = 'wood', eid = 2 },    -- self-exclusion
      { cost = { wood = 10, stone = 5 }, reg = { stone = { [3] = 5 } }, mat = 'stone', eid = 7 },
      { cost = { wood = 10 }, reg = {}, mat = 'clay', eid = 1 },                                  -- absent
      { cost = {}, reg = {}, mat = 'wood', eid = 1 },                                             -- Empty cost.
   }
   local mism = 0
   for _, tc in ipairs(cases) do
      local bc = setmetatable({
         _sv = { resource_cost = tc.cost },
         _registered_materials_to_be_banked = tc.reg,
      }, { __index = B })
      local fake_e = { get_id = function() return tc.eid end }
      local stock = bc:get_remaining_resource_cost(fake_e)
      local stock_ready = stock and stock[tc.mat] ~= nil
      local fast = bc:sperf_v203_has_remaining_material(tc.mat, tc.eid)
      if (stock_ready and true or false) ~= fast then
         mism = mism + 1
      end
   end
   k.parity = (mism == 0) and 1 or 0

   local bc2, scans2 = mk_building({ wood = 10 }, {}, true)
   local st = { utility = nil, outputs = 0, clears = 0 }
   local fake_ai = {
      set_utility = function(_, u) st.utility = u end,
      set_think_output = function(_) st.outputs = st.outputs + 1 end,
      clear_think_output = function() st.clears = st.clears + 1 end,
   }
   local fb = radiant.entities.create_entity('stonehearth:object:transient', { owner = '' })
   local worker = radiant.entities.create_entity('stonehearth:object:transient', { owner = '' })
   local fake_building_entity = {
      get_component = function(_, name)
         if name == 'stonehearth:build2:building' then return bc2 end
      end,
   }
   local action_self = setmetatable({}, { __index = Action })
   Action.start_thinking(action_self, fake_ai, worker, { material = 'wood', building = fake_building_entity })
   local l2 = st.outputs == 1 and st.utility ~= nil and scans2() == 0
      and action_self._building_costs_changed_listener ~= nil
      and action_self._building_resumed_listener ~= nil
   k.ready_flow = l2 and 1 or 0

   k.utility_exact = (st.utility == 1) and 1 or 0

   local bc4, scans4 = mk_building({ wood = 10 }, {}, false)
   local st4 = { outputs = 0, clears = 0 }
   local ai4 = {
      set_utility = function() end,
      set_think_output = function() st4.outputs = st4.outputs + 1 end,
      clear_think_output = function() st4.clears = st4.clears + 1 end,
   }
   local as4 = setmetatable({}, { __index = Action })
   Action.start_thinking(as4, ai4, worker, { material = 'wood',
      building = { get_component = function() return bc4 end } })
   k.not_ready = (st4.outputs == 0 and st4.clears == 0 and scans4() == 0) and 1 or 0

   local bc5, scans5 = mk_building({ wood = 4 }, {}, true)
   local st5 = { outputs = 0, clears = 0 }
   local ai5 = {
      set_utility = function() end,
      set_think_output = function() st5.outputs = st5.outputs + 1 end,
      clear_think_output = function() st5.clears = st5.clears + 1 end,
   }
   local building5 = { get_component = function() return bc5 end }
   local as5 = setmetatable({}, { __index = Action })
   Action.start_thinking(as5, ai5, worker, { material = 'wood', building = building5 })
   local ready_first = st5.outputs == 1
   bc5._sv.resource_cost.wood = nil
   radiant.events.trigger(building5, 'stonehearth:build2:costs_changed')
   k.transition = (ready_first and st5.clears == 1 and scans5() == 0) and 1 or 0

   Action.stop_thinking(as5, ai5, worker, {})
   k.teardown = (as5._building_costs_changed_listener == nil
      and as5._building_resumed_listener == nil) and 1 or 0

   radiant.entities.destroy_entity(fb)
   radiant.entities.destroy_entity(worker)
end

function V203.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v203'))
   if radiant.util.get_config('v203_fix', true) ~= true then
      log:always('PATCH v203_fix SKIPPED (kill switch)')
      log:always('PATCH v1474_fix SKIPPED (needs v203_fix)')
      log:always('PATCH v1051_fix SKIPPED (needs v203_fix)')
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v203_fix %s%s',
      ok and 'INSTALLED (single-material query for collect checks)' or 'SKIPPED',
      ok and '' or (' err=' .. tostring(err)))
   if not ok then
      log:always('PATCH v1474_fix SKIPPED (needs v203_fix)')
      log:always('PATCH v1051_fix SKIPPED (needs v203_fix)')
      return
   end

   -- V-1474 (default on): the drop-off registration asks for one material
   if radiant.util.get_config('v1474_fix', true) == false then
      log:always('PATCH v1474_fix SKIPPED (kill switch mods.aoc.v1474_fix=false)')
   else
      local ok4, err4 = pcall(V203._install_dropoff, log)
      log:always('PATCH v1474_fix %s', ok4 and 'INSTALLED (the drop-off registration asks for one material)'
         or ('SKIPPED err=' .. tostring(err4)))
   end

   -- V-1051 (default on since Alviun 2026-12-02; kill switch mods.aoc.v1051_fix=false): a ready collector is re-rated
   -- when the bank or the reservations change. v1051_census (test, default off) counts the ready callbacks whose rating
   -- moved and logs a summary each minute. MP latched at install keeps the stock rating.
   V203.c = { ready_checks = 0, stale = 0, updates = 0, delivered = 0 }
   V203._log = log
   V203.v1296 = radiant.util.get_config('v1296_merge', true) ~= false
   if not V203.v1296 then
      log:always('PATCH v1296_merge SKIPPED (diagnosis bit mods.aoc.v1296_merge=false: two walks)')
   elseif not V203._banked_pinned then
      log:always('PATCH v1296_merge SKIPPED (ACE\'s get_banked_resource_count is not the pinned body: two walks)')
   else
      log:always('PATCH v1296_merge INSTALLED (a ready material check walks the reservations once)')
   end
   local mp = require('lib.mp_gate')
   V203.v1051_census = radiant.util.get_config('v1051_census', false) == true
   if radiant.util.get_config('v1051_fix', true) == false then
      V203.v1051_fix = false
      log:always('PATCH v1051_fix SKIPPED (kill switch mods.aoc.v1051_fix=false)')
   elseif mp.latched() then
      V203.v1051_fix = false
      log:always('PATCH v1051_fix SKIPPED (MP: the stock rating)')
   else
      V203.v1051_fix = true
      log:always('PATCH v1051_fix INSTALLED (a ready material collector is re-rated when the bank or the reservations change)')
   end
   if V203.v1051_census then
      log:always('PATCH v1051_census INSTALLED (counting only)')
      radiant.set_realtime_interval('v1051 summary', 60000, function()
         log:always('V1051SUM fix=%d ready_checks=%d stale=%d updates=%d', V203.v1051_fix and 1 or 0, V203.c.ready_checks, V203.c.stale, V203.c.updates)
      end)
   end

   if radiant.util.get_config('v203_cell', false) == true then
      local nonce = tostring(radiant.util.get_config('v203_nonce', 'none'))
      radiant.set_realtime_timer('v203 cell start', 25000, function()
         local k = { parity = -1, ready_flow = -1, utility_exact = -1,
                     not_ready = -1, transition = -1, teardown = -1, err = 0 }
         local okc, errc = pcall(_run_cell, k)
         if not okc then
            k.err = k.err + 1
            log:always('V203CELL korfel: %s', tostring(errc))
         end
         log:always('V203CELL RESULT nonce=%s schema=1 parity=%d ready_flow=%d utility_exact=%d not_ready=%d transition=%d teardown=%d err=%d',
            nonce, k.parity, k.ready_flow, k.utility_exact, k.not_ready,
            k.transition, k.teardown, k.err)
      end)
   end
end

return V203
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 1110f2c7
