--[[
   V-591 host cell on demand (route aoc:drive_v591 via call_handlers/cell_dispatch_handler.lua,
   gated by mods.aoc.drive_rpc; harness only). A REAL sapling planter (stonehearth_ace:planters:pot:sapling) with a real crop selected (its planter task destroyed so no villager plants it), a
   disposable citizen whose ai thread is parked in a hold action, REAL seed entities picked up
   through the real CarryBlock (radiant.entities.pickup_item), and the REAL
   PlantHerbalistPlanterAdjacent class driven with an ai shell inside a coroutine: execute
   ('stonehearth:run_effect') yields exactly where the real thread yields for the planting effect.
     setup    planter, crop, citizen, two seeds (one carried)
     cancel   run until the effect yields, then the real stop -- fix: the seed is still carried
              and valid; control: the seed was already taken out of the hand (orphan: valid,
              not carried, nowhere in the world)
     normal   a fresh run to the yield, then the effect completes: both legs plant the crop and
              destroy the seed; the fix carried it through the effect (carried_during 1), the
              control had detached it before (carried_during 0)
     cleanup  stop anything left, destroy the orphan/seeds, planter and citizen
   Provenance: the instances carry _aoc_v591_cell, so only their commits book cell_commits.
]]

local CELL = {}
local Point3 = _radiant.csg.Point3
local PLANTER = 'stonehearth_ace:planters:pot:sapling'   -- the sapling planter: its allowed crops are the seed-bearing saplings (batch153: the small herb planter allows none)
local COMP = 'stonehearth_ace:herbalist_planter'
local HERBALIST = 'stonehearth:jobs:herbalist'   -- the shipped planter actor; its job controller carries the tending proficiency

local fx = {}

local Hold = radiant.class()
Hold.name = 'aoc v591 cell hold'
Hold.does = 'stonehearth:top'
Hold.args = {}
Hold.priority = 1
function Hold:start_thinking(ai, entity, args)
   ai:set_think_output()
end
function Hold:run(ai, entity, args)
   ai:suspend('aoc v591 cell hold')
end

local function _origin()
   local o
   pcall(function()
      local t = stonehearth.town:get_town('player_1')
      o = t and t:get_landing_location()
   end)
   if not o then
      pcall(function()
         for _, c in stonehearth.population:get_population('player_1'):get_citizens():each() do
            o = radiant.entities.get_world_grid_location(c)
            if o then break end
         end
      end)
   end
   assert(o, 'no origin (landing location or citizen)')
   return o
end

local function _ground(o, dx, dz)
   local p = Point3(o.x + dx, o.y, o.z + dz)
   local on
   pcall(function() on = radiant.terrain.get_point_on_terrain(p) end)
   return on or p
end

