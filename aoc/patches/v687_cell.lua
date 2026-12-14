--[[
   V-687 harness fixture (route aoc:drive_v687 via call_handlers/cell_dispatch_handler.lua, gated by mods.aoc.drive_rpc;
   harness only). The REAL AttackRanged class (ACE _shoot, stock _create_projectile) fires real arrows from a disposable
   placed rabbit at disposable rabbit targets (max_health 100000, speed 1); arrows, assaults, ends and batteries are
   counted at their live functions from setup to cleanup.
     preshot        target never placed (valid, no world location): fix = nothing created, no assault, no error
     normal/nstate  placed target 6 blocks away: impact, battery, assault ended, arrow gone after impact (both legs)
     flight/lstate  slow arrow at a placed target 10 blocks away; the target is removed from the world in the same
                    call, right after the shot started; two game loops later the arrow state is snapshotted and any
                    surviving arrow destroyed (bounds the stock control's per-loop error)
     postimpact     the target is destroyed only after its arrow impacted: no fix branch, the stock impact completes
     window         the target is removed from the world while its arrow is placed: fix = owned abort, arrow destroyed,
                    no assault
     cleanup        every entity the cell made is destroyed, every hook restored
   V-1535 (the live SiegeAttackRanged, ACE's _shoot, the stock _create_projectile; same counting hooks):
     siege          a siege shot at a target never placed: fix = nothing created, no assault, no error
     siegetimer/    a siege shot through the class's own _add_shoot_timer (the combat service's timer); the target
     siegetstate    leaves the world right after the timer is set; read after the timer fired
     siegehit/      a siege shot at a placed target 6 blocks away: impact, battery, assault ended (both legs)
     siegehstate
]]

local CELL = {}
local Point3 = _radiant.csg.Point3
local ARROW = 'stonehearth:weapons:arrow'
local GUST = 'stonehearth_ace:weapons:gust'   -- impact_fade_time 2 500 ms: it follows its target after the hit
local RABBIT = 'stonehearth:rabbit'
local fx = { made = {}, arrows = {}, cnt = nil, hooks = nil }

local function V()
   local m = require 'patches.v687_projectile_abort'   -- not a tail call: env.lua resolves the requiring module from this frame
   return m
end
local function AR()
   local m = radiant.mods.require('stonehearth.ai.actions.combat.attack_ranged_action')
   return m
end

local function _ground(x, z)
   local on
   pcall(function() on = radiant.terrain.get_point_on_terrain(Point3(x, 0, z)) end)
   assert(on, 'no terrain point at ' .. tostring(x) .. ',' .. tostring(z))
   return on
end

local function _rabbit(at)
   local e = radiant.entities.create_entity(RABBIT, { owner = 'animals' })
   local attrs = e:add_component('stonehearth:attributes')
   attrs:set_attribute('max_health', 100000)
   pcall(radiant.entities.set_health, e, 100000)
   attrs:set_attribute('speed', 1)
   fx.made[#fx.made + 1] = e
   if at then radiant.terrain.place_entity(e, at, { force_iconic = false }) end
   return e
end

local function _action()
   return setmetatable({ _attack_info = { projectile_speed = 30 }, _attacker_offset = Point3(0, 1, 0), _target_offset = Point3(0, 1, 0) },
      { __index = AR() })
end

local function _state(out)
   local c = fx.cnt
   out.created, out.begun, out.ended, out.battery = c.created, c.begun, c.ended, c.battery
   local k = V().counters
   out.preshot, out.create_aborts, out.flight_aborts, out.cell_events, out.delivered = k.preshot_skips, k.create_aborts, k.flight_aborts, k.cell_events, k.delivered
   out.fix_live_n = rawget(AR(), '_aoc_v687') == true and 1 or 0
end

function CELL.setup()
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      assert(fx.hooks == nil, 'already armed; cleanup first')
      local pop = stonehearth.population:get_population('player_1')
      local anchor
      for _, c in pop:get_citizens():each() do
         anchor = c and c:is_valid() and radiant.entities.get_world_grid_location(c)
         if anchor then break end
      end
      assert(anchor, 'no placed player_1 citizen')
      fx.base = Point3(anchor.x + 12, anchor.y, anchor.z + 12)
      fx.attacker = _rabbit(_ground(fx.base.x, fx.base.z))
      fx.cnt = { created = 0, begun = 0, ended = 0, battery = 0 }
      local E, CS = radiant.entities, stonehearth.combat
      local real_create = E.create_entity
      local real_begin, real_end, real_battery = CS.begin_assault, CS.end_assault, CS.battery
      fx.hooks = { create = real_create, begin = real_begin, ['end'] = real_end, battery = real_battery,
                   place = radiant.terrain.place_entity_at_exact_location }
      E.create_entity = function(uri, ...)
         local e = real_create(uri, ...)
         if uri == ARROW or uri == GUST then fx.cnt.created = fx.cnt.created + 1; fx.arrows[#fx.arrows + 1] = e end
         return e
      end
      rawset(CS, 'begin_assault', function(self, ...) fx.cnt.begun = fx.cnt.begun + 1; return real_begin(self, ...) end)
      rawset(CS, 'end_assault', function(self, ...) fx.cnt.ended = fx.cnt.ended + 1; return real_end(self, ...) end)
      rawset(CS, 'battery', function(self, ...) fx.cnt.battery = fx.cnt.battery + 1; return real_battery(self, ...) end)
      V()._cell_active = true
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.preshot()
   local out = { ok_n = 0 }
   local t = _rabbit(nil)
   local ok, err = pcall(function() return _action():_shoot(fx.attacker, t, {}) end)
   out.shot_ok_n = ok and 1 or 0
   out.shot_err = ok and '' or tostring(err)
   _state(out)
   out.ok_n = 1
   return out
end

function CELL.normal()
   local out = { ok_n = 0 }
   fx.normal_target = _rabbit(_ground(fx.base.x + 6, fx.base.z))
   local n0 = #fx.arrows
   local ok, err = pcall(function() return _action():_shoot(fx.attacker, fx.normal_target, {}) end)
   fx.normal_arrow = fx.arrows[n0 + 1]
   out.shot_ok_n = ok and 1 or 0
   out.shot_err = ok and '' or tostring(err)
   _state(out)
   out.ok_n = 1
   return out
end

function CELL.nstate()
   local out = { ok_n = 1 }
   out.arrow_valid_n = (fx.normal_arrow and fx.normal_arrow:is_valid()) and 1 or 0
   _state(out)
   return out
end

-- The loss happens in the same call, right after _shoot returned: the arrow has started and cannot have impacted (a
-- separate RPC arrived after the impact at harness speed, batch 2026-10-03 23:12). Slow arrow, 10 blocks.
function CELL.flight()
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      fx.flight_target = _rabbit(_ground(fx.base.x + 10, fx.base.z))
      local n0, e0 = #fx.arrows, fx.cnt.ended
      local inst = _action()
      inst._attack_info.projectile_speed = 5
      local sok, serr = pcall(function() return inst:_shoot(fx.attacker, fx.flight_target, {}) end)
      fx.flight_arrow = fx.arrows[n0 + 1]
      out.shot_ok_n = sok and 1 or 0
      out.shot_err = sok and '' or tostring(serr)
      out.arrow_valid_n = (fx.flight_arrow and fx.flight_arrow:is_valid()) and 1 or 0
      local pc = fx.flight_arrow and fx.flight_arrow:is_valid() and fx.flight_arrow:get_component('stonehearth:projectile')
      out.impacted_at_loss_n = (pc and pc._impacted) and 1 or 0
      radiant.terrain.remove_entity(fx.flight_target)
      out.target_in_world_n = radiant.entities.get_world_grid_location(fx.flight_target) and 1 or 0
      local loops = 0
      fx.lose_snapshot = nil
      fx.lose_trace = radiant.on_game_loop('aoc v687 cell loss watch', function()
         loops = loops + 1
         if loops < 2 then return end
         fx.lose_snapshot = { arrow_valid = (fx.flight_arrow and fx.flight_arrow:is_valid()) and 1 or 0, ended = fx.cnt.ended - e0 }
         if fx.flight_arrow and fx.flight_arrow:is_valid() then radiant.entities.destroy_entity(fx.flight_arrow) end
         fx.lose_trace:destroy()
         fx.lose_trace = nil
      end)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

-- Negative boundary: after the arrow impacted, the target is destroyed (invalid, the stock post-impact path keeps the
-- last location); the fix must not take its branch and the impact/fade completes the stock way.
function CELL.postimpact()
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      local t = _rabbit(_ground(fx.base.x + 3, fx.base.z))
      local n0, f0, b0 = #fx.arrows, V().counters.flight_aborts, fx.cnt.battery
      local sok, serr = pcall(function() return _action():_shoot(fx.attacker, t, {}) end)
      local arrow = fx.arrows[n0 + 1]
      out.shot_ok_n = sok and 1 or 0
      out.shot_err = sok and '' or tostring(serr)
      local stage, loops = 'wait_impact', 0
      fx.post_snapshot = nil
      fx.post_trace = radiant.on_game_loop('aoc v687 cell post-impact watch', function()
         loops = loops + 1
         local pc = arrow and arrow:is_valid() and arrow:get_component('stonehearth:projectile')
         if stage == 'wait_impact' then
            if pc and pc._impacted then
               stage = 'after'
               loops = 0
               if t:is_valid() then radiant.entities.destroy_entity(t) end
            elseif loops > 200 or not (arrow and arrow:is_valid()) then
               stage = 'after'   -- impacted and gone within one loop: the destroy below is still post-impact
               loops = 0
               if t:is_valid() then radiant.entities.destroy_entity(t) end
            end
            return
         end
         if loops < 10 then return end
         -- the target was destroyed at the impact loop, before the async impact event: damage is recorded, not judged
         fx.post_snapshot = { flight_delta = V().counters.flight_aborts - f0, battery_delta = fx.cnt.battery - b0,
                              arrow_valid = (arrow and arrow:is_valid()) and 1 or 0 }
         fx.post_trace:destroy()
         fx.post_trace = nil
      end)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

-- V-1408 (tools/cells/cr667.ps1): a real arrow at a real rabbit; at the hit the rabbit is taken out of the world but
-- stays valid, and the arrow fades for ten loops. The loop's own errors are counted by the cell from the log.
function CELL.afterhit()
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      local t = _rabbit(_ground(fx.base.x + 3, fx.base.z + 4))
      fx.after_target = t
      local n0, b0 = #fx.arrows, fx.cnt.battery
      local inst = _action()
      inst._projectile_uri = GUST
      local sok, serr = pcall(function() return inst:_shoot(fx.attacker, t, {}) end)
      local arrow = fx.arrows[n0 + 1]
      out.shot_ok_n = sok and 1 or 0
      out.shot_err = sok and '' or tostring(serr)
      out.uri = arrow and arrow:get_uri() or ''
      local stage, loops = 'wait_impact', 0
      fx.after_snapshot = nil
      local kept0 = V().counters.v1408_kept or 0
      fx.after_trace = radiant.on_game_loop('aoc v1408 cell after-hit watch', function()
         loops = loops + 1
         local pc = arrow and arrow:is_valid() and arrow:get_component('stonehearth:projectile')
         if stage == 'wait_impact' then
            if pc and pc._impacted then
               stage = 'after'
               loops = 0
               fx.after_removed = true
               radiant.terrain.remove_entity(t)
            elseif loops > 200 or not (arrow and arrow:is_valid()) then
               stage = 'missed'
            end
            if stage ~= 'missed' then return end
         end
         if stage == 'after' and loops < 60 and arrow and arrow:is_valid() then return end
         fx.after_snapshot = { stage = stage, loops = loops, battery_delta = fx.cnt.battery - b0, arrow_valid = (arrow and arrow:is_valid()) and 1 or 0,
                               target_valid = t:is_valid() and 1 or 0, target_in_world = radiant.entities.get_world_grid_location(t) and 1 or 0,
                               kept = (V().counters.v1408_kept or 0) - kept0 }
         fx.after_trace:destroy()
         fx.after_trace = nil
      end)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.astate()
   local out = { ok_n = 1 }
   local s = fx.after_snapshot
   out.snap_n = s and 1 or 0
   if s then
      out.stage, out.loops, out.battery_delta, out.arrow_valid, out.target_valid, out.target_in_world, out.kept =
         s.stage, s.loops, s.battery_delta, s.arrow_valid, s.target_valid, s.target_in_world, s.kept
   end
   out.v1408_on_n = (V().v1408_on and V().v1408_on()) and 1 or -1
   _state(out)
   return out
end

function CELL.pstate()
   local out = { ok_n = 1 }
   local s = fx.post_snapshot
   out.snap_n = s and 1 or 0
   out.flight_delta = s and s.flight_delta or -1
   out.battery_delta = s and s.battery_delta or -1
   out.arrow_valid = s and s.arrow_valid or -1
   _state(out)
   return out
end

function CELL.lstate()
   local out = { ok_n = 1 }
   local s = fx.lose_snapshot
   out.snap_n = s and 1 or 0
   out.arrow_valid_after_loss = s and s.arrow_valid or -1
   out.ended_after_loss = s and s.ended or -1
   _state(out)
   return out
end

function CELL.window()
   local out = { ok_n = 0 }
   local t = _rabbit(_ground(fx.base.x + 8, fx.base.z))
   local real_place = fx.hooks.place
   radiant.terrain.place_entity_at_exact_location = function(e, at, ...)
      local r = real_place(e, at, ...)
      if e:get_uri() == ARROW and t:is_valid() and radiant.entities.get_world_grid_location(t) then
         radiant.terrain.remove_entity(t)
      end
      return r
   end
   local n0, b0 = #fx.arrows, fx.cnt.begun
   local ok, err = pcall(function() return _action():_shoot(fx.attacker, t, {}) end)
   radiant.terrain.place_entity_at_exact_location = real_place
   local arrow = fx.arrows[n0 + 1]
   out.shot_ok_n = ok and 1 or 0
   out.shot_err = ok and '' or tostring(err)
   out.arrow_made_n = arrow and 1 or 0
   out.arrow_valid_n = (arrow and arrow:is_valid()) and 1 or 0
   out.begun_delta = fx.cnt.begun - b0
   _state(out)
   out.ok_n = 1
   return out
end

-- V-1535
local function SA()
   local m = radiant.mods.require('stonehearth.ai.actions.combat.siege_attack_ranged_action')
   return m
end
local SIEGE_WEAPON = { projectile_speed = 30, projectile_uri = ARROW }
local function _siege()
   return setmetatable({ _attack_info = {}, _attacker_offset = Point3(0, 1, 0), _target_offset = Point3(0, 1, 0),
                         _weapon_data = SIEGE_WEAPON, _shoot_timers = {} }, { __index = SA() })
end
local function _siege_state(out)
   local k = V().counters
   out.siege_shots, out.siege_skips, out.cell_events = k.siege_shots, k.siege_skips, k.cell_events
   out.v1535_delivered = k.v1535_delivered
   out.siege_live_n = rawget(SA(), '_aoc_v1535') == true and 1 or 0
end

function CELL.siege()
   local out = { ok_n = 0 }
   local t = _rabbit(nil)
   local c0, b0 = fx.cnt.created, fx.cnt.begun
   local n0 = #fx.arrows
   local ok, err = pcall(function() return _siege():_shoot(fx.attacker, t, SIEGE_WEAPON) end)
   local arrow = fx.arrows[n0 + 1]
   out.shot_ok_n = ok and 1 or 0
   out.shot_err = ok and '' or tostring(err)
   out.created_delta, out.begun_delta = fx.cnt.created - c0, fx.cnt.begun - b0
   out.arrow_valid_n = (arrow and arrow:is_valid()) and 1 or 0
   _siege_state(out)
   out.ok_n = 1
   return out
end

function CELL.siegetimer()
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      local t = _rabbit(_ground(fx.base.x + 8, fx.base.z))
      fx.siege_t0 = { created = fx.cnt.created, begun = fx.cnt.begun, arrows = #fx.arrows, skips = V().counters.siege_skips }
      local inst = _siege()
      inst:_add_shoot_timer(fx.attacker, t, 500)
      radiant.terrain.remove_entity(t)
      fx.siege_target = t
      out.timers_n = #inst._shoot_timers
      out.target_in_world_n = radiant.entities.get_world_grid_location(t) and 1 or 0
      out.target_valid_n = t:is_valid() and 1 or 0
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.siegetstate()
   local out = { ok_n = 1 }
   local z = fx.siege_t0 or {}
   local arrow = fx.arrows[(z.arrows or 0) + 1]
   out.created_delta = fx.cnt.created - (z.created or 0)
   out.begun_delta = fx.cnt.begun - (z.begun or 0)
   out.skips_delta = V().counters.siege_skips - (z.skips or 0)
   out.arrow_valid_n = (arrow and arrow:is_valid()) and 1 or 0
   out.target_valid_n = (fx.siege_target and fx.siege_target:is_valid()) and 1 or 0
   _siege_state(out)
   return out
end

function CELL.siegehit()
   local out = { ok_n = 0 }
   local t = _rabbit(_ground(fx.base.x + 6, fx.base.z))
   fx.siege_h0 = { created = fx.cnt.created, begun = fx.cnt.begun, ended = fx.cnt.ended, battery = fx.cnt.battery, arrows = #fx.arrows }
   local ok, err = pcall(function() return _siege():_shoot(fx.attacker, t, SIEGE_WEAPON) end)
   out.shot_ok_n = ok and 1 or 0
   out.shot_err = ok and '' or tostring(err)
   out.created_delta, out.begun_delta = fx.cnt.created - fx.siege_h0.created, fx.cnt.begun - fx.siege_h0.begun
   out.ok_n = 1
   return out
end

function CELL.siegehstate()
   local out = { ok_n = 1 }
   local z = fx.siege_h0 or {}
   local arrow = fx.arrows[(z.arrows or 0) + 1]
   out.ended_delta = fx.cnt.ended - (z.ended or 0)
   out.battery_delta = fx.cnt.battery - (z.battery or 0)
   out.arrow_valid_n = (arrow and arrow:is_valid()) and 1 or 0
   return out
end

function CELL.cleanup()
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      if fx.lose_trace then fx.lose_trace:destroy(); fx.lose_trace = nil end
      if fx.post_trace then fx.post_trace:destroy(); fx.post_trace = nil end
      if fx.after_trace then fx.after_trace:destroy(); fx.after_trace = nil end
      local h = fx.hooks
      if h then
         radiant.entities.create_entity = h.create
         radiant.terrain.place_entity_at_exact_location = h.place
         local CS = stonehearth.combat
         rawset(CS, 'begin_assault', nil); rawset(CS, 'end_assault', nil); rawset(CS, 'battery', nil)
         out.hooks_restored_n = (CS.begin_assault == h.begin and CS.end_assault == h['end'] and CS.battery == h.battery) and 1 or 0
      end
      local destroyed = 0
      for _, e in ipairs(fx.arrows) do if e:is_valid() then radiant.entities.destroy_entity(e); destroyed = destroyed + 1 end end
      out.orphan_arrows_destroyed = destroyed
      for _, e in ipairs(fx.made) do if e:is_valid() then radiant.entities.destroy_entity(e) end end
      V()._cell_active = false
      fx = { made = {}, arrows = {}, cnt = nil, hooks = nil }
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v687_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file d46b1546
