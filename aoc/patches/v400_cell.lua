-- Real Evolve-component entry tests. Held-method delivery models an already
-- dequeued callback, not lookup through a fully destroyed component. Save/F5,
-- component removal, stop faults and mid-transform reentrancy remain separate.
local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v400cell'))
local fx = { ready = false, generation = 0, entities = {}, listeners = {}, rows = {} }
local EC, V400

local function valid(entity)
   local ok, alive = pcall(function() return entity:is_valid() end)
   return ok and alive == true
end

local function dead(entity)
   local ok, alive = pcall(function() return entity:is_valid() end)
   return ok and alive == false
end

local function own(entity)
   if entity and valid(entity) then fx.entities[entity:get_id()] = entity end
end

local function snapshot()
   local c = V400.counters
   return { calls = c.calls, blocked = c.blocked, passed = c.passed,
      stop_faults = c.stop_faults or 0 }
end

function CELL._accept(o)
   if o.leg ~= 'fix' and o.leg ~= 'control' then return false end
   if o.identity ~= true or o.calls_delivered ~= 1 or o.setup_error ~= '' then return false end
   if o.arm == 'normal' then
      return o.call_ok == true and o.result_valid == true and o.uri_same == true
         and o.events == 1 and o.options_calls == 1
         and o.blocked == 0 and o.passed == (o.leg == 'fix' and 1 or 0)
   end
   if o.arm ~= 'destroyed_world' and o.arm ~= 'destroyed_offworld' then return false end
   if o.dead_before ~= true or o.events ~= 0 or o.options_calls ~= 0 or o.result_valid ~= false then return false end
   if o.leg == 'fix' then
      return o.call_ok == true and o.blocked == 1 and o.passed == 0
   end
   return o.call_ok == false and o.expected_assert == true and o.blocked == 0 and o.passed == 0
end

local function anchor()
   local population = assert(stonehearth.population:get_population('player_1'), 'player population missing')
   for _, citizen in population:get_citizens():each() do
      if valid(citizen) then
         local p = radiant.entities.get_world_grid_location(citizen)
         if p then return p end
      end
   end
   error('no citizen location for disposable fixture')
end

function CELL.setup(arg)
   assert(not fx.ready and next(fx.entities) == nil, 'previous fixture not cleaned')
   local leg = type(arg) == 'table' and arg.leg
   assert(leg == 'fix' or leg == 'control', 'invalid leg')
   EC = radiant.mods.require('stonehearth.components.evolve.evolve_component')
   V400 = require 'patches.v400_evolve_gate'
   assert((rawget(EC, '_sperf_v400') == true) == (leg == 'fix'), 'wrong installed leg')
   local source = debug.getinfo(EC.evolve, 'S')
   if leg == 'fix' then
      assert(source.source:find('v400_evolve_gate', 1, true), 'foreign evolve wrapper')
   else
      assert(source.source:find('ace_evolve_component', 1, true)
         and source.linedefined == 145 and source.lastlinedefined == 170, 'foreign stock evolve')
   end
   fx.anchor = anchor()
   fx.generation, fx.leg, fx.ready, fx.rows = fx.generation + 1, leg, true, {}
   log:always('V400CELL SETUP PASS leg=%s generation=%d scope=live_entry', leg, fx.generation)
   return { pass = true, generation = fx.generation, leg = leg }
end

local function schedule(fn)
   local generation = fx.generation
   fx.pending = radiant.on_game_loop_once('v400 cell owned callback', function()
      fx.pending = nil
      if fx.ready and generation == fx.generation then
         local ok, err = pcall(fn)
         if not ok then
            local row = fx.active and fx.rows[fx.active]
            if row then
               row.setup_error, row.terminal, row.pass = tostring(err), true, false
               log:always('V400CELL %s FAIL leg=%s generation=%d callback_error=%s', row.arm, row.leg, row.generation, tostring(err))
            end
            fx.active = nil
         end
      end
   end)
end

