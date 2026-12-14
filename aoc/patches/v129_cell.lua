-- Native event delivery and live callback gating on an owned off-world entity.
-- The real producer uses a private sender; route search, MP and save remain separate.
local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v129cell'))
local fx = { generation = 0, rows = {}, ready = false }
local GPR, V129, producer
local EVENT = 'stonehearth:patrol_route_available'
-- false_player_id (G-1130): { player_id = false } through the real event bus is malformed and reaches stock in both legs.
local ARMS = { own_event = 'own', foreign_event = 'foreign', repeated_foreign = 'foreign',
   missing_payload_id = 'direct', scalar_payload = 'direct', direct_call = 'direct', false_player_id = 'malformed' }
local N_ARMS = 7
local CLASSES = { 'own', 'foreign', 'missing', 'direct', 'malformed' }

local function is_valid(entity)
   local ok, value = pcall(function() return entity:is_valid() end)
   return ok and value == true
end
local function is_dead(entity)
   local ok, value = pcall(function() return entity:is_valid() end)
   return ok and value == false
end
local function count_rows()
   local n, passed = 0, 0
   for _, row in pairs(fx.rows) do
      n = n + 1
      if row.pass == true and row.terminal == true then passed = passed + 1 end
   end
   return n, passed
end
local function envelope(out)
   out = out or {}
   out.generation, out.nonce, out.leg = fx.generation, fx.nonce, fx.leg
   return out
end
local function require_owner(arg)
   assert(type(arg) == 'table' and arg.generation == fx.generation and arg.nonce == fx.nonce,
      'wrong fixture owner')
end
function CELL._accept(row)
   if row.leg ~= 'fix' and row.leg ~= 'control' then return false end
   local kind = ARMS[row.arm]
   if not kind or row.classification ~= kind or row.identity ~= true or row.error ~= '' or
      row.deliveries ~= 1 or row.class_delta ~= 1 or row.other_delta ~= 0 or row.mp ~= false then return false end
   local skip = kind == 'foreign' and row.leg == 'fix'
   return row.skipped == (skip and 1 or 0) and row.delegate_ran == not skip and
      row.state_unchanged == skip and row.pathfinder == false and row.proxy == false
end

function CELL.setup(arg)
   assert(not fx.ready and not fx.entity and not fx.listener, 'previous fixture not cleaned')
   assert(type(arg) == 'table' and (arg.leg == 'fix' or arg.leg == 'control'), 'invalid leg')
   local nonce = radiant.util.get_config('benchmark_run_nonce', '')
   assert(type(nonce) == 'string' and nonce ~= '' and arg.nonce == nonce, 'missing or wrong run nonce')
   GPR = radiant.mods.require('stonehearth.ai.actions.get_patrol_route_action')
   V129 = require 'patches.v129_routegate'
   local TP = stonehearth.town_patrol
   producer = TP._trigger_patrol_route_available
   assert(rawget(GPR, '_sperf_v129') == true, 'fix or census wrapper required')
   assert(radiant.util.get_config('v129_fix', true) == (arg.leg == 'fix'), 'wrong leg flag')
   assert(V129._mp_latched() == false, 'SP-only fixture; do not override MP latch')
   local wrapped = debug.getinfo(GPR._check_for_patrol_route, 'S')
   local old = debug.getinfo(GPR._sperf_v129_old_check, 'S')
   local emit = debug.getinfo(producer, 'S')
   assert(wrapped.source:find('v129_routegate', 1, true), 'unknown active wrapper')
   assert(old.source:find('get_patrol_route_action', 1, true) and old.linedefined == 92 and
      old.lastlinedefined == 111, 'unknown delegated callback')
   assert(emit.source:find('town_patrol_service', 1, true) and emit.linedefined == 247 and
      emit.lastlinedefined == 249, 'unknown event producer')
   fx.generation, fx.nonce, fx.leg = fx.generation + 1, nonce, arg.leg
   fx.rows, fx.active, fx.sender = {}, nil, {}
   fx.entity = radiant.entities.create_entity('stonehearth:object:transient', { owner = 'player_1' })
   assert(is_valid(fx.entity), 'fixture entity not valid')
   assert(radiant.entities.get_world_location(fx.entity) == nil, 'fixture must remain off-world')
   fx.player_id = radiant.entities.get_work_player_id(fx.entity)
   assert(type(fx.player_id) == 'string' and fx.player_id ~= '', 'work player missing')
   local objects = TP:get_patrollable_objects(fx.entity, fx.player_id)
   assert(type(objects) == 'table' and next(objects) == nil, 'off-world route set is not empty')
   fx.action = setmetatable({ _entity = fx.entity }, { __index = GPR })
   fx.callback, fx.delegate = GPR._check_for_patrol_route, GPR._sperf_v129_old_check
   fx.ready = true
   local generation = fx.generation
   fx.listener = radiant.events.listen(fx.sender, EVENT, function(payload)
      if fx.ready and fx.generation == generation and fx.active then CELL._deliver(payload) end
   end)
   assert(fx.listener, 'owned event listener missing')
   log:always('V129CELL SETUP PASS leg=%s generation=%d nonce=%s work_player=%s scope=event_boundary',
      fx.leg, fx.generation, fx.nonce, fx.player_id)
   return envelope({ pass = true, owns_fixture = true, entity_id = fx.entity:get_id(), work_player = fx.player_id })
