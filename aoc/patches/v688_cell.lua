--[[
   V-688 cell (route aoc:drive_v688 via call_handlers/cell_dispatch_handler.lua, gated by mods.aoc.drive_rpc; harness
   only). Legs: fix (v688_fix=true) and control (v688_fix=false). The live class slot of the REAL
   FindHealableTargetObserver:_calculate_target_cost_benefit is called with real native Point3/mob/terrain objects:
     probe     which body owns the slot (the V-688 wrapper or the pinned stock body), counters
     run       a disposable rabbit that is created but never placed (its mob has no world location) is scored by an
               observer shell whose sight sees it (an existing citizen is the shell's entity, booked as a cell id so no
               product receipt is consumed): fix -> 0 without an error, control -> stock throws natively. Then the
               rabbit is placed next to the shell entity and scored again: the live slot must equal the pinned
               original on the same inputs (both legs), with and without a leash.
     cleanup   destroys the rabbit and clears the cell id
]]

local CELL = {}
local Point3 = _radiant.csg.Point3
local Cube3 = _radiant.csg.Cube3
local F = nil

local function V()
   local m = require 'patches.v688_healerpos'   -- not a tail call: env.lua resolves the requiring module from this frame
   return m
end

local function FHO()
   return radiant.mods.require('stonehearth.ai.observers.find_healable_target_observer')
end

local function b(v) return v and 1 or 0 end

local function shell_entity()
   local town = stonehearth.town:get_town('player_1')
   assert(town, 'no player_1 town')
   for _, c in town:get_citizens():each() do
      if c and c:is_valid() and radiant.entities.get_world_grid_location(c) then return c end
   end
   error('no placed citizen')
end

local function shell(ent, leash)
   return {
      _entity = ent,
      _sight_sensor = { contains_contents = function() return true end },
      _combat_state = {
         get_primary_target = function() return nil end,
         get_leash_data = function() return leash end,
      },
   }
end

function CELL.probe()
   local slot = rawget(FHO(), '_calculate_target_cost_benefit')
   local m = V()
   local stock_ok = m._matches(slot, m.PIN)
   return { slot_is_fix_n = b(m.wrapper ~= nil and slot == m.wrapper), slot_is_stock_n = b(stock_ok == true),
            delivered = m.counters.delivered, cell_guarded = m.counters.cell_guarded }
end

function CELL.run()
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      assert(F == nil, 'fixture live: cleanup first')
      local m = V()
      local C = FHO()
      local slot = rawget(C, '_calculate_target_cost_benefit')
      local orig = m.orig or slot   -- control leg: the slot is the stock body itself
      assert(m._matches(orig, m.PIN), 'original is not the pinned stock body')
      local ent = shell_entity()
      m._cell_ids[ent:get_id()] = true
      local rabbit = radiant.entities.create_entity('stonehearth:rabbit', { owner = '' })
      F = { rabbit = rabbit, ent = ent }
      local here = radiant.entities.get_world_grid_location(ent)
      local mob = rabbit:get_component('mob')
      out.rabbit_has_mob_n = b(mob ~= nil)
      out.rabbit_loc_nil_n = b(mob ~= nil and mob:get_world_grid_location() == nil)
      local g0 = m.counters.cell_guarded
      local d0 = m.counters.delivered
      -- positionless target, no leash, heal score 10: stock reaches distance_to(nil)
      local sok, sv = pcall(slot, shell(ent, nil), here, rabbit, 10)
      out.unplaced_ok_n = b(sok)
      out.unplaced_value = sok and tonumber(sv) or -1
      out.unplaced_err = sok and '' or tostring(sv):sub(1, 160)
      out.cell_guarded_delta = m.counters.cell_guarded - g0
      out.delivered_delta = m.counters.delivered - d0
      -- placed: live slot == pinned original on the same inputs
      radiant.terrain.place_entity(rabbit, here + Point3(2, 0, 2))
      out.rabbit_placed_n = b(mob:get_world_grid_location() ~= nil)
      local a = slot(shell(ent, nil), here, rabbit, 10)
      local o = orig(shell(ent, nil), here, rabbit, 10)
      out.placed_value = a
      out.placed_parity_n = b(a == o and type(a) == 'number' and a > 0)
      local lc = { center = here, cube = Cube3(here - Point3(1, 1, 1), here + Point3(1, 1, 1)) }
      local la = slot(shell(ent, lc), here, rabbit, 10)
      local lo = orig(shell(ent, lc), here, rabbit, 10)
      out.leash_parity_n = b(la == lo and type(la) == 'number')
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

