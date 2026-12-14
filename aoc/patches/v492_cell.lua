--[[
   Lab module of the startheat cell (tools/cells/startheat.ps1): CLIENT route aoc:drive_v492 through
   call_handlers/cell_dispatch_handler.lua, gated by mods.aoc.drive_rpc. Harness only; nothing here is product.

   V-492 (settings_*). ACE's page root (ui/root/js/stonehearth_ace.js:363-383) calls two client endpoints whose bodies
   enumerate saved_objects/stonehearth_ace/settings and drop the list (fence_call_handler.lua:298,
   settings_call_handler.lua:74), then read their own object.
     settings_arm     wraps both getters on their classes (wall per call) and replaces radiant.mods.enum_objects and
                      read_object (radiant/modules/mods.lua:14-26) with copies that take the namespace at the same stack
                      depth (__get_current_module_name(3)) and time the native call. A call made from either handler
                      file is booked to that handler, also when the engine did not reach the class wrapper.
     settings_phase   labels later records (page, f5, boot); settings_bench times the native enumeration alone;
     settings_read    returns the records; settings_disarm restores every slot it still owns.
     arm_boot()       the same arm for a gated call at AOC's client script load (not wired here).

   V-137 (heat_*). The live HeatmapService (services/client/heatmap/heatmap_service.lua) while a map is shown.
     heat_arm         instance wrappers on _update_tiles, _get_min_max_heat_values and _get_location_key (count only),
                      a counter on radiant.terrain.get_entities_in_cube; class slots are not touched. Times 2000 calls of
                      the key formatter first (its unit cost, G1070).
     heat_drive       one synthetic mouse event per client game loop into the live _on_mouse_event (:197-232) along a
                      screen line and back; the event source is modelled, query_scene and everything after it is live.
     heat_marks       marks the service datastore once per game loop without a value change: the publication a probe
                      with an unchanged value makes (:284-287).
     heat_read        returns per-probe rows; heat_disarm stops the loop and restores the slots it still owns.
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v492_cell'))
local CLK = require 'lib.clock_us'

local function now() return CLK.now_us() end

local function count(t)
   local k = 0
   if type(t) == 'table' then for _ in pairs(t) do k = k + 1 end end
   return k
end

local function join(list)
   local parts = {}
   for i = 1, #list do parts[i] = string.format('%d', list[i]) end
   return table.concat(parts, ',')
end

local function clamp(v, lo, hi, def)
   v = tonumber(v) or def
   if v < lo then v = lo end
   if v > hi then v = hi end
   return math.floor(v)
end

local function norm_src(info)
   if type(info) ~= 'table' then return '' end
   local s = tostring(info.source or ''):gsub('^[@=]', ''):gsub('\\', '/')
   return s:lower()
end

-- ============================================================ V-492 settings getters
local PINS = {
   fence = { 'stonehearth_ace/call_handlers/fence_call_handler.lua', 297, 326 },
   presets = { 'stonehearth_ace/call_handlers/settings_call_handler.lua', 73, 96 },
   enum = { 'radiant/modules/mods.lua', 14, 21 },
   read = { 'radiant/modules/mods.lua', 23, 26 },
}
CELL.PINS = PINS
local MAX_RECS = 64

local SET = { armed = false, phase = 'page', recs = {}, other_enum = 0, other_read = 0, scope = nil, slots = nil }
CELL._set = SET

local function pinned(fn, pin)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = norm_src(d)
   if src:sub(-#pin[1]) == pin[1] and d.linedefined == pin[2] and d.lastlinedefined == pin[3] then return true end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined)
end
CELL._pinned = pinned

local function tag_of(src)
   if src:find('stonehearth_ace/call_handlers/fence_call_handler.lua', 1, true) then return 'fence' end
   if src:find('stonehearth_ace/call_handlers/settings_call_handler.lua', 1, true) then return 'presets' end
   return nil
end

local function new_rec(tag)
   local r = { phase = SET.phase, tag = tag, handler_us = -1, enum_n = 0, enum_us = 0, read_n = 0, read_us = 0,
               entries = -1, modname = 'none', read_modname = 'none', complete = 0, line = -1 }
   if #SET.recs < MAX_RECS then SET.recs[#SET.recs + 1] = r end
   return r
end

-- Books one native call made by a handler file (outside the timed span). complete = -1: no class wrapper was active.
local function book(kind, info, modname, dt, result)
   local tag = tag_of(norm_src(info))
   if not tag then
      if kind == 'enum' then SET.other_enum = SET.other_enum + 1 else SET.other_read = SET.other_read + 1 end
      return
   end
   local r = SET.scope
   if not (r and r.tag == tag) then
      local last = SET.recs[#SET.recs]
      if kind == 'read' and last and last.complete == -1 and last.tag == tag and last.read_n == 0 then
         r = last
      else
         r = new_rec(tag)
         r.complete = -1
      end
   end
   if kind == 'enum' then
      r.enum_n = r.enum_n + 1
      r.enum_us = r.enum_us + dt
      r.entries = count(result)
      r.modname = tostring(modname)
      r.line = (info and info.currentline) or -1
   else
      r.read_n = r.read_n + 1
      r.read_us = r.read_us + dt
      r.read_modname = tostring(modname)
   end
end

-- Same body as radiant/modules/mods.lua:14-26 (namespace from the caller at depth 3), timed around the native call.
local function make_replicas(host, gcm)
   local function enum_post(info, modname, t0, ...)
      local dt = now() - t0
      pcall(book, 'enum', info, modname, dt, (...))
      return ...
   end
   local function read_post(info, modname, t0, ...)
      local dt = now() - t0
      pcall(book, 'read', info, modname, dt, nil)
      return ...
   end
   local function enum_rep(path)
      local modname = gcm(3)
      local info = debug.getinfo(2, 'Sl')
      local t0 = now()
      return enum_post(info, modname, t0, host:enum_objects(modname, path))
   end
   local function read_rep(path)
      local modname = gcm(3)
      local info = debug.getinfo(2, 'Sl')
      local t0 = now()
      return read_post(info, modname, t0, host:read_object(modname, path))
   end
   return enum_rep, read_rep
end

local function handler_post(r, t0, ...)
   r.handler_us = now() - t0
   r.complete = 1
   if SET.scope == r then SET.scope = nil end
   return ...
end

-- The getter runs in its own frame (not a tail call), so its enum/read calls keep their depth.
local function wrap_handler(orig, tag)
   return function(self, session, response, ...)
      local r = new_rec(tag)
      SET.scope = r
      local t0 = now()
      return handler_post(r, t0, orig(self, session, response, ...))
   end
end

local function settings_arm(phase)
   if SET.armed then
      SET.phase = phase
      return 'already'
   end
   local mods = radiant.mods
   local gcm, host = rawget(_G, '__get_current_module_name'), rawget(_G, '_host')
   assert(type(mods) == 'table' and type(gcm) == 'function' and host ~= nil, 'radiant.mods, __get_current_module_name or _host missing')
   local ok, why = pinned(mods.enum_objects, PINS.enum)
   assert(ok, 'radiant.mods.enum_objects is not the stock body: ' .. tostring(why))
   ok, why = pinned(mods.read_object, PINS.read)
   assert(ok, 'radiant.mods.read_object is not the stock body: ' .. tostring(why))
   local F = radiant.mods.require('stonehearth_ace.call_handlers.fence_call_handler')
   local SC = radiant.mods.require('stonehearth_ace.call_handlers.settings_call_handler')
   assert(type(F) == 'table' and type(SC) == 'table', 'ACE settings call handler classes missing')
   local f0, p0 = rawget(F, 'get_fence_settings_command'), rawget(SC, 'get_storage_filter_custom_presets_command')
   ok, why = pinned(f0, PINS.fence)
   assert(ok, 'get_fence_settings_command is not the pinned ACE body: ' .. tostring(why))
   ok, why = pinned(p0, PINS.presets)
   assert(ok, 'get_storage_filter_custom_presets_command is not the pinned ACE body: ' .. tostring(why))
   local enum_rep, read_rep = make_replicas(host, gcm)
   local fw, pw = wrap_handler(f0, 'fence'), wrap_handler(p0, 'presets')
   SET.slots = { mods = mods, enum0 = mods.enum_objects, read0 = mods.read_object, enum_rep = enum_rep, read_rep = read_rep,
                 F = F, SC = SC, f0 = f0, p0 = p0, fw = fw, pw = pw }
   SET.phase = phase
   mods.enum_objects, mods.read_object = enum_rep, read_rep
   F.get_fence_settings_command = fw
   SC.get_storage_filter_custom_presets_command = pw
   SET.armed = true
   return 'armed'
end

local function settings_disarm()
   local s = SET.slots
   if not s then return 1, 'not armed' end
   local ok, why = true, {}
   if s.mods.enum_objects == s.enum_rep then s.mods.enum_objects = s.enum0 else ok = false; why[#why + 1] = 'enum_objects' end
   if s.mods.read_object == s.read_rep then s.mods.read_object = s.read0 else ok = false; why[#why + 1] = 'read_object' end
   if rawget(s.F, 'get_fence_settings_command') == s.fw then s.F.get_fence_settings_command = s.f0 else ok = false; why[#why + 1] = 'fence' end
   if rawget(s.SC, 'get_storage_filter_custom_presets_command') == s.pw then
      s.SC.get_storage_filter_custom_presets_command = s.p0
   else
      ok = false; why[#why + 1] = 'presets'
   end
   if ok then
      SET.slots, SET.armed, SET.scope = nil, false, nil
   end
   return ok and 1 or 0, table.concat(why, ',')
end

local CMD = {}

function CMD.settings_arm(a)
   local state = settings_arm(tostring(a.phase or 'page'))
   log:always('V492CELL settings %s phase=%s', state, SET.phase)
   return { state = state, armed_n = SET.armed and 1 or 0, phase = SET.phase }
end

function CMD.settings_phase(a)
   SET.phase = tostring(a.phase or SET.phase)
   return { armed_n = SET.armed and 1 or 0, phase = SET.phase }
end

function CMD.settings_read()
   local rows = {}
   for i, r in ipairs(SET.recs) do
      rows[i] = string.format('%s:%s:%d:%d:%d:%d:%d:%d:%s:%s:%d:%d', r.phase, r.tag, r.handler_us, r.enum_n, r.enum_us,
         r.read_n, r.read_us, r.entries, r.modname, r.read_modname, r.complete, r.line)
   end
   return { armed_n = SET.armed and 1 or 0, phase = SET.phase, recs = table.concat(rows, ';'), rec_count = #SET.recs,
            other_enum = SET.other_enum, other_read = SET.other_read }
end

-- The native enumeration alone, under ACE's namespace as the getters ask for it.
function CMD.settings_bench(a)
   local host = rawget(_G, '_host')
   assert(host ~= nil, '_host missing')
   local k = clamp(a.count, 1, 500, 50)
   local us, entries = {}, -1
   for i = 1, k do
      local t0 = now()
      local r = host:enum_objects('stonehearth_ace', 'settings')
      us[i] = now() - t0
      entries = count(r)
   end
   return { bench_us = join(us), bench_entries = entries, bench_count = k }
end

function CMD.settings_disarm()
   local restored, why = settings_disarm()
   log:always('V492CELL settings disarm restored=%d %s', restored, why)
   return { restored = restored, why = why }
end

function CELL.arm_boot()
   local ok, err = pcall(settings_arm, 'boot')
   log:always('V492CELL boot arm %s', ok and 'ARMED' or ('SKIPPED ' .. tostring(err)))
end

-- ============================================================ V-137 heatmap probe
local HEAT = { armed = false, rows = {}, events = 0, no_probe = 0, foreign = 0, errs = 0, first_err = '', path = {}, i = 0,
               done = true, cur = nil, loop = nil, marks = {}, mark_target = 0, mark_done = true, slots = nil, svc = nil }
CELL._heat = HEAT
local MAX_ROWS = 400

local function svc_()
   local ace = rawget(_G, 'stonehearth_ace')
   return type(ace) == 'table' and rawget(ace, 'heatmap') or nil
end

local function heat_class()
   local H = radiant.mods.require('stonehearth_ace.services.client.heatmap.heatmap_service')
   return H
end

local function stop_loop()
   if HEAT.loop then
      pcall(function() HEAT.loop:destroy() end)
      HEAT.loop = nil
   end
end

local function no_button() return false end

local function heat_tick()
   if HEAT.done then return end
   local svc = HEAT.svc
   local i = HEAT.i + 1
   if i > #HEAT.path or not rawget(svc, '_heatmap_node') then
      HEAT.done = true
      return
   end
   HEAT.i = i
   local pt = HEAT.path[i]
   local P = { tiles_n = 0, tiles_us = 0, mm_n = 0, mm_in = 0, mm_us = 0, q_tiles = 0, q_other = 0, keys = 0, in_tiles = false }
   P.size0 = count(rawget(svc, '_saved_tiles'))
   local e = { x = pt[1], y = pt[2], down = no_button }
   HEAT.cur = P
   local t0 = now()
   local ok, err = pcall(svc._on_mouse_event, svc, e)
   local wall = now() - t0
   HEAT.cur = nil
   HEAT.events = HEAT.events + 1
   if not ok then
      HEAT.errs = HEAT.errs + 1
      if HEAT.first_err == '' then HEAT.first_err = tostring(err) end
      return
   end
   if P.tiles_n == 0 then
      HEAT.no_probe = HEAT.no_probe + 1
      return
   end
   local sv = rawget(svc, '_sv')
   local v1 = type(sv) == 'table' and sv.current_probe_value or nil
   P.val = (P.v0 == nil) and 'F' or ((v1 == P.v0) and 'S' or 'C')
   P.size1 = count(rawget(svc, '_saved_tiles'))
   local hl = rawget(svc, '_hilighted_item_ids')
   P.hl = type(hl) == 'table' and #hl or -1
   P.bi = (rawget(svc, '_sperf_v137_builtin') ~= nil) and 1 or 0
   P.wall = wall
   if #HEAT.rows < MAX_ROWS then HEAT.rows[#HEAT.rows + 1] = P end
end
CELL._heat_tick = heat_tick

local function mark_tick()
   if HEAT.mark_done then return end
   local svc = HEAT.svc
   if #HEAT.marks >= HEAT.mark_target or not rawget(svc, '_heatmap_node') then
      HEAT.mark_done = true
      return
   end
   local ds = rawget(svc, '__saved_variables')
   local t0 = now()
   ds:mark_changed()
   HEAT.marks[#HEAT.marks + 1] = now() - t0
end
CELL._mark_tick = mark_tick

local function loop_guard(fn)
   return function()
      local ok, err = pcall(fn)
      if not ok then
         HEAT.errs = HEAT.errs + 1
         if HEAT.first_err == '' then HEAT.first_err = tostring(err) end
         HEAT.done, HEAT.mark_done = true, true
      end
   end
end

local function state_of(svc, key)
   local H = heat_class()
   local out = { svc_n = svc and 1 or 0, shown_n = 0, init_n = 0, map = 'none', saved = -1, settings_file = 'none',
                 v137_fix_n = (type(H) == 'table' and rawget(H, '_sperf_v137') == true) and 1 or 0, builtin = 'nil' }
   if not svc then return out end
   out.shown_n = rawget(svc, '_heatmap_node') ~= nil and 1 or 0
   out.init_n = rawget(svc, '_mouse_trace') ~= nil and 1 or 0
   local s = rawget(svc, '_settings')
   out.map = type(s) == 'table' and tostring(s.name) or 'none'
   out.saved = count(rawget(svc, '_saved_tiles'))
   out.builtin = tostring(rawget(svc, '_sperf_v137_builtin'))
   local keys = rawget(svc, '_heatmap_keys')
   local kd = type(keys) == 'table' and key and keys[key] or nil
   out.settings_file = type(kd) == 'table' and tostring(kd.settings_file) or 'none'
   return out
end

function CMD.heat_state(a)
   return state_of(svc_(), a.key)
end

function CMD.heat_arm(a)
   assert(not HEAT.armed, 'heat recorder already armed')
   local svc = svc_()
   assert(svc, 'live heatmap service missing')
   assert(rawget(svc, '_heatmap_node') ~= nil, 'no heatmap shown')
   assert(rawget(svc, '_update_tiles') == nil and rawget(svc, '_get_min_max_heat_values') == nil
      and rawget(svc, '_get_location_key') == nil, 'instance slots already set')
   local T = radiant.terrain
   local tiles0, mm0, key0, q0 = svc._update_tiles, svc._get_min_max_heat_values, svc._get_location_key, T.get_entities_in_cube
   assert(type(tiles0) == 'function' and type(mm0) == 'function' and type(key0) == 'function' and type(q0) == 'function',
      'heatmap methods missing')
   local kt0 = now()
   for i = 1, 2000 do key0(svc, i, 7, -i) end
   HEAT.key_bench_us = now() - kt0

   local function tiles_post(P, t0, ...)
      P.tiles_us = P.tiles_us + (now() - t0)
      P.in_tiles = false
      return ...
   end
   local function tiles_w(self, origin, ...)
      local P = HEAT.cur
      if not P then
         HEAT.foreign = HEAT.foreign + 1
         return tiles0(self, origin, ...)
      end
      P.tiles_n = P.tiles_n + 1
      local sv = rawget(self, '_sv')
      P.v0 = type(sv) == 'table' and sv.current_probe_value or nil
      P.in_tiles = true
      local t0 = now()
      return tiles_post(P, t0, tiles0(self, origin, ...))
   end
   local function mm_post(P, t0, ...)
      P.mm_us = P.mm_us + (now() - t0)
      return ...
   end
   local function mm_w(self, ...)
      local P = HEAT.cur
      if not P then return mm0(self, ...) end
      P.mm_n = P.mm_n + 1
      if P.in_tiles then P.mm_in = P.mm_in + 1 end
      local t0 = now()
      return mm_post(P, t0, mm0(self, ...))
   end
   local function key_w(self, x, y, z)
      local P = HEAT.cur
      if P then P.keys = P.keys + 1 end
      return key0(self, x, y, z)
   end
   local function q_w(...)
      local P = HEAT.cur
      if P then
         if P.in_tiles then P.q_tiles = P.q_tiles + 1 else P.q_other = P.q_other + 1 end
      end
      return q0(...)
   end

   HEAT.slots = { svc = svc, T = T, q0 = q0, tiles_w = tiles_w, mm_w = mm_w, key_w = key_w, q_w = q_w }
   HEAT.svc = svc
   HEAT.rows, HEAT.events, HEAT.no_probe, HEAT.foreign, HEAT.errs, HEAT.first_err = {}, 0, 0, 0, 0, ''
   HEAT.marks, HEAT.done, HEAT.mark_done = {}, true, true
   rawset(svc, '_update_tiles', tiles_w)
   rawset(svc, '_get_min_max_heat_values', mm_w)
   rawset(svc, '_get_location_key', key_w)
   T.get_entities_in_cube = q_w
   HEAT.armed = true
   local st = state_of(svc, a.key)
   log:always('V492CELL heat arm map=%s builtin=%s settings_file=%s v137_fix=%d', st.map, st.builtin, st.settings_file, st.v137_fix_n)
   st.armed_n = 1
   return st
end

-- A line from 30 %/42 % to 70 %/58 % of the screen in `steps` points, then `back` points of the same line reversed.
function CELL.path(w, h, steps, back)
   local x0, y0, x1, y1 = 0.30 * w, 0.42 * h, 0.70 * w, 0.58 * h
   local path = {}
   for k = 0, steps - 1 do
      local f = k / (steps - 1)
      path[#path + 1] = { math.floor(x0 + (x1 - x0) * f + 0.5), math.floor(y0 + (y1 - y0) * f + 0.5) }
   end
   for k = 1, back do
      local src = path[steps - k]
      if not src then break end
      path[#path + 1] = { src[1], src[2] }
   end
   return path
end

function CMD.heat_drive(a)
   assert(HEAT.armed, 'heat recorder not armed')
   assert(HEAT.loop == nil, 'a loop is running')
   local w, h = tonumber(a.w) or 0, tonumber(a.h) or 0
   assert(w > 100 and h > 100, 'screen size missing')
   HEAT.path = CELL.path(w, h, clamp(a.steps, 2, 200, 60), clamp(a.back, 0, 200, 60))
   HEAT.i, HEAT.done, HEAT.rows = 0, false, {}
   HEAT.events, HEAT.no_probe, HEAT.foreign = 0, 0, 0
   HEAT.loop = radiant.on_game_loop('aoc v492 heat drive', loop_guard(heat_tick))
   return { started_n = 1, points = #HEAT.path }
end

function CMD.heat_marks(a)
   assert(HEAT.armed, 'heat recorder not armed')
   stop_loop()
   HEAT.marks, HEAT.mark_target, HEAT.mark_done = {}, clamp(a.count, 1, 200, 30), false
   HEAT.loop = radiant.on_game_loop('aoc v492 heat marks', loop_guard(mark_tick))
   return { started_n = 1, target = HEAT.mark_target }
end

function CMD.heat_read(a)
   local out = state_of(HEAT.svc or svc_(), a.key)
   local rows = {}
   for i, P in ipairs(HEAT.rows) do
      rows[i] = string.format('%d:%d:%d:%d:%d:%d:%d:%d:%d:%d:%d:%s:%d:%d', P.wall, P.tiles_n, P.tiles_us, P.mm_n, P.mm_in, P.mm_us,
         P.size0, P.size1, P.q_tiles, P.q_other, P.hl, P.val, P.bi, P.keys)
   end
   out.rows = table.concat(rows, ';')
   out.probes = #HEAT.rows
   out.points = #HEAT.path
   out.events = HEAT.events
   out.no_probe = HEAT.no_probe
   out.foreign = HEAT.foreign
   out.errs = HEAT.errs
   out.first_err = HEAT.first_err
   out.done_n = HEAT.done and 1 or 0
   out.marks_us = join(HEAT.marks)
   out.marks_count = #HEAT.marks
   out.marks_done_n = HEAT.mark_done and 1 or 0
   out.armed_n = HEAT.armed and 1 or 0
   out.key_bench_us = HEAT.key_bench_us or -1
   if HEAT.done and HEAT.mark_done then stop_loop() end
   return out
end

function CMD.heat_disarm()
   stop_loop()
   HEAT.done, HEAT.mark_done, HEAT.cur = true, true, nil
   local s = HEAT.slots
   if not s then return { restored = 1, why = 'not armed' } end
   local ok, why = true, {}
   if rawget(s.svc, '_update_tiles') == s.tiles_w then rawset(s.svc, '_update_tiles', nil) else ok = false; why[#why + 1] = '_update_tiles' end
   if rawget(s.svc, '_get_min_max_heat_values') == s.mm_w then
      rawset(s.svc, '_get_min_max_heat_values', nil)
   else
      ok = false; why[#why + 1] = '_get_min_max_heat_values'
   end
   if rawget(s.svc, '_get_location_key') == s.key_w then rawset(s.svc, '_get_location_key', nil) else ok = false; why[#why + 1] = '_get_location_key' end
   if s.T.get_entities_in_cube == s.q_w then s.T.get_entities_in_cube = s.q0 else ok = false; why[#why + 1] = 'get_entities_in_cube' end
   if ok then HEAT.slots, HEAT.armed = nil, false end
   log:always('V492CELL heat disarm restored=%d %s', ok and 1 or 0, table.concat(why, ','))
   return { restored = ok and 1 or 0, why = table.concat(why, ',') }
end

function CELL.drive(cmd, arg)
   local f = CMD[tostring(cmd)]
   assert(type(f) == 'function', 'v492_cell: unknown command ' .. tostring(cmd))
   return f(type(arg) == 'table' and arg or {})
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file f786e894
