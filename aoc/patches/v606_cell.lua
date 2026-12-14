--[[
   V-606 host cell on demand (route aoc:drive_v606 via call_handlers/cell_dispatch_handler.lua,
   gated by mods.aoc.drive_rpc; harness only). A disposable trapper is created, promoted and
   levelled to the Master Survivalist perk, given a stamina-tonic-shaped modifier
   (additive_guts_subtraction_modifier -2 through the real attribute modifier API), laid in a
   real comfy bed through the bed's mount component and knocked out through the REAL health
   path (expendable resource health set to 0 -> the incapacitation state machine's health
   handler -> normal -> recuperating). Fix leg: guts drop by exactly 1 (the ground branch's
   clamp) and the module counts one cell_corrected; control leg: the shipped closure ADDS 1
   guts. Three commands so the asynchronous transition can run between them:
     setup    creates citizen/bed/modifier, mounts, records guts_before, zeroes health
     result   reads guts_after, state, buffs and the module counters
     cleanup  dismounts, removes the modifier, destroys bed and citizen (owner-exact)
]]

local CELL = {}
local Point3 = _radiant.csg.Point3
local BED = 'stonehearth:furniture:comfy_bed'
local TRAPPER = 'stonehearth:jobs:trapper'
local PERK = 'trapper_master_survivalist'
local MODIFIER_ATTR = 'additive_guts_subtraction_modifier'

local fx = {}   -- the probe's own objects, destroyed by cleanup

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

local function _guts(e)
   return e:get_component('stonehearth:expendable_resources'):get_value('guts')
end

local function _state(e)
   local ic = e:get_component('stonehearth:incapacitation')
   local sm = ic and ic._sv and ic._sv.sm
   return (sm and sm.get_current_state and sm:get_current_state()) or 'n/a'
end

function CELL.setup(arg)
   local V = require 'patches.v606_gutsclamp'
   V._cell_active = true
   local ok, r = pcall(function()
      local out = {}
      local origin = _ground(_origin(), tonumber(arg and arg.dx) or 10, tonumber(arg and arg.dz) or -8)
      local pop = stonehearth.population:get_population('player_1')
      local cit = pop:create_new_citizen()
      fx.cit = cit
      radiant.terrain.place_entity(cit, origin)
      local job = cit:get_component('stonehearth:job')
      job:promote_to(TRAPPER, { skip_visual_effects = true })
      -- Level 4 carries the Master Survivalist perk; level_up runs the job class's own perk unlocks.
      for _ = 1, 3 do job:level_up(true) end
      out.job_level = job:get_current_job_level()
      out.perk_n = radiant.entities.has_job_perk(cit, PERK) and 1 or 0
      local attrs = cit:get_component('stonehearth:attributes')
      fx.modifier = attrs:modify_attribute(MODIFIER_ATTR, { add = -2 })
      out.modifier = attrs:get_attribute(MODIFIER_ATTR)
      local bed = radiant.entities.create_entity(BED, { owner = 'player_1' })
      fx.bed = bed
      radiant.terrain.place_entity(bed, _ground(origin, 2, 0), { force_iconic = false })
      local mount = bed:get_component('stonehearth:mount')
      assert(mount, 'bed has no mount component')
      out.can_mount_n = mount:can_mount(cit) and 1 or 0
      mount:mount(cit)
      out.mounted_n = (mount:get_user() == cit and radiant.entities.get_parent(cit) == bed) and 1 or 0
      -- Guts below the maximum first: a fresh citizen has full guts (24), where the shipped
      -- closure's +1 is clamped away and the recuperating state's guts handler sees 100 percent
      -- and returns the hearthling to normal at once (batch140/141 control legs: normal, 24, out
      -- of bed). At 20 both outcomes are visible: fix 19, shipped 21, both stay recuperating.
      local resources = cit:get_component('stonehearth:expendable_resources')
      resources:set_value('guts', 20)
      out.guts_before = _guts(cit)
      out.state_before = _state(cit)
      -- The real knockout path: health to zero -> resource event -> the incapacitation state
      -- machine's health handler. set_value queues the event asynchronously; the same event is
      -- also delivered synchronously here so the handler runs while the citizen is still mounted.
      -- The later async duplicate finds the machine in another state and is ignored by the
      -- per-state handler table. Guts are read right here, before the bed recovery regenerates.
      resources:set_value('health', 0)
      out.health_after_set = radiant.entities.get_health(cit)
      radiant.events.trigger(cit, 'stonehearth:expendable_resource_changed:health', { name = 'health', value = 0 })
      out.guts_after_trigger = _guts(cit)
      out.state_after_trigger = _state(cit)
      out.in_bed_after_trigger = (radiant.entities.get_parent(cit) == bed) and 1 or 0
      return out
   end)
   if not ok then return { ok = false, ok_n = 0, err = tostring(r) } end
   r.ok = true; r.ok_n = 1
   return r
end

