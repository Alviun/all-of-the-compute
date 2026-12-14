--[[
   V-590 host cell on demand (route aoc:drive_v590 via call_handlers/cell_dispatch_handler.lua,
   gated by mods.aoc.drive_rpc; harness only). A REAL building under construction from the running
   village (stonehearth.building:get_buildings(): the first one whose build2 component still lists a
   resource cost and has a delivery entity), a disposable citizen parked in a hold action, a REAL oak
   log picked up through the real CarryBlock, and the REAL DropOffBuildingMaterial class driven with
   an ai shell inside a coroutine: execute('stonehearth:run_putdown_effect') yields exactly where the
   real thread yields for the putdown effect.
     setup    building + material key, citizen, the carried log; the building's bank snapshot
     cancel   run to the effect yield, then the real stop -- fix: nothing banked at the yield, the
              log still carried, the interruption booked; control: the material was ALREADY banked
              at the yield while the log is still in the hand (stock has no stop)
     normal   a fresh run to the yield, then the effect completes: both legs bank and destroy the
              log; over cancel+normal the fix banked ONE log once, the control banked the same log
              twice (the double booking the retry causes)
     cleanup  hold removed, citizen and leftovers destroyed, the building's bank and cost for the
              material restored to the setup snapshot (mark_changed)
   Provenance: the instances carry _aoc_v590_cell, so an interruption books cell_interrupted only.
]]

local CELL = {}
local Point3 = _radiant.csg.Point3
local LOG_URI = 'stonehearth:resources:wood:oak_log'
local BUILDING_COMP = 'stonehearth:build2:building'

local fx = {}

local Hold = radiant.class()
Hold.name = 'aoc v590 cell hold'
Hold.does = 'stonehearth:top'
Hold.args = {}
Hold.priority = 1
function Hold:start_thinking(ai, entity, args)
   ai:set_think_output()
end
function Hold:run(ai, entity, args)
   ai:suspend('aoc v590 cell hold')
end

local function _carried()
   local cb = fx.who and fx.who:get_component('stonehearth:carry_block')
   return cb and cb:get_carrying() or nil
end