-- The first allowed crop (sorted) that needs a seed and whose seed entity exists.
local function _pick_crop(pc)
   local data = radiant.resources.load_json('stonehearth_ace:data:herbalist_planter:crops')
   local allowed = pc._sv.allowed_crops or {}
   local keys = {}
   for k, v in pairs(data.crops or {}) do
      if v.seed_uri and (allowed[k] or next(allowed) == nil) then keys[#keys + 1] = k end
   end
   table.sort(keys)
   for _, k in ipairs(keys) do
      local ok, e = pcall(radiant.entities.create_entity, data.crops[k].seed_uri)
      if ok and e and e:is_valid() then
         return k, data.crops[k].seed_uri, e
      end
   end
   return nil
end

-- The ai shell inside a coroutine: execute yields like the real thread does for the effect.
local function _shell(rec)
   local ai = { aborts = 0, executes = 0 }
   function ai:set_status_text_key() end
   function ai:abort(why) self.aborts = self.aborts + 1; rec.abort_reason = tostring(why); error('ABORT:' .. tostring(why), 0) end
   function ai:execute(name, args)
      self.executes = self.executes + 1
      rec.carried_during = (fx.who:get_component('stonehearth:carry_block'):get_carrying() == rec.seed) and 1 or 0
      coroutine.yield('effect')
   end
   return ai
end

local function _carried()
   local cb = fx.who and fx.who:get_component('stonehearth:carry_block')
   return cb and cb:get_carrying() or nil
end

local function _seed_state(s)
   if not s then return 'nil' end
   if not s:is_valid() then return 'destroyed' end
   if _carried() == s then return 'carried' end
   local loc = radiant.entities.get_world_grid_location(s)
   return loc and ('world ' .. tostring(loc)) or 'orphan'
end

function CELL.setup(arg)
   local V = require 'patches.v591_planterseed'
   local ok, r = pcall(function()
      local out = {}
      local A = radiant.mods.require('stonehearth_ace.ai.actions.herbalist.plant_herbalist_planter_adjacent')
      fx.A = A
      local d = debug.getinfo(A.run, 'S')
      out.wrapper_n = d.short_src:find('v591_planterseed', 1, true) and 1 or 0
      out.shipped_n = d.short_src:find('plant_herbalist_planter_adjacent', 1, true) and 1 or 0
      local origin = _ground(_origin(), tonumber(arg and arg.dx) or 24, tonumber(arg and arg.dz) or 14)
      local planter = radiant.entities.create_entity(PLANTER, { owner = 'player_1' })
      fx.planter = planter
      radiant.terrain.place_entity(planter, origin, { force_iconic = false })
      local pc = planter:get_component(COMP)
      assert(pc, 'no herbalist planter component')
      fx.pc = pc
      local crop, seed_uri, seed1 = _pick_crop(pc)
      assert(crop, 'no plantable crop with a seed')
      fx.crop, fx.seed_uri = crop, seed_uri
      out.crop = crop; out.seed_uri = seed_uri
      pc:set_current_crop(crop)
      pc:_destroy_planter_tasks()   -- no villager plants it; the cell drives the action
      out.plantable = pc:is_plantable() and 1 or 0
      out.req_seed_ok = (pc:get_seed_uri() == seed_uri) and 1 or 0
      local pop = stonehearth.population:get_population('player_1')
      local who = pop:create_new_citizen()
      fx.who = who
      radiant.terrain.place_entity(who, _ground(origin, 2, 0))
      local aic = who:get_component('stonehearth:ai')
      if aic then aic:add_custom_action(Hold); fx.hold_added = true end
      out.hold_added = fx.hold_added and 1 or 0
      -- The real planter is an herbalist: plant_crop's tend path reads the tender's job controller
      -- category proficiency (batch154: a plain worker has no such controller method).
      local job = who:get_component('stonehearth:job')
      job:promote_to(HERBALIST, { skip_visual_effects = true })
      out.who_job = tostring(job:get_job_uri())
      -- batch155: item_quality_lib:160 indexed a nil job controller for the tender; probe the promotion result
      out.who_ctrl = job:get_curr_job_controller() and 1 or 0
      out.who_level = tostring(job:get_current_job_level())
      out.who_ctrl_prof = (job:get_curr_job_controller() and type(job:get_curr_job_controller().get_category_proficiency) == 'function') and 1 or 0
      fx.seed1 = seed1
      fx.seed2 = radiant.entities.create_entity(seed_uri)
      radiant.entities.pickup_item(who, seed1)
      out.carrying_seed1 = (_carried() == seed1) and 1 or 0
      out.seed1_id, out.seed2_id = seed1:get_id(), fx.seed2:get_id()
      return out
   end)
   if not ok then return { ok = false, ok_n = 0, err = tostring(r) } end
   r.ok = true; r.ok_n = 1
   return r
end

-- Runs the action to the effect yield inside a coroutine; returns the record and the coroutine.
local function _start_run(seed)
   local rec = { seed = seed }
   local a = fx.A()
   a._aoc_v591_cell = true
   local ai = _shell(rec)
   local args = { planter = fx.planter }
   local co = coroutine.create(function() a.run(a, ai, fx.who, args) end)
   local okr, yielded = coroutine.resume(co)
   rec.ok = okr; rec.yielded = yielded; rec.status = coroutine.status(co)
   if not okr then rec.err = tostring(yielded) end
   return rec, a, ai, co, args
end

function CELL.cancel()
   local V = require 'patches.v591_planterseed'
   local ok, r = pcall(function()
      local out = {}
      local seed = assert(fx.seed1, 'no seed from setup')
      local rec, a, ai, co, args = _start_run(seed)
      out.started_ok = rec.ok and 1 or 0
      out.yielded_effect = (rec.yielded == 'effect') and 1 or 0
      out.run_err = rec.err or ''
      out.carried_during = rec.carried_during or -1
      out.seed_before_stop = _seed_state(seed)
      -- the real stop, exactly as the compound does when the effect is interrupted
      a:stop(ai, fx.who, args)
      fx.dead_co = co
      out.seed_after_stop = _seed_state(seed)
      out.seed_carried_after_stop = (_carried() == seed) and 1 or 0
      out.seed_valid_after_stop = seed:is_valid() and 1 or 0
      out.planted_after_stop = fx.pc._sv.planted_crop and 1 or 0
      out.plantable_after_stop = fx.pc:is_plantable() and 1 or 0
      out.epoch_retired = (a._aoc_v591_epoch and a._aoc_v591_epoch.active == false) and 1 or 0
      return out
   end)
   if not ok then return { ok = false, ok_n = 0, err = tostring(r) } end
   r.ok = true; r.ok_n = 1
   return r
end

function CELL.normal()
   local V = require 'patches.v591_planterseed'
   local ok, r = pcall(function()
      local out = {}
      -- make sure a seed is carried: the fix left seed1 in the hand, the control orphaned it
      local seed = _carried()
      if not seed then
         seed = fx.seed2
         radiant.entities.pickup_item(fx.who, seed)
      end
      fx.normal_seed = seed
      out.seed_used = seed:get_id()
      out.used_seed1 = (seed == fx.seed1) and 1 or 0
      local rec, a, ai, co, args = _start_run(seed)
      out.started_ok = rec.ok and 1 or 0
      out.yielded_effect = (rec.yielded == 'effect') and 1 or 0
      out.carried_during = rec.carried_during or -1
      -- the effect completes: resume the run
      local okc, errc = coroutine.resume(co)
      out.completed_ok = okc and 1 or 0
      out.complete_err = okc and '' or tostring(errc)
      out.status = coroutine.status(co)
      out.planted = (fx.pc._sv.planted_crop == fx.crop) and 1 or 0
      out.seed_quality = fx.pc._sv.seed_quality or -1
      out.seed_state = _seed_state(seed)
      out.seed_destroyed = seed:is_valid() and 0 or 1
      out.hand_empty = (_carried() == nil) and 1 or 0
      out.plantable_after = fx.pc:is_plantable() and 1 or 0
      out.aborts = ai.aborts
      local c = V.counters
      out.runs = c.runs; out.commits = c.commits; out.cell_commits = c.cell_commits; out.seeds_consumed = c.seeds_consumed
      out.stops = c.stops; out.revalidation_aborts = c.revalidation_aborts; out.wrong_seed = c.wrong_seed
      out.uncertain_detach = c.uncertain_detach; out.uncertain_destroy = c.uncertain_destroy; out.delivered = c.delivered; out.delegated_mp = c.delegated_mp
      return out
   end)
   if not ok then return { ok = false, ok_n = 0, err = tostring(r) } end
   r.ok = true; r.ok_n = 1
   return r
end

function CELL.cleanup()
   local out = { destroyed_n = 0 }
   pcall(function()
      if fx.hold_added and fx.who and fx.who:is_valid() then
         local aic = fx.who:get_component('stonehearth:ai')
         if aic then aic:remove_custom_action(Hold) end
      end
   end)
   for _, k in ipairs({ 'seed1', 'seed2', 'planter', 'who' }) do
      local e = fx[k]
      if e and e:is_valid() then
         local okd = pcall(radiant.entities.destroy_entity, e)
         if okd then out.destroyed_n = out.destroyed_n + 1 end
      end
   end
   fx = {}
   out.ok = true; out.ok_n = 1
   return out
end

--[[
   Real-AI block (G-931 p4): the REAL herbalist AI runs the REAL planter task through the shipped chain
   stonehearth_ace:plant_herbalist_planter (clear_carrying_now -> pickup_item_with_uri -> goto_entity ->
   reserve_entity -> plant_herbalist_planter_adjacent). Nothing is driven from a shell: real_setup places a sapling
   planter with crop 1 selected (its task is created by the component itself), two owned seeds on the ground (crop 1
   and crop 2, added to the player's inventory the way ACE's _drop_talisman does) and a disposable citizen promoted to
   herbalist. The fixture planter INSTANCE gets a probe on run_planter_plant_effect (the class body the fix pins is
   untouched): it records whether the seed is still carried when the planting effect starts and, once, schedules a
   REAL interruption one game loop later -- the player's crop change (set_current_crop(crop 2)), which destroys the
   running task and unwinds the action while run_effect yields. Fix: the seed is still in the hand at the effect and
   at the interruption, never an orphan afterwards (the new task's clear_carrying_now drops it into the world);
   control: the shipped :36 remove_carrying detached it before the effect, so it is an orphan (valid, not carried,
   nowhere) from the effect on. The chain then plants crop 2 with seed 2 for real (the normal commit: fix consumes the
   seed at the commit, seeds_consumed +1; both legs plant). Provenance: _cell_active for the window, so the fixture
   commit books cell_commits, never the natural receipt.
]]
local rl = {}
local real_forms = radiant.mods.require('stonehearth.lib.entity_forms.entity_forms_lib')

-- The seeds have entity forms: the ground and the hand hold the ICONIC, the cell tracks the ROOT.
local function _real_root_of(e)
   if not e or not e:is_valid() then return nil end
   return real_forms.get_root_entity(e) or e
end

local function _real_iconic_of(root)
   local ef = root and root:is_valid() and root:get_component('stonehearth:entity_forms')
   return ef and ef:get_iconic_entity() or nil
end

-- The root of whatever the herbalist carries (nil when the hand is empty).
local function _real_carrying()
   local cb = rl.who and rl.who:is_valid() and rl.who:get_component('stonehearth:carry_block')
   local item = cb and cb:get_carrying() or nil
   return _real_root_of(item)
end

local function _real_seed_state(s)
   if not s then return 'nil' end
   if not s:is_valid() then return 'destroyed' end
   if _real_carrying() == s then return 'carried' end
   local loc = radiant.entities.get_world_grid_location(s)
   if loc then return 'world ' .. tostring(loc) end
   local ic = _real_iconic_of(s)
   if ic and ic:is_valid() then
      loc = radiant.entities.get_world_grid_location(ic)
      if loc then return 'world ' .. tostring(loc) end
      local parent = radiant.entities.get_parent(ic)
      if parent then return 'contained ' .. tostring(parent) end
   end
   local parent = radiant.entities.get_parent(s)
   if parent then return 'contained ' .. tostring(parent) end
   return 'orphan'
end

-- G-938: every owner a seed can have, in one row -- root/iconic validity, location and parent, the player's
-- inventory container (Inventory:container_for), any citizen carrying the root or the iconic (a hauling handoff).
local function _ent(e)
   if not e then return 'nil' end
   if not e:is_valid() then return 'destroyed' end
   return tostring(e:get_id()) .. '/' .. tostring(e:get_uri()):gsub('^stonehearth[_a-z]*:', '')
end
local function _real_seed_facts(s)
   local parts = { 'state=' .. _real_seed_state(s) }
   if not s then return table.concat(parts, ' ') end
   parts[#parts + 1] = 'root=' .. _ent(s)
   if s:is_valid() then
      local loc = radiant.entities.get_world_grid_location(s)
      parts[#parts + 1] = 'root_loc=' .. tostring(loc or 'nil')
      parts[#parts + 1] = 'root_parent=' .. _ent(radiant.entities.get_parent(s))
      local ic = _real_iconic_of(s)
      parts[#parts + 1] = 'iconic=' .. _ent(ic)
      if ic and ic:is_valid() then
         parts[#parts + 1] = 'iconic_loc=' .. tostring(radiant.entities.get_world_grid_location(ic) or 'nil')
         parts[#parts + 1] = 'iconic_parent=' .. _ent(radiant.entities.get_parent(ic))
      end
      local okc, cont = pcall(function()
         local inv = stonehearth.inventory:get_inventory('player_1')
         local c = inv and inv:container_for(s)
         if not c and ic and ic:is_valid() then c = inv and inv:container_for(ic) end
         return c
      end)
      parts[#parts + 1] = 'container=' .. (okc and _ent(cont) or 'err')
      local carrier = 'none'
      pcall(function()
         for _, c in stonehearth.population:get_population('player_1'):get_citizens():each() do
            local cb = c:get_component('stonehearth:carry_block')
            local item = cb and cb:get_carrying()
            if item and (item == s or item == ic or _real_root_of(item) == s) then carrier = _ent(c); break end
         end
      end)
      parts[#parts + 1] = 'carrier=' .. carrier
   end
   return table.concat(parts, ' ')
end

-- The first two allowed crops (sorted) that need a seed whose entity can be created; returns {key, seed_uri, seed}.
local function _pick_two_crops(pc)
   local data = radiant.resources.load_json('stonehearth_ace:data:herbalist_planter:crops')
   local allowed = pc._sv.allowed_crops or {}
   local keys = {}
   for k, v in pairs(data.crops or {}) do
      if v.seed_uri and (allowed[k] or next(allowed) == nil) then keys[#keys + 1] = k end
   end
   table.sort(keys)
   local picked = {}
   for _, k in ipairs(keys) do
      local ok, e = pcall(radiant.entities.create_entity, data.crops[k].seed_uri, { owner = 'player_1' })
      if ok and e and e:is_valid() then
         picked[#picked + 1] = { key = k, seed_uri = data.crops[k].seed_uri, seed = e }
         if #picked == 2 then break end
      end
   end
   return picked
end

local function _place_owned_item(e, loc)
   radiant.terrain.place_entity(e, loc)
   local inv = stonehearth.inventory:get_inventory('player_1')
   if inv then inv:add_item(e) end
end

local function _counters_into(out, V)
   local c, b = V.counters, rl.base or {}
   for _, k in ipairs({ 'runs', 'effects', 'commits', 'cell_commits', 'seeds_consumed', 'stops', 'stale_after_effect',
                        'revalidation_aborts', 'wrong_seed', 'uncertain_detach', 'uncertain_destroy', 'foreign_helper' }) do
      out['d_' .. k] = (c[k] or 0) - (b[k] or 0)
   end
   out.delivered = c.delivered
   out.delegated_mp = c.delegated_mp
end

function CELL.real_setup(arg)
   local V = require 'patches.v591_planterseed'
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      assert(rl.planter == nil, 'real fixture already armed; real_cleanup first')
      V._cell_active = true
      rl.base = {}
      for k, v in pairs(V.counters) do rl.base[k] = v end
      local A = radiant.mods.require('stonehearth_ace.ai.actions.herbalist.plant_herbalist_planter_adjacent')
      local d = debug.getinfo(A.run, 'S')
      out.wrapper_n = d.short_src:find('v591_planterseed', 1, true) and 1 or 0
      out.shipped_n = d.short_src:find('plant_herbalist_planter_adjacent', 1, true) and 1 or 0
      local origin = _ground(_origin(), tonumber(arg and arg.dx) or 24, tonumber(arg and arg.dz) or 14)
      rl.origin = origin
      local planter = radiant.entities.create_entity(PLANTER, { owner = 'player_1' })
      rl.planter = planter
      radiant.terrain.place_entity(planter, origin, { force_iconic = false })
      local pc = planter:get_component(COMP)
      assert(pc, 'no herbalist planter component')
      rl.pc = pc
      -- Persist the cell marker on the fixture planter so a commit on the RESTORED fixture (v591load) still books
      -- cell_commits: the action-instance flag and _cell_active do not survive a save (2026-09-18 provenance leak).
      pc._sv._aoc_v591_cell = true
      pcall(function() pc.__saved_variables:mark_changed() end)
      local crops = _pick_two_crops(pc)
      assert(#crops == 2, 'need two plantable crops with seeds, got ' .. #crops)
      rl.crop1, rl.crop2 = crops[1].key, crops[2].key
      rl.seed1, rl.seed2 = crops[1].seed, crops[2].seed
      out.crop1, out.crop2 = rl.crop1, rl.crop2
      out.seed1_id, out.seed2_id = rl.seed1:get_id(), rl.seed2:get_id()
      _place_owned_item(rl.seed1, _ground(origin, 3, 2))
      _place_owned_item(rl.seed2, _ground(origin, -3, 2))
      out.seed1_state, out.seed2_state = _real_seed_state(rl.seed1), _real_seed_state(rl.seed2)
      -- the component creates the REAL planter task itself
      pc:set_current_crop(rl.crop1)
      out.plantable_n = pc:is_plantable() and 1 or 0
      out.req_seed_ok_n = (pc:get_seed_uri() == crops[1].seed_uri) and 1 or 0
      out.tasks_n = pc._added_planter_tasks and #pc._added_planter_tasks or 0
      -- instance probe on the fixture planter only (the class body the fix pins is untouched)
      -- pause_at_effect: the save leg's mode -- no interruption; the game is paused from inside the first planting
      -- effect while the seed is still carried, the driver saves, real_resume continues
      rl.pause_at_effect = (arg and arg.pause_at_effect) and true or false
      rl.effects, rl.interrupt_armed, rl.interrupt_seen = 0, not rl.pause_at_effect, false
      local class_effect = pc.run_planter_plant_effect
      rl.class_effect = class_effect
      pc.run_planter_plant_effect = function(self_)
         rl.effects = rl.effects + 1
         if rl.effects == 1 then
            -- the interrupted run (crop 1, seed 1)
            rl.carried_at_effect_n = (_real_carrying() == rl.seed1) and 1 or 0
            rl.seed1_state_at_effect = _real_seed_state(rl.seed1)
            if rl.pause_at_effect and not rl.paused_at_effect then
               rl.speed_before = stonehearth.game_speed:get_game_speed()
               stonehearth.game_speed:set_game_speed(0, true)
               rl.paused_at_effect = true
               rl.elapsed_at_pause = stonehearth.calendar:get_elapsed_time()
            end
         elseif rl.effects == 2 then
            -- the normal run after the interruption (crop 2, seed 2)
            rl.carried_at_effect2_n = (_real_carrying() == rl.seed2) and 1 or 0
            rl.seed1_state_at_effect2 = _real_seed_state(rl.seed1)
            rl.seed1_facts_at_effect2 = _real_seed_facts(rl.seed1)
         end
         class_effect(self_)
         if rl.interrupt_armed then
            rl.interrupt_armed = false
            radiant.on_game_loop_once('aoc v591 real interruption', function()
               -- the player's crop change while the planting effect runs: a real interruption of the yielding action
               rl.seed1_state_before_interrupt = _real_seed_state(rl.seed1)
               rl.pc:set_current_crop(rl.crop2)
               rl.interrupt_seen = true
               rl.seed1_state_at_interrupt = _real_seed_state(rl.seed1)
               rl.tasks_after_interrupt = rl.pc._added_planter_tasks and #rl.pc._added_planter_tasks or 0
            end)
         end
      end
      local pop = stonehearth.population:get_population('player_1')
      local who = pop:create_new_citizen()
      rl.who = who
      radiant.terrain.place_entity(who, _ground(origin, 5, -2))
      local job = who:get_component('stonehearth:job')
      job:promote_to(HERBALIST, { skip_visual_effects = true })
      out.who_id = who:get_id()
      out.who_job = tostring(job:get_job_uri())
      out.who_ctrl_n = job:get_curr_job_controller() and 1 or 0
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.real_state(arg)
   local V = require 'patches.v591_planterseed'
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      out.who_valid_n = (rl.who and rl.who:is_valid()) and 1 or 0
      local carrying = _real_carrying()
      out.who_carrying = carrying and carrying:get_id() or 0
      out.carrying_seed1_n = (carrying ~= nil and carrying == rl.seed1) and 1 or 0
      out.carrying_seed2_n = (carrying ~= nil and carrying == rl.seed2) and 1 or 0
      out.seed1_state = _real_seed_state(rl.seed1)
      out.seed2_state = _real_seed_state(rl.seed2)
      out.seed1_valid_n = (rl.seed1 and rl.seed1:is_valid()) and 1 or 0
      out.effects = rl.effects or 0
      out.carried_at_effect_n = rl.carried_at_effect_n or -1
      out.seed1_state_at_effect = rl.seed1_state_at_effect or ''
      out.carried_at_effect2_n = rl.carried_at_effect2_n or -1
      out.seed1_state_at_effect2 = rl.seed1_state_at_effect2 or ''
      out.seed1_facts_at_effect2 = rl.seed1_facts_at_effect2 or ''
      out.seed1_facts = _real_seed_facts(rl.seed1)
      out.interrupt_seen_n = rl.interrupt_seen and 1 or 0
      out.paused_at_effect_n = rl.paused_at_effect and 1 or 0
      out.speed_before = rl.speed_before or -1
      out.elapsed_at_pause = rl.elapsed_at_pause or -1
      out.elapsed = stonehearth.calendar:get_elapsed_time()
      out.planter_id = rl.planter and rl.planter:is_valid() and rl.planter:get_id() or 0
      out.who_id = rl.who and rl.who:is_valid() and rl.who:get_id() or 0
      out.seed1_id = rl.seed1 and rl.seed1:is_valid() and rl.seed1:get_id() or 0
      out.seed2_id = rl.seed2 and rl.seed2:is_valid() and rl.seed2:get_id() or 0
      out.crop1, out.crop2 = tostring(rl.crop1), tostring(rl.crop2)
      out.seed1_state_before_interrupt = rl.seed1_state_before_interrupt or ''
      out.seed1_state_at_interrupt = rl.seed1_state_at_interrupt or ''
      out.tasks_after_interrupt = rl.tasks_after_interrupt or -1
      if rl.pc then
         out.current_crop = tostring(rl.pc._sv.current_crop)
         out.planted_crop = tostring(rl.pc._sv.planted_crop)
         out.planted_crop2_n = (rl.pc._sv.planted_crop == rl.crop2) and 1 or 0
         out.seed_quality = rl.pc._sv.seed_quality or -1
         out.plantable_n = rl.pc:is_plantable() and 1 or 0
         out.tasks_n = rl.pc._added_planter_tasks and #rl.pc._added_planter_tasks or 0
         -- 1 on a fixture planter (real_setup), 0 on a staged natural carrier (natural_setup)
         out.marker_n = (type(rl.pc._sv) == 'table' and rl.pc._sv._aoc_v591_cell == true) and 1 or 0
      end
      _counters_into(out, V)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

-- the save leg resumes the paused game after the explicit save
function CELL.real_resume(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      stonehearth.game_speed:set_game_speed(rl.speed_before or 1, true)
      out.resumed_n = 1
      out.speed_now = stonehearth.game_speed:get_game_speed()
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

-- the load leg: the fixture entities by id from the save leg's sidecar; nothing is created or driven here
function CELL.real_find(arg)
   local V = require 'patches.v591_planterseed'
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      assert(arg and arg.who and arg.planter and arg.seed1, 'who/planter/seed1 ids required')
      rl.who = radiant.entities.get_entity(tonumber(arg.who))
      rl.planter = radiant.entities.get_entity(tonumber(arg.planter))
      rl.seed1 = radiant.entities.get_entity(tonumber(arg.seed1))
      rl.seed2 = arg.seed2 and radiant.entities.get_entity(tonumber(arg.seed2)) or nil
      rl.crop1, rl.crop2 = arg.crop1, arg.crop2
      out.who_valid_n = (rl.who and rl.who:is_valid()) and 1 or 0
      out.planter_valid_n = (rl.planter and rl.planter:is_valid()) and 1 or 0
      out.seed1_valid_n = (rl.seed1 and rl.seed1:is_valid()) and 1 or 0
      out.seed2_valid_n = (rl.seed2 and rl.seed2:is_valid()) and 1 or 0
      if out.planter_valid_n == 1 then
         rl.pc = rl.planter:get_component(COMP)
         if rl.pc then
            -- Older carrier saves predate the persisted marker: set it here as well (the load leg's first RPC).
            if rl.pc._sv._aoc_v591_cell ~= true then rl.pc._sv._aoc_v591_cell = true; pcall(function() rl.pc.__saved_variables:mark_changed() end) end
            out.cell_marker_n = (rl.pc._sv._aoc_v591_cell == true) and 1 or 0
            out.current_crop = tostring(rl.pc._sv.current_crop)
            out.planted_crop = tostring(rl.pc._sv.planted_crop)
            out.planted_crop1_n = (tostring(rl.pc._sv.planted_crop) == tostring(rl.crop1)) and 1 or 0
            out.plantable_n = rl.pc:is_plantable() and 1 or 0
            out.tasks_n = rl.pc._added_planter_tasks and #rl.pc._added_planter_tasks or 0
         end
      end
      local carrying = _real_carrying()
      out.who_carrying = carrying and carrying:get_id() or 0
      out.carrying_seed1_n = (carrying ~= nil and rl.seed1 ~= nil and carrying == rl.seed1) and 1 or 0
      out.seed1_state = rl.seed1 and _real_seed_state(rl.seed1) or 'gone'
      out.seed1_facts = rl.seed1 and _real_seed_facts(rl.seed1) or 'gone'
      out.seed1_orphan_n = (out.seed1_state == 'orphan') and 1 or 0
      out.elapsed = stonehearth.calendar:get_elapsed_time()
      _counters_into(out, V)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.real_cleanup(arg)
   local V = require 'patches.v591_planterseed'
   local out = { ok_n = 0, destroyed_n = 0 }
   pcall(function()
      if rl.pc then rl.pc.run_planter_plant_effect = nil end   -- back to the class body
      if rl.pc and type(rl.pc._sv) == 'table' then rl.pc._sv._aoc_v591_cell = nil end
   end)
   for _, k in ipairs({ 'seed1', 'seed2', 'planter', 'who' }) do
      local e = rl[k]
      if e and e:is_valid() then
         local okd = pcall(radiant.entities.destroy_entity, e)
         if okd and not e:is_valid() then out.destroyed_n = out.destroyed_n + 1 else out['left_' .. k] = 1 end
      end
   end
   V._cell_active = false
   rl = {}
   out.ok_n = 1
   return out
end

-- Natural carrier for the R receipt (2026-09-18): stage what a player would -- a placed planter with a crop chosen,
-- one seed in the world, a herbalist -- and touch nothing else: no cell marker on the planter, no effect wrap, no
-- interruption, and the RPC-window flag lowered before returning. The real AI chain plants; the module then books
-- the commit as natural and prints the one bounded receipt naming this planter. real_state/real_cleanup are reused.
function CELL.natural_setup(arg)
   local V = require 'patches.v591_planterseed'
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      assert(rl.planter == nil, 'real fixture already armed; real_cleanup first')
      rl.base = {}
      for k, v in pairs(V.counters) do rl.base[k] = v end
      local A = radiant.mods.require('stonehearth_ace.ai.actions.herbalist.plant_herbalist_planter_adjacent')
      out.wrapper_n = debug.getinfo(A.run, 'S').short_src:find('v591_planterseed', 1, true) and 1 or 0
      local origin = _ground(_origin(), tonumber(arg and arg.dx) or 24, tonumber(arg and arg.dz) or 14)
      rl.origin = origin
      local planter = radiant.entities.create_entity(PLANTER, { owner = 'player_1' })
      rl.planter = planter
      radiant.terrain.place_entity(planter, origin, { force_iconic = false })
      local pc = planter:get_component(COMP)
      assert(pc, 'no herbalist planter component')
      rl.pc = pc
      local crops = _pick_two_crops(pc)
      assert(#crops >= 1, 'need a plantable crop with a seed, got ' .. #crops)
      rl.crop1, rl.seed1 = crops[1].key, crops[1].seed
      if crops[2] then radiant.entities.destroy_entity(crops[2].seed) end   -- one seed only; the second was never placed
      out.crop1, out.seed1_id = rl.crop1, rl.seed1:get_id()
      _place_owned_item(rl.seed1, _ground(origin, 3, 2))
      pc:set_current_crop(rl.crop1)   -- the component creates the REAL planter task itself
      out.plantable_n = pc:is_plantable() and 1 or 0
      out.tasks_n = pc._added_planter_tasks and #pc._added_planter_tasks or 0
      out.marker_n = (type(pc._sv) == 'table' and pc._sv._aoc_v591_cell == true) and 1 or 0
      local pop = stonehearth.population:get_population('player_1')
      local who = pop:create_new_citizen()
      rl.who = who
      radiant.terrain.place_entity(who, _ground(origin, 5, -2))
      who:get_component('stonehearth:job'):promote_to(HERBALIST, { skip_visual_effects = true })
      out.who_id = who:get_id()
      out.planter_id = planter:get_id()
      out.ok_n = 1
   end)
   V._cell_active = false   -- staged, not driven: no RPC window is open while the real chain runs
   out.cell_active_n = V._cell_active and 1 or 0
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v591_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file da520d29