end

function CELL._deliver(payload)
   local row = fx.rows[fx.active]
   row.deliveries = row.deliveries + 1
   local ok, err = pcall(function()
      assert(is_valid(fx.entity), 'fixture entity died')
      assert(radiant.entities.get_work_player_id(fx.entity) == fx.player_id, 'work owner changed')
      row.identity = GPR._check_for_patrol_route == fx.callback and GPR._sperf_v129_old_check == fx.delegate
      row.mp = V129._mp_latched()
      row.classification = V129._classify(fx.action, payload)
      local before = {}
      for _, key in ipairs({ 'own', 'foreign', 'missing', 'direct', 'malformed', 'skipped' }) do
         before[key] = V129.counters[key]
         assert(type(before[key]) == 'number', 'missing counter: ' .. key)
      end
      local marker = {}
      fx.action._patrollable_object = marker
      fx.callback(fx.action, payload)
      row.delegate_ran = fx.action._patrollable_object == nil
      row.state_unchanged = fx.action._patrollable_object == marker
      row.class_delta = V129.counters[row.classification] - before[row.classification]
      row.other_delta = 0
      for _, key in ipairs(CLASSES) do
         if key ~= row.classification then row.other_delta = row.other_delta + math.abs(V129.counters[key] - before[key]) end
      end
      row.skipped = V129.counters.skipped - before.skipped
      row.pathfinder, row.proxy = fx.action._pathfinder ~= nil, fx.action._proxy_entity ~= nil
   end)
   row.error, row.terminal = ok and '' or tostring(err), true
   row.pass = CELL._accept(row)
   log:always('V129CELL %s %s leg=%s generation=%d nonce=%s deliveries=%d skipped=%s delegated=%s error=%s',
      row.arm, row.pass and 'PASS' or 'FAIL', fx.leg, fx.generation, fx.nonce,
      row.deliveries, tostring(row.skipped), tostring(row.delegate_ran), row.error)
end

function CELL.arm(arg)
   require_owner(arg)
   assert(fx.ready and (not fx.active or fx.rows[fx.active].terminal), 'setup required or arm pending')
   assert(ARMS[arg.arm] and not fx.rows[arg.arm], 'unknown or duplicate arm')
   fx.active = arg.arm
   local row = envelope({ arm = arg.arm, deliveries = 0, terminal = false, pass = false, error = '' })
   fx.rows[arg.arm] = row
   if arg.arm == 'own_event' then
      producer(fx.sender, fx.player_id)
   elseif ARMS[arg.arm] == 'foreign' then
      producer(fx.sender, 'aoc_v129_foreign_' .. fx.nonce)
   elseif arg.arm == 'missing_payload_id' then
      radiant.events.trigger_async(fx.sender, EVENT, {})
   elseif arg.arm == 'scalar_payload' then
      radiant.events.trigger_async(fx.sender, EVENT, false)
   elseif arg.arm == 'false_player_id' then
      radiant.events.trigger_async(fx.sender, EVENT, { player_id = false })
   else
      CELL._deliver(nil)
   end
   return envelope({ pass = true, armed = true, arm = arg.arm })
end
function CELL.read(arg)
   require_owner(arg)
   if arg.arm then return assert(fx.rows[arg.arm], 'unknown arm') end
   local total, passed = count_rows()
   return envelope({ pass = total == N_ARMS and passed == N_ARMS, total = total, passed = passed, failed = total - passed })
end
function CELL.teardown(arg)
   require_owner(arg)
   fx.ready, fx.active = false, nil
   local errors = 0
   if fx.listener then
      local ok = pcall(function() fx.listener:destroy() end)
      if ok then fx.listener = nil else errors = errors + 1 end
   end
   if fx.entity and not is_dead(fx.entity) then
      local ok = pcall(function() radiant.entities.destroy_entity(fx.entity) end)
      if not ok then errors = errors + 1 end
   end
   fx.action, fx.sender = nil, nil
   log:always('V129CELL TEARDOWN %s generation=%d nonce=%s errors=%d',
      errors == 0 and 'PASS' or 'FAIL', fx.generation, tostring(fx.nonce), errors)
   return envelope({ pass = errors == 0, errors = errors })
end
function CELL.verify_cleanup(arg)
   require_owner(arg)
   if fx.entity and is_dead(fx.entity) then fx.entity = nil end
   local entities, listeners = fx.entity and 1 or 0, fx.listener and 1 or 0
   return envelope({ pass = entities == 0 and listeners == 0, entities = entities, listeners = listeners })
end
function CELL.drive(cmd, arg)
   if cmd == 'setup' then
      local before = fx.generation
      local ok, result = pcall(CELL.setup, arg)
      if ok then return result end
      return envelope({ pass = false, error = tostring(result), owns_fixture = fx.generation > before })
   end
   local methods = { setup = CELL.setup, arm = CELL.arm, read = CELL.read,
      teardown = CELL.teardown, verify_cleanup = CELL.verify_cleanup }
   return assert(methods[cmd], 'unknown command')(arg)
end
return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file a53ec9a5
