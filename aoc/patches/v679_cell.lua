--[[
   V-679 real carrier on demand (route aoc:drive_v679 via call_handlers/cell_dispatch_handler.lua, gated by
   mods.aoc.drive_rpc; harness only). The finding's race with the harness village's REAL collectors: a disposable
   wooden wall is designed and built through Build2's real path (BuildingService:_create_new_building, add_wall_command,
   build); the moment ACE creates the resource collection tasks (Building:_create_resource_collection_tasks, shadowed
   on this instance only) the cell registers N fixture reservations -- one per unit of the first material's remaining
   cost, each a disposable log entity acting as worker and item -- through the very API the drop-off action calls
   (register_material_to_be_banked, register_building_material_drop_off.lua:25). Every real collector's think therefore
   goes unready (get_remaining_resource_cost subtracts other workers' reservations; costs_changed fires per register).
   real_release then unregisters ONE fixture reservation exactly as the drop-off's stop does (:34): the shipped body
   clears it silently and no real worker wakes; the fix re-signals costs_changed once and a real worker registers its
   own drop-off within seconds. The instance-level recorder (register/unregister shadows on this building's component
   plus a costs_changed listener) binds who registered, when, and how many events lay between the release and the
   first real registration. Cell-driven releases run under V679._cell_active (cell_signals), never the receipt.
     real_setup{dx,dz,len,height}  building + wall + build; shadows armed; returns when the tasks exist or a timeout
     real_state                    counts, remaining cost, remaining-for-others, module counters
     real_release                  release one fixture reservation (cell provenance)
     real_cleanup                  release the rest, destroy the fixture entities and the building, restore shadows
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v679_cell'))
local Point3 = _radiant.csg.Point3

local WALL = 'stonehearth:build:brushes:wall:wooden_wall'
local FAKE_URI = 'stonehearth:resources:wood:oak_log'
local SESSION = { player_id = 'player_1' }
local EVENT = 'stonehearth:build2:costs_changed'

local fx = {}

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

local function _ground(x, z)
   local on
   pcall(function() on = radiant.terrain.get_point_on_terrain(Point3(x, 0, z)) end)
   assert(on, 'no terrain point at ' .. tostring(x) .. ',' .. tostring(z))
   return on
end

local function _now()
   local ok, t = pcall(function() return stonehearth.calendar:get_elapsed_time() end)
   return ok and tonumber(t) or -1
end

local function _resp()
   local r = {}
   function r:resolve(o) self.result = o end
   function r:reject(o) self.rejected = o end
   return r
end

local function _cmd(name, ...)
   local r = _resp()
   stonehearth.building:do_command(SESSION, r, name, ...)
   assert(not r.rejected, name .. ' rejected: ' .. tostring(r.rejected))
   return r.result
end

local function _counters(out)
   local V = require 'patches.v679_release_signal'
   local c = type(V) == 'table' and V.counters or nil
   out.v679_module_n = c and 1 or 0
   if c then for k, v in pairs(c) do out['v679_' .. k] = v end end
end

local function _comp()
   assert(fx.building, 'no building armed')
   local e = stonehearth.building:get_building(fx.building)
   assert(e and e:is_valid(), 'building entity gone')
   local c = e:get_component('stonehearth:build2:building')
   assert(c, 'no build2 building component')
   return c, e
end

local function _is_fake(id)
   return fx.fake_ids and fx.fake_ids[id] == true
end

-- Remaining cost of the material as a worker that holds no reservation sees it (nil = that worker is unready).
local function _remaining_for_others(c)
   local probe = { get_id = function() return -1 end }
   local ok, r = pcall(function() return c:get_remaining_resource_cost(probe) end)
   return (ok and r) and r[fx.material] or nil
end

-- Register the fixture reservations synchronously (the same tick the tasks appear, before any collector thinks).
local function _register_fakes(c)
   local B = radiant.mods.require('stonehearth.components.building2.building')
   local cost = c._sv and c._sv.resource_cost or {}
   local material, amount
   for m, n in pairs(cost) do
      if type(n) == 'number' and n > 0 and (not material or m < material) then material, amount = m, n end
   end
   assert(material, 'no remaining resource cost after the build started')
   assert(amount <= 12, 'cost too large for the fixture: ' .. tostring(amount))
   fx.material = material
   fx.cost0 = amount
   fx.fake_ids = {}
   fx.fakes = {}
   fx.fake_stacks = 0
   -- one log at a time until the demand is covered for every OTHER worker: each log registers its own stack count
   -- (batch201: twelve logs over-covered a cost of 12, so releasing one uncovered nothing); the last one is the
   -- reservation whose release re-exposes the demand
   for i = 1, amount do
      if _remaining_for_others(c) == nil then break end
      local ent = radiant.entities.create_entity(FAKE_URI, { owner = 'player_1' })
      fx.fakes[#fx.fakes + 1] = ent
      fx.fake_ids[ent:get_id()] = true
      -- the class body, not the shadow: fixture registrations are bookkept as fakes below
      B.register_material_to_be_banked(c, ent, material, ent)
      fx.rec.fake_regs = fx.rec.fake_regs + 1
      local per = c._registered_materials_to_be_banked and c._registered_materials_to_be_banked[material]
      fx.fake_stacks = fx.fake_stacks + ((per and per[ent:get_id()]) or 0)
   end
   fx.t_reserved = _now()
   fx.others_after_reserve = _remaining_for_others(c)
end

local function _arm_shadows(c, e)
   local B = radiant.mods.require('stonehearth.components.building2.building')
   fx.rec = { fake_regs = 0, real_regs = 0, real_reg_rows = {}, unregs = 0, events = 0, event_rows = {}, first_real_after_release = nil, events_before_first_real = nil, tasks_calls = 0 }
   fx.shadowed = {}
   -- instance-level shadows: this building only; the class methods (fix-wrapped or shipped) run underneath
   c.register_material_to_be_banked = function(self, entity, material, item)
      local id = entity and entity:get_id()
      if not _is_fake(id) then
         fx.rec.real_regs = fx.rec.real_regs + 1
         fx.rec.real_reg_rows[#fx.rec.real_reg_rows + 1] = string.format('%s@%s', tostring(id), tostring(_now()))
         if fx.t_release and not fx.rec.first_real_after_release then
            fx.rec.first_real_after_release = _now()
            fx.rec.events_before_first_real = fx.rec.events - (fx.events_at_release or 0)
         end
      end
      return B.register_material_to_be_banked(self, entity, material, item)
   end
   c.unregister_material_to_be_banked = function(self, entity_id, material)
      fx.rec.unregs = fx.rec.unregs + 1
      return B.unregister_material_to_be_banked(self, entity_id, material)
   end
   c._create_resource_collection_tasks = function(self)
      local r = B._create_resource_collection_tasks(self)
      fx.rec.tasks_calls = fx.rec.tasks_calls + 1
      if not fx.fake_ids then
         local ok, err = pcall(_register_fakes, self)
         if not ok then fx.reserve_err = tostring(err); log:always('V679 cell: fixture reservation failed: %s', tostring(err)) end
      end
      return r
   end
   fx.shadowed = { 'register_material_to_be_banked', 'unregister_material_to_be_banked', '_create_resource_collection_tasks' }
   fx.listener = radiant.events.listen(e, EVENT, function()
      fx.rec.events = fx.rec.events + 1
      fx.rec.event_rows[#fx.rec.event_rows + 1] = tostring(_now())
   end)
end

function CELL.real_setup(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      assert(fx.building == nil, 'carrier already armed; real_cleanup first')
      local BS = stonehearth.building
      local o = _origin()
      local base = _ground(o.x + (tonumber(arg and arg.dx) or 24), o.z + (tonumber(arg and arg.dz) or -16))
      local len = tonumber(arg and arg.len) or 3
      local height = tonumber(arg and arg.height) or 3
      fx.building = BS:_create_new_building('player_1')
      out.building = tostring(fx.building)
      local c, e = _comp()
      _arm_shadows(c, e)
      fx.wall = _cmd('add_wall_command', fx.building, { x = base.x, y = base.y, z = base.z }, { x = base.x + len, y = base.y, z = base.z }, height, WALL, nil)
      out.wall = tostring(fx.wall)
      local status = BS:build(fx.building)
      out.plan_job_status = tostring(status)
      fx.t_build = _now()
      out.t_build = fx.t_build
      out.building_status = tostring(c:get_building_status())
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

-- The bound reading for the first real registrant (G942's consumer gate): started before the release, unready at
-- start, readiness observed from a callback read after the release, no stop_thinking between.
local function _bound_into(out)
   -- one record per start GENERATION (ai2 reuses action instances across think cycles: batch228 overwrote the
   -- record on every restart); the generation that was LIVE at the release is the one the gate is about
   local gens = fx.gens or {}
   local first_id = tonumber((fx.rec.real_reg_rows[1] or ''):match('^(%-?%d+)@'))
   out.bound_first_who = first_id or -1
   out.bound_who_match_n, out.bound_ready_via, out.bound_stops_between, out.bound_t_ready, out.bound_t_start, out.bound_initial_ready, out.bound_gen, out.bound_t_stop = 0, '', -1, -1, -1, -1, -1, -1
   local waiting = 0
   local tr = fx.t_release
   for _, rec in ipairs(gens) do
      local live_at_release = tr and rec.t_start < tr and (rec.t_stop == nil or rec.t_stop >= tr) and (rec.destroyed == nil or rec.destroyed >= tr)
      if live_at_release and rec.initial_ready ~= true then waiting = waiting + 1 end
      if first_id and rec.who == first_id and live_at_release and out.bound_who_match_n == 0 then
         out.bound_who_match_n = 1
         out.bound_gen = rec.gen
         out.bound_ready_via = tostring(rec.ready_via or '')
         out.bound_t_ready = rec.ready_after or -1
         out.bound_t_start = rec.t_start
         out.bound_t_stop = rec.t_stop or -1
         out.bound_initial_ready = rec.initial_ready and 1 or 0
         -- a stop of THIS generation between the release and its ready read (a restart would be a new generation)
         -- a stop strictly BEFORE the ready read is a restart; a stop AT the ready tick is ai2 choosing the action to
         -- run (stop_thinking precedes run): batch229 gen 500 had t_stop == ready_after == the registration tick
         local between = 0
         if rec.t_stop and rec.t_stop >= tr and rec.ready_after and rec.t_stop < rec.ready_after then between = 1 end
         out.bound_stops_between = between
         out.bound_stop_is_run_transition = (rec.t_stop and rec.ready_after and rec.t_stop == rec.ready_after) and 1 or 0
      end
   end
   out.bound_n, out.waiting_before_release_n = #gens, waiting
   out.reads_n = #(fx.reads or {})
   -- self-explaining rows (bounded): gen:who@t_start..t_stop:r<start reads>:cb<cb reads>/<cb at start>:<ready_via>@<t_ready>
   local rows = {}
   for _, rec in ipairs(gens) do
      rows[#rows + 1] = string.format('%d:%s@%s..%s:r%d:cb%d/%s:%s@%s', rec.gen, tostring(rec.who), tostring(rec.t_start), tostring(rec.t_stop or '-'),
         rec.start_read or 0, rec.cb_reads or 0, tostring(rec.cb_at_start or -1), (rec.ready_via ~= '' and rec.ready_via) or '-', tostring(rec.ready_after or '-'))
      if #rows >= 32 then break end
   end
   out.bound_rows = table.concat(rows, ' ')
   out.reads_rows = table.concat(fx.reads or {}, ' ')
   out.cb_unattributed = fx.cb_unattributed or 0
   out.body_src, out.body_lines, out.body_nups = tostring(fx.body_src or ''), tostring(fx.body_lines or ''), fx.body_nups or -1
   out.predicate = tostring(fx.predicate or '')
   if out.bound_stop_is_run_transition == nil then out.bound_stop_is_run_transition = -1 end
end

function CELL.real_state(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      local c = _comp()
      _bound_into(out)
      out.building_status = tostring(c:get_building_status())
      out.currently_building_n = c:currently_building() and 1 or 0
      out.material = tostring(fx.material or '')
      out.cost0 = fx.cost0 or -1
      local cost = c._sv and c._sv.resource_cost or {}
      out.remaining_cost = fx.material and cost[fx.material] or -1
      out.remaining_for_others = _remaining_for_others(c) or -1
      out.tasks_calls = fx.rec.tasks_calls
      out.fake_regs = fx.rec.fake_regs
      out.fake_stacks = fx.fake_stacks or 0
      out.real_regs = fx.rec.real_regs
      out.real_reg_rows = table.concat(fx.rec.real_reg_rows, ',')
      out.unregs = fx.rec.unregs
      out.events = fx.rec.events
      out.event_rows = table.concat(fx.rec.event_rows, ',')
      out.reserve_err = tostring(fx.reserve_err or '')
      out.t_now = _now()
      out.t_reserved = fx.t_reserved or -1
      out.t_release = fx.t_release or -1
      out.events_at_release = fx.events_at_release or -1
      out.real_regs_at_release = fx.real_regs_at_release or -1
      out.first_real_after_release = fx.rec.first_real_after_release or -1
      out.events_before_first_real = fx.rec.events_before_first_real or -1
      local left = 0
      for _ in pairs(fx.fake_ids or {}) do left = left + 1 end
      out.fakes_left = left
      _counters(out)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.real_release(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      local c = _comp()
      assert(fx.fakes and #fx.fakes > 0, 'no fixture reservation to release')
      assert(fx.t_release == nil, 'already released')
      local V = require 'patches.v679_release_signal'
      local ent = table.remove(fx.fakes)
      local id = ent:get_id()
      fx.fake_ids[id] = nil
      fx.events_at_release = fx.rec.events
      fx.real_regs_at_release = fx.rec.real_regs
      out.others_before = _remaining_for_others(c) or -1
      V._cell_active = true
      local okr, errr = pcall(function() c:unregister_material_to_be_banked(id, fx.material) end)
      V._cell_active = false
      assert(okr, 'release threw: ' .. tostring(errr))
      fx.t_release = _now()
      out.released_id = id
      out.t_release = fx.t_release
      out.others_after = _remaining_for_others(c) or -1
      out.events_at_release = fx.events_at_release
      out.real_regs_at_release = fx.real_regs_at_release
      pcall(radiant.entities.destroy_entity, ent)
      _counters(out)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.real_cleanup(arg)
   local out = { ok_n = 0, released = 0, destroyed = 0 }
   pcall(function()
      local V = require 'patches.v679_release_signal'
      local okc, c = pcall(_comp)
      if okc and c then
         V._cell_active = true
         for _, ent in ipairs(fx.fakes or {}) do
            pcall(function() c:unregister_material_to_be_banked(ent:get_id(), fx.material) end)
            out.released = out.released + 1
         end
         V._cell_active = false
         for _, name in ipairs(fx.shadowed or {}) do c[name] = nil end
      end
      -- the consumer class wraps (bind_consumers) go back to the originals whether or not the building still exists
      if fx.cbm and fx.cbm_orig then
         fx.cbm.start_thinking, fx.cbm.stop_thinking = fx.cbm_orig.start_thinking, fx.cbm_orig.stop_thinking
         fx.cbm[fx.cbm_orig.destroy_name] = fx.cbm_orig.destroy
         out.consumers_unbound_n = 1
      end
      for _, ent in ipairs(fx.fakes or {}) do
         if ent:is_valid() then pcall(radiant.entities.destroy_entity, ent); out.destroyed = out.destroyed + 1 end
      end
      if fx.listener then pcall(function() fx.listener:destroy() end) end
      if fx.building then
         pcall(function() stonehearth.building:destroy_building(fx.building) end)
         out.building_gone_n = stonehearth.building:get_building(fx.building) == nil and 1 or 0
      end
   end)
   fx = {}
   out.ok_n = 1
   return out
end

-- Consumer binding (G942): which CollectBuildingMaterial instance waited on the fixture building before the release,
-- and did the SAME instance become ready from the costs_changed callback with no stop/start between. The node's ai
-- proxy is native, so readiness is observed where check_fn reads it, building_comp:get_remaining_resource_cost(entity)
-- (collect_building_material.lua:32), shadowed on the fixture building's component like the other shadows. The class
-- wraps sit on the live base class (compound_action_factory._base_action) and are called from the native node:
-- bookkeeping in pcall, the original always runs. Fixture building only; restored by real_cleanup.
local CBM_MODULE = 'stonehearth_ace.ai.actions.fabrication.collect_building_material'

function CELL.bind_consumers(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      assert(fx.building, 'no building armed; real_setup first')
      assert(fx.cbm == nil, 'consumers already bound')
      local F = radiant.mods.require(CBM_MODULE)
      local C = (type(F) == 'table' and F._base_action) or F
      assert(type(C) == 'table' and type(C.start_thinking) == 'function' and type(C.stop_thinking) == 'function', 'collect_building_material class drifted')
      local destroy_name = (C.__user_destroy and '__user_destroy') or 'destroy'
      assert(type(C[destroy_name]) == 'function', 'collect_building_material destroy drifted')
      local c = _comp()
      local B = radiant.mods.require('stonehearth.components.building2.building')
      assert(type(B.get_remaining_resource_cost) == 'function' and type(B.currently_building) == 'function', 'building class drifted')
      -- pin the LIVE action body (batch228: the start read never reached the shadow; the reference is lines 22-54)
      local si = debug.getinfo(C.start_thinking, 'S')
      fx.body_src = si and tostring(si.short_src) or '?'
      fx.body_lines = si and (tostring(si.linedefined) .. '-' .. tostring(si.lastlinedefined)) or '?'
      fx.body_nups = (debug.getinfo(C.start_thinking, 'u') or {}).nups or -1
      out.body_src, out.body_lines, out.body_nups = fx.body_src, fx.body_lines, fx.body_nups
      local o = { start_thinking = C.start_thinking, stop_thinking = C.stop_thinking, destroy = C[destroy_name], destroy_name = destroy_name }
      fx.cbm, fx.cbm_orig, fx.gens, fx.cur, fx.in_start_who, fx.reads = C, o, {}, {}, {}, {}
      local building_id = fx.building
      C.start_thinking = function(self, ai, entity, args)
         local mine, who = false, nil
         pcall(function()
            mine = args and args.building and args.building:get_id() == building_id
            if mine then
               who = entity:get_id()
               -- one record PER START: ai2 reuses the instance across think cycles (batch228). initial_ready starts
               -- FALSE: check_fn short-circuits on currently_building() before the building starts, and no read ==
               -- no think output == unready; only a ready start read raises it.
               local rec = { gen = #fx.gens + 1, who = who, inst = tostring(self), t_start = _now(), stops = 0, initial_ready = false, start_read = 0, cb_reads = 0, cb_at_start = -1, ready_after = nil, ready_via = '' }
               fx.gens[#fx.gens + 1] = rec
               fx.cur[self] = rec
               fx.in_start_who[who] = rec
            end
         end)
         local r = o.start_thinking(self, ai, entity, args)
         if mine then pcall(function() fx.in_start_who[who] = nil end) end
         return r
      end
      C.stop_thinking = function(self, ...)
         pcall(function()
            local rec = fx.cur and fx.cur[self]
            if rec then rec.stops = rec.stops + 1; rec.t_stop = _now(); fx.cur[self] = nil end
         end)
         return o.stop_thinking(self, ...)
      end
      C[destroy_name] = function(self, ...)
         pcall(function()
            local rec = fx.cur and fx.cur[self]
            if rec then rec.destroyed = _now(); fx.cur[self] = nil end
         end)
         return o.destroy(self, ...)
      end
      -- readiness as check_fn sees it: the material key present in the remaining cost for THIS worker
      c.get_remaining_resource_cost = function(self_, entity)
         local r = B.get_remaining_resource_cost(self_, entity)
         pcall(function()
            local id = entity and entity.get_id and entity:get_id() or nil
            if not id or id == -1 then return end   -- the cell's own probe
            local ready = (type(r) == 'table' and fx.material and r[fx.material] ~= nil) and true or false
            local now = _now()
            fx.reads[#fx.reads + 1] = string.format('%s@%s=%s', tostring(id), tostring(now), ready and 1 or 0)
            local rec = fx.in_start_who[id]
            if rec then
               rec.start_read = rec.start_read + 1
               if ready then rec.initial_ready = true end
               return
            end
            -- a callback read (costs_changed or building_resumed): attribute to the worker's LIVE generation(s)
            for _, g in ipairs(fx.gens) do
               if g.who == id and g.t_stop == nil and g.destroyed == nil and g.ready_after == nil and ready then
                  g.ready_after = now
                  g.ready_via = (fx.t_release and now >= fx.t_release) and 'callback_after_release' or 'callback_before_release'
               end
            end
         end)
         return r
      end
      fx.shadowed[#fx.shadowed + 1] = 'get_remaining_resource_cost'
      -- V-203 (AOC, default on) replaces the live start_thinking (batch229 body pin: v203_material.lua:64-113) and its
      -- check_fn asks sperf_v203_has_remaining_material(material, entity_id) instead of the cost table: that call IS
      -- the live consumer's start read and callback read, so shadow it too (a '*' marks these reads in the rows)
      if type(B.sperf_v203_has_remaining_material) == 'function' then
         c.sperf_v203_has_remaining_material = function(self_, material, entity_id)
            local r = B.sperf_v203_has_remaining_material(self_, material, entity_id)
            pcall(function()
               local id = tonumber(entity_id)
               if not id then return end
               local ready = r and true or false
               local now = _now()
               fx.reads[#fx.reads + 1] = string.format('%s@%s=%s*', tostring(id), tostring(now), ready and 1 or 0)
               local rec = fx.in_start_who[id]
               if rec then
                  rec.start_read = rec.start_read + 1
                  if ready then rec.initial_ready = true end
                  return
               end
               for _, g in ipairs(fx.gens) do
                  if g.who == id and g.t_stop == nil and g.destroyed == nil and g.ready_after == nil and ready then
                     g.ready_after = now
                     g.ready_via = (fx.t_release and now >= fx.t_release) and 'callback_after_release' or 'callback_before_release'
                  end
               end
            end)
            return r
         end
         fx.shadowed[#fx.shadowed + 1] = 'sperf_v203_has_remaining_material'
         fx.predicate = 'sperf_v203_has_remaining_material'
      else
         fx.predicate = 'get_remaining_resource_cost'
      end
      -- the short-circuit read: currently_building() has no entity argument, so attribute it only while exactly one
      -- generation is inside start_thinking; otherwise count it as unattributed
      c.currently_building = function(self_)
         local r = B.currently_building(self_)
         pcall(function()
            local only, n = nil, 0
            for _, rec in pairs(fx.in_start_who) do only = rec; n = n + 1 end
            if n == 1 and only then only.cb_reads = only.cb_reads + 1; only.cb_at_start = r and 1 or 0
            else fx.cb_unattributed = (fx.cb_unattributed or 0) + 1 end
         end)
         return r
      end
      fx.shadowed[#fx.shadowed + 1] = 'currently_building'
      out.bound_class = tostring(C.name or '?')
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v679_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 9a76ebdc
