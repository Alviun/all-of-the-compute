--[[
   V-644 census cell (route aoc:drive_v644 via call_handlers/cell_dispatch_handler.lua, gated by mods.aoc.drive_rpc;
   harness only). Legs: census on (v644_census=true) and census off (positive control: the same searches and the same
   natural heal run without a wrapper).
     setup{dx,dz}  a disposable patient (parked on a Hold action, promoted to herbalist so its own AI carries
                   heal_self), eight disposable medicines of distinct URIs on the
                   ground next to it and in the real inventory (the healing tracker keys on-ground medicine by URI):
                   six quality-tiered medicines that heal health, fever_cordial (quality-tiered, cures only) and
                   antidote (no quality rows, cures only); every medicine is leased to the patient so restock
                   haulers leave it alone while the patient may still take it; health set to 30% of max, guts full
     search{reps}  the REAL FindHealingItem (through V517Fix's start_thinking when that is installed) driven with an ai
                   shell reps times, the patient as healer and target; per run the selection; census deltas
     natural       the Hold action is removed: from here the patient's own AI decides (rest_when_injured ->
                   rest_from_injuries -> heal_self -> pickup_healing_item -> find_healing_item); census snapshot
     state         census deltas since natural, fixture medicines consumed, patient health
     cleanup       releases the leases, destroys the remaining medicines and the patient
]]

local CELL = {}
local Point3 = _radiant.csg.Point3

local MEDICINES = {
   'stonehearth_ace:consumables:healing_tonic', 'stonehearth_ace:consumables:common_salve',
   'stonehearth_ace:consumables:rough_salve', 'stonehearth_ace:consumables:simple_compress',
   'stonehearth_ace:consumables:herbal_compress', 'stonehearth_ace:consumables:simple_ointment',
   'stonehearth_ace:consumables:fever_cordial', 'stonehearth_ace:consumables:antidote',
}
local HEALTH_FRACTION = 0.3
local HERBALIST = 'stonehearth:jobs:herbalist'

local function C()
   local m = require 'patches.v644_census'   -- not a tail call: env.lua resolves the requiring module from this frame
   return m
end

local fx = { meds = {} }

local Hold = radiant.class()
Hold.name = 'aoc v644 cell hold'
Hold.does = 'stonehearth:top'
Hold.args = {}
Hold.priority = 1
function Hold:start_thinking(ai, entity, args)
   ai:set_think_output()
end
function Hold:run(ai, entity, args)
   ai:suspend('aoc v644 cell hold')
end

local function _live()
   local ok, hl = pcall(radiant.mods.require, 'stonehearth_ace.ai.lib.healing_lib')
   return (ok and type(hl) == 'table' and rawget(hl, '_aoc_v644c') == true) and 1 or 0
end

local function _snap()
   if _live() ~= 1 then return nil end
   return C().snapshot()
end

local KEYS = { 'filter_n', 'filter_true', 'filter_us', 'filter_find_n', 'rate_n', 'rate_us', 'rate_find_n', 'checked',
               'candidates', 'selections', 'err', 'read_err' }