function CELL.arm(arg)
   assert(fx.ready and fx.active == nil, 'setup required or another arm pending')
   local name = type(arg) == 'table' and arg.arm
   assert(name == 'normal' or name == 'destroyed_world' or name == 'destroyed_offworld', 'unknown arm')
   assert(fx.rows[name] == nil, 'duplicate arm')
   local row = { arm = name, leg = fx.leg, generation = fx.generation,
      terminal = false, pass = false, setup_error = '', events = 0, options_calls = 0,
      calls_delivered = 0, identity = false, dead_before = false, frames = 0 }
   fx.rows[name], fx.active = row, name
   local ok_setup, setup_error = pcall(function()
      local entity = radiant.entities.create_entity('stonehearth:trees:oak:seed', { owner = 'player_1' })
      own(entity)
      row.entity_id = entity:get_id()
      if name ~= 'destroyed_offworld' then
         local p = radiant.terrain.get_point_on_terrain(fx.anchor + _radiant.csg.Point3(9, 0, 9))
         radiant.terrain.place_entity(entity, p)
      end
      local component = assert(entity:get_component('stonehearth:evolve'), 'real evolve component missing')
      local entry = component.evolve
      row.identity = entry == EC.evolve
      assert(row.identity, 'live instance is not using the installed class')
      local expected_uri = component._evolve_data.next_stage
      assert(type(expected_uri) == 'string', 'fixture next stage is not deterministic')
      component:_stop_evolve_timer()
      local options = component._get_transform_options
      component._get_transform_options = function(self, ...)
         row.options_calls = row.options_calls + 1
         return options(self, ...)
      end
      local listener = radiant.events.listen(entity, 'stonehearth:on_evolved', function(event)
         row.events = row.events + 1
         if event then own(event.evolved_form) end
      end)
      fx.listeners[#fx.listeners + 1] = listener

      local function deliver()
         local before = snapshot()
         row.calls_delivered = row.calls_delivered + 1
         local ok_call, result = pcall(function() return entry(component) end)
         local after = snapshot()
         row.call_ok = ok_call
         row.blocked, row.passed = after.blocked - before.blocked, after.passed - before.passed
         row.stop_faults = after.stop_faults - before.stop_faults
         row.result_valid = ok_call and result ~= nil and valid(result) or false
         row.uri_same = row.result_valid and result:get_uri() == expected_uri or false
         if row.result_valid then own(result) end
         local err = ok_call and '' or tostring(result)
         row.expected_assert = not ok_call and
            (err:find('check.lua', 1, true) ~= nil or err:find('destroyed', 1, true) ~= nil)
         row.captured_error = err
         row.pass, row.terminal = CELL._accept(row), true
         fx.active = nil
         log:always('V400CELL %s %s leg=%s generation=%d entity=%.0f frames=%d dead=%s delivered=%d blocked=%d passed=%d events=%d options=%d call_ok=%s expected_assert=%s stop_faults=%d',
            name, row.pass and 'PASS' or 'FAIL', row.leg, row.generation, row.entity_id,
            row.frames, tostring(row.dead_before), row.calls_delivered, row.blocked, row.passed,
            row.events, row.options_calls, tostring(row.call_ok), tostring(row.expected_assert), row.stop_faults)
      end

      if name == 'normal' then
         deliver()
      else
         radiant.entities.destroy_entity(entity)
         local function poll()
            row.frames = row.frames + 1
            row.dead_before = dead(entity)
            if row.dead_before then
               deliver()
            elseif row.frames < 120 then
               schedule(poll)
            else
               row.setup_error, row.terminal, fx.active = 'entity stayed valid for 120 frames', true, nil
               log:always('V400CELL %s FAIL leg=%s generation=%d err=dead_carrier_missing', name, row.leg, row.generation)
            end
         end
         schedule(poll)
      end
   end)
   if not ok_setup then
      row.setup_error, row.terminal, fx.active = tostring(setup_error), true, nil
      log:always('V400CELL %s FAIL leg=%s generation=%d err=%s', name, row.leg, row.generation, row.setup_error)
   end
   return { pass = ok_setup, armed = ok_setup, generation = fx.generation, arm = name, leg = fx.leg }
end

function CELL.read(arg)
   local name = type(arg) == 'table' and arg.arm
   return assert(fx.rows[name], 'arm missing')
end

function CELL.teardown()
   fx.ready, fx.active = false, nil
   local errors = 0
   if fx.pending then
      local ok = pcall(function() fx.pending:destroy() end)
      if ok then fx.pending = nil else errors = errors + 1 end
   end
   local kept = {}
   for _, listener in ipairs(fx.listeners) do
      local ok = pcall(function() listener:destroy() end)
      if not ok then kept[#kept + 1] = listener; errors = errors + 1 end
   end
   fx.listeners = kept
   for _, entity in pairs(fx.entities) do
      if valid(entity) then
         local ok = pcall(function() radiant.entities.destroy_entity(entity) end)
         if not ok then errors = errors + 1 end
      end
   end
   fx.cleanup_errors = errors
   log:always('V400CELL TEARDOWN %s leg=%s generation=%d errors=%d pending_destroy_check=true',
      errors == 0 and 'PASS' or 'FAIL', tostring(fx.leg), fx.generation, errors)
   return { pass = errors == 0, generation = fx.generation, errors = errors }
end

function CELL.verify_cleanup()
   local alive = 0
   for id, entity in pairs(fx.entities) do
      if dead(entity) then fx.entities[id] = nil else alive = alive + 1 end
   end
   local pass = not fx.ready and alive == 0 and #fx.listeners == 0
      and fx.pending == nil and (fx.cleanup_errors or 0) == 0
   log:always('V400CELL cleanup %s leg=%s generation=%d alive=%d listeners=%d pending=%s',
      pass and 'PASS' or 'FAIL', tostring(fx.leg), fx.generation, alive, #fx.listeners, tostring(fx.pending ~= nil))
   return { pass = pass, generation = fx.generation, alive = alive, listeners = #fx.listeners }
end

function CELL.drive(cmd, arg)
   assert(cmd == 'setup' or cmd == 'arm' or cmd == 'read' or cmd == 'teardown'
      or cmd == 'verify_cleanup', 'unknown command')
   return CELL[cmd](arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 3899d59c
