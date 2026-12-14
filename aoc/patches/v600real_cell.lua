--[[
   V-600 real-consumer cell on demand (reached through patches/v600_cell.lua's drive for the real_* commands; route
   aoc:drive_v600, gated by mods.aoc.drive_rpc; harness only). G-932's next gate: the actual ranged AI/seek chain
   through a changed verdict to a shot, with a bounded real receipt and 0 errors.
   Carrier: a 16-block terrain pillar (radiant.terrain.add_cube with the ground's own block tag) next to the village,
   a disposable citizen promoted to archer with a real bow (range 30) standing on top, and a disposable hostile npc
   (add_player is_npc + set_amenity hostile) 12 blocks away at the base. h = 16 >= R/2 = 15: the shipped elevation
   guard refuses every location on the pillar (the archer never fires), the fix's formula allows it (adjusted range
   30*sqrt(1+32/30) ~ 43 >= 12): the archer shoots, the target loses health, the fix counts changed_allow with no
   cell flag (V600._cell_active stays false) -> one natural `V600 DELIVERED #1`.
   Control leg (v600_fix=false): a record-only observer around the PUBLIC CombatService:location_in_range counts
   calls with h >= R/2 that the shipped guard refused (the positive control); the target's health stays.
     real_setup    npc player + pillar + archer + target + observer
     real_state    product counters, observer, archer/target facts (health, primary target, positions)
     real_cleanup  archer/target destroyed, pillar subtracted, observer restored, npc player removed
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v600real_cell'))
local Point3 = _radiant.csg.Point3
local Cube3 = _radiant.csg.Cube3

local NPC = 'aoc_v600_npc'
local BOW = 'stonehearth:weapons:bow'
local ARCHER_JOB = 'stonehearth:jobs:archer'
local HEIGHT = 16

local fx = {}
local obs = { calls = 0, ranged_calls = 0, high_refused = 0, high_allowed = 0, max_h = -999, observer_err = 0 }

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

local function _counters(out)
   local V = require 'patches.v600_rangedheight'
   local c = type(V) == 'table' and V.counters or nil
   out.v600_module_n = c and 1 or 0
   if c then for k, v in pairs(c) do out['v600_' .. k] = v end end
   out.v600_cell_active_n = (type(V) == 'table' and V._cell_active) and 1 or 0
   for k, v in pairs(obs) do out['obs_' .. k] = v end
   if fx.base then
      out.d_changed_allow = (tonumber(out.v600_changed_allow) or 0) - fx.base.changed_allow
      out.d_changed_reject = (tonumber(out.v600_changed_reject) or 0) - fx.base.changed_reject
      out.d_seek_ranged = (tonumber(out.v600_seek_ranged) or 0) - fx.base.seek_ranged
      out.d_ranged = (tonumber(out.v600_ranged) or 0) - fx.base.ranged
   end
   if fx.hits then
      out.hits_by_archer = fx.hits.by_archer
      out.hits_by_others = fx.hits.by_others
      out.last_hit_attacker = fx.hits.last_attacker
      out.last_hit_damage = fx.hits.last_damage
   end
end

-- Record-only observer on the public predicate (the shipped body in the control leg; in the fix leg the ranged branch
-- goes to the fix's private predicate and only reach/default calls pass here).
local function _install_observer()
   assert(fx.orig_lir == nil, 'observer already installed')
   local CS = stonehearth.combat
   local orig = CS.location_in_range
   assert(type(orig) == 'function', 'location_in_range missing')
   fx.orig_lir = orig
   CS.location_in_range = function(self, attacker_location, target_location, range, ...)
      obs.calls = obs.calls + 1
      local r = orig(self, attacker_location, target_location, range, ...)
      local ok = pcall(function()
         if type(range) == 'number' and range > 5 and attacker_location and target_location then
            obs.ranged_calls = obs.ranged_calls + 1
            local h = attacker_location.y - target_location.y
            if h > obs.max_h then obs.max_h = h end
            if h >= 0.5 * range then
               if r then obs.high_allowed = obs.high_allowed + 1 else obs.high_refused = obs.high_refused + 1 end
            end
         end
      end)
      if not ok then obs.observer_err = obs.observer_err + 1 end
      return r
   end
end

local function _restore_observer(out)
   if fx.orig_lir then
      stonehearth.combat.location_in_range = fx.orig_lir
      out.observer_restored_n = (stonehearth.combat.location_in_range == fx.orig_lir) and 1 or 0
   else
      out.observer_restored_n = 1
   end
   fx.orig_lir = nil
end

local function _facts(out)
   local a, t = fx.archer, fx.target
   out.archer_valid_n = (a and a:is_valid()) and 1 or 0
   out.target_valid_n = (t and t:is_valid()) and 1 or 0
   if out.archer_valid_n == 1 then
      out.archer_id = a:get_id()
      out.archer_pos = tostring(radiant.entities.get_world_grid_location(a))
      out.archer_hp = radiant.entities.get_health(a) or -1
      local okj, job = pcall(function() return a:get_component('stonehearth:job'):get_job_uri() end)
      out.archer_job = okj and tostring(job) or '?'
      local okw, range = pcall(function()
         local ec = a:get_component('stonehearth:equipment')
         local w = ec and ec:get_item_in_slot('mainhand')
         local wd = w and radiant.entities.get_entity_data(w, 'stonehearth:combat:weapon_data')
         return wd and wd.range or -1
      end)
      out.archer_range = okw and tonumber(range) or -1
      local okp, pt = pcall(function() return stonehearth.combat:get_primary_target(a) end)
      out.archer_target_id = (okp and pt and pt:is_valid()) and pt:get_id() or 0
   end
   if out.target_valid_n == 1 then
      out.target_id = t:get_id()
      out.target_pos = tostring(radiant.entities.get_world_grid_location(t))
      out.target_hp = radiant.entities.get_health(t) or -1
   end
   if out.archer_valid_n == 1 and out.target_valid_n == 1 then
      local pa, pt = radiant.entities.get_world_grid_location(a), radiant.entities.get_world_grid_location(t)
      if pa and pt then
         out.h = pa.y - pt.y
         out.horizontal = Point3(pa.x, 0, pa.z):distance_to(Point3(pt.x, 0, pt.z))
      end
   end
end

function CELL.real_setup(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      assert(fx.archer == nil and fx.player == nil, 'carrier already armed; real_cleanup first')
      local pop1 = stonehearth.population:get_population('player_1')
      assert(pop1, 'no player_1 population')
      -- the pillar on the ground's own block kind
      local o = _origin()
      local px, pz = o.x + (tonumber(arg and arg.dx) or 14), o.z + (tonumber(arg and arg.dz) or 10)
      local base = _ground(px, pz)
      local tag = radiant.terrain.get_block_tag_at(Point3(base.x, base.y - 1, base.z))
      if not tag then tag = radiant.terrain.get_block_tag_from_kind('rock') end
      assert(tag, 'no terrain block tag for the pillar')
      fx.cube = Cube3(Point3(base.x - 1, base.y, base.z - 1), Point3(base.x + 2, base.y + HEIGHT, base.z + 2), tag)
      radiant.terrain.add_cube(fx.cube)
      local top = Point3(base.x, base.y + HEIGHT, base.z)
      out.pillar = tostring(fx.cube.min) .. '..' .. tostring(fx.cube.max) .. ' tag=' .. tostring(tag)
      -- the archer on top: a disposable citizen, promoted, with a real bow
      local archer = pop1:create_new_citizen()
      fx.archer = archer
      radiant.terrain.place_entity(archer, top)
      archer:add_component('stonehearth:job'):promote_to(ARCHER_JOB)
      local ec = archer:add_component('stonehearth:equipment')
      ec:equip_item(BOW)
      -- the hostile target at the base
      local kingdom = pop1:get_kingdom()
      assert(stonehearth.population:get_population(NPC) == nil, 'npc player already exists')
      stonehearth.player:add_player(NPC, kingdom, { is_npc = true })
      fx.player = true
      stonehearth.player:set_amenity(NPC, 'player_1', 'hostile')
      out.hostile_n = stonehearth.player:are_player_ids_hostile(NPC, 'player_1') and 1 or 0
      local pop = stonehearth.population:get_population(NPC)
      fx.pop = pop
      local target = pop:create_new_citizen()
      fx.target = target
      -- the hit ledger: every battery on the target, by attacker id (the shot must be THIS archer's)
      fx.hits = { by_archer = 0, by_others = 0, last_damage = 0, last_attacker = 0 }
      fx.battery_listener = radiant.events.listen(target, 'stonehearth:combat:battery', function(ctx)
         local a = ctx and ctx.attacker
         local aid = (a and a.get_id and a:is_valid()) and a:get_id() or 0
         if fx.archer and fx.archer:is_valid() and aid == fx.archer:get_id() then fx.hits.by_archer = fx.hits.by_archer + 1 else fx.hits.by_others = fx.hits.by_others + 1 end
         fx.hits.last_attacker = aid
         fx.hits.last_damage = tonumber(ctx and ctx.damage) or 0
      end)
      local tx, tz = base.x + (tonumber(arg and arg.tdx) or 12), base.z
      radiant.terrain.place_entity(target, _ground(tx, tz))
      _install_observer()
      out.observer_n = 1
      _facts(out)
      _counters(out)
      fx.base = { changed_allow = tonumber(out.v600_changed_allow) or 0, changed_reject = tonumber(out.v600_changed_reject) or 0, seek_ranged = tonumber(out.v600_seek_ranged) or 0, ranged = tonumber(out.v600_ranged) or 0 }
      out.elapsed = stonehearth.calendar:get_elapsed_time()
      log:always('V600REAL carrier: archer %d (%s, range %s) on the pillar at %s; hostile target %d at %s; h=%s horizontal=%s',
         archer:get_id(), out.archer_job, tostring(out.archer_range), tostring(top), target:get_id(), tostring(out.target_pos), tostring(out.h), tostring(out.horizontal))
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.real_state(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      _facts(out)
      _counters(out)
      out.elapsed = stonehearth.calendar:get_elapsed_time()
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.real_cleanup(arg)
   local out = { ok_n = 0, destroyed = 0 }
   pcall(function()
      _restore_observer(out)
      if fx.battery_listener then pcall(function() fx.battery_listener:destroy() end); fx.battery_listener = nil end
      for _, k in ipairs({ 'archer', 'target' }) do
         local e = fx[k]
         if e and e:is_valid() then
            pcall(radiant.entities.destroy_entity, e)
            if not e:is_valid() then out.destroyed = out.destroyed + 1 end
         end
      end
      if fx.cube then
         local okc = pcall(function() radiant.terrain.subtract_cube(fx.cube) end)
         out.pillar_removed_n = okc and 1 or 0
      end
      if fx.pop then
         pcall(function()
            for _, c in fx.pop:get_citizens():each() do
               if c and c:is_valid() then pcall(radiant.entities.destroy_entity, c) end
            end
         end)
      end
      if fx.player then
         pcall(function() stonehearth.player:remove_player(NPC) end)
         pcall(function() stonehearth.population:remove_population(NPC) end)
         out.player_removed_n = stonehearth.population:get_population(NPC) == nil and 1 or 0
      end
   end)
   fx = {}
   out.ok_n = 1
   return out
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v600real_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 5c884957