for _, k in ipairs(C().CALLERS) do
   for _, s in ipairs({ '_n', '_proj_n', '_us', '_proj_us' }) do KEYS[#KEYS + 1] = 'gcd_' .. k .. s end
end

local function _delta(out, a, b)
   if not (a and b) then
      out.census_n = 0
      return
   end
   out.census_n = 1
   for _, k in ipairs(KEYS) do out['d_' .. k] = (b[k] or 0) - (a[k] or 0) end
   out.clock_floor_us = b.clock_floor_us
   out.elapsed_us = b.elapsed_us
   out.elapsed_game = b.elapsed_game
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

local function _shell()
   local s = { outputs = 0 }
   function s:set_think_output(o) self.outputs = self.outputs + 1; self.last = o end
   function s:clear_think_output() end
   function s:abort(why) self.aborted = tostring(why) end
   return s
end

local function _health(e)
   local res = e and e:is_valid() and e:get_component('stonehearth:expendable_resources')
   return res and res:get_value('health') or -1
end

local function _consumed()
   local n = 0
   for _, m in ipairs(fx.meds) do
      if not m.entity:is_valid() then n = n + 1 end
   end
   return n
end

function CELL.setup(arg)
   local ok, r = pcall(function()
      local out = { census_live_n = _live() }
      assert(#fx.meds == 0 and fx.patient == nil, 'fixture already present')
      local inv = stonehearth.inventory:get_inventory('player_1')
      assert(inv, 'no player inventory')
      fx.inv = inv
      -- every URI resolves before the first world mutation
      for _, uri in ipairs(MEDICINES) do
         assert(radiant.resources.load_json(uri, true, false), 'unknown medicine uri ' .. uri)
      end
      local origin = _ground(_origin(), tonumber(arg and arg.dx) or 14, tonumber(arg and arg.dz) or -14)
      local pop = stonehearth.population:get_population('player_1')
      local patient = pop:create_new_citizen()
      fx.patient = patient
      radiant.terrain.place_entity(patient, _ground(origin, 0, 0))
      local aic = patient:get_component('stonehearth:ai')
      assert(aic, 'patient without ai')
      aic:add_custom_action(Hold)
      fx.parked = true
      -- heal_self and find_healing_item come only with stonehearth:ai_pack:healing (herbalist/cleric/grower); a worker
      -- rests in bed instead (first legs cells_fix_20261008_073606 / cells_control_20261008_074031: no natural search)
      local job = patient:get_component('stonehearth:job')
      job:promote_to(HERBALIST, { skip_visual_effects = true })
      out.patient_job = tostring(job:get_job_uri())
      out.patient_level = job and job:get_current_job_level() or -1
      local tracker = inv:add_item_tracker('stonehearth_ace:healing_item_tracker')
      fx.tracker = tracker
      for i, uri in ipairs(MEDICINES) do
         local e = radiant.entities.create_entity(uri, { owner = 'player_1' })
         radiant.terrain.place_entity(e, _ground(origin, 2 + (i - 1) % 4, 2 + math.floor((i - 1) / 4)))
         if not inv:contains_item(e) then inv:add_item(e) end
         local leased = stonehearth.ai:acquire_ai_lease(e, patient)
         fx.meds[#fx.meds + 1] = { uri = uri, entity = e, leased = leased }
      end
      local in_inv, leased, rows = 0, 0, 0
      for _, m in ipairs(fx.meds) do
         if inv:contains_item(m.entity) then in_inv = in_inv + 1 end
         if m.leased then leased = leased + 1 end
      end
      for _ in tracker:get_tracking_data():each() do rows = rows + 1 end
      out.meds_n, out.meds_in_inventory, out.meds_leased, out.tracker_rows = #fx.meds, in_inv, leased, rows
      local res = patient:get_component('stonehearth:expendable_resources')
      local max_health = res:get_max_value('health')
      res:set_value('health', math.floor(max_health * HEALTH_FRACTION))
      pcall(function() res:set_value('guts', res:get_max_value('guts')) end)
      out.health = res:get_value('health')
      out.health_max = max_health
      return out
   end)
   if not ok then return { ok = false, ok_n = 0, err = tostring(r) } end
   r.ok = true; r.ok_n = 1
   return r
end

function CELL.search(arg)
   local ok, r = pcall(function()
      local out = { census_live_n = _live() }
      local patient = fx.patient
      assert(patient and patient:is_valid() and fx.parked, 'parked patient missing')
      local reps = math.max(1, math.min(50, tonumber(arg and arg.reps) or 20))
      local F = radiant.mods.require('stonehearth_ace.ai.actions.health.find_healing_item_action')
      local fixture = {}
      for _, m in ipairs(fx.meds) do fixture[m.entity:get_id()] = m.uri end
      local a = _snap()
      local selected, ready, fixture_sel, uri = 0, 0, 0, ''
      local h0 = _health(patient)
      for _ = 1, reps do
         local s = _shell()
         local f = F()
         f:start_thinking(s, patient, { target = patient })
         if f._ready then ready = ready + 1 end
         local item = s.last and s.last.item
         if item then
            selected = selected + 1
            local id = item:get_id()
            if fixture[id] then fixture_sel = fixture_sel + 1 end
            uri = item:get_uri()
         end
         f:stop_thinking()
      end
      _delta(out, a, _snap())
      out.reps, out.ready_n, out.selected_n, out.fixture_selected_n, out.selected_uri = reps, ready, selected, fixture_sel, uri
      out.health_unchanged_n = (_health(patient) == h0) and 1 or 0
      out.consumed = _consumed()
      return out
   end)
   if not ok then return { ok = false, ok_n = 0, err = tostring(r) } end
   r.ok = true; r.ok_n = 1
   return r
end

function CELL.natural()
   local ok, r = pcall(function()
      local out = { census_live_n = _live() }
      local patient = fx.patient
      assert(patient and patient:is_valid() and fx.parked, 'parked patient missing')
      fx.natural0 = _snap()
      fx.health0 = _health(patient)
      fx.consumed0 = _consumed()
      patient:get_component('stonehearth:ai'):remove_custom_action(Hold)
      fx.parked = false
      out.health = fx.health0
      out.consumed = fx.consumed0
      return out
   end)
   if not ok then return { ok = false, ok_n = 0, err = tostring(r) } end
   r.ok = true; r.ok_n = 1
   return r
end

function CELL.state()
   local ok, r = pcall(function()
      local out = { census_live_n = _live() }
      assert(fx.patient and fx.consumed0, 'natural not started')
      _delta(out, fx.natural0, _snap())
      out.consumed = _consumed() - fx.consumed0
      out.health = _health(fx.patient)
      out.health_gain = out.health - fx.health0
      local gone = {}
      for _, m in ipairs(fx.meds) do
         if not m.entity:is_valid() then gone[#gone + 1] = m.uri:match('[^:]+$') end
      end
      out.consumed_uris = table.concat(gone, ',')
      return out
   end)
   if not ok then return { ok = false, ok_n = 0, err = tostring(r) } end
   r.ok = true; r.ok_n = 1
   return r
end

function CELL.cleanup()
   local out = { destroyed_n = 0, released_n = 0 }
   pcall(function()
      if fx.parked and fx.patient and fx.patient:is_valid() then
         fx.patient:get_component('stonehearth:ai'):remove_custom_action(Hold)
      end
   end)
   for _, m in ipairs(fx.meds) do
      local e = m.entity
      if e and e:is_valid() then
         if m.leased and fx.patient and fx.patient:is_valid() then
            if pcall(function() stonehearth.ai:release_ai_lease(e, fx.patient) end) then out.released_n = out.released_n + 1 end
         end
         pcall(function() if fx.inv and fx.inv:contains_item(e) then fx.inv:remove_item(e:get_id()) end end)
         if pcall(radiant.entities.destroy_entity, e) then out.destroyed_n = out.destroyed_n + 1 end
      end
   end
   if fx.patient and fx.patient:is_valid() then
      -- the herbalist took a town medic slot at its promotion (v517_cell cleanup pattern)
      pcall(function() stonehearth.town:get_town('player_1'):remove_medic(fx.patient) end)
      if pcall(radiant.entities.destroy_entity, fx.patient) then out.destroyed_n = out.destroyed_n + 1 end
   end
   local left = 0
   for _, m in ipairs(fx.meds) do if m.entity:is_valid() then left = left + 1 end end
   out.meds_left = left
   out.patient_left = (fx.patient and fx.patient:is_valid()) and 1 or 0
   fx = { meds = {} }
   out.ok = true; out.ok_n = 1
   return out
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v644_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 85520f6c