-- The first building under construction with a remaining resource cost and a delivery entity.
local function _pick_building()
   local buildings = stonehearth.building:get_buildings()
   local found, comp, material, container
   for _, b in buildings:each() do
      if b and b:is_valid() then
         local bc = b:get_component(BUILDING_COMP)
         local cost = bc and bc._sv and bc._sv.resource_cost
         if cost then
            local keys = {}
            for k, v in pairs(cost) do if type(v) == 'number' and v > 0 then keys[#keys + 1] = k end end
            table.sort(keys)
            -- prefer the wood key: the carried item is an oak log
            local key = nil
            for _, k in ipairs(keys) do if tostring(k):find('wood', 1, true) then key = k; break end end
            key = key or keys[1]
            local okc, c = pcall(function() return bc:get_resource_delivery_entity() end)
            if key and okc and c and c:is_valid() and radiant.entities.get_world_grid_location(c) then
               found, comp, material, container = b, bc, key, c
               break
            end
         end
      end
   end
   return found, comp, material, container
end

local function _bank(material)
   local bc = fx.bc
   local banked = bc._sv._banked_resources and bc._sv._banked_resources[material]
   return (banked and banked.count) or 0, bc._sv.resource_cost[material] or 0
end

local function _item_state(it)
   if not it then return 'nil' end
   if not it:is_valid() then return 'destroyed' end
   if _carried() == it then return 'carried' end
   local loc = radiant.entities.get_world_grid_location(it)
   return loc and ('world ' .. tostring(loc)) or 'orphan'
end

-- The ai shell inside a coroutine: execute yields like the real thread does for the effect and
-- records the bank at that moment.
local function _shell(rec)
   local ai = { aborts = 0, executes = 0 }
   function ai:set_status_text_key() end
   function ai:abort(why) self.aborts = self.aborts + 1; rec.abort_reason = tostring(why); error('ABORT:' .. tostring(why), 0) end
   function ai:execute(name, args)
      self.executes = self.executes + 1
      rec.effect_name = tostring(name)
      rec.banked_during, rec.cost_during = _bank(fx.material)
      rec.carried_during = (_carried() == rec.item) and 1 or 0
      coroutine.yield('effect')
   end
   return ai
end

function CELL.setup(arg)
   local ok, r = pcall(function()
      local out = {}
      local A = radiant.mods.require('stonehearth_ace.ai.actions.fabrication.drop_off_building_material')
      fx.A = A
      local d = debug.getinfo(A.run, 'S')
      out.wrapper_n = d.short_src:find('v590_bankafter', 1, true) and 1 or 0
      out.shipped_n = d.short_src:find('drop_off_building_material', 1, true) and 1 or 0
      local b, bc, material, container = _pick_building()
      assert(b, 'no building under construction with a remaining resource cost and a delivery entity')
      fx.building, fx.bc, fx.material, fx.container = b, bc, material, container
      out.building_id = b:get_id()
      out.material = tostring(material)
      out.container_id = container:get_id()
      local b0, c0 = _bank(material)
      fx.snapshot = { banked = b0, cost = c0,
                      banked_copy = (function() local t = bc._sv._banked_resources and bc._sv._banked_resources[material]; if t then return { count = t.count, quality = t.quality, quality_count = t.quality_count } end end)() }
      out.banked_before, out.cost_before = b0, c0
      local pop = stonehearth.population:get_population('player_1')
      local who = pop:create_new_citizen()
      fx.who = who
      local loc = radiant.entities.get_world_grid_location(container)
      local stand = Point3(loc.x + 2, loc.y, loc.z)
      pcall(function() stand = radiant.terrain.get_point_on_terrain(stand) or stand end)
      radiant.terrain.place_entity(who, stand)
      local aic = who:get_component('stonehearth:ai')
      if aic then aic:add_custom_action(Hold); fx.hold_added = true end
      out.hold_added = fx.hold_added and 1 or 0
      fx.log1 = radiant.entities.create_entity(LOG_URI, { owner = 'player_1' })
      radiant.entities.pickup_item(who, fx.log1)
      out.carrying_log = (_carried() == fx.log1) and 1 or 0
      out.log_id = fx.log1:get_id()
      local sc = fx.log1:get_component('stonehearth:stacks')
      fx.stacks = (sc and sc:get_stacks()) or 1
      out.stacks = fx.stacks
      return out
   end)
   if not ok then return { ok = false, ok_n = 0, err = tostring(r) } end
   r.ok = true; r.ok_n = 1
   return r
end

-- Runs the action to the effect yield inside a coroutine; returns the record and the coroutine.
local function _start_run(item)
   local rec = { item = item }
   local a = fx.A()
   a._aoc_v590_cell = true
   local ai = _shell(rec)
   local args = { building = fx.building, material = fx.material }
   local co = coroutine.create(function() a.run(a, ai, fx.who, args) end)
   local okr, yielded = coroutine.resume(co)
   rec.ok = okr; rec.yielded = yielded; rec.status = coroutine.status(co)
   if not okr then rec.err = tostring(yielded) end
   return rec, a, ai, co, args
end

local function _counters(out)
   pcall(function()
      local V = require 'patches.v590_bankafter'
      local c = V.counters
      out.runs = c.runs; out.effects = c.effects; out.banked = c.banked; out.consumed = c.consumed
      out.interrupted_unbanked = c.interrupted_unbanked; out.cell_interrupted = c.cell_interrupted
      out.revalidation_aborts = c.revalidation_aborts; out.bank_refused = c.bank_refused; out.delivered = c.delivered; out.delegated_mp = c.delegated_mp
   end)
end

function CELL.cancel()
   local ok, r = pcall(function()
      local out = {}
      local item = assert(fx.log1, 'no log from setup')
      assert(_carried() == item, 'the log is not carried')
      local b0, c0 = _bank(fx.material)
      out.banked_before, out.cost_before = b0, c0
      local rec, a, ai, co, args = _start_run(item)
      out.started_ok = rec.ok and 1 or 0
      out.yielded_effect = (rec.yielded == 'effect') and 1 or 0
      out.effect_name = rec.effect_name or ''
      out.run_err = rec.err or ''
      out.banked_during, out.cost_during = rec.banked_during or -1, rec.cost_during or -1
      out.carried_during = rec.carried_during or -1
      -- the real stop, exactly as the compound does when the effect is interrupted (stock has none)
      out.has_stop_n = (type(a.stop) == 'function') and 1 or 0
      if type(a.stop) == 'function' then a:stop(ai, fx.who, args) end
      fx.dead_co = co
      local b1, c1 = _bank(fx.material)
      out.banked_after_stop, out.cost_after_stop = b1, c1
      out.item_after_stop = _item_state(item)
      out.item_carried_after_stop = (_carried() == item) and 1 or 0
      out.item_valid_after_stop = item:is_valid() and 1 or 0
      out.pending_cleared_n = (a._aoc_v590_pending == nil) and 1 or 0
      _counters(out)
      return out
   end)
   if not ok then return { ok = false, ok_n = 0, err = tostring(r) } end
   r.ok = true; r.ok_n = 1
   return r
end

function CELL.normal()
   local ok, r = pcall(function()
      local out = {}
      -- both legs leave the log in the hand after the cancel; a missing one gets a fresh log
      local item = _carried()
      if not item then
         item = radiant.entities.create_entity(LOG_URI, { owner = 'player_1' })
         fx.log2 = item
         radiant.entities.pickup_item(fx.who, item)
      end
      out.item_used = item:get_id()
      out.used_log1 = (item == fx.log1) and 1 or 0
      local b0, c0 = _bank(fx.material)
      out.banked_before, out.cost_before = b0, c0
      local rec, a, ai, co, args = _start_run(item)
      out.started_ok = rec.ok and 1 or 0
      out.yielded_effect = (rec.yielded == 'effect') and 1 or 0
      out.banked_during, out.cost_during = rec.banked_during or -1, rec.cost_during or -1
      out.carried_during = rec.carried_during or -1
      -- the effect completes: resume the run
      local okc, errc = coroutine.resume(co)
      out.completed_ok = okc and 1 or 0
      out.complete_err = okc and '' or tostring(errc)
      out.status = coroutine.status(co)
      local b1, c1 = _bank(fx.material)
      out.banked_after, out.cost_after = b1, c1
      out.banked_total_delta = b1 - fx.snapshot.banked
      out.cost_total_delta = fx.snapshot.cost - c1
      out.item_state = _item_state(item)
      out.item_destroyed = item:is_valid() and 0 or 1
      out.hand_empty = (_carried() == nil) and 1 or 0
      out.aborts = ai.aborts
      out.stacks = fx.stacks
      _counters(out)
      return out
   end)
   if not ok then return { ok = false, ok_n = 0, err = tostring(r) } end
   r.ok = true; r.ok_n = 1
   return r
end

function CELL.cleanup()
   local out = { destroyed_n = 0, restored_n = 0 }
   pcall(function()
      if fx.hold_added and fx.who and fx.who:is_valid() then
         local aic = fx.who:get_component('stonehearth:ai')
         if aic then aic:remove_custom_action(Hold) end
      end
   end)
   for _, k in ipairs({ 'log1', 'log2', 'who' }) do
      local e = fx[k]
      if e and e:is_valid() then
         local okd = pcall(radiant.entities.destroy_entity, e)
         if okd then out.destroyed_n = out.destroyed_n + 1 end
      end
   end
   -- the real building keeps its pre-cell bank and cost for the material
   pcall(function()
      local bc, m, snap = fx.bc, fx.material, fx.snapshot
      if bc and snap and fx.building and fx.building:is_valid() then
         bc._sv.resource_cost[m] = (snap.cost > 0) and snap.cost or nil
         if snap.banked_copy then
            bc._sv._banked_resources[m] = { count = snap.banked_copy.count, quality = snap.banked_copy.quality, quality_count = snap.banked_copy.quality_count }
         else
            bc._sv._banked_resources[m] = nil
         end
         bc.__saved_variables:mark_changed()
         out.restored_n = 1
         local b, c = _bank(m)
         out.banked_restored, out.cost_restored = b, c
      end
   end)
   fx = {}
   out.ok = true; out.ok_n = 1
   return out
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v590_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 529b1d6c