-- V-940: the live slot with heal_score nil on a placed, visible rabbit (what _update_target_score passes once the
-- target's table value is gone). Fix (v940_fix on): 0 without an error; control (v940_fix=false): stock throws at :595.
function CELL.nilscore()
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      assert(F == nil, 'fixture live: cleanup first')
      local m = V()
      local slot = rawget(FHO(), '_calculate_target_cost_benefit')
      local ent = shell_entity()
      m._cell_ids[ent:get_id()] = true
      local rabbit = radiant.entities.create_entity('stonehearth:rabbit', { owner = '' })
      F = { rabbit = rabbit, ent = ent }
      local here = radiant.entities.get_world_grid_location(ent)
      radiant.terrain.place_entity(rabbit, here + Point3(2, 0, 2))
      out.placed_n = b(radiant.entities.get_world_grid_location(rabbit) ~= nil)
      out.v940_on_n = b(m._v940_on == true)
      local n0, d0 = m.counters.v940_nil, m.counters.v940_delivered
      local sok, sv = pcall(slot, shell(ent, nil), here, rabbit, nil)
      out.nil_ok_n = b(sok)
      out.nil_value = sok and tonumber(sv) or -1
      out.nil_err = sok and '' or tostring(sv):sub(1, 160)
      out.nil_arith_n = b(not sok and tostring(sv):find('arithmetic', 1, true) ~= nil)
      out.v940_nil_delta = m.counters.v940_nil - n0
      out.delivered_delta = m.counters.v940_delivered - d0
      -- an ordinary score on the same target is untouched
      out.score10 = slot(shell(ent, nil), here, rabbit, 10)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.cleanup()
   local out = { ok_n = 0, err = '', destroyed = 0 }
   local ok, err = pcall(function()
      if F then
         if F.rabbit and F.rabbit:is_valid() then radiant.entities.destroy_entity(F.rabbit); out.destroyed = 1 end
         if F.ent then V()._cell_ids[F.ent:get_id()] = nil end
      end
      F = nil
      out.cell_ids_left = 0
      for _ in pairs(V()._cell_ids) do out.cell_ids_left = out.cell_ids_left + 1 end
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

-- ---- re-take on the REAL observer and score table (G-1074) -------------------------------------------------------
-- A disposable cleric (healing AI pack -> stonehearth:observers:find_healable_target) and a disposable injured
-- patient, both player_1 and placed. The patient (then the healer) is taken out of the world and placed back; the
-- observer's own sight-sensor re-entry must re-score the tabled patient and select it. No AOC wake exists.
local OBS_URI = 'stonehearth:observers:find_healable_target'
local CLERIC = 'stonehearth:jobs:cleric'
local R = nil

local function observer_of(e)
   local oc = e and e:is_valid() and e:get_component('stonehearth:observers')
   local sv = oc and oc._sv
   return sv and sv._observers and sv._observers[OBS_URI] or nil
end

local function snap(out, tag)
   local o = R and observer_of(R.healer)
   local pid = R and R.patient and R.patient:is_valid() and R.patient:get_id()
   out[tag .. '_obs_n'] = b(o ~= nil)
   if o and pid then
      local st = o._scored_targets and o._scored_targets[pid]
      out[tag .. '_score'] = st and tonumber(st.score) or -1
      out[tag .. '_tabled_n'] = b(o._target_table ~= nil and o._target_table:contains(R.patient))
      out[tag .. '_selected_n'] = b(o._highest_scored_target == R.patient)
      out[tag .. '_running_n'] = b(o._running == true)
   end
   out[tag .. '_patient_loc_n'] = b(R and R.patient and radiant.entities.get_world_grid_location(R.patient) ~= nil)
   out[tag .. '_healer_loc_n'] = b(R and R.healer and radiant.entities.get_world_grid_location(R.healer) ~= nil)
end

function CELL.rt_setup()
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      assert(R == nil, 're-take fixture live: cleanup first')
      local pop = stonehearth.population:get_population('player_1')
      local town = stonehearth.town:get_town('player_1')
      assert(pop and town, 'player_1 missing')
      local here
      for _, c in town:get_citizens():each() do
         local p = c and c:is_valid() and radiant.entities.get_world_grid_location(c)
         if p then here = p; break end
      end
      assert(here, 'no placed citizen')
      local healer = pop:create_new_citizen_traitless()
      local patient = pop:create_new_citizen_traitless()
      R = { healer = healer, patient = patient, at = here + Point3(4, 0, 4) }
      radiant.terrain.place_entity(healer, R.at)
      radiant.terrain.place_entity(patient, R.at + Point3(2, 0, 0))
      healer:get_component('stonehearth:job'):promote_to(CLERIC, { skip_visual_effects = true })
      V()._cell_ids[healer:get_id()] = true   -- guard answers for this healer book cell_guarded, never the receipt
      out.healer_job = tostring(healer:get_component('stonehearth:job'):get_job_uri())
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

-- injure the patient (stock health path -> _update_heal_score) and read the table
function CELL.rt_injure()
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      assert(R, 'no re-take fixture')
      local er = R.patient:get_component('stonehearth:expendable_resources')
      local maxh = radiant.entities.get_attribute(R.patient, 'max_health') or er:get_max_value('health')
      er:set_value('health', math.max(1, math.floor(maxh * 0.3)))
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.rt_state(arg)
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      snap(out, 's')
      out.cell_guarded = V().counters.cell_guarded
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

-- take the patient (or the healer) out of the world / put it back at its spot
function CELL.rt_move(arg)
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      assert(R, 'no re-take fixture')
      local who, op = arg and arg.who, arg and arg.op
      local e = who == 'healer' and R.healer or R.patient
      if op == 'remove' then
         radiant.terrain.remove_entity(e)
      else
         radiant.terrain.place_entity(e, who == 'healer' and R.at or (R.at + Point3(2, 0, 0)))
      end
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.rt_cleanup()
   local out = { ok_n = 0, err = '', destroyed = 0 }
   local ok, err = pcall(function()
      if R then
         if R.healer then V()._cell_ids[R.healer:get_id()] = nil end
         for _, e in ipairs({ R.patient, R.healer }) do
            if e and e:is_valid() then radiant.entities.destroy_entity(e); out.destroyed = out.destroyed + 1 end
         end
      end
      R = nil
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

-- ---- v2 (G-1078 GO): the natural carrier of C933 -- an incapacitated hearthling carried by stock rescue. Every
-- transition is the stock incapacitation state machine's own (incapacitation_component.lua:259-496):
--   down     patient health -> 0: NORMAL -> AWAITING_RESCUE; then the player's rescue command event
--            (stonehearth:entity:toggle_rescue -> _toggle_rescue -> town rescue task); stock AI picks the patient up
--            (parent_changed -> RESCUING) and carries it to a bed or the hearth
--   tick     while carried (RESCUING, no world position): patient health 0 -> 1, a fresh health event; the observer's
--            own health trace reaches _update_heal_score -> the evaluator with the target location nil (:600 in stock)
--   recover  once rescued (RECUPERATING): patient guts to max -> the state machine's own RECUPERATING -> NORMAL transition
--            (health to 50%, incapacitate_state_changed), which the observer re-scores through its own incap trace
-- No direct pickup, score write, wake, sensor or current_target change. Every fixture citizen has a job; the cleric is
-- demoted before cleanup (destroying a live cleric tripped stock injected-AI teardown, boot 171929).
local WORKER = 'stonehearth:jobs:worker'
local R3 = nil

local function incap_state(e)
   local ic = e and e:is_valid() and e:get_component('stonehearth:incapacitation')
   local sm = ic and ic._sv and ic._sv.sm
   return sm and tostring(sm:get_current_state()) or 'none', ic
end

local function snap3(out)
   local o = R3 and observer_of(R3.healer)
   local pid = R3 and R3.patient and R3.patient:is_valid() and R3.patient:get_id()
   out.obs_n = b(o ~= nil)
   if o and pid then
      local st = o._scored_targets and o._scored_targets[pid]
      out.score = st and tonumber(st.score) or -1
      out.tabled_n = b(o._target_table ~= nil and o._target_table:contains(R3.patient))
      out.selected_n = b(o._highest_scored_target == R3.patient)
      out.current_target_n = b(o._current_target ~= nil)
      out.running_n = b(o._running == true)
      out.sensor_has_patient_n = b(o._sight_sensor ~= nil and o._sight_sensor:contains_contents(pid))
   end
   local state, ic = incap_state(R3 and R3.patient)
   out.incap_state = state
   out.carried_n = b(ic ~= nil and state == 'rescuing' and ic:is_carried())
   out.patient_loc_n = b(R3 and R3.patient and radiant.entities.get_world_grid_location(R3.patient) ~= nil)
   out.healer_loc_n = b(R3 and R3.healer and radiant.entities.get_world_grid_location(R3.healer) ~= nil)
   out.cell_guarded = V().counters.cell_guarded
   out.delivered = V().counters.delivered
   out.ticked_n = b(R3 and R3.ticked)
   if R3 and R3.ticked then
      out.tick_loc_nil_n = b(R3.tick_loc_nil)
      out.tick_sensor_n = b(R3.tick_sensor)
      out.tick_current_n = b(R3.tick_current)
      out.tick_guarded0 = R3.tick_guarded0
      out.tick_state = tostring(R3.tick_state)
      out.tick_err = R3.tick_err or ''
   end
end

function CELL.rt3_setup()
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      assert(R3 == nil, 'v2 fixture live: cleanup first')
      local pop = stonehearth.population:get_population('player_1')
      local town = stonehearth.town:get_town('player_1')
      assert(pop and town, 'player_1 missing')
      local here
      for _, c in town:get_citizens():each() do
         local p = c and c:is_valid() and radiant.entities.get_world_grid_location(c)
         if p then here = p; break end
      end
      assert(here, 'no placed citizen')
      local healer, patient, rescuer = pop:create_new_citizen_traitless(), pop:create_new_citizen_traitless(), pop:create_new_citizen_traitless()
      R3 = { healer = healer, patient = patient, rescuer = rescuer, at = here + Point3(4, 0, -4) }
      for _, e in ipairs({ patient, rescuer }) do e:get_component('stonehearth:job'):promote_to(WORKER, { skip_visual_effects = true }) end
      healer:get_component('stonehearth:job'):promote_to(CLERIC, { skip_visual_effects = true })
      radiant.terrain.place_entity(healer, R3.at)
      radiant.terrain.place_entity(patient, R3.at + Point3(2, 0, 0))
      radiant.terrain.place_entity(rescuer, R3.at + Point3(3, 0, 0))
      V()._cell_ids[healer:get_id()] = true   -- the guard books cell_guarded for this healer, never the receipt
      out.healer_job = tostring(healer:get_component('stonehearth:job'):get_job_uri())
      out.incap_state = incap_state(patient)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

local function set_resource(e, name, value)
   e:get_component('stonehearth:expendable_resources'):set_value(name, value)
end

-- The carry window is short (boots 203442/203915: an adjacent rescuer carried and dropped the patient between two
-- 2 s polls, so the poller never saw RESCUING). The tick is therefore made inside the stock AWAITING_RESCUE -> RESCUING
-- transition's own synchronous event (incapacitation_component.lua:448-450), i.e. while the patient is carried.
function CELL.rt3_down()
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      assert(R3, 'no v2 fixture')
      R3.pickup = radiant.events.listen(R3.patient, 'stonehearth:incapacitation:was_picked_up', function()
         if R3.ticked then return end
         R3.ticked = true
         R3.tick_loc_nil = radiant.entities.get_world_grid_location(R3.patient) == nil
         local o = observer_of(R3.healer)
         R3.tick_sensor = o ~= nil and o._sight_sensor ~= nil and o._sight_sensor:contains_contents(R3.patient:get_id())
         R3.tick_current = o ~= nil and o._current_target ~= nil
         R3.tick_guarded0 = V().counters.cell_guarded
         R3.tick_state = incap_state(R3.patient)
         local okT, errT = pcall(set_resource, R3.patient, 'health', 1)
         R3.tick_err = okT and '' or tostring(errT)
      end)
      set_resource(R3.patient, 'health', 0)
      out.state_after_health0 = incap_state(R3.patient)
      radiant.events.trigger(R3.patient, 'stonehearth:entity:toggle_rescue', { player_id = 'player_1' })
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.rt3_tick()
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      assert(R3, 'no v2 fixture')
      out.state_before = incap_state(R3.patient)
      out.loc_nil_n = b(radiant.entities.get_world_grid_location(R3.patient) == nil)
      set_resource(R3.patient, 'health', 1)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.rt3_recover()
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      assert(R3, 'no v2 fixture')
      out.state_before = incap_state(R3.patient)
      local er = R3.patient:get_component('stonehearth:expendable_resources')
      er:set_value('guts', er:get_max_value('guts'))
      out.state_after = incap_state(R3.patient)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.rt3_state()
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function() snap3(out); out.ok_n = 1 end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.rt3_cleanup()
   local out = { ok_n = 0, err = '', destroyed = 0 }
   local ok, err = pcall(function()
      if R3 then
         if R3.pickup then pcall(function() R3.pickup:destroy() end); R3.pickup = nil end
         V()._cell_ids[R3.healer:get_id()] = nil
         pcall(function() if R3.healer:is_valid() then R3.healer:get_component('stonehearth:job'):promote_to(WORKER, { skip_visual_effects = true }) end end)
         for _, e in ipairs({ R3.patient, R3.rescuer, R3.healer }) do
            if e and e:is_valid() then radiant.entities.destroy_entity(e); out.destroyed = out.destroyed + 1 end
         end
      end
      R3 = nil
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

-- ---- v3: ACE golem undeployment as the carrier of C933 (132808: an ally at 0.29 -> 0.11 health at 13:34:07.12x).
-- Every ACE golem carries stonehearth_ace:buffs:golem:undeployment (undeploy_self_when_hurt.lua): on a health event
-- at <= 20% it removes the ROOT from the world and places its iconic form. The health event is async
-- (expendable_resources_component.lua:292 trigger_async), so the observer's own health trace can run after that
-- removal while the native sight sensor still lists the root. The cell only builds the fixture (cleric + a player
-- golem root placed next to it) and sets the golem's health once; buff, removal, event delivery, sensor and scoring
-- are stock. No direct observer call, score write, sensor or current_target change.
local GOLEM = 'stonehearth:monsters:golems:golem_mining'
local UNDEPLOY = 'stonehearth_ace:buffs:golem:undeployment'
local G = nil

local function golem_iconic(g)
   local ef = g and g:is_valid() and g:get_component('stonehearth:entity_forms')
   return ef and ef:get_iconic_entity() or nil
end

local function snapg(out)
   local o = G and observer_of(G.healer)
   local gid = G and G.golem and G.golem:is_valid() and G.golem:get_id()
   out.obs_n = b(o ~= nil)
   out.golem_valid_n = b(gid ~= nil and gid ~= false)
   if o and gid then
      local tr = o._entity_traces and o._entity_traces[gid]
      out.health_trace_n = b(tr ~= nil and tr.health_trace ~= nil)
      out.tabled_n = b(o._target_table ~= nil and o._target_table:contains(G.golem))
      out.running_n = b(o._running == true)
      out.current_target_n = b(o._current_target ~= nil)
      out.sensor_has_golem_n = b(o._sight_sensor ~= nil and o._sight_sensor:contains_contents(gid))
      local cs = o._combat_state
      out.leash_n = b(cs ~= nil and cs:get_leash_data() ~= nil)
   end
   out.golem_loc_n = b(gid and radiant.entities.get_world_grid_location(G.golem) ~= nil)
   local ic = G and golem_iconic(G.golem)
   out.iconic_loc_n = b(ic ~= nil and ic:is_valid() and radiant.entities.get_world_grid_location(ic) ~= nil)
   out.healer_loc_n = b(G and G.healer and radiant.entities.get_world_grid_location(G.healer) ~= nil)
   if gid then
      out.golem_health_pct = tonumber(radiant.entities.get_health_percentage(G.golem)) or -1
      local bc = G.golem:get_component('stonehearth:buffs')
      out.undeploy_buff_n = b(bc ~= nil and bc:has_buff(UNDEPLOY))
      out.golem_player = tostring(radiant.entities.get_player_id(G.golem))
   end
   out.cell_guarded = V().counters.cell_guarded
   out.delivered = V().counters.delivered
   out.hurt_n = b(G and G.hurt)
   if G and G.hurt then out.hurt_guarded0 = G.hurt_guarded0 end
end

function CELL.gl_setup()
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      assert(G == nil, 'v3 fixture live: cleanup first')
      local pop = stonehearth.population:get_population('player_1')
      local town = stonehearth.town:get_town('player_1')
      assert(pop and town, 'player_1 missing')
      local here
      for _, c in town:get_citizens():each() do
         local p = c and c:is_valid() and radiant.entities.get_world_grid_location(c)
         if p then here = p; break end
      end
      assert(here, 'no placed citizen')
      local healer = pop:create_new_citizen_traitless()
      local golem = radiant.entities.create_entity(GOLEM, { owner = 'player_1' })
      G = { healer = healer, golem = golem, at = here + Point3(-4, 0, 4) }
      healer:get_component('stonehearth:job'):promote_to(CLERIC, { skip_visual_effects = true })
      radiant.terrain.place_entity(healer, G.at)
      radiant.terrain.place_entity(golem, G.at + Point3(3, 0, 0), { force_iconic = false })
      V()._cell_ids[healer:get_id()] = true   -- the guard books cell_guarded for this healer, never the receipt
      out.healer_job = tostring(healer:get_component('stonehearth:job'):get_job_uri())
      snapg(out)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

-- one health change on the placed golem root to 10% (<= the buff's 20% threshold, > 0 so it stays healable)
function CELL.gl_hurt()
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      assert(G and not G.hurt, 'no v3 fixture or already hurt')
      local er = G.golem:get_component('stonehearth:expendable_resources')
      local maxh = er:get_max_value('health')
      G.hurt_guarded0 = V().counters.cell_guarded
      G.hurt = true
      er:set_value('health', math.max(1, math.floor(maxh * 0.1)))
      out.max_health = tonumber(maxh) or -1
      out.loc_after_set_n = b(radiant.entities.get_world_grid_location(G.golem) ~= nil)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.gl_state()
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function() snapg(out); out.ok_n = 1 end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.gl_cleanup()
   local out = { ok_n = 0, err = '', destroyed = 0 }
   local ok, err = pcall(function()
      if G then
         V()._cell_ids[G.healer:get_id()] = nil
         pcall(function() if G.healer:is_valid() then G.healer:get_component('stonehearth:job'):promote_to(WORKER, { skip_visual_effects = true }) end end)
         local ic = golem_iconic(G.golem)
         for _, e in ipairs({ ic, G.golem, G.healer }) do
            if e and e:is_valid() then radiant.entities.destroy_entity(e); out.destroyed = out.destroyed + 1 end
         end
      end
      G = nil
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

-- ---- v3b: the corrected retry of v3. Probe 212115 showed trigger_async delivering three listeners registered
-- 1,2,3 in the order 3,1,2: the order of the undeployment buff's listener and the observer's health listener on one
-- golem is not registration order, so one golem (210709/210928) is a single draw. Six golems around one cleric, all
-- hurt to 10% in one call (one event flush). A seventh golem is removed by the cell after tracking to read whether the
-- sight sensor drops a removed entity synchronously (diagnostic, decides whether the carrier can exist at all).
local GM = nil

local function gm_golem_state(g)
   local o = GM and observer_of(GM.healer)
   local gid = g and g:is_valid() and g:get_id()
   local s = { valid = gid and true or false, loc = false, iconic_loc = false, trace = false, sensor = false }
   if not gid then return s end
   s.loc = radiant.entities.get_world_grid_location(g) ~= nil
   local ic = golem_iconic(g)
   s.iconic_loc = ic ~= nil and ic:is_valid() and radiant.entities.get_world_grid_location(ic) ~= nil
   if o then
      local tr = o._entity_traces and o._entity_traces[gid]
      s.trace = tr ~= nil and tr.health_trace ~= nil
      s.sensor = o._sight_sensor ~= nil and o._sight_sensor:contains_contents(gid)
   end
   return s
end

local function gm_snap(out)
   local o = GM and observer_of(GM.healer)
   out.obs_n = b(o ~= nil)
   out.running_n = b(o ~= nil and o._running == true)
   out.leash_n = b(o ~= nil and o._combat_state ~= nil and o._combat_state:get_leash_data() ~= nil)
   local n, tracked, undeployed, placed = 0, 0, 0, 0
   for _, g in ipairs(GM and GM.golems or {}) do
      local s = gm_golem_state(g)
      n = n + 1
      if s.trace and s.sensor then tracked = tracked + 1 end
      if s.valid and not s.loc and s.iconic_loc then undeployed = undeployed + 1 end
      if s.loc then placed = placed + 1 end
   end
   out.golems = n
   out.tracked = tracked
   out.undeployed = undeployed
   out.placed = placed
   out.cell_guarded = V().counters.cell_guarded
   out.delivered = V().counters.delivered
   out.nil_target = V().counters.nil_target
   if GM and GM.hurt_guarded0 then out.hurt_guarded0 = GM.hurt_guarded0 end
   if GM and GM.drop then for k, v in pairs(GM.drop) do out['drop_' .. k] = v end end
end

function CELL.gm_setup(arg)
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      assert(GM == nil, 'v3b fixture live: cleanup first')
      local pop = stonehearth.population:get_population('player_1')
      local town = stonehearth.town:get_town('player_1')
      assert(pop and town, 'player_1 missing')
      local here
      for _, c in town:get_citizens():each() do
         local p = c and c:is_valid() and radiant.entities.get_world_grid_location(c)
         if p then here = p; break end
      end
      assert(here, 'no placed citizen')
      local n = (type(arg) == 'table' and tonumber(arg.n)) or 6
      local healer = pop:create_new_citizen_traitless()
      GM = { healer = healer, golems = {}, at = here + Point3(-6, 0, 6) }
      healer:get_component('stonehearth:job'):promote_to(CLERIC, { skip_visual_effects = true })
      radiant.terrain.place_entity(healer, GM.at)
      local ring = { Point3(3, 0, 0), Point3(-3, 0, 0), Point3(0, 0, 3), Point3(0, 0, -3), Point3(3, 0, 3), Point3(-3, 0, -3),
                     Point3(3, 0, -3), Point3(-3, 0, 3) }
      for i = 1, math.min(n, #ring) do
         local g = radiant.entities.create_entity(GOLEM, { owner = 'player_1' })
         GM.golems[#GM.golems + 1] = g
         radiant.terrain.place_entity(g, GM.at + ring[i], { force_iconic = false })
      end
      -- the drop-probe golem stays out of GM.golems (it is never hurt)
      GM.probe = radiant.entities.create_entity(GOLEM, { owner = 'player_1' })
      radiant.terrain.place_entity(GM.probe, GM.at + ring[#ring], { force_iconic = false })
      -- deliver mode (G-963 shape): the cleric is NOT a cell id, so the product's own guard books its bounded receipt
      GM.deliver = type(arg) == 'table' and arg.deliver == true
      if not GM.deliver then V()._cell_ids[healer:get_id()] = true end   -- cell legs: cell_guarded only, never the receipt
      out.deliver_n = b(GM.deliver)
      out.healer_job = tostring(healer:get_component('stonehearth:job'):get_job_uri())
      gm_snap(out)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

-- remove the probe golem (tracked by the observer) and read the sensor in the same call and one call later
function CELL.gm_dropprobe()
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      assert(GM and GM.probe and GM.probe:is_valid(), 'no probe golem')
      local o = observer_of(GM.healer)
      local pid = GM.probe:get_id()
      if not GM.drop then
         local d = {}
         d.tracked_before = b(o ~= nil and o._entity_traces[pid] ~= nil and o._sight_sensor:contains_contents(pid))
         radiant.terrain.remove_entity(GM.probe)
         d.loc_after = b(radiant.entities.get_world_grid_location(GM.probe) ~= nil)
         d.sensor_right_after = b(o ~= nil and o._sight_sensor:contains_contents(pid))
         d.trace_right_after = b(o ~= nil and o._entity_traces[pid] ~= nil)
         GM.drop = d
      else
         GM.drop.sensor_later = b(o ~= nil and o._sight_sensor:contains_contents(pid))
         GM.drop.trace_later = b(o ~= nil and o._entity_traces[pid] ~= nil)
      end
      gm_snap(out)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.gm_hurt()
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      assert(GM and not GM.hurt, 'no v3b fixture or already hurt')
      GM.hurt = true
      GM.hurt_guarded0 = V().counters.cell_guarded
      local n = 0
      for _, g in ipairs(GM.golems) do
         local er = g:get_component('stonehearth:expendable_resources')
         er:set_value('health', math.max(1, math.floor(er:get_max_value('health') * 0.1)))
         n = n + 1
      end
      out.hurt = n
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.gm_state()
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function() gm_snap(out); out.ok_n = 1 end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.gm_cleanup()
   local out = { ok_n = 0, err = '', destroyed = 0 }
   local ok, err = pcall(function()
      if GM then
         if not GM.deliver then V()._cell_ids[GM.healer:get_id()] = nil end
         pcall(function() if GM.healer:is_valid() then GM.healer:get_component('stonehearth:job'):promote_to(WORKER, { skip_visual_effects = true }) end end)
         local all = {}
         for _, g in ipairs(GM.golems) do all[#all + 1] = golem_iconic(g); all[#all + 1] = g end
         all[#all + 1] = GM.probe and golem_iconic(GM.probe)
         all[#all + 1] = GM.probe
         all[#all + 1] = GM.healer
         for i = 1, #all do
            local e = all[i]
            if e and e:is_valid() then radiant.entities.destroy_entity(e); out.destroyed = out.destroyed + 1 end
         end
      end
      GM = nil
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

-- ---- diagnostic probe (no gate, no claim): why v3 (210709/210928) undeployed the golem without reaching the
-- observer. (1) the native event manager's dispatch order for three listeners registered in order on one sender,
-- sync and async; (2) whether a sight sensor still lists an entity right after radiant.terrain.remove_entity.
local P = nil

function CELL.gp_start()
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      assert(P == nil, 'probe live: cleanup first')
      local ent = shell_entity()
      local here = radiant.entities.get_world_grid_location(ent)
      local sender = radiant.entities.create_entity('stonehearth:rabbit', { owner = '' })
      local seen = radiant.entities.create_entity('stonehearth:rabbit', { owner = '' })
      P = { ent = ent, sender = sender, seen = seen, sync = {}, async = {}, ls = {} }
      for i = 1, 3 do
         P.ls[#P.ls + 1] = radiant.events.listen(sender, 'aoc:v688:order_sync', function() P.sync[#P.sync + 1] = i end)
         P.ls[#P.ls + 1] = radiant.events.listen(sender, 'aoc:v688:order_async', function() P.async[#P.async + 1] = i end)
      end
      radiant.events.trigger(sender, 'aoc:v688:order_sync')
      radiant.events.trigger_async(sender, 'aoc:v688:order_async')
      out.sync_order = table.concat(P.sync, '')
      out.async_order_now = table.concat(P.async, '')
      radiant.terrain.place_entity(seen, here + Point3(2, 0, 1))
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.gp_read()
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      assert(P, 'no probe')
      out.sync_order = table.concat(P.sync, '')
      out.async_order = table.concat(P.async, '')
      local sensor = radiant.entities.get_sight_sensor(P.ent)
      local sid = P.seen:get_id()
      out.sensor_n = b(sensor ~= nil)
      out.contains_before_n = b(sensor ~= nil and sensor:contains_contents(sid))
      if out.contains_before_n == 1 and not P.removed then
         P.removed = true
         radiant.terrain.remove_entity(P.seen)
         out.loc_after_remove_n = b(radiant.entities.get_world_grid_location(P.seen) ~= nil)
         out.contains_right_after_remove_n = b(sensor:contains_contents(sid))
      end
      out.removed_n = b(P.removed)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.gp_cleanup()
   local out = { ok_n = 0, err = '', destroyed = 0 }
   local ok, err = pcall(function()
      if P then
         for _, l in ipairs(P.ls) do pcall(function() l:destroy() end) end
         for _, e in ipairs({ P.sender, P.seen }) do
            if e and e:is_valid() then radiant.entities.destroy_entity(e); out.destroyed = out.destroyed + 1 end
         end
      end
      P = nil
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.drive(cmd, arg)
   if cmd == 'gm_setup' then return CELL.gm_setup(arg) end
   if cmd == 'gm_dropprobe' then return CELL.gm_dropprobe() end
   if cmd == 'gm_hurt' then return CELL.gm_hurt() end
   if cmd == 'gm_state' then return CELL.gm_state() end
   if cmd == 'gm_cleanup' then return CELL.gm_cleanup() end
   if cmd == 'gp_start' then return CELL.gp_start() end
   if cmd == 'gp_read' then return CELL.gp_read() end
   if cmd == 'gp_cleanup' then return CELL.gp_cleanup() end
   if cmd == 'gl_setup' then return CELL.gl_setup() end
   if cmd == 'gl_hurt' then return CELL.gl_hurt() end
   if cmd == 'gl_state' then return CELL.gl_state() end
   if cmd == 'gl_cleanup' then return CELL.gl_cleanup() end
   if cmd == 'rt3_setup' then return CELL.rt3_setup() end
   if cmd == 'rt3_down' then return CELL.rt3_down() end
   if cmd == 'rt3_tick' then return CELL.rt3_tick() end
   if cmd == 'rt3_recover' then return CELL.rt3_recover() end
   if cmd == 'rt3_state' then return CELL.rt3_state() end
   if cmd == 'rt3_cleanup' then return CELL.rt3_cleanup() end
   if cmd == 'probe' then return CELL.probe() end
   if cmd == 'run' then return CELL.run() end
   if cmd == 'cleanup' then return CELL.cleanup() end
   if cmd == 'rt_setup' then return CELL.rt_setup() end
   if cmd == 'rt_injure' then return CELL.rt_injure() end
   if cmd == 'rt_state' then return CELL.rt_state(arg) end
   if cmd == 'rt_move' then return CELL.rt_move(arg) end
   if cmd == 'rt_cleanup' then return CELL.rt_cleanup() end
   if cmd == 'nilscore' then return CELL.nilscore() end
   error('unknown cmd ' .. tostring(cmd))
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file d891a5a1
