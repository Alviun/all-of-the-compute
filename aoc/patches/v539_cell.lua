--[[
   V-539 census cell (route aoc:drive_v539 via call_handlers/cell_dispatch_handler.lua, gated by mods.aoc.drive_rpc;
   harness only, server). Read-only measurement; both legs boot the same census (v539_census=true).
   Carriers: real stock hearth stumps (stonehearth:decoration:hearth:makers) whose ACE mixinto adds the
   stonehearth_ace:buffs:weather:warmth_source aura (target_any_player, no emit_if_enemies_nearby, pulse 20m, sensor
   'warmth' radius 12) through ACE's buffs component on create/activate; around each, disposable oak logs inside the
   sensor radius as guaranteed occupants (the stock body calls the target getter for every occupant before the type
   filter, so logs are eligible without receiving a buff). Natural aura controllers of the village are measured too.
     probe    census live, pins, composition (V-094 adapters), registry and counters, game speed
     setup    { carriers, logs, dx, dz, gap } verify every site (flat) first, then spawn; every carrier must carry the
              aura controller with the removable tuning; the census instruments and marks them as fixture
     begin    rescan (natural controllers too), counter snapshot, burst reset, real and game clocks
     window   deltas since begin: pulses, eligible / removable getter calls (natural and fixture), inclusive wall,
              per real second and per game second, the largest one-second burst, per-carrier pulses
     bench    { reps } stock scan vs gated scan on the live controllers (parity first, ABBAABBA), the fix dispatch
     cleanup  every controller uninstrumented owner-exactly, every fixture entity destroyed
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v539_cell'))
local CARRIER = 'stonehearth:decoration:hearth:makers'
local AURA_BUFF = 'stonehearth_ace:buffs:weather:warmth_source'
local LOG_URI = 'stonehearth:resources:wood:oak_log'
local RING = { { 2, 0 }, { -2, 0 }, { 0, 2 }, { 0, -2 }, { 2, 2 }, { -2, -2 }, { 2, -2 }, { -2, 2 } }

local fx = { entities = {}, carriers = {} }
local st = nil

local function C()
   local m = require 'patches.v539_census'   -- not a tail call: env.lua resolves the requiring module from this frame
   return m
end

local function _now_game()
   local ok, v = pcall(function() return stonehearth.calendar:get_elapsed_time() end)
   return (ok and tonumber(v)) or -1
end

local function _round(x, d) local m = 10 ^ (d or 1); return math.floor((tonumber(x) or 0) * m + 0.5) / m end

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
   pcall(function() on = radiant.terrain.get_point_on_terrain(_radiant.csg.Point3(x, 0, z)) end)
   assert(on, 'no terrain point at ' .. tostring(x) .. ',' .. tostring(z))
   return on
end

local function _copy(out, prefix, t)
   for k, v in pairs(t) do out[prefix .. k] = v end
end

function CELL.probe(arg)
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      local Cm = C()
      out.census_live_n = Cm.is_live() and 1 or 0
      local okA, why = pcall(Cm.admit)
      out.pins_n = okA and 1 or 0
      out.pins_err = okA and '' or tostring(why)
      out.v094_installed_n = 0
      pcall(function()
         local Buff = radiant.mods.require('stonehearth.components.buffs.buff')
         out.v094_installed_n = rawget(Buff, '_aoc_v094') == true and 1 or 0
      end)
      out.game_speed = -1
      pcall(function() out.game_speed = stonehearth.game_speed:get_game_speed() end)
      out.nonce = tostring(radiant.util.get_config('v539_nonce', 'none'))
      _copy(out, 'c_', Cm.snapshot())
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.setup(arg)
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      assert(#fx.entities == 0, 'fixture already armed; cleanup first')
      local Cm = C()
      assert(Cm.is_live(), 'census not live')
      local cls = Cm.admit()
      local n = math.max(1, math.min(6, tonumber(arg and arg.carriers) or 3))
      local k = math.max(0, math.min(#RING, tonumber(arg and arg.logs) or 6))
      local gap = tonumber(arg and arg.gap) or 30
      local o = _origin()
      local x0, z0 = o.x + (tonumber(arg and arg.dx) or -24), o.z + (tonumber(arg and arg.dz) or 24)
      -- every site first, before the first spawn: flat with its carrier
      local sites = {}
      for i = 1, n do
         local c = _ground(x0 + (i - 1) * gap, z0)
         local ring = {}
         for j = 1, k do
            local p = _ground(c.x + RING[j][1], c.z + RING[j][2])
            assert(p.y == c.y, 'log site ' .. j .. ' of carrier ' .. i .. ' not flat: ' .. tostring(p) .. ' vs ' .. tostring(c))
            ring[j] = p
         end
         sites[i] = { c = c, ring = ring }
      end
      local marked, tuned = 0, 0
      for i, s in ipairs(sites) do
         local e = radiant.entities.create_entity(CARRIER, { owner = 'player_1' })
         fx.entities[#fx.entities + 1] = e
         radiant.terrain.place_entity_at_exact_location(e, s.c)
         for _, p in ipairs(s.ring) do
            local l = radiant.entities.create_entity(LOG_URI, { owner = 'player_1' })
            fx.entities[#fx.entities + 1] = l
            radiant.terrain.place_entity_at_exact_location(l, p)
         end
         local found = nil
         for _, x in ipairs(Cm.aura_controllers_of(e)) do
            if x.uri == AURA_BUFF then found = x.sc end
         end
         assert(found, 'carrier ' .. i .. ' has no ' .. AURA_BUFF .. ' aura controller')
         if Cm._removable_tuning(found._tuning) then tuned = tuned + 1 end
         Cm.instrument(found, cls, AURA_BUFF)
         if Cm.mark_fixture(found) then marked = marked + 1 end
         fx.carriers[#fx.carriers + 1] = { e = e, sc = found }
      end
      out.carriers = #fx.carriers
      out.logs_per_carrier = k
      out.removable_tuning = tuned
      out.marked = marked
      out.entities = #fx.entities
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   log:always('V539CELL setup ok=%d carriers=%s marked=%s err=%s', out.ok_n, tostring(out.carriers), tostring(out.marked), out.err)
   return out
end

function CELL.begin(arg)
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      local Cm = C()
      out.added = Cm.scan()
      Cm.reset_burst()
      local s = Cm.snapshot()
      st = { c0 = s, rt0 = Cm._us(), g0 = _now_game(), per0 = {} }
      for _, x in ipairs(fx.carriers) do
         local r = Cm._reg[x.sc]
         st.per0[x.sc] = r and r.pulses or -1
      end
      out.reg_any, out.reg_other = s.reg_any, s.reg_other
      out.instrumented = s.instrumented
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   log:always('V539CELL begin ok=%d added=%s any=%s other=%s err=%s', out.ok_n, tostring(out.added), tostring(out.reg_any), tostring(out.reg_other), out.err)
   return out
end

function CELL.window(arg)
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      assert(st ~= nil, 'no begin state')
      local Cm = C()
      local s = Cm.snapshot()
      for _, k in ipairs({ 'pulses_any', 'pulses_other', 'early', 'no_sensor', 'occupants', 'eligible_any', 'eligible_other', 'removable',
                           'wall_us_any', 'wall_us_other', 'fixture_pulses', 'fixture_removable', 'pulse_err', 'count_err', 'err',
                           'instrumented', 'foreign', 'conflicts' }) do
         out['d_' .. k] = (s[k] or 0) - (st.c0[k] or 0)
      end
      out.burst_max = s.burst_max
      out.burst_max_pulses = s.burst_max_pulses
      out.wall_us_max = s.wall_us_max
      out.real_ms = math.floor((Cm._us() - st.rt0) / 1000)
      out.game_s = _round(_now_game() - st.g0, 1)
      local real_s = out.real_ms / 1000
      out.game_s_per_real_s = real_s > 0 and _round(out.game_s / real_s, 1) or -1
      out.natural_pulses_any = out.d_pulses_any - out.d_fixture_pulses
      out.natural_removable = out.d_removable - out.d_fixture_removable
      out.removable_per_real_s = real_s > 0 and _round(out.d_removable / real_s, 2) or -1
      out.natural_removable_per_real_s = real_s > 0 and _round(out.natural_removable / real_s, 2) or -1
      out.pulses_any_per_real_s = real_s > 0 and _round(out.d_pulses_any / real_s, 2) or -1
      out.removable_per_game_hour = out.game_s > 0 and _round(out.d_removable * 3600 / out.game_s, 1) or -1
      out.natural_removable_per_game_hour = out.game_s > 0 and _round(out.natural_removable * 3600 / out.game_s, 1) or -1
      out.wall_us_per_any_pulse = out.d_pulses_any > 0 and _round(out.d_wall_us_any / out.d_pulses_any, 1) or -1
      local per, pulsed = {}, 0
      for i, x in ipairs(fx.carriers) do
         local r = Cm._reg[x.sc]
         local d = r and (r.pulses - (st.per0[x.sc] or 0)) or -1
         if d >= 1 then pulsed = pulsed + 1 end
         per[i] = tostring(d) .. '/' .. tostring(r and r.removable or -1)
      end
      out.carriers_pulsed = pulsed
      out.per_carrier = table.concat(per, ' ')
      out.reg_any, out.reg_other = s.reg_any, s.reg_other
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   log:always('V539CELL window ok=%d pulses_any=%s removable=%s real_ms=%s burst=%s err=%s', out.ok_n, tostring(out.d_pulses_any),
      tostring(out.d_removable), tostring(out.real_ms), tostring(out.burst_max), out.err)
   return out
end

function CELL.bench(arg)
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      local r = C().bench({ reps = arg and arg.reps, order = arg and arg.order, max = arg and arg.max })
      for k, v in pairs(r) do out[k] = v end
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   log:always('V539CELL bench ok=%d controllers=%s mismatches=%s delta_ns=%s a_ns=%s dispatch_ns=%s err=%s', out.ok_n, tostring(out.controllers),
      tostring(out.mismatches), tostring(out.delta_ns_per_occupant), tostring(out.a_ns_per_occupant), tostring(out.dispatch_ns), out.err)
   return out
end

function CELL.cleanup(arg)
   local out = { ok_n = 0, err = '', uninstrumented = 0, destroyed = 0, left = 0, reg_left = 0 }
   local ok, err = pcall(function()
      local Cm = C()
      out.uninstrumented = Cm.uninstrument_all()
      for sc in pairs(Cm._reg) do out.reg_left = out.reg_left + 1 end
      for _, e in ipairs(fx.entities) do
         if e:is_valid() then
            radiant.entities.destroy_entity(e)
            out.destroyed = out.destroyed + 1
            if e:is_valid() then out.left = out.left + 1 end
         end
      end
      out.conflicts = Cm.counters.conflicts
   end)
   if not ok then out.err = tostring(err) end
   fx = { entities = {}, carriers = {} }
   st = nil
   out.ok_n = ok and 1 or 0
   log:always('V539CELL cleanup ok=%d uninstrumented=%d destroyed=%d left=%d err=%s', out.ok_n, out.uninstrumented, out.destroyed, out.left, out.err)
   return out
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v539_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 5391abdc