function CELL.result()
   local V = require 'patches.v606_gutsclamp'
   local ok, r = pcall(function()
      local cit = fx.cit
      assert(cit and cit:is_valid(), 'no citizen from setup')
      local out = { guts_after = _guts(cit), state_after = _state(cit), health_now = radiant.entities.get_health(cit) }
      out.recuperating_n = radiant.entities.has_buff(cit, 'stonehearth:buffs:recuperating') and 1 or 0
      out.incapacitated_n = radiant.entities.has_buff(cit, 'stonehearth:buffs:incapacitated') and 1 or 0
      out.in_bed_n = (radiant.entities.get_parent(cit) == fx.bed) and 1 or 0
      out.guts_at_event = fx.guts_at_event or -1
      out.state_at_event = fx.state_at_event or 'none'
      return out
   end)
   if not ok then return { ok = false, ok_n = 0, err = tostring(r) } end
   local c = V.counters or {}
   r.ok = true; r.ok_n = 1
   r.attempts = c.attempts or 0; r.transitions = c.transitions or 0; r.corrected = c.corrected or 0; r.cell_corrected = c.cell_corrected or 0
   r.delivered = c.delivered or 0; r.certified = c.certified or 0; r.shape_skips = c.shape_skips or 0; r.fix_err = c.err or 0
   return r
end

function CELL.cleanup()
   local V = require 'patches.v606_gutsclamp'
   local out = { destroyed_n = 0 }
   pcall(function()
      if fx.bed and fx.bed:is_valid() then
         local mount = fx.bed:get_component('stonehearth:mount')
         if mount and mount:is_in_use() then mount:dismount() end
      end
   end)
   pcall(function() if fx.modifier then fx.modifier:destroy() end end)
   pcall(function() if fx.listener then fx.listener:destroy() end end)
   for _, k in ipairs({ 'bed', 'cit' }) do
      local e = fx[k]
      if e and e:is_valid() then
         local okd = pcall(radiant.entities.destroy_entity, e)
         if okd and not e:is_valid() then out.destroyed_n = out.destroyed_n + 1 else out['left_' .. k] = 1 end
      end
   end
   fx = {}
   V._cell_active = false
   out.ok = true; out.ok_n = 1
   return out
end

-- Natural delivery (G-963 shape; default composition, V606._cell_active stays false). The fixture is
-- the same Master Survivalist in a real comfy bed at guts 20, but the modifier comes from the real
-- stamina tonic buff (stonehearth:buffs:stamina_tonic, ACE's mixin: additive_guts_subtraction_modifier
-- -2) and the knockout is only `health = 0`: the expendable resource component's own async
-- resource-changed event reaches ACE's health handler (ace_incapacitation_component.lua:142-163),
-- which sends a mounted hearthling normal -> recuperating. No event is triggered by the cell. The
-- fixture citizen's free will is off before the knockout (the transition sets the same) so its AI
-- cannot leave the bed before that event arrives. `result` and `cleanup` are shared with the cell.
function CELL.deliver_setup(arg)
   local V = require 'patches.v606_gutsclamp'
   local ok, r = pcall(function()
      assert(V._cell_active ~= true, 'cell flag is up')
      local out = {}
      local c = V.counters or {}
      out.delivered_before, out.corrected_before, out.cell_corrected_before = c.delivered or 0, c.corrected or 0, c.cell_corrected or 0
      local origin = _ground(_origin(), tonumber(arg and arg.dx) or 10, tonumber(arg and arg.dz) or -8)
      local pop = stonehearth.population:get_population('player_1')
      local cit = pop:create_new_citizen()
      fx.cit = cit
      radiant.terrain.place_entity(cit, origin)
      local job = cit:get_component('stonehearth:job')
      job:promote_to(TRAPPER, { skip_visual_effects = true })
      for _ = 1, 3 do job:level_up(true) end
      out.job_level = job:get_current_job_level()
      out.perk_n = radiant.entities.has_job_perk(cit, PERK) and 1 or 0
      radiant.entities.add_buff(cit, 'stonehearth:buffs:stamina_tonic')
      out.tonic_n = radiant.entities.has_buff(cit, 'stonehearth:buffs:stamina_tonic') and 1 or 0
      out.modifier = cit:get_component('stonehearth:attributes'):get_attribute(MODIFIER_ATTR)
      local bed = radiant.entities.create_entity(BED, { owner = 'player_1' })
      fx.bed = bed
      radiant.terrain.place_entity(bed, _ground(origin, 2, 0), { force_iconic = false })
      local mount = bed:get_component('stonehearth:mount')
      assert(mount, 'bed has no mount component')
      out.can_mount_n = mount:can_mount(cit) and 1 or 0
      mount:mount(cit)
      cit:get_component('mob'):set_has_free_will(false)
      out.mounted_n = (mount:get_user() == cit and radiant.entities.get_parent(cit) == bed) and 1 or 0
      local resources = cit:get_component('stonehearth:expendable_resources')
      resources:set_value('guts', 20)
      out.guts_before = _guts(cit)
      out.state_before = _state(cit)
      -- Read-only: guts when the transition's own became_incapacitated event arrives (the harness
      -- clock runs an in-game hour every few real seconds, and recuperation changes guts hourly).
      fx.listener = radiant.events.listen(cit, 'stonehearth:entity:became_incapacitated', function()
         if fx.guts_at_event == nil and fx.cit and fx.cit:is_valid() then
            fx.guts_at_event = _guts(fx.cit)
            fx.state_at_event = _state(fx.cit)
         end
      end)
      resources:set_value('health', 0)
      out.health_after_set = radiant.entities.get_health(cit)
      out.state_right_after = _state(cit)
      out.cell_flag_n = V._cell_active and 1 or 0
      return out
   end)
   if not ok then return { ok = false, ok_n = 0, err = tostring(r) } end
   r.ok = true; r.ok_n = 1
   return r
end

function CELL.drive(cmd, arg)
   local fn = cmd and CELL[cmd]
   assert(cmd ~= 'drive' and type(fn) == 'function', 'unknown command')
   return fn(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file fbe22f76
