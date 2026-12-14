--[[
   V-546 host cell (route aoc:drive_v546 via call_handlers/cell_dispatch_handler.lua, gated by mods.aoc.drive_rpc;
   harness only, no product patch, no receipt). Blue blocker per Verified: bind a SECOND queued RPC delivery to the
   still-live DispatchQuest callback_instance and the resulting owner overwrite (_dispatch_citizens :163-164 replaces
   dispatched_citizens and _return_timer without a once-only gate in _on_try_dispatch :72-96).
     setup     four disposable citizens + one REAL DispatchQuest controller (stonehearth:game_master:encounters:
               dispatch_quest, ACE start body) started with a minimal ctx whose arc/encounter answer through
               metatables (nothing serializable is faked); it posts a real sticky bulletin for player_1. The
               instance's _on_try_dispatch is wrapped on the instance only, to count deliveries and capture the
               return timer after each call. The page then sends two radiant.call_obj dispatches back to back
               (the same call dispatchPeople makes) before the bulletin removal reaches the client.
     state     deliveries, dispatched ids, timer identities/activity, town dispatch flags per citizen, arc triggers
     complete_first  fallback only: fires the FIRST return timer by hand when the natural fire did not come in time
     cleanup   returns every still-dispatched citizen, destroys the controller (bulletin/timers) and the citizens
   Persistence fixture (G-961, persist_*): two quests on a serializable ctx (real node_ctx/Arc/Encounter), q1 with its
   return timer pending and q2 with a held completion and one attempted return, saved and loaded; see the block below.
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v546_cell'))
local Point3 = _radiant.csg.Point3
local CTRL_URI = 'stonehearth:game_master:encounters:dispatch_quest'

local fx = { ctrl = nil, citizens = {}, calls = 0, call_sizes = {}, timers = {}, arc_triggers = 0, wrapped = false }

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

local function _town()
   return stonehearth.town:get_town('player_1')
end

local function _timer_text(t)
   if t == nil then return 'nil' end
   local s = tostring(t)
   return s:sub(1, 40)
end

local function _timer_active(t)
   if t == nil then return false end
   local ok, a = pcall(function() return t:is_active() end)
   return ok and a == true
end

function CELL.setup(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      assert(fx.ctrl == nil, 'setup already armed; cleanup first')
      local pop = stonehearth.population:get_population('player_1')
      local origin = _ground(_origin(), tonumber(arg and arg.dx) or 10, tonumber(arg and arg.dz) or 14)
      fx.citizens = {}
      for i = 1, 4 do
         local c = pop:create_new_citizen()
         radiant.terrain.place_entity(c, _ground(origin, i, 0))
         fx.citizens[i] = c
      end
      fx.calls = 0
      fx.call_sizes = {}
      fx.timers = {}
      fx.arc_triggers = 0
      local ctx = {
         player_id = 'player_1',
         arc = setmetatable({}, { __index = { trigger_next_encounter = function(_, c) fx.arc_triggers = fx.arc_triggers + 1 end } }),
         encounter = setmetatable({}, { __index = { get_info = function() return { out_edge = 'aoc_v546_done' } end } }),
      }
      local info = {
         title = 'AOC V546 cell',
         dialog_title = 'AOC V546 cell',
         text = 'harness fixture: two dispatch groups',
         return_delay = tostring(arg and arg.return_delay or '6m'),
         requirements = { {}, {} },
         xp_gained = 0,
      }
      local ctrl = radiant.create_controller(CTRL_URI)
      assert(ctrl, 'controller not created')
      fx.ctrl = ctrl
      -- instance-only wrapper: counts deliveries and captures the return timer after each shipped body run
      local old = ctrl._on_try_dispatch
      assert(type(old) == 'function', 'no _on_try_dispatch on the controller')
      ctrl._on_try_dispatch = function(self, session, request, citizens)
         fx.calls = fx.calls + 1
         fx.call_sizes[#fx.call_sizes + 1] = type(citizens) == 'table' and #citizens or -1
         log:always('V546CELL delivery %d citizens=%d', fx.calls, fx.call_sizes[#fx.call_sizes])
         local r = old(self, session, request, citizens)
         fx.timers[#fx.timers + 1] = self._sv._return_timer
         return r
      end
      fx.wrapped = true
      -- the fix module's facts and the cell-provenance flag (the fixture's second delivery is booked as cell_refused)
      local V = require 'patches.v546_onceonly'
      if arg and arg.cell_active then V._cell_active = true end
      out.v546_module_n = 1
      local klass = radiant.mods.require('stonehearth.services.server.game_master.controllers.encounters.dispatch_quest_encounter')
      out.v546_installed_n = (rawget(klass, '_aoc_v546') == true) and 1 or 0
      out.v546_cell_active_n = V._cell_active and 1 or 0
      ctrl:start(ctx, info)
      local b = ctrl._sv.bulletin
      assert(b, 'no bulletin posted')
      out.bulletin_id = b:get_id()
      out.bulletin_type = tostring(b:get_type())
      out.citizen_ids = table.concat({ fx.citizens[1]:get_id(), fx.citizens[2]:get_id(), fx.citizens[3]:get_id(), fx.citizens[4]:get_id() }, ',')
      out.return_delay = info.return_delay
      out.start_owner = tostring(debug.getinfo(ctrl.start, 'S').short_src):sub(-60)
      log:always('V546CELL setup bulletin=%d citizens=%s', out.bulletin_id, out.citizen_ids)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.state(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      assert(fx.ctrl, 'setup not armed')
      local ctrl = fx.ctrl
      out.calls = fx.calls
      out.call_sizes = table.concat(fx.call_sizes, ',')
      local ids = {}
      for _, c in pairs(ctrl._sv.dispatched_citizens or {}) do
         if c and c.get_id then ids[#ids + 1] = c:get_id() end
      end
      table.sort(ids)
      out.dispatched_ids = table.concat(ids, ',')
      out.dispatched_count = #ids
      out.timer1 = _timer_text(fx.timers[1])
      out.timer2 = _timer_text(fx.timers[2])
      out.timer1_active = _timer_active(fx.timers[1])
      out.timer2_active = _timer_active(fx.timers[2])
      out.timers_distinct = (fx.timers[1] ~= nil and fx.timers[2] ~= nil and fx.timers[1] ~= fx.timers[2])
      out.current_timer_is_2 = (fx.timers[2] ~= nil and ctrl._sv._return_timer == fx.timers[2])
      out.current_timer_nil = (ctrl._sv._return_timer == nil)
      local town = _town()
      local flags, inworld = {}, {}
      for i = 1, 4 do
         local c = fx.citizens[i]
         local id = c and c:is_valid() and c:get_id() or -1
         local f = town and town._dispatched_citizens and town._dispatched_citizens[id]
         flags[i] = (f == true) and 1 or 0
         inworld[i] = (c and c:is_valid() and radiant.entities.get_world_location(c) ~= nil) and 1 or 0
      end
      out.town_dispatched_flags = table.concat(flags, ',')
      out.in_world = table.concat(inworld, ',')
      out.arc_triggers = fx.arc_triggers
      out.bulletin_present = (ctrl._sv.bulletin ~= nil)
      out.resolved_out_edge = tostring(ctrl._sv.resolved_out_edge)
      -- the once-only journal (fix leg) and the module counters
      local j = ctrl._sv._aoc_v546
      out.v546_state = tostring(j and j.state or 'none')
      out.v546_serial = (j and j.serial) or 0
      out.v546_attempted = (j and j.attempted and #j.attempted) or 0
      out.v546_confirmed = (j and j.confirmed and #j.confirmed) or 0
      local V = require 'patches.v546_onceonly'
      for k, v in pairs(V.counters) do out['v546_' .. k] = v end
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.complete_first(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      assert(fx.ctrl, 'setup not armed')
      local t = fx.timers[1]
      assert(t, 'no first timer captured')
      assert(_timer_active(t), 'first timer already fired or destroyed')
      out.fired_by_hand = true
      t:fire(stonehearth.calendar:get_elapsed_time())
      log:always('V546CELL first timer fired by hand')
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

-- Re-enter the controller's _complete directly, whatever the first timer's state. The by-hand timer
-- path (complete_first) is void once the natural fire consumed the timer, which is exactly when the
-- terminal latch must refuse a second edge (v206a 2026-09-18: the arm was unexercised, not disproved).
function CELL.reenter(arg)
   local out = { ok_n = 0, reentered_n = 0 }
   local ok, err = pcall(function()
      assert(fx.ctrl, 'setup not armed')
      local before = fx.arc_triggers
      fx.ctrl:_complete()
      out.reentered_n = 1
      out.arc_triggers_before = before
      out.arc_triggers_after = fx.arc_triggers
      log:always('V546CELL _complete re-entered directly (arc_triggers %d -> %d)', before, fx.arc_triggers)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end
function CELL.cleanup(arg)
   local out = { ok_n = 0, returned_n = 0, destroyed_n = 0 }
   local ok, err = pcall(function()
      local town = _town()
      for i = 1, 4 do
         local c = fx.citizens[i]
         if c and c:is_valid() then
            local id = c:get_id()
            if town and town._dispatched_citizens and town._dispatched_citizens[id] == true then
               town:return_citizen(c)
               out.returned_n = out.returned_n + 1
            end
         end
      end
      if fx.ctrl then
         fx.ctrl._sv.dispatched_citizens = {}
         pcall(function() fx.ctrl:destroy() end)
         fx.ctrl = nil
      end
      for i = 1, 4 do
         local c = fx.citizens[i]
         if c and c:is_valid() then
            radiant.entities.destroy_entity(c)
            if not c:is_valid() then out.destroyed_n = out.destroyed_n + 1 end
         end
      end
      fx.citizens = {}
      fx.timers = {}
      fx.calls = 0
      fx.call_sizes = {}
      fx.wrapped = false
      require('patches.v546_onceonly')._cell_active = false
      out.cell_cleared_n = 1
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

-- ---- persistence fixture (G-961) -------------------------------------------------------------------------------------
-- Two quests on a SERIALIZABLE ctx: a real node_ctx controller whose arc is a real (never started) Arc and whose
-- encounter is a real Encounter built from a node file exactly as node_list.lua:126 does it -- the harness fixture
-- /aoc/data/fixtures/v546_dispatch_encounter.json (out_edge 'none', so Arc:_trigger_out_edge only logs) -- which
-- creates its own DispatchQuest script (encounter.lua:16-36) and starts it through Encounter:start. The lookup root is a
-- fixture-only key in the player town's _sv (harness saves only; persist_cleanup removes it).
-- batch263 v263b: an Encounter created without a node file dies in its own create (encounter.lua:155, info nil).
--   q1  dispatched, its return timer pending at the save
--   q2  completion held: the return of its second citizen faulted (an injected instance-only Town:return_citizen fault,
--       removed right after), and the retry kept that attempted entry owned with no edge
local PJOB = 'stonehearth:jobs:carpenter'
local px = { arc_triggers = 0 }

local function _exp(c)
   local job = c and c:is_valid() and c:get_component('stonehearth:job')
   if not job then return -1, -1 end
   return tonumber(job._sv.current_level_exp) or -1, tonumber(job._sv.curr_job_level) or -1
end

local function _count_keys(t)
   local n = 0
   for _ in pairs(t or {}) do n = n + 1 end
   return n
end

local function _ids(list)
   local ids = {}
   for _, c in pairs(list or {}) do
      if c and c.get_id then ids[#ids + 1] = c:get_id() end
   end
   table.sort(ids)
   return table.concat(ids, ',')
end

local FIXTURE_NODE = '/aoc/data/fixtures/v546_dispatch_encounter.json'

-- delivery: no dispatch by the cell and plain workers (batch273 v273a: a carpenter promoted here and destroyed at
-- teardown left ACE's workshop holding a dead crafter reference, one error block and its native twin)
local function _mk_quest(tag, arc, origin, dx, n, delivery)
   local pop = stonehearth.population:get_population('player_1')
   local cits = {}
   for i = 1, n or 2 do
      local c = pop:create_new_citizen()
      radiant.terrain.place_entity(c, _ground(origin, dx + i, 0))
      if not delivery then c:add_component('stonehearth:job'):promote_to(PJOB) end
      cits[i] = c
   end
   local gm = stonehearth.game_master:get_game_master('player_1')
   assert(gm, 'no game master for player_1')
   local enc = radiant.create_controller('stonehearth:game_master:encounter', FIXTURE_NODE, gm)
   assert(enc and enc._sv._info and radiant.is_controller(enc._sv.script), 'the fixture node did not create its dispatch script')
   local quest = enc._sv.script
   -- the ctx exactly as Arc:_start_encounter builds it (game_master_lib.create_context stashes it in the node)
   local gml = radiant.mods.require('stonehearth.lib.game_master.game_master_lib')
   local ctx = gml.create_context('aoc_v546_' .. tag, enc, nil)
   ctx.player_id = 'player_1'
   ctx.arc = arc
   ctx.encounter = enc
   ctx.encounter_name = 'aoc_v546_' .. tag
   arc._sv.running_encounters[ctx.encounter_name] = enc
   arc.__saved_variables:mark_changed()
   enc:start(ctx)   -- Encounter:start -> the script's (ACE) start with the node's own dispatch_quest_info
   if not delivery then quest:_on_try_dispatch({ player_id = 'player_1' }, nil, cits) end
   return { enc = enc, quest = quest, citizens = cits }
end

local function _q_state(tag, q, out)
   local quest = q.quest
   local sv = quest._sv
   local j = sv._aoc_v546
   out[tag .. '_state'] = tostring(j and j.state or 'none')
   out[tag .. '_serial'] = (j and j.serial) or -1
   out[tag .. '_timer_serial'] = (j and j.timer_serial) or -1
   out[tag .. '_edge'] = tostring(j and j.edge)
   out[tag .. '_attempted'] = table.concat((j and j.attempted) or {}, ',')
   out[tag .. '_confirmed'] = table.concat((j and j.confirmed) or {}, ',')
   local rs = {}
   for id, st in pairs((j and j.returns) or {}) do rs[#rs + 1] = tostring(id) .. '=' .. tostring(st) end
   table.sort(rs)
   out[tag .. '_returns'] = table.concat(rs, ';')
   out[tag .. '_dispatched'] = _ids(sv.dispatched_citizens)
   local t = sv._return_timer
   out[tag .. '_timer_n'] = t and 1 or 0
   out[tag .. '_timer_active_n'] = _timer_active(t) and 1 or 0
   local fn = t and rawget(rawget(t, '_sv') or {}, '_fn')
   out[tag .. '_bound_serial'] = (type(fn) == 'table' and type(fn.args) == 'table' and fn.args[1]) or -1
   out[tag .. '_bound_self_n'] = (type(fn) == 'table' and rawequal(fn.obj, quest) and fn.fn == '_complete') and 1 or 0
   out[tag .. '_resolved_edge'] = tostring(sv.resolved_out_edge)
   out[tag .. '_bulletin_n'] = sv.bulletin and 1 or 0
   -- the node_ctx is a dynamic-sv datastore with a plain metatable: judged by its restored fields
   local ctx = sv.ctx
   out[tag .. '_ctx_serializable_n'] = (type(ctx) == 'table' and type(rawget(ctx, '_sv')) == 'table' and ctx.player_id == 'player_1'
      and radiant.is_controller(ctx.arc) and radiant.is_controller(ctx.encounter) and rawequal(ctx.encounter._sv.script, quest)
      and rawequal(ctx.encounter._sv.ctx, ctx)) and 1 or 0
   local town = _town()
   local flags, inworld, exps = {}, {}, {}
   for i, c in ipairs(q.citizens) do
      local id = c and c:is_valid() and c:get_id() or -1
      flags[i] = (town and town._dispatched_citizens and town._dispatched_citizens[id] == true) and 1 or 0
      inworld[i] = (c and c:is_valid() and radiant.entities.get_world_location(c) ~= nil) and 1 or 0
      local e, lv = _exp(c)
      exps[i] = tostring(e) .. '@' .. tostring(lv)
   end
   out[tag .. '_citizen_ids'] = _ids(q.citizens)
   out[tag .. '_town_flags'] = table.concat(flags, ',')
   out[tag .. '_in_world'] = table.concat(inworld, ',')
   out[tag .. '_exp'] = table.concat(exps, ',')
end

local function _p_state(out)
   _q_state('q1', px.q1, out)
   _q_state('q2', px.q2, out)
   out.arc_triggers = px.arc_triggers
   out.arc_running = _count_keys(px.arc._sv.running_encounters)
   local V = require 'patches.v546_onceonly'
   for k, v in pairs(V.counters) do
      out['v546_' .. k] = v
      if px.c0 then out['d_' .. k] = v - (px.c0[k] or 0) end
   end
   out.speed = stonehearth.game_speed:get_game_speed()
   out.t = stonehearth.calendar:get_elapsed_time()
end

function CELL.persist_setup(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      assert(px.arc == nil and fx.ctrl == nil, 'a fixture is armed; cleanup first')
      local klass = radiant.mods.require('stonehearth.services.server.game_master.controllers.encounters.dispatch_quest_encounter')
      out.v546_installed_n = (rawget(klass, '_aoc_v546') == true) and 1 or 0
      assert(out.v546_installed_n == 1, 'v546 fix not installed')
      local town = _town()
      assert(town and town._sv._aoc_v546_fixture == nil, 'town already holds a fixture root')
      local V = require 'patches.v546_onceonly'
      px.c0 = {}
      for k, v in pairs(V.counters) do px.c0[k] = v end
      local origin = _ground(_origin(), tonumber(arg and arg.dx) or 10, tonumber(arg and arg.dz) or 18)
      px.arc = radiant.create_controller('stonehearth:game_master:arc')
      px.q1 = _mk_quest('q1', px.arc, origin, 0)
      px.q2 = _mk_quest('q2', px.arc, origin, 4)
      town._sv._aoc_v546_fixture = { arc = px.arc, q1 = px.q1, q2 = px.q2 }
      town.__saved_variables:mark_changed()
      _p_state(out)
      log:always('V546PERSIST setup q1=%s q2=%s', out.q1_citizen_ids, out.q2_citizen_ids)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.persist_hold(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      assert(px.q2, 'persistence fixture not armed')
      local quest = px.q2.quest
      local j = quest._sv._aoc_v546
      local bad_id = px.q2.citizens[2]:get_id()
      local town = _town()
      assert(rawget(town, 'return_citizen') == nil, 'town already has an instance return_citizen')
      local orig = town.return_citizen
      rawset(town, 'return_citizen', function(self, c)
         if c:get_id() == bad_id then error('V546 fixture: injected return fault', 0) end
         return orig(self, c)
      end)
      local ok1, e1 = pcall(function() quest:_complete(j.timer_serial) end)
      rawset(town, 'return_citizen', nil)
      out.fault_raised_n = ok1 and 0 or 1
      out.fault_err = ok1 and '' or tostring(e1)
      out.fault_removed_n = (rawget(town, 'return_citizen') == nil) and 1 or 0
      -- the retry (the serial-less trigger_now path) reaches the same owned entries
      local ok2, e2 = pcall(function() quest:_complete() end)
      out.retry_ok_n = ok2 and 1 or 0
      out.retry_err = ok2 and '' or tostring(e2)
      _p_state(out)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.persist_pause(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      px.speed_before = stonehearth.game_speed:get_game_speed()
      stonehearth.game_speed:set_game_speed(0, true)
      out.speed_before = px.speed_before
      out.speed_now = stonehearth.game_speed:get_game_speed()
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.persist_resume(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      stonehearth.game_speed:set_game_speed(tonumber(arg and arg.speed) or px.speed_before or 1, true)
      out.speed_now = stonehearth.game_speed:get_game_speed()
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

-- The load half: the root comes back from the town's _sv; the arc's trigger_next_encounter is counted on the instance
-- (not persisted) from here on, the module counters are deltas from here.
function CELL.persist_find(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      assert(px.arc == nil, 'persistence fixture already armed in this VM')
      local town = _town()
      local root = town and town._sv._aoc_v546_fixture
      assert(type(root) == 'table' and root.arc and root.q1 and root.q2, 'no fixture root in the loaded town')
      px.arc, px.q1, px.q2 = root.arc, root.q1, root.q2
      local V = require 'patches.v546_onceonly'
      px.c0 = {}
      for k, v in pairs(V.counters) do px.c0[k] = v end
      out.adopted_since_boot = V.counters.adopted
      px.arc_triggers = 0
      assert(rawget(px.arc, 'trigger_next_encounter') == nil, 'arc already counted')
      local orig = px.arc.trigger_next_encounter
      rawset(px.arc, 'trigger_next_encounter', function(self, c)
         px.arc_triggers = px.arc_triggers + 1
         return orig(self, c)
      end)
      out.quests_valid_n = (radiant.is_controller(px.q1.quest) and radiant.is_controller(px.q2.quest)) and 1 or 0
      _p_state(out)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.persist_state(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      assert(px.arc, 'persistence fixture not armed')
      _p_state(out)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

-- A late second delivery to q1 after the load (two fresh citizens): refused as cell provenance.
function CELL.persist_second(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      assert(px.q1, 'persistence fixture not armed')
      local pop = stonehearth.population:get_population('player_1')
      local o = _ground(_origin(), 18, 18)
      px.extra = {}
      for i = 1, 2 do
         local c = pop:create_new_citizen()
         radiant.terrain.place_entity(c, _ground(o, i, 0))
         px.extra[i] = c
      end
      local V = require 'patches.v546_onceonly'
      V._cell_active = true
      local ok2, e2 = pcall(function() px.q1.quest:_on_try_dispatch({ player_id = 'player_1' }, nil, px.extra) end)
      V._cell_active = false
      out.call_ok_n = ok2 and 1 or 0
      out.call_err = ok2 and '' or tostring(e2)
      local town = _town()
      local flags = {}
      for i, c in ipairs(px.extra) do
         flags[i] = (town._dispatched_citizens and town._dispatched_citizens[c:get_id()] == true) and 1 or 0
      end
      out.extra_flags = table.concat(flags, ',')
      _p_state(out)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

-- Fallback only: fire q1's restored return timer by hand (its own fire(now), the real binding) when the natural expiry
-- did not come within the window.
function CELL.persist_fire(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      assert(px.q1, 'persistence fixture not armed')
      local t = px.q1.quest._sv._return_timer
      assert(t and _timer_active(t), 'no active q1 return timer')
      t:fire(stonehearth.calendar:get_elapsed_time())
      out.fired_by_hand_n = 1
      _p_state(out)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.persist_reenter(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      assert(px.q1, 'persistence fixture not armed')
      local ok1, e1 = pcall(function() px.q1.quest:_complete() end)
      local ok2, e2 = pcall(function() px.q2.quest:_complete() end)
      out.q1_reenter_ok_n = ok1 and 1 or 0
      out.q2_reenter_ok_n = ok2 and 1 or 0
      out.reenter_err = (ok1 and '' or tostring(e1)) .. (ok2 and '' or tostring(e2))
      _p_state(out)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.persist_cleanup(arg)
   local out = { ok_n = 0, returned_n = 0, destroyed_n = 0 }
   local ok, err = pcall(function()
      local town = _town()
      if px.arc then rawset(px.arc, 'trigger_next_encounter', nil) end
      local all = {}
      for _, q in ipairs({ px.q1, px.q2 }) do
         if q then for _, c in ipairs(q.citizens) do all[#all + 1] = c end end
      end
      for _, c in ipairs(px.extra or {}) do all[#all + 1] = c end
      for _, c in ipairs(all) do
         if c and c:is_valid() and town and town._dispatched_citizens and town._dispatched_citizens[c:get_id()] == true then
            town:return_citizen(c)
            out.returned_n = out.returned_n + 1
         end
      end
      local errs = {}
      for _, q in ipairs({ px.q1, px.q2 }) do
         if q then
            q.quest._sv.dispatched_citizens = {}
            local okd, ed = pcall(function() q.enc:destroy() end)
            if not okd then errs[#errs + 1] = 'encounter: ' .. tostring(ed) end
         end
      end
      if px.arc then
         local oka, ea = pcall(function() px.arc:destroy() end)
         if not oka then errs[#errs + 1] = 'arc: ' .. tostring(ea) end
      end
      out.destroy_err = table.concat(errs, ' | ')
      for _, c in ipairs(all) do
         if c and c:is_valid() then
            radiant.entities.destroy_entity(c)
            if not c:is_valid() then out.destroyed_n = out.destroyed_n + 1 end
         end
      end
      if town and town._sv._aoc_v546_fixture ~= nil then
         town._sv._aoc_v546_fixture = nil
         town.__saved_variables:mark_changed()
      end
      out.root_cleared_n = (town and town._sv._aoc_v546_fixture == nil) and 1 or 0
      require('patches.v546_onceonly')._cell_active = false
      out.ok_n = 1
   end)
   px = { arc_triggers = 0 }
   if not ok then out.err = tostring(err) end
   return out
end

-- ---- delivery (G-962) ------------------------------------------------------------------------------------------------
-- The same serializable fixture as persist_* (real node_ctx/Arc/Encounter from the node file, the quest's own sticky
-- bulletin for player_1) with four citizens and NO dispatch here: both groups arrive through the normal RPC path, two
-- radiant.call_obj on the bulletin's callback_instance from the page (what dispatchPeople sends). The fix module's cell
-- flag stays down and nothing wraps the quest, so its refusal is the natural one and books the product receipt.
-- The arc's trigger_next_encounter is counted on the instance (terminal edge only, outside the dispatch path).
local dv = { arc_triggers = 0 }

local function _dv_state(out)
   local q = dv.q
   local sv = q.quest._sv
   local j = sv._aoc_v546
   out.state = tostring(j and j.state or 'none')
   out.serial = (j and j.serial) or -1
   out.dispatched = _ids(sv.dispatched_citizens)
   local t = sv._return_timer
   out.timer_active_n = _timer_active(t) and 1 or 0
   out.bulletin_n = sv.bulletin and 1 or 0
   out.resolved_edge = tostring(sv.resolved_out_edge)
   local town = _town()
   local flags, inworld = {}, {}
   for i, c in ipairs(q.citizens) do
      local id = c and c:is_valid() and c:get_id() or -1
      flags[i] = (town and town._dispatched_citizens and town._dispatched_citizens[id] == true) and 1 or 0
      inworld[i] = (c and c:is_valid() and radiant.entities.get_world_location(c) ~= nil) and 1 or 0
   end
   out.town_flags = table.concat(flags, ',')
   out.in_world = table.concat(inworld, ',')
   out.arc_triggers = dv.arc_triggers
   local V = require 'patches.v546_onceonly'
   out.cell_active_n = V._cell_active and 1 or 0
   for k, v in pairs(V.counters) do
      out['v546_' .. k] = v
      if dv.c0 then out['d_' .. k] = v - (dv.c0[k] or 0) end
   end
   out.speed = stonehearth.game_speed:get_game_speed()
end

function CELL.deliver_setup(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      assert(dv.arc == nil and px.arc == nil and fx.ctrl == nil, 'a fixture is armed; cleanup first')
      local klass = radiant.mods.require('stonehearth.services.server.game_master.controllers.encounters.dispatch_quest_encounter')
      out.v546_installed_n = (rawget(klass, '_aoc_v546') == true) and 1 or 0
      local V = require 'patches.v546_onceonly'
      assert(V._cell_active == false, 'the cell flag must be down for the delivery')
      dv.c0 = {}
      for k, v in pairs(V.counters) do dv.c0[k] = v end
      local origin = _ground(_origin(), tonumber(arg and arg.dx) or 10, tonumber(arg and arg.dz) or 22)
      dv.arc = radiant.create_controller('stonehearth:game_master:arc')
      dv.q = _mk_quest('dv', dv.arc, origin, 0, 4, true)
      dv.arc_triggers = 0
      local orig = dv.arc.trigger_next_encounter
      rawset(dv.arc, 'trigger_next_encounter', function(self, c)
         dv.arc_triggers = dv.arc_triggers + 1
         return orig(self, c)
      end)
      local b = dv.q.quest._sv.bulletin
      assert(b, 'no bulletin posted')
      out.bulletin_id = b:get_id()
      out.citizen_ids = table.concat({ dv.q.citizens[1]:get_id(), dv.q.citizens[2]:get_id(), dv.q.citizens[3]:get_id(), dv.q.citizens[4]:get_id() }, ',')
      _dv_state(out)
      log:always('V546DELIVER setup bulletin=%d citizens=%s', out.bulletin_id, out.citizen_ids)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.deliver_state(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      assert(dv.q, 'delivery fixture not armed')
      _dv_state(out)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

-- Fallback only: the quest's own return timer fired by hand (reported as such) when the natural expiry did not come.
function CELL.deliver_fire(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      assert(dv.q, 'delivery fixture not armed')
      local t = dv.q.quest._sv._return_timer
      assert(t and _timer_active(t), 'no active return timer')
      t:fire(stonehearth.calendar:get_elapsed_time())
      out.fired_by_hand_n = 1
      _dv_state(out)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.deliver_cleanup(arg)
   local out = { ok_n = 0, returned_n = 0, destroyed_n = 0 }
   local ok, err = pcall(function()
      local town = _town()
      if dv.arc then rawset(dv.arc, 'trigger_next_encounter', nil) end
      local all = (dv.q and dv.q.citizens) or {}
      for _, c in ipairs(all) do
         if c and c:is_valid() and town and town._dispatched_citizens and town._dispatched_citizens[c:get_id()] == true then
            town:return_citizen(c)
            out.returned_n = out.returned_n + 1
         end
      end
      local errs = {}
      if dv.q then
         dv.q.quest._sv.dispatched_citizens = {}
         local okd, ed = pcall(function() dv.q.enc:destroy() end)
         if not okd then errs[#errs + 1] = 'encounter: ' .. tostring(ed) end
      end
      if dv.arc then
         local oka, ea = pcall(function() dv.arc:destroy() end)
         if not oka then errs[#errs + 1] = 'arc: ' .. tostring(ea) end
      end
      out.destroy_err = table.concat(errs, ' | ')
      for _, c in ipairs(all) do
         if c and c:is_valid() then
            radiant.entities.destroy_entity(c)
            if not c:is_valid() then out.destroyed_n = out.destroyed_n + 1 end
         end
      end
      out.ok_n = 1
   end)
   dv = { arc_triggers = 0 }
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v546_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file f95b2d88
