--[[
   V-094 native timer API certification cell (route aoc:drive_v094 via call_handlers/cell_dispatch_handler.lua,
   gated by mods.aoc.drive_rpc; harness only, no product patch, no receipt). The P578 candidate contract for the
   buff-script restore seam is NATIVE_TIMER_API_BLOCKED: Calendar:set_interval (calendar_service.lua:284/379-408)
   hands the interval to TimeTracker:set_timer, which constructs the C++ NonPersistentTimer for non-persistent
   timers (time_tracker_controller.lua:158-163); only the Lua TimerController (timer_controller.lua) is known to
   expose get_duration/set_duration/fire/reset. This cell binds, on the live object returned to a real caller:
     probe    one real calendar interval (default 10 game minutes) + one control interval; the returned object's
              type/class text, which of the TimerController methods it answers, its first deadline before and
              after a set_duration call (when the setter exists), and the trail row
     result   fire counts and the game-time offsets of the first fires (advance-before-pulse order: does the
              first deadline stay, does the new period apply from the second fire)
     cleanup  destroys both timers and reports whether is_active reflects it
   The verdict is taken by the driver from the numbers; a missing setter is a valid terminal result.
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v094_cell'))

local METHODS = { 'set_duration', 'get_duration', 'get_expire_time', 'is_active', 'is_repeating', 'fire', 'reset',
                  'bind', 'destroy', 'get_reason' }

local fx = { probe = nil, control = nil, created_at = nil, dur = nil, fires = {}, control_fires = {} }

local function _class_text(t)
   local s = ''
   pcall(function() s = tostring(t) end)
   s = tostring(s):gsub('[%c]', ' ')
   if #s > 60 then s = s:sub(1, 60) end
   return s
end

local function _has(t, name)
   local ok, kind = pcall(function() return type(t[name]) end)
   return ok and kind == 'function'
end

local function _call(t, name, ...)
   local args = { ... }
   local ok, r = pcall(function() return t[name](t, unpack(args)) end)
   if ok then return true, r end
   return false, tostring(r)
end

local function _now()
   return stonehearth.calendar:get_elapsed_time()
end

function CELL.probe(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      assert(fx.probe == nil, 'probe already armed; cleanup first')
      local dur = tonumber(arg and arg.dur) or 600   -- game seconds (10 game minutes)
      local factor = tonumber(arg and arg.factor) or 3
      fx.dur = dur
      fx.fires = {}
      fx.control_fires = {}
      fx.created_at = _now()
      fx.probe = stonehearth.calendar:set_interval('aoc v094 probe', dur, function()
         fx.fires[#fx.fires + 1] = _now() - fx.created_at
      end)
      fx.control = stonehearth.calendar:set_interval('aoc v094 control', dur, function()
         fx.control_fires[#fx.control_fires + 1] = _now() - fx.created_at
      end)
      local t = fx.probe
      out.timer_type = type(t)
      out.class_text = _class_text(t)
      out.created_at = fx.created_at
      out.dur = dur
      for _, m in ipairs(METHODS) do
         out['has_' .. m] = _has(t, m)
      end
      if out.has_get_expire_time then
         local okE, e = _call(t, 'get_expire_time')
         out.expire_before = okE and tonumber(e) or -1
         out.expire_before_err = okE and '' or tostring(e)
      end
      if out.has_get_duration then
         local okD, d = _call(t, 'get_duration')
         out.duration_before = okD and tonumber(d) or -1
      end
      if out.has_set_duration then
         local okS, e = _call(t, 'set_duration', dur * factor)
         out.set_duration_ok = okS
         out.set_duration_err = okS and '' or tostring(e)
         if out.has_get_expire_time then
            local okE, e2 = _call(t, 'get_expire_time')
            out.expire_after_set = okE and tonumber(e2) or -1
         end
         if out.has_get_duration then
            local okD, d2 = _call(t, 'get_duration')
            out.duration_after_set = okD and tonumber(d2) or -1
         end
      else
         out.set_duration_ok = false
         out.set_duration_err = 'no setter on the live object'
      end
      out.is_active_before = out.has_is_active and select(2, _call(t, 'is_active')) == true or false
      log:always('V094CELL probe type=%s class=%s setter=%s expire_before=%s expire_after_set=%s dur=%d',
         out.timer_type, out.class_text, tostring(out.has_set_duration), tostring(out.expire_before),
         tostring(out.expire_after_set), dur)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.result(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      assert(fx.probe ~= nil, 'probe not armed')
      out.elapsed = _now() - fx.created_at
      out.dur = fx.dur
      out.fires = #fx.fires
      out.control_fires = #fx.control_fires
      local function offsets(list)
         local s = {}
         for i = 1, math.min(#list, 6) do s[#s + 1] = string.format('%.0f', list[i]) end
         return table.concat(s, ',')
      end
      out.fire_offsets = offsets(fx.fires)
      out.control_offsets = offsets(fx.control_fires)
      out.first_fire = fx.fires[1] or -1
      out.second_fire = fx.fires[2] or -1
      out.control_first_fire = fx.control_fires[1] or -1
      if _has(fx.probe, 'get_expire_time') then
         local okE, e = _call(fx.probe, 'get_expire_time')
         out.expire_now = okE and tonumber(e) or -1
      end
      out.is_active_now = _has(fx.probe, 'is_active') and select(2, _call(fx.probe, 'is_active')) == true or false
      log:always('V094CELL result elapsed=%.0f fires=%d offsets=%s control=%d control_offsets=%s',
         out.elapsed, out.fires, out.fire_offsets, out.control_fires, out.control_offsets)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.cleanup(arg)
   local out = { ok_n = 0, destroyed_n = 0 }
   local ok, err = pcall(function()
      for _, k in ipairs({ 'probe', 'control' }) do
         local t = fx[k]
         if t ~= nil then
            local okD = _call(t, 'destroy')
            if okD then out.destroyed_n = out.destroyed_n + 1 end
            out['active_after_' .. k] = _has(t, 'is_active') and select(2, _call(t, 'is_active')) == true or false
            fx[k] = nil
         end
      end
      fx.fires = {}
      fx.control_fires = {}
      fx.created_at = nil
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

-- probe3 (G-931 p8): bind the advance-before-callback order on the LIVE NonPersistentTimer -- inside the interval
-- callback, does get_expire_time() already hold the NEXT deadline (advance before the callback, as the Lua
-- TimerController:fire does at timer_controller.lua:67-68) or still the current one (advance after)? Each fire
-- records now, get_expire_time() read INSIDE the callback and the same read right after the callback returned
-- (from a one-shot on_game_loop_once). Cleanup destroys the interval.
local p3 = { timer = nil, created_at = nil, dur = nil, fires = {} }

function CELL.probe3(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      assert(p3.timer == nil, 'probe3 already armed; cleanup3 first')
      local dur = tonumber(arg and arg.dur) or 300
      p3.dur = dur
      p3.fires = {}
      p3.created_at = _now()
      p3.timer = stonehearth.calendar:set_interval('aoc v094 probe3', dur, function()
         local t = p3.timer
         local rec = { at = _now() - p3.created_at, expire_in_cb = -1, expire_after_cb = -1 }
         pcall(function() rec.expire_in_cb = tonumber(t:get_expire_time()) or -1 end)
         p3.fires[#p3.fires + 1] = rec
         pcall(function()
            radiant.on_game_loop_once('aoc v094 probe3 after', function()
               pcall(function() rec.expire_after_cb = tonumber(t:get_expire_time()) or -1 end)
            end)
         end)
      end)
      out.timer_type = type(p3.timer)
      out.created_at = p3.created_at
      out.dur = dur
      local okE, e = _call(p3.timer, 'get_expire_time')
      out.expire_at_arm = okE and tonumber(e) or -1
      log:always('V094CELL probe3 armed dur=%d expire_at_arm=%s', dur, tostring(out.expire_at_arm))
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.result3(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      assert(p3.timer ~= nil, 'probe3 not armed')
      out.elapsed = _now() - p3.created_at
      out.dur = p3.dur
      out.created_at = p3.created_at
      out.fires = #p3.fires
      local s = {}
      for i = 1, math.min(#p3.fires, 5) do
         local r = p3.fires[i]
         s[#s + 1] = string.format('%.0f:%s/%s', r.at, tostring(r.expire_in_cb), tostring(r.expire_after_cb))
      end
      out.fire_rows = table.concat(s, ' ')   -- at:expire_in_cb/expire_after_cb (absolute game seconds)
      if p3.fires[1] then
         local r = p3.fires[1]
         local abs_now_at_fire = p3.created_at + r.at
         out.first_at = r.at
         out.first_expire_in_cb = r.expire_in_cb
         out.first_expire_after_cb = r.expire_after_cb
         -- advanced before the callback: the value read inside the callback is already beyond the fire time
         out.first_advanced_before_cb = (r.expire_in_cb > abs_now_at_fire)
         out.first_advanced_after_only = (r.expire_in_cb <= abs_now_at_fire and r.expire_after_cb > abs_now_at_fire)
      end
      log:always('V094CELL result3 fires=%d rows=%s', out.fires, out.fire_rows)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.cleanup3(arg)
   local out = { ok_n = 0, destroyed_n = 0 }
   local ok, err = pcall(function()
      if p3.timer ~= nil then
         local okD = _call(p3.timer, 'destroy')
         if okD then out.destroyed_n = 1 end
         out.active_after = _has(p3.timer, 'is_active') and select(2, _call(p3.timer, 'is_active')) == true or false
         p3.timer = nil
      end
      p3.fires = {}
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

--[[
   Carrier block (P578 NATIVE EXTERNAL BOUNDARY, G-931 p8): six REAL buffs -- one per admitted script -- on a
   disposable citizen in the village boot: minor_poison (periodic_health, pulse 30m, duration 8h+8h),
   lonely_increase (periodic_attribute, randomized pulse 2h+45m), the cleric minor debuff aura (aura, pulse 20m),
   fast/vigil/poultry day. carrier_setup adds them and reads each buff's record and live timer; carrier_pause
   freezes the sim so the values read by carrier_state are the values the explicit save writes; after the load
   (tools/cells/v094load.ps1) carrier_find reads the same buffs, records, live deadlines, HP/calories/sleepiness
   and the poyo count again. Nothing here drives the product: the fix's restore path runs on the engine's own load.
]]
local CARRIERS = {
   { key = 'health', uri = 'stonehearth_ace:buffs:poison:minor_poison', timer = '_pulse_listener' },   -- 8h+8h: outlives the harness clock (batch189: hailstorm's 20m expired within seconds)
   { key = 'attribute', uri = 'stonehearth:buffs:lonely_increase', timer = '_pulse_listener' },
   { key = 'aura', uri = 'stonehearth_ace:buffs:cleric:minor_debuff_aura', timer = '_pulse_listener' },
   { key = 'fast', uri = 'stonehearth:buffs:deity_town_bonus:fast_day', timer = '_hunger_reset_interval' },
   { key = 'vigil', uri = 'stonehearth:buffs:deity_town_bonus:vigil_day', timer = '_sleepiness_reset_interval' },
   { key = 'poultry', uri = 'stonehearth:buffs:deity_town_bonus:poultry_day', timer = '_poyo_spawn_interval' },
}
local POYO = 'stonehearth:poyo:poultry_day'
local cr = {}

local function _cr_origin()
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

local function _cr_ground(o, dx, dz)
   local Point3 = _radiant.csg.Point3
   local p = Point3(o.x + dx, o.y, o.z + dz)
   local on
   pcall(function() on = radiant.terrain.get_point_on_terrain(p) end)
   return on or p
end

local function _buff_of(cit, uri)
   local bc = cit and cit:is_valid() and cit:get_component('stonehearth:buffs')
   local buffs = bc and bc:get_buffs() or nil
   return buffs and buffs[uri] or nil
end

local function _buff_facts(out, cit, c)
   local p = c.key
   local b = _buff_of(cit, c.uri)
   if not b then
      out[p .. '_present_n'] = 0
      return
   end
   out[p .. '_present_n'] = 1
   local rec = b._sv and b._sv._aoc_v094
   out[p .. '_rec_n'] = rec and 1 or 0
   if rec then
      out[p .. '_rec_dur'] = rec.dur
      out[p .. '_rec_exp'] = rec.exp
      out[p .. '_rec_incap'] = rec.incap or -1
      out[p .. '_rec_sig'] = tostring(rec.sig)
   end
   local sc = b._script_controller
   local t = sc and sc[c.timer] or nil
   out[p .. '_timer_n'] = t and 1 or 0
   if t then
      local okE, e = pcall(function() return t:get_expire_time() end)
      local okD, d = pcall(function() return t:get_duration() end)
      out[p .. '_timer_exp'] = okE and tonumber(e) or -1
      out[p .. '_timer_dur'] = okD and tonumber(d) or -1
   end
   out[p .. '_adapter_n'] = (sc and sc._aoc_v094_state) and 1 or 0
   if sc and sc._incapacitations ~= nil then out[p .. '_incap'] = sc._incapacitations end
end

local function _cit_facts(out, cit)
   if not (cit and cit:is_valid()) then
      out.cit_valid_n = 0
      return
   end
   out.cit_valid_n = 1
   out.cit_id = cit:get_id()
   local res = cit:get_component('stonehearth:expendable_resources')
   out.hp = res and res:get_value('health') or -1
   out.hp_max = res and res:get_max_value('health') or -1
   out.calories = res and res:get_value('calories') or -1
   out.sleepiness = res and res:get_value('sleepiness') or -1
   out.social = res and res:get_value('social_satisfaction') or -1
   for _, c in ipairs(CARRIERS) do _buff_facts(out, cit, c) end
end

local function _poyo_count()
   local n = 0
   pcall(function()
      local Point3, Cube3 = _radiant.csg.Point3, _radiant.csg.Cube3
      local b = stonehearth.terrain:get_territory('player_1'):get_region():get_bounds()
      local cube = Cube3(Point3(b.min.x - 8, -200, b.min.y - 8), Point3(b.max.x + 8, 400, b.max.y + 8))
      for _, e in pairs(radiant.terrain.get_entities_in_cube(cube)) do
         if e:is_valid() and e:get_uri() == POYO then n = n + 1 end
      end
   end)
   return n
end

local function _v094_counters(out)
   local V = require 'patches.v094_buffrestore'
   local c = type(V) == 'table' and V.counters or nil
   if not c then
      out.v094_module_n = 0
      return
   end
   out.v094_module_n = 1
   for _, k in ipairs({ 'admitted', 'fresh', 'legacy', 'restored', 'cell_restored', 'invalid_record', 'drift_legacy',
                        'no_timer', 'pulses', 'journal_writes', 'journal_err', 'stale_callbacks', 'foreign_class',
                        'api_unproven', 'unadmitted', 'delivered', 'delegated_mp' }) do
      out['v094_' .. k] = c[k]
   end
end

local function _set_speed(speed)
   local ok, err = pcall(function() stonehearth.game_speed:set_game_speed(speed, true) end)
   if not ok then log:always('V094CELL set_game_speed(%s) failed: %s', tostring(speed), tostring(err)) end
   return ok
end

function CELL.carrier_setup(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      assert(cr.cit == nil, 'carrier fixture already armed; carrier_cleanup first')
      local origin = _cr_ground(_cr_origin(), tonumber(arg and arg.dx) or 12, tonumber(arg and arg.dz) or 10)
      local pop = stonehearth.population:get_population('player_1')
      local cit = pop:create_new_citizen()
      cr.cit = cit
      radiant.terrain.place_entity(cit, origin)
      out.added = 0
      out.add_failed = ''
      for _, c in ipairs(CARRIERS) do
         local okA, b = pcall(radiant.entities.add_buff, cit, c.uri)
         if okA and b then out.added = out.added + 1 else out.add_failed = out.add_failed .. c.key .. ' ' end
      end
      out.elapsed = _now()
      out.poyos = _poyo_count()
      _cit_facts(out, cit)
      _v094_counters(out)
      log:always('V094CELL carrier setup citizen %d buffs added=%d hp=%s', cit:get_id(), out.added, tostring(out.hp))
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.carrier_pause(arg)
   local out = { ok_n = 0 }
   pcall(function() cr.speed0 = stonehearth.game_speed:get_game_speed() end)
   out.paused_n = _set_speed(0) and 1 or 0
   out.elapsed = _now()
   out.ok_n = 1
   return out
end

-- Effect-state baselines set while PAUSED right before the save (the day scripts reset them at every pulse): the
-- shipped restore replays the immediate pulses on the load (vigil -> sleepiness 0, fast -> calories max), the
-- tracked restore leaves them where the save put them.
function CELL.carrier_baseline(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      assert(cr.cit and cr.cit:is_valid(), 'no carrier citizen')
      radiant.entities.set_resource(cr.cit, 'calories', tonumber(arg and arg.calories) or 50)
      radiant.entities.set_resource(cr.cit, 'sleepiness', tonumber(arg and arg.sleepiness) or 50)
      _cit_facts(out, cr.cit)
      out.poyos = _poyo_count()
      out.elapsed = _now()
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.carrier_resume(arg)
   local out = { ok_n = 0 }
   out.resumed_n = _set_speed(cr.speed0 or 1) and 1 or 0
   out.elapsed = _now()
   out.ok_n = 1
   return out
end

function CELL.carrier_state(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      out.elapsed = _now()
      out.poyos = _poyo_count()
      _cit_facts(out, cr.cit)
      _v094_counters(out)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

-- After the load: the same citizen by id, the same buffs, their records and live deadlines.
function CELL.carrier_find(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      local id = tonumber(arg and arg.id)
      assert(id, 'no citizen id')
      local cit = radiant.entities.get_entity(id)
      cr.cit = cit
      out.elapsed = _now()
      out.poyos = _poyo_count()
      _cit_facts(out, cit)
      _v094_counters(out)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.carrier_cleanup(arg)
   local out = { ok_n = 0, destroyed_n = 0 }
   pcall(function()
      if cr.cit and cr.cit:is_valid() then
         radiant.entities.destroy_entity(cr.cit)
         if not cr.cit:is_valid() then out.destroyed_n = 1 end
      end
   end)
   cr = {}
   out.ok_n = 1
   return out
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v094_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file b197520b
