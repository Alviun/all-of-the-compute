--[[
   V-645 census cell (route aoc:drive_v645 via call_handlers/cell_dispatch_handler.lua, gated by mods.aoc.drive_rpc;
   harness only). Legs: census on (v645_census=true) and census off (positive control: the same lamp actions run).
     setup{dx,dz}  two disposable stonehearth:decoration:wooden_garden_lantern on the ground near the town origin;
                   lamp B is set to the 'manual' policy (its calendar alarms then re-run light_on/light_off with the
                   state it already has); every call inside setup is a cell call
     begin         natural window start: census snapshot and both clocks
     window        natural deltas since begin by origin/op/class (the two fixture lamps keep their real alarms), the
                   lamp population, wall time totals
     probe         on lamp A, all as cell calls: always_on, always_on again (expected noop), its running effect handle
                   stopped and cleared then _check_light (expected repair), never (expected change), never again
                   (expected noop); per step the census class and the lamp's own is_lit / effect presence
     cleanup       destroys both lamps
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v645_cell'))
local Point3 = _radiant.csg.Point3

local LAMP_URI = 'stonehearth:decoration:wooden_garden_lantern'

local function C()
   local m = require 'patches.v645_census'   -- not a tail call: env.lua resolves the requiring module from this frame
   return m
end

local fx = { lamps = {} }
local st = nil

local function _rt()
   local h = rawget(_G, '_host')
   return (h and h.get_realtime_us) and h:get_realtime_us() or 0
end

local function _now()
   local ok, v = pcall(function() return radiant.gamestate.now() end)
   return (ok and tonumber(v)) or -1
end

local function _live()
   local cls = C()._class
   return (cls and rawget(cls, '_aoc_v645c') == true) and 1 or 0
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

local function _lamp(i)
   local e = fx.lamps[i]
   assert(e and e:is_valid(), 'fixture lamp ' .. tostring(i) .. ' missing')
   local lc = e:get_component('stonehearth:lamp')
   assert(lc, 'fixture lamp ' .. tostring(i) .. ' has no stonehearth:lamp')
   return lc, e
end

local function _flat(out, prefix, c0, c1)
   for _, k in ipairs({ 'calls_on', 'calls_off', 'change', 'repair', 'noop', 'us_sum', 'us_noop_sum', 'events', 'marks',
                        'children_reached', 'noop_children_reached', 'deliveries', 'delivery_us', 'lamps_seen', 'origin_stale',
                        'read_err', 'err' }) do
      out[prefix .. k] = (c1[k] or 0) - (c0[k] or 0)
   end
end

local function _by_delta(by0, by1)
   local parts = {}
   local Cm = C()
   for _, o in ipairs(Cm.ORIGINS) do
      local t0, t1 = by0[o] or {}, by1[o] or {}
      local cell = {}
      for _, op in ipairs({ 'on', 'off' }) do
         for _, cl in ipairs(Cm.CLASSES) do
            local k = op .. ':' .. cl
            local d = (t1[k] or 0) - (t0[k] or 0)
            if d ~= 0 then cell[#cell + 1] = k .. '=' .. d end
         end
      end
      if #cell > 0 then parts[#parts + 1] = o .. '{' .. table.concat(cell, ',') .. ' us=' .. math.floor((t1.us or 0) - (t0.us or 0)) .. '}' end
   end
   return table.concat(parts, ' ')
end

local function _origin_count(by0, by1, origin)
   local n = 0
   local t0, t1 = by0[origin] or {}, by1[origin] or {}
   for _, op in ipairs({ 'on', 'off' }) do
      for _, cl in ipairs(C().CLASSES) do
         local k = op .. ':' .. cl
         n = n + (t1[k] or 0) - (t0[k] or 0)
      end
   end
   return n
end

function CELL.setup(arg)
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      assert(#fx.lamps == 0, 'fixture exists; cleanup first')
      out.census_live_n = _live()
      local o = _origin()
      local dx, dz = tonumber(arg and arg.dx) or 9, tonumber(arg and arg.dz) or -7
      local Cm = C()
      Cm._in_cell = true
      local okC, errC = pcall(function()
         for i = 1, 2 do
            local e = radiant.entities.create_entity(LAMP_URI, { owner = 'player_1' })
            fx.lamps[i] = e
            local at = radiant.terrain.get_point_on_terrain(Point3(o.x + dx + 2 * i, 0, o.z + dz))
            radiant.terrain.place_entity(e, at)
         end
         local lb = _lamp(2)
         lb:set_light_policy('manual')
      end)
      Cm._in_cell = false
      assert(okC, tostring(errC))
      local la = _lamp(1)
      local lb = _lamp(2)
      out.lamp_a = fx.lamps[1]:get_id()
      out.lamp_b = fx.lamps[2]:get_id()
      out.policy_a = tostring(la._sv.light_policy)
      out.policy_b = tostring(lb._sv.light_policy)
      out.alarms_b_n = (lb._sunrise_listener ~= nil and lb._sunset_listener ~= nil) and 1 or 0
      out.effect_name = tostring(la._sv.light_effect)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   log:always('V645CELL setup ok=%d live=%s lamps=%s,%s policies=%s,%s alarms_b=%s err=%s', out.ok_n, tostring(out.census_live_n), tostring(out.lamp_a),
      tostring(out.lamp_b), tostring(out.policy_a), tostring(out.policy_b), tostring(out.alarms_b_n), out.err)
   return out
end

-- Calendar seconds (gamestate ms / ticks_per_second) and the time of day, so the driver bounds its natural window by
-- actual calendar time (the lamp alarms sit at sunrise_start and sunset_end) and records the game speed / pause.
local function _cal()
   local ok, v = pcall(function() return stonehearth.calendar:get_elapsed_time() end)
   return (ok and tonumber(v)) or -1
end

local function _calendar(out)
   pcall(function()
      local d = stonehearth.calendar:get_time_and_date()
      out.cal_hour, out.cal_minute = d.hour, d.minute
      local ev = stonehearth.calendar:get_constants().event_times
      out.sunrise_start, out.sunset_end = ev.sunrise_start, ev.sunset_end
   end)
   pcall(function() out.game_speed = stonehearth.game_speed:get_game_speed() end)
end

function CELL.begin(arg)
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      out.census_live_n = _live()
      out.nonce = tostring(radiant.util.get_config('v645_nonce', 'none'))
      local c, by = C().snapshot()
      st = { c0 = c, by0 = by, tick0 = _now(), rt0 = _rt(), cal0 = _cal() }
      _calendar(out)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   log:always('V645CELL begin ok=%d live=%s nonce=%s err=%s', out.ok_n, tostring(out.census_live_n), tostring(out.nonce), out.err)
   return out
end

function CELL.window(arg)
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      assert(st ~= nil, 'no begin state')
      local c, by = C().snapshot()
      _flat(out, 'd_', st.c0, c)
      out.by_origin = _by_delta(st.by0, by)
      out.alarm_calls = _origin_count(st.by0, by, 'alarm_sunrise') + _origin_count(st.by0, by, 'alarm_sunset')
      out.parent_event_calls = _origin_count(st.by0, by, 'parent_event')
      out.policy_calls = _origin_count(st.by0, by, 'policy')
      out.direct_calls = _origin_count(st.by0, by, 'direct')
      out.cell_calls = _origin_count(st.by0, by, 'cell')
      local calls = out.d_calls_on + out.d_calls_off
      out.noop_permille = calls > 0 and math.floor(1000 * out.d_noop / calls) or -1
      out.us_mean = calls > 0 and math.floor(10 * out.d_us_sum / calls + 0.5) / 10 or -1
      local p = C().population()
      out.pop_seen, out.pop_live, out.pop_lit, out.pop_with_parent, out.pop_listening, out.pop_with_alarms = p.seen, p.live, p.lit, p.with_parent, p.listening, p.with_alarms
      local pol = {}
      for k, v in pairs(p.policies) do pol[#pol + 1] = k .. '=' .. v end
      table.sort(pol)
      out.pop_policies = table.concat(pol, ',')
      out.game_elapsed = _now() - st.tick0
      out.real_elapsed_ms = math.floor((_rt() - st.rt0) / 1000)
      local cal = _cal()
      out.cal_elapsed_s = (cal >= 0 and st.cal0 >= 0) and math.floor(cal - st.cal0) or -1
      _calendar(out)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   log:always('V645CELL window ok=%d calls=%s/%s change=%s repair=%s noop=%s alarm=%s parent=%s lamps=%s game=%s by=%s err=%s', out.ok_n,
      tostring(out.d_calls_on), tostring(out.d_calls_off), tostring(out.d_change), tostring(out.d_repair), tostring(out.d_noop), tostring(out.alarm_calls),
      tostring(out.parent_event_calls), tostring(out.pop_live), tostring(out.game_elapsed), tostring(out.by_origin), out.err)
   return out
end

-- One step under the cell flag; the class is the census's own row for this lamp (census leg only).
local function _step(out, tag, lc, e, fn)
   local Cm = C()
   local n0 = #Cm._rows
   local last0 = Cm._rows[n0]
   Cm._in_cell = true
   local ok, err = pcall(fn)
   Cm._in_cell = false
   assert(ok, tag .. ': ' .. tostring(err))
   local cls = '-'
   local last = Cm._rows[#Cm._rows]
   if last ~= nil and not rawequal(last, last0) and last.entity == e:get_id() then cls = last.op .. ':' .. last.class end
   out[tag .. '_class'] = cls
   out[tag .. '_lit_n'] = (lc._sv.is_lit == true) and 1 or 0
   out[tag .. '_fx_n'] = (lc._running_effect ~= nil) and 1 or 0
end

function CELL.probe(arg)
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      local lc, e = _lamp(1)
      out.census_live_n = _live()
      local c0 = C().snapshot()
      out.has_effect_n = lc._sv.light_effect and 1 or 0
      _step(out, 's1_always_on', lc, e, function() lc:set_light_policy('always_on') end)
      _step(out, 's2_always_on_again', lc, e, function() lc:set_light_policy('always_on') end)
      local fx0 = lc._running_effect
      _step(out, 's3_repair', lc, e, function()
         if lc._running_effect then
            lc._running_effect:stop()
            lc._running_effect = nil
         end
         lc:_check_light()
      end)
      out.s3_new_handle_n = (lc._running_effect ~= nil and not rawequal(lc._running_effect, fx0)) and 1 or 0
      _step(out, 's4_never', lc, e, function() lc:set_light_policy('never') end)
      _step(out, 's5_never_again', lc, e, function() lc:set_light_policy('never') end)
      local c1 = C().snapshot()
      _flat(out, 'd_', c0, c1)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   log:always('V645CELL probe ok=%d live=%s s1=%s s2=%s s3=%s s4=%s s5=%s noop=%s repair=%s change=%s err=%s', out.ok_n, tostring(out.census_live_n),
      tostring(out.s1_always_on_class), tostring(out.s2_always_on_again_class), tostring(out.s3_repair_class), tostring(out.s4_never_class),
      tostring(out.s5_never_again_class), tostring(out.d_noop), tostring(out.d_repair), tostring(out.d_change), out.err)
   return out
end

function CELL.cleanup(arg)
   local out = { ok_n = 0, cleanup_err = '', destroyed = 0, left = 0 }
   local ok, err = pcall(function()
      pcall(function() C()._in_cell = false end)
      for _, e in ipairs(fx.lamps) do
         if e and e:is_valid() then
            pcall(radiant.entities.destroy_entity, e)
            if e:is_valid() then out.left = out.left + 1 else out.destroyed = out.destroyed + 1 end
         end
      end
      fx.lamps = {}
      st = nil
   end)
   out.ok_n = ok and 1 or 0
   if not ok then out.cleanup_err = tostring(err) end
   log:always('V645CELL cleanup ok=%d destroyed=%d left=%d err=%s', out.ok_n, out.destroyed, out.left, out.cleanup_err)
   return out
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v645_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file c496c6a3
