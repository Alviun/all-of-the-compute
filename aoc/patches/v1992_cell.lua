--[[
   Client FPS batch cells (route aoc:drive_v1992, CLIENT endpoint, via call_handlers/cell_dispatch_handler.lua; gated
   by mods.aoc.drive_rpc; harness only). Each command runs the live client class bodies (fix leg: AOC's version;
   control leg with the kill switch: stock) and reports the work done and the result. Replies carry numbers and
   strings only, never the key `n`.
     bubbles  V-992  24 bubble stand-ins on the live ThoughtBubbleRenderer._update_shading against the live sky renderer;
                     the sun node is wrapped by a counting proxy for the call, then the live setter is called with the
                     current colour and one more frame runs. Native ambient reads, material writes, their colour.
     weather  V-993  the live weather render service's anchor (rain set by the server cell first): its position
                     against camera + forward * 50, and V-993's counters (moves skipped, moves made).
     camera   V-999  the live PlayerCameraController's _calculate_keyboard_pan on a stand-in controller, 60 calls
                     with no pan key, the camera's left/forward getters counted; the resulting delta.
     ladder   V-1000 the live LadderRenderer's _rebuild_ladder_nodes on a stand-in with recording nodes and a counting
                     origin, 12 rungs and 3 ghosts; the node calls digest and the scalings.
     terrain  V-1118 the counters of the season palette calls since this client started (at once, progressive, late).
     painthover  V-1154 the live PaintTool._draw_cursor_paint on stand-ins: how many of 40 equal calls reach the stock
                        body, then another brick, a commit and other widget data; painthover_again: the same call
                        once the time bound has passed.
]]

local M = {}
local Point3 = _radiant.csg.Point3

local function _req(name)
   local m
   pcall(function() m = require(name) end)
   return m
end

local function _digest(s)
   local h = 5381
   for i = 1, #s do h = (h * 33 + s:byte(i)) % 2147483647 end
   return h
end

function M.bubbles()
   local V120 = _req('patches.v120_client')
   local TBR = radiant.mods.require('stonehearth.renderers.thought_bubble.thought_bubble_renderer')
   local sky = stonehearth.sky_renderer
   local cel = sky:get_celestial('sun')
   local real = cel.node
   local reads = 0
   local proxy = setmetatable({}, { __index = function(_, k)
      local v = real[k]
      if type(v) == 'function' then
         return function(_, ...)
            if k == 'get_ambient_color' then reads = reads + 1 end
            return v(real, ...)
         end
      end
      return v
   end })
   local writes, colors = 0, {}
   local bubbles = {}
   for i = 1, 24 do
      local mat = { set_vector_parameter = function(_, name, x, y, z, a)
         writes = writes + 1
         colors[#colors + 1] = string.format('%s:%.6f,%.6f,%.6f,%g', name, x, y, z, a)
      end }
      local node = { as_billboard = function(self) return self end, get_material = function() return mat end }
      bubbles[i] = setmetatable({ _current_bubble_node_id = 'cell' .. i, _get_bubble_node = function() return node end }, { __index = TBR })
   end
   local out = {}
   local ok, err = pcall(function()
      cel.node = proxy
      for _, b in ipairs(bubbles) do b:_update_shading() end
      out.reads_frame1, out.writes_frame1 = reads, writes
      local c = real:get_ambient_color()
      out.native = string.format('%.6f,%.6f,%.6f', c.x, c.y, c.z)
      -- the live setter with the current colour: nothing visible changes, the snapshot must be read again
      sky:_light_ambient_color(cel, c.x, c.y, c.z)
      for _, b in ipairs(bubbles) do b:_update_shading() end
      out.reads_frame2, out.writes_frame2 = reads - out.reads_frame1, writes - out.writes_frame1
   end)
   cel.node = real
   assert(ok, tostring(err))
   local all_native = 0
   for _, s in ipairs(colors) do
      if s == 'ambientLightColor:' .. out.native .. ',1' then all_native = all_native + 1 end
   end
   out.colors_native = all_native
   out.colors_digest = _digest(table.concat(colors, '|'))
   out.v992_on = (V120 and V120.v992 and V120.v992.on) and 1 or 0
   return out
end

function M.weather()
   local V993 = _req('patches.v993_weatheranchor')
   local svc = rawget(stonehearth, 'weather_render')
   local anchor = svc and rawget(svc, '_camera_anchor')
   local out = { has_anchor = anchor and 1 or 0, has_trace = (svc and rawget(svc, '_camera_effect_frame_trace')) and 1 or 0,
                 has_effect = (svc and rawget(svc, '_camera_effect')) and 1 or 0 }
   local c = V993 and V993.counters or {}
   out.skipped, out.moved, out.fallback, out.anchors = c.skipped or 0, c.moved or 0, c.fallback or 0, c.anchors or 0
   out.v993_installed = (V993 and V993._anchor ~= nil) and 1 or 0
   if anchor and anchor:is_valid() then
      local mob = anchor:get_component('mob')
      local cur = mob and mob:get_location()
      local target = stonehearth.camera:get_position() + stonehearth.camera:get_forward() * 50
      if cur then
         out.dx, out.dy, out.dz = cur.x - target.x, cur.y - target.y, cur.z - target.z
         out.at_target = (out.dx == 0 and out.dy == 0 and out.dz == 0) and 1 or 0
      end
   end
   return out
end

-- a counting window on move_to_absolute for the weather anchor (outermost, pass-through), so the control leg shows
-- the moves stock makes; stop restores it only while it is still the installed function
local _count = nil
function M.weather_count_start()
   assert(_count == nil, 'window already open')
   -- the moves skipped while the cell's rain runs are cell traffic: V-993's receipt stays unspent for this boot
   local V993 = _req('patches.v993_weatheranchor')
   if V993 then V993._cell_active = true end
   local inner = radiant.entities.move_to_absolute
   _count = { calls = 0, inner = inner }
   _count.fn = function(entity, ...)
      local svc = rawget(stonehearth, 'weather_render')
      if svc and rawequal(entity, rawget(svc, '_camera_anchor')) then _count.calls = _count.calls + 1 end
      return inner(entity, ...)
   end
   radiant.entities.move_to_absolute = _count.fn
   -- V-993's counters at the same instant, so stop can report the moves inside the window (c187b read them outside)
   local c = V993 and V993.counters or {}
   _count.skipped0, _count.moved0 = c.skipped or 0, c.moved or 0
   return { started = 1 }
end
function M.weather_count_stop()
   assert(_count ~= nil, 'no window open')
   local restored = 0
   if radiant.entities.move_to_absolute == _count.fn then
      radiant.entities.move_to_absolute = _count.inner
      restored = 1
   end
   local calls = _count.calls
   local V993 = _req('patches.v993_weatheranchor')
   local c = V993 and V993.counters or {}
   local skipped, moved = (c.skipped or 0) - _count.skipped0, (c.moved or 0) - _count.moved0
   _count = nil
   return { calls = calls, restored = restored, window_skipped = skipped, window_moved = moved }
end

function M.camera()
   local V999 = _req('patches.v999_camerapan')
   local PCC = radiant.mods.require('stonehearth.services.client.camera.player_camera_controller')
   local cam = stonehearth.camera
   local reads = 0
   local gl, gf = cam.get_left, cam.get_forward
   local raw_l, raw_f = rawget(cam, 'get_left'), rawget(cam, 'get_forward')
   local o = setmetatable({}, { __index = PCC })
   local ok, err = pcall(function()
      rawset(cam, 'get_left', function(self, ...) reads = reads + 1; return gl(self, ...) end)
      rawset(cam, 'get_forward', function(self, ...) reads = reads + 1; return gf(self, ...) end)
      for _ = 1, 60 do o:_calculate_keyboard_pan() end
   end)
   rawset(cam, 'get_left', raw_l)
   rawset(cam, 'get_forward', raw_f)
   assert(ok, tostring(err))
   local d = o._continuous_delta
   return { basis_reads = reads, dx = d and d.x or -1, dy = d and d.y or -1, dz = d and d.z or -1,
            zero = (d and d.x == 0 and d.y == 0 and d.z == 0) and 1 or 0,
            v999_on = (rawget(PCC, '_aoc_v999') ~= nil) and 1 or 0,
            idle = V999 and V999.counters and V999.counters.idle or 0 }
end

function M.ladder()
   local LR = radiant.mods.require('stonehearth.renderers.ladder.ladder_renderer')
   local calls = {}
   local function node(i)
      return { set_transform = function(_, ...) calls[#calls + 1] = 'T' .. i .. ':' .. table.concat({ ... }, ',') end,
               set_material = function(_, m) calls[#calls + 1] = 'M' .. i .. ':' .. m end,
               set_visible = function(_, v) calls[#calls + 1] = 'V' .. i .. ':' .. tostring(v) end }
   end
   local scalings = 0
   local origin = Point3(3, 5, 7)
   local counting = setmetatable({}, { __index = function(_, k)
      if k == 'scaled' then return function(_, s) scalings = scalings + 1; return origin:scaled(s) end end
      local v = origin[k]
      if type(v) == 'function' then return function(_, ...) return v(origin, ...) end end
      return v
   end })
   local o = setmetatable({ _origin = counting, _rotation = 90, _scale = 0.1, _ladder_nodes = {}, _node = {}, _lattice = 'x' }, { __index = LR })
   for i = 1, 16 do o._ladder_nodes[i] = node(i) end
   local pts, ghosts = {}, {}
   for y = 1, 12 do pts[#pts + 1] = Point3(0, y, 0) end
   for y = 13, 15 do ghosts[#ghosts + 1] = Point3(0, y, 0) end
   o:_rebuild_ladder_nodes(pts, ghosts)
   return { scalings = scalings, calls = #calls, calls_digest = _digest(table.concat(calls, '|')),
            v1000_on = (rawget(LR, '_aoc_v1000') ~= nil) and 1 or 0 }
end

-- V-1118: how the season palette calls of this client session reached the engine
function M.terrain()
   local V1118 = _req('patches.v1118_terrainpalette')
   assert(V1118 and V1118.state, 'v1118 module missing')
   local s = V1118.state()
   s.answered = 1
   return s
end

-- V-1154 (tools/cells/v1154.ps1). NO REAL BUILDING IS PAINTED, PREVIEWED OR READ HERE. The live class method (the fix's
-- wrapper, or the stock body with v1154_fix=false) is called on a stand-in tool; its brush, the hit entity, the widget,
-- the structure data and the client building service the stock body talks to are recorders. While the calls run,
-- stonehearth.building is the recorder service, so the stock body runs to its end without touching the real service,
-- its flush set or the presence region; the real service is put back before anything else, after an error too. A run
-- of the stock body is counted at the recorder's begin_commit (paint_tool.lua:115).
--   painthover        `count` calls (default 40) with one brick and entity, then one call each: another brick, the
--                     first brick again, after the tool's _commit, with another data object on the widget, and once
--                     more unchanged. The stand-ins are kept for the second command.
--   painthover_again  the unchanged call once more (the cell waits out the time bound in between) and again at once;
--                     the stand-ins are dropped.
-- Replies carry numbers and short strings. Harness only.
local PH = nil

local function _ph_stand_ins(PT)
   local st = { runs = 0, previews = 0, paints = 0, sent = 0, untouched = 0 }
   local function new_data()
      local d = {}
      function d:get_bid() return -1154 end
      function d:paint() st.paints = st.paints + 1; return self end
      function d:deferred_build() return self end
      return d
   end
   st.new_data = new_data
   st.data = new_data()
   st.widget = { get_bid = function() return -1154 end, get_data = function() return st.data end,
                 preview_data = function() st.previews = st.previews + 1 end }
   -- the uri gives the stock lookup (paint_tool.lua:109) the real blocks widget's entity data
   st.entity = { get_id = function() return -1154 end, is_valid = function() return true end,
                 get_uri = function() return 'stonehearth:build2:entities:blocks_widget' end,
                 get = function(_, name) if name == 'stonehearth:build2:blocks_widget' then return st.widget end end }
   local mutated = {}
   st.service = {
      get_data = function() return st.data end,
      begin_commit = function() st.runs = st.runs + 1; mutated = {} end,
      mutate_data = function(_, d) mutated[d:get_bid()] = d end,
      get_all_mutation_data = function() return mutated, {}, {} end,
      end_commit = function() end,
      get_widget = function() return st.widget end,
      paint = function() st.sent = st.sent + 1 end,
   }
   st.tool = setmetatable({ _paint_region_w = _radiant.csg.Region3(), _painted_bids = {}, _current_color = 1154,
                            _brush = { paint_through_stencil = function(_, r) return r end } }, { __index = PT })
   st.normal = Point3(0, 1, 0)
   -- a new point per call, as the scene query gives; returns the runs of the stock body this call made
   function st.call(x, y, z)
      local before = st.runs
      st.tool:_draw_cursor_paint(Point3(x, y, z), st.entity, st.normal)
      return st.runs - before
   end
   return st
end

local function _ph_flush_size(svc)
   local set = svc:get_flushed_data()
   local size = 0
   for _ in pairs(set) do size = size + 1 end
   return set, size
end

-- fn with the recorder where stock reads stonehearth.building; V-1154 books the calls as cell traffic
local function _ph_run(st, V, fn)
   local real = rawget(stonehearth, 'building')
   assert(real ~= nil and real ~= st.service, 'no client building service to stand in for')
   local set0, size0 = _ph_flush_size(real)
   if V then V._cell_active = true end
   rawset(stonehearth, 'building', st.service)
   local ok, err = pcall(fn)
   rawset(stonehearth, 'building', real)
   if V then V._cell_active = false end
   local set1, size1 = _ph_flush_size(real)
   st.untouched = (rawget(stonehearth, 'building') == real and set1 == set0 and size1 == size0) and 1 or 0
   return ok, err
end

local function _ph_report(out, st, V, s0, ok, err)
   local s1 = (V and V.state) and V.state() or {}
   for _, k in ipairs({ 'asked', 'ran', 'skipped', 'cell_skipped', 'aged', 'data_changed', 'resets', 'faults', 'delivered' }) do
      out['d_' .. k] = (s1[k] or 0) - (s0[k] or 0)
   end
   out.runs, out.previews, out.paints, out.sent, out.real_untouched = st.runs, st.previews, st.paints, st.sent, st.untouched
   out.err = ok and '' or (tostring(err):gsub('[\r\n]+', ' ')):sub(-160)
end

function M.painthover(arg)
   local V = _req('patches.v1154_painthover')
   local PT = radiant.mods.require('stonehearth.services.client.building.paint_tool')
   assert(type(PT) == 'table' and type(PT._draw_cursor_paint) == 'function', 'PaintTool class missing')
   local count = math.floor(math.max(2, math.min(tonumber(type(arg) == 'table' and arg.count or nil) or 40, 400)))
   PH = nil
   local st = _ph_stand_ins(PT)
   local s0 = (V and V.state) and V.state() or {}
   local out = { answered = 1, count = count, wrapped = (rawget(PT, '_aoc_v1154') == true) and 1 or 0 }
   local t0 = _host:get_realtime_us()
   local ok, err = _ph_run(st, V, function()
      local runs = 0
      for _ = 1, count do runs = runs + st.call(11, 54, 11) end
      out.burst_runs = runs
      out.burst_us = _host:get_realtime_us() - t0
      out.other_brick_runs = st.call(11, 54, 12)
      out.first_brick_runs = st.call(11, 54, 11)
      st.tool:_commit()
      out.after_commit_runs = st.call(11, 54, 11)
      st.data = st.new_data()
      out.other_data_runs = st.call(11, 54, 11)
      out.rest_runs = st.call(11, 54, 11)
   end)
   st.t_end = _host:get_realtime_us()
   out.total_us = st.t_end - t0
   _ph_report(out, st, V, s0, ok, err)
   if ok then PH = st end
   return out
end

function M.painthover_again()
   local st = PH
   PH = nil
   local V = _req('patches.v1154_painthover')
   local out = { answered = 1, kept = st and 1 or 0 }
   if not st then return out end
   local s0 = (V and V.state) and V.state() or {}
   out.waited_us = _host:get_realtime_us() - st.t_end
   local ok, err = _ph_run(st, V, function()
      out.again_runs = st.call(11, 54, 11)
      out.rest_runs = st.call(11, 54, 11)
   end)
   _ph_report(out, st, V, s0, ok, err)
   return out
end

-- V-1154 (tools/cells/paintplan.ps1): the paint tool's hover preview timed over a REAL building plan under edit (the
-- server drive 'paintplan_place' loads one from a template and never starts it). The live paint tool is started the way
-- the palette's paint button does it (BuildingService:paint_command) and its own _draw_cursor_paint, the body every
-- mouse move over a structure runs (paint_tool.lua:62-71), is called for bricks inside the plan's largest structure,
-- spread over it, and then for one brick again and again. Each call is timed and split into mutation_utils.paint, the
-- service's end_commit, the widget lookups and the widget previews (instance wrappers, removed after). The tool and its
-- cursor are then destroyed the way the palette leaves a tool (unset_tool_command: the flushed data put back). Harness
-- only.
local function _pp_summary(t)
   local s = {}
   for i = 1, #t do s[i] = t[i] end
   table.sort(s)
   local sum = 0
   for i = 1, #s do sum = sum + s[i] end
   local function r(x) return math.floor((x or 0) * 100 + 0.5) / 100 end
   return { calls = #s, median = r(s[math.max(1, math.ceil(#s / 2))]), max = r(s[#s]), sum = r(sum) }
end

function M.paintplan(arg)
   local out = { ok_n = 0, err = '' }
   local svc = stonehearth.building
   local clock = _req('lib.clock_us')
   local function now() return clock and clock.now_us() or _host:get_realtime() * 1000000 end
   local MU = radiant.mods.require('stonehearth.lib.building.mutation_utils')
   local saved_paint = MU and rawget(MU, 'paint')
   local acc = { paint = 0, commit = 0, lookup = 0, preview = 0, previews = 0 }
   local wrapped = {}
   local started = false
   local raw_end, raw_get = rawget(svc, 'end_commit'), rawget(svc, 'get_widget')
   local ok, err = pcall(function()
      assert(saved_paint, 'no mutation_utils.paint')
      local id = tonumber(type(arg) == 'table' and arg.id)
      local b = id and svc:get_building(id)
      assert(b and b:is_valid(), 'no client building ' .. tostring(id))
      local cb = b:get('stonehearth:build2:building')
      local widgets = cb and rawget(cb, '_widgets')
      assert(type(widgets) == 'table', 'no widgets on the client building')
      local best, nw, total = nil, 0, 0
      for bid, wc in pairs(widgets) do
         local e = rawget(wc, '_entity')
         if e and e:is_valid() and radiant.entities.get_entity_data(e, 'stonehearth:build2:widget') and svc:has_data(bid) then
            local shape = svc:get_data(bid):get_world_shape()
            local n = shape:get_area()
            nw, total = nw + 1, total + n
            if not best or n > best.n then best = { bid = bid, wc = wc, e = e, shape = shape, n = n } end
         end
      end
      assert(best, 'no widget with data on the plan')
      out.widgets, out.blocks_total, out.largest_blocks = nw, total, best.n
      out.client_buildings = svc._buildings:get_size()
      local pts = {}
      for p in best.shape:each_point() do
         pts[#pts + 1] = Point3(p.x, p.y, p.z)
         if #pts >= 20000 then break end
      end
      assert(#pts > 0, 'the largest structure has no points')
      -- the palette's own switch (do_tool_command: the active tool, usually the pointer, is destroyed first)
      out.prev_tool = svc._tool and 1 or 0
      svc:do_tool_command(nil, { resolve = function() end, reject = function() end, notify = function() end }, 'paint_command')
      started = true
      local tool = svc._tool
      assert(tool and type(tool._draw_cursor_paint) == 'function', 'paint_command made no paint tool')
      -- the split: each wrapper adds its own time; the widget previews are wrapped on every widget of the plan
      MU.paint = function(...)
         local t = now()
         local r1, r2, r3 = saved_paint(...)
         acc.paint = acc.paint + (now() - t)
         return r1, r2, r3
      end
      local end_commit, get_widget = svc.end_commit, svc.get_widget
      rawset(svc, 'end_commit', function(...)
         local t = now()
         local a1, a2, a3 = end_commit(...)
         acc.commit = acc.commit + (now() - t)
         return a1, a2, a3
      end)
      rawset(svc, 'get_widget', function(...)
         local t = now()
         local w = get_widget(...)
         acc.lookup = acc.lookup + (now() - t)
         return w
      end)
      for _, wc in pairs(widgets) do
         local f = wc.preview_data
         if type(f) == 'function' and rawget(wc, 'preview_data') == nil then
            wrapped[#wrapped + 1] = wc
            rawset(wc, 'preview_data', function(self, ...)
               local t = now()
               local r = f(self, ...)
               acc.preview = acc.preview + (now() - t)
               acc.previews = acc.previews + 1
               return r
            end)
         end
      end
      local normal = Point3(0, 0, 1)
      local function run(list)
         for k in pairs(acc) do acc[k] = 0 end
         local t = {}
         for i = 1, #list do
            local t0 = now()
            tool:_draw_cursor_paint(list[i], best.e, normal)
            t[#t + 1] = (now() - t0) / 1000
         end
         local s = _pp_summary(t)
         s.paint_ms = math.floor(acc.paint / 10 + 0.5) / 100
         s.commit_ms = math.floor(acc.commit / 10 + 0.5) / 100
         s.lookup_ms = math.floor(acc.lookup / 10 + 0.5) / 100
         s.preview_ms = math.floor(acc.preview / 10 + 0.5) / 100
         s.previews = acc.previews
         return s
      end
      local moving, step = {}, math.max(1, math.floor(#pts / 40))
      for i = 1, #pts, step do
         moving[#moving + 1] = pts[i]
         if #moving >= 40 then break end
      end
      local same = {}
      for i = 1, 40 do same[i] = pts[1] end
      for k, v in pairs(run(moving)) do out['move_' .. k] = v end
      for k, v in pairs(run(same)) do out['same_' .. k] = v end
      out.ok_n = 1
   end)
   if saved_paint then MU.paint = saved_paint end
   rawset(svc, 'end_commit', raw_end)
   rawset(svc, 'get_widget', raw_get)
   for _, wc in ipairs(wrapped) do rawset(wc, 'preview_data', nil) end
   if started then
      pcall(function() svc:unset_tool_command(nil, { resolve = function() end, reject = function() end }) end)
   end
   out.tool_left = svc._tool == nil and 0 or 1
   if not ok then out.err = tostring(err):sub(-200) end
   return out
end

function M.drive(cmd, arg)
   local fn = cmd and M[cmd]
   assert(cmd ~= 'drive' and type(fn) == 'function', 'unknown command')
   return fn(arg)
end

-- V-469 (tools/cells/v469real.ps1): a REAL ClientBuilding, the client component of a building the server cell made
-- through the stock building service. The terrain is long ready, so client_activate placed the active entity at once;
-- v469_arm makes the one call client_activate makes while the root entity is missing (client_building.lua:43-44): the
-- instance's own _wait_for_terrain (AOC's replica in the fix leg, the stock body with v469_fix=false). Nothing is
-- replaced: the one-shot is a real engine listener on radiant, and the building is destroyed by the server.
--   v469_arm {id}          registers the one-shot on the building's component and keeps the instance
--   v469_after {peek}      peek=1: only whether the client has lost the entity. Otherwise what the destroyed component
--                          still holds; from then on the instance is kept by a weak reference only
--   v469_probe {release, done}  two full collections, then whether the instance is still reachable (alive). release=1
--                          first destroys the handle stock left behind (the control's teardown and the proof that the
--                          handle was what held the instance); done=1 ends the cell
-- No terrain_ready is fired: the engine publishes it once per client session (radiant/client.lua:47-62), and firing it
-- again would run the permanent listeners of the weather, signal, seasons and subterranean services a second time.
-- Replies carry numbers and short strings. Harness only.
local S469 = nil
function M.v469_arm(arg)
   local out = { answered = 0 }
   local ok, err = pcall(function()
      local V = _req('patches.v469_terrainready')
      local CB = radiant.mods.require('stonehearth.components.building2.client_building')
      out.installed = (rawget(CB, '_aoc_v469') == true) and 1 or 0
      local id = tonumber(arg and arg.id)
      local e = id and radiant.entities.get_entity(id)
      assert(e and e:is_valid(), 'the building is not on the client')
      local cb = e:get('stonehearth:build2:building')
      assert(cb and type(cb._wait_for_terrain) == 'function', 'no ClientBuilding on the entity')
      out.live_class = (cb._wait_for_terrain == CB._wait_for_terrain) and 1 or 0
      out.active_before = (cb._building_active_entity ~= nil) and 1 or 0
      out.listener_before = (cb._terrain_listener ~= nil) and 1 or 0
      assert(cb._terrain_listener == nil, 'a terrain_ready one-shot is already pending')
      if V then V._cell_active = true end
      cb:_wait_for_terrain()
      out.listener = (cb._terrain_listener ~= nil) and 1 or 0
      S469 = { id = id, cb = cb }
      out.answered = 1
   end)
   if not ok then out.err = tostring(err):gsub('[\r\n]+', ' '):sub(-200) end
   return out
end
function M.v469_after(arg)
   local out = { answered = 0 }
   local S = S469
   if not S then out.err = 'not armed'; return out end
   local ok, err = pcall(function()
      local okg, gone = pcall(function()
         local e = radiant.entities.get_entity(S.id)
         return e == nil or not e:is_valid()
      end)
      out.entity_gone = (not okg or gone) and 1 or 0
      if arg and tonumber(arg.peek) == 1 then
         out.answered = 1
         return
      end
      assert(S.cb ~= nil, 'already read')
      local V = _req('patches.v469_terrainready')
      out.listener_left = (S.cb._terrain_listener ~= nil) and 1 or 0
      out.active_left = (S.cb._building_active_entity ~= nil) and 1 or 0
      out.debt = (V and V.debt) and V.debt() or -1
      S.h = S.cb._terrain_listener
      S.weak = setmetatable({ S.cb }, { __mode = 'v' })
      S.cb = nil
      out.answered = 1
   end)
   if not ok then out.err = tostring(err):gsub('[\r\n]+', ' '):sub(-200) end
   return out
end
function M.v469_probe(arg)
   local out = { answered = 0 }
   local S = S469
   if not S or not S.weak then out.err = 'not read'; return out end
   local ok, err = pcall(function()
      out.released = 0
      if arg and tonumber(arg.release) == 1 and S.h ~= nil then
         local h = S.h
         S.h = nil
         out.released = pcall(function() h:destroy() end) and 1 or 0
      end
      collectgarbage('collect')
      collectgarbage('collect')
      out.alive = (S.weak[1] ~= nil) and 1 or 0
      out.handle_kept = (S.h ~= nil) and 1 or 0
      if arg and tonumber(arg.done) == 1 then
         local V = _req('patches.v469_terrainready')
         if V then V._cell_active = false end
         S469 = nil
      end
      out.answered = 1
   end)
   if not ok then out.err = tostring(err):gsub('[\r\n]+', ' '):sub(-200) end
   return out
end

-- V-728 (tools/cells/v728wait.ps1): a REAL CosmeticChildEntityRenderer that the engine constructs by itself while the
-- root entity is withheld from its constructor, then destroyed while it waits. The carrier is a root of evil the server
-- cell places in the world; the client draws it on its own, as it drew the first one: the engine finishes a render
-- entity and builds its component renderers on a later frame, inside its "create render entities" pass, never inside a
-- Lua call (cells_fix 2026-11-15: a draw from Lua constructed nothing before it returned). So the root entity is
-- withheld across frames, and only from the constructor: while the hold lasts, radiant._root_entity is absent from the
-- radiant table and a metatable answers the read. The live class's initialize (AOC's replica, or the census wrapper),
-- AOC's module file and the stock renderer file get nil; every other reader, radiant.update among them, gets the root
-- entity, so the engine never sees it missing and publishes no terrain_ready. The hold ends at the first frame start after the
-- constructor took its not-ready branch, after max_s seconds (20), after max_frames frames (6000), on v728_held
-- {release = 1} and on v728_probe {done = 1}; ending it removes the metatable and puts the field back.
-- The listener is the real one (stock: permanent; fix: an owned one-shot) on the engine's event map; the class under
-- test is not replaced.
--   v728_hold {max_s, max_frames}  starts the hold; the server cell then places the carrier
--   v728_held {release}            whether the hold is over, and then whether a new renderer waits, owns a handle, has
--                                  no child; release=1 ends the hold first
--   v728_after {peek}              peek=1: only whether the renderer's destroy has run (the server destroyed the
--                                  carrier). Otherwise what the destroyed renderer still holds; from then on it is
--                                  kept by a weak reference only
--   v728_probe {done}              two full collections, then whether the renderer is still reachable; done=1 ends
--                                  the cell
-- No terrain_ready is fired (see the V-469 drives). In the control leg the stock listener cannot be removed (stock
-- dropped its handle): it stays, inert, until the client closes. Replies carry numbers and short strings. Harness only.
local S728 = nil
local function _v728_release(S)
   if S.held then
      S.held = false
      if getmetatable(radiant) == S.mt then setmetatable(radiant, nil) end
      rawset(radiant, '_root_entity', S.root)
   end
   local t = S.trace
   if t ~= nil then
      S.trace = nil
      pcall(function() t:destroy() end)
   end
end
function M.v728_hold(arg)
   local out = { answered = 0 }
   local mine = nil   -- this call's hold, so a refused call never touches an earlier one
   local ok, err = pcall(function()
      local V = _req('patches.v728_cosmeticready')
      assert(V and type(V._pending_set) == 'function', 'v728 module missing')
      out.mode = tostring(V.mode)
      assert(V.mode == 'fix' or V.mode == 'census', 'the renderer is neither fixed nor counted')
      assert(S728 == nil, 'already armed')
      local root = rawget(radiant, '_root_entity')
      assert(root ~= nil, 'the world is not ready')
      assert(getmetatable(radiant) == nil, 'radiant already has a metatable')
      local getinfo = debug.getinfo
      assert(type(getinfo) == 'function', 'no debug.getinfo')
      local C = radiant.mods.require('stonehearth.renderers.cosmetic_child_entity.cosmetic_child_entity_renderer')
      local live_init = rawget(C, 'initialize')
      assert(type(live_init) == 'function', 'no initialize on the live class')
      local max_s = tonumber(arg and arg.max_s) or 20
      local max_frames = tonumber(arg and arg.max_frames) or 6000
      local S = { root = root, held = false, hits = 0, frames = 0, verdicts = {}, before = setmetatable({}, { __mode = 'k' }),
                  early0 = V.counters.early, spawns0 = V.counters.spawns, d0 = V.counters.destroyed_early,
                  retired0 = V.counters.retired or 0, failed0 = V.counters.release_failed or 0 }
      for r in pairs(V._pending_set()) do S.before[r] = true end
      local clock, t0 = pcall(radiant.get_realtime)
      S.mt = { __index = function(_, k)
         if k ~= '_root_entity' then return nil end
         local who = getinfo(2, 'Sf')   -- the function that read the field; a pcall here would shift the level
         local f = who and who.func
         if f ~= nil then
            local withheld = S.verdicts[f]
            if withheld == nil then
               -- the constructor is the only reader of this field in either file
               local src = tostring(who.source):gsub('\\', '/'):lower()
               withheld = f == live_init or src:find('cosmetic_child_entity_renderer', 1, true) ~= nil
                  or src:find('v728_cosmeticready', 1, true) ~= nil
               S.verdicts[f] = withheld
            end
            if withheld then
               S.hits = S.hits + 1
               return nil
            end
         end
         return S.root
      end }
      S728, mine = S, S
      V._cell_active = true
      S.held = true
      setmetatable(radiant, S.mt)
      rawset(radiant, '_root_entity', nil)
      S.trace = _radiant.client.trace_render_frame():on_frame_start('aoc v728 cell hold', function()
            S.frames = S.frames + 1
            local over = V.counters.early > S.early0 or S.frames >= max_frames
            if not over and clock then
               local okn, now = pcall(radiant.get_realtime)
               over = okn and (now - t0) >= max_s
            end
            if over then _v728_release(S) end
         end)
      out.held = 1
      out.others_see_root = (radiant._root_entity == root) and 1 or 0
      out.answered = 1
   end)
   if not ok then
      if mine ~= nil then
         _v728_release(mine)
         if S728 == mine then S728 = nil end
         local V = _req('patches.v728_cosmeticready')
         if V then V._cell_active = false end
      end
      out.err = tostring(err):gsub('[\r\n]+', ' '):sub(-200)
   end
   return out
end
function M.v728_held(arg)
   local out = { answered = 0 }
   local S = S728
   if not S then out.err = 'not armed'; return out end
   local ok, err = pcall(function()
      local V = _req('patches.v728_cosmeticready')
      if arg and tonumber(arg.release) == 1 then _v728_release(S) end
      out.held = S.held and 1 or 0
      out.frames, out.hits = S.frames, S.hits
      out.early = V.counters.early - S.early0
      out.spawns = V.counters.spawns - S.spawns0
      out.root_restored = (not S.held and getmetatable(radiant) == nil and rawget(radiant, '_root_entity') == S.root) and 1 or 0
      out.armed = 0
      if not S.held then
         if S.r == nil and S.before ~= nil then
            for r in pairs(V._pending_set()) do
               if not S.before[r] then
                  S.r = r
                  break
               end
            end
            S.before = nil
         end
         if S.r ~= nil then
            out.armed = 1
            out.child = (S.r._child_entity ~= nil) and 1 or 0
            out.owned_handle = (S.r._aoc_v728_listener ~= nil) and 1 or 0
            out.waiting = V._pending_set()[S.r] and 1 or 0
         end
      end
      out.answered = 1
   end)
   if not ok then out.err = tostring(err):gsub('[\r\n]+', ' '):sub(-200) end
   return out
end
function M.v728_after(arg)
   local out = { answered = 0 }
   local S = S728
   if not S then out.err = 'not armed'; return out end
   local ok, err = pcall(function()
      local V = _req('patches.v728_cosmeticready')
      out.destroy_seen = V.counters.destroyed_early - S.d0
      if arg and tonumber(arg.peek) == 1 then
         out.answered = 1
         return
      end
      assert(S.r ~= nil, 'no waiting renderer, or already read')
      out.child_left = (S.r._child_entity ~= nil) and 1 or 0
      out.handle_left = (S.r._aoc_v728_listener ~= nil) and 1 or 0
      out.waiting = V._pending_set()[S.r] and 1 or 0
      out.retired = (V.counters.retired or 0) - S.retired0
      out.release_failed = (V.counters.release_failed or 0) - S.failed0
      out.debt = V.debt and V.debt() or -1
      S.weak = setmetatable({ S.r }, { __mode = 'v' })
      S.r = nil
      out.answered = 1
   end)
   if not ok then out.err = tostring(err):gsub('[\r\n]+', ' '):sub(-200) end
   return out
end
function M.v728_probe(arg)
   local out = { answered = 0 }
   local S = S728
   if not S then out.err = 'not armed'; return out end
   local ok, err = pcall(function()
      collectgarbage('collect')
      collectgarbage('collect')
      out.alive = (S.weak ~= nil and S.weak[1] ~= nil) and 1 or 0
      out.read = (S.weak ~= nil) and 1 or 0
      if arg and tonumber(arg.done) == 1 then
         _v728_release(S)
         out.root_restored = (getmetatable(radiant) == nil and rawget(radiant, '_root_entity') == S.root) and 1 or 0
         local V = _req('patches.v728_cosmeticready')
         if V then V._cell_active = false end
         S728 = nil
      end
      out.answered = 1
   end)
   if not ok then out.err = tostring(err):gsub('[\r\n]+', ' '):sub(-200) end
   return out
end

-- PASTE INTO aoc/patches/v1992_cell.lua (CLIENT endpoint, route aoc:drive_v1992), before the final `return M`.
-- V-495 real pair (tools/cells/v495.ps1). The buildings are real (server cell aoc:drive_v1960 'v495_setup'); the save
-- is the live client service's own save_building_command (the fix's replica, or the stock body with v495_fix=false)
-- with the real server call, the real template write and the real screenshot. Only the RPC plumbing is the cell's:
-- an empty session and a response that counts resolve/reject. The selection is moved with the service's own
-- _update_current_building right after the request is sent, inside the same call, so the completion always runs
-- after the switch. While the cell is up, template_utils.save_building_template_screenshot passes through an
-- observer that notes which building entity each screenshot is taken of.
--   v495_begin  { a, b, e }               the client has the three buildings; observer on; ready = 1 when usable
--   v495_save   { building, switch_to }   select `building`, send the save, select `switch_to` (0 = stay)
--   v495_state  {}                        the last save: resolved/rejected, the screenshot's building and template,
--                                         the template header's preview_image as the game reads it
--   v495_end    { templates = 'a,b' }     observer off, the selection back, the templates deleted with the
--                                         service's own delete_template_command
-- Replies carry numbers and short strings. Harness only.
local V495C = nil

function M.v495_begin(arg)
   local svc = stonehearth.building
   local BS = radiant.mods.require('stonehearth.services.client.building.building_client_service')
   local TU = radiant.mods.require('stonehearth.lib.building.template_utils')
   assert(type(arg) == 'table', 'ids missing')
   local out = { answered = 1, installed = (rawget(BS, '_aoc_v495') == true) and 1 or 0 }
   local function facts(key)
      local id = tonumber(arg[key])
      local present, blueprints, area = 0, -1, -1
      pcall(function()
         if not svc._buildings:contains(id) then return end
         present = 1
         local bc = svc._buildings:get(id):get('stonehearth:build2:building')
         blueprints = bc:get_blueprints():get_size()
         area = bc:get_blueprint_bounds():get_area()
      end)
      out[key .. '_present'], out[key .. '_blueprints'], out[key .. '_bounds_area'] = present, blueprints, area
   end
   facts('a'); facts('b'); facts('e')
   out.ready = (out.a_bounds_area > 0 and out.b_bounds_area > 0 and out.e_present == 1 and out.e_blueprints == 0) and 1 or 0
   if out.ready == 1 and V495C == nil then
      local st = { a = tonumber(arg.a), b = tonumber(arg.b), e = tonumber(arg.e), original = svc._current_building_id,
                   shots = {}, saves = 0, TU = TU, inner = TU.save_building_template_screenshot }
      st.fn = function(building, template_name, ...)
         local id = -1
         pcall(function() id = building:get_id() end)
         st.shots[#st.shots + 1] = { building = id, template = tostring(template_name) }
         return st.inner(building, template_name, ...)
      end
      TU.save_building_template_screenshot = st.fn
      V495C = st
   end
   out.observing = V495C and 1 or 0
   out.current = svc:get_current_building_id()
   return out
end

function M.v495_save(arg)
   local st = assert(V495C, 'v495_begin first')
   local svc = stonehearth.building
   local V = _req('patches.v495_templatesave')
   local from, to = tonumber(arg and arg.building), tonumber(arg and arg.switch_to) or 0
   assert(from, 'building missing')
   assert(st.pending == nil or (st.pending.resolved + st.pending.rejected) > 0, 'the previous save is still in flight')
   svc:_update_current_building(from)
   local c = (V and V.counters) or {}
   local rec = { resolved = 0, rejected = 0, shots0 = #st.shots, current_at_resolve = -1,
                 c0 = { cell_saves = c.cell_saves or 0, cell_moved = c.cell_moved or 0, saves = c.saves or 0,
                        identity_kept = c.identity_kept or 0, delivered = c.delivered or 0 } }
   st.pending = rec
   st.saves = st.saves + 1
   local response = {
      resolve = function() rec.resolved = rec.resolved + 1; rec.current_at_resolve = svc:get_current_building_id() end,
      reject = function() rec.rejected = rec.rejected + 1 end,
   }
   local out = { answered = 1, current_at_request = svc:get_current_building_id() }
   -- the request captures the cell flag: its completion is booked as cell traffic and never takes the receipt
   if V then V._in_cell = true end
   local ok, err = pcall(svc.save_building_command, svc, {}, response, false)
   if V then V._in_cell = false end
   if ok and to ~= 0 then svc:_update_current_building(to) end
   out.sent = ok and 1 or 0
   out.err = ok and '' or (tostring(err):gsub('[\r\n]+', ' ')):sub(-200)
   out.current_after_switch = svc:get_current_building_id()
   return out
end

function M.v495_state(arg)
   local st = V495C
   local svc = stonehearth.building
   local out = { answered = 1, observing = st and 1 or 0, current = svc:get_current_building_id() }
   local rec = st and st.pending
   if not rec then return out end
   out.saves = st.saves
   out.resolved, out.rejected, out.current_at_resolve = rec.resolved, rec.rejected, rec.current_at_resolve
   out.shots = #st.shots - rec.shots0
   local last = out.shots > 0 and st.shots[#st.shots] or nil
   out.shot_building = last and last.building or -1
   out.shot_template = last and last.template or ''
   out.has_template, out.preview, out.revision = 0, '', -1
   if last then
      pcall(function()
         local t = _radiant.res.get_custom_building_template(last.template)
         if t and t.header then
            out.has_template = 1
            out.preview = tostring(t.header.preview_image or '')
            out.revision = tonumber(t.header.revision) or -1
         end
      end)
   end
   local V = _req('patches.v495_templatesave')
   local c = (V and V.counters) or {}
   for k, v0 in pairs(rec.c0) do out['d_' .. k] = (c[k] or 0) - v0 end
   return out
end

function M.v495_end(arg)
   local st = V495C
   local svc = stonehearth.building
   local out = { answered = 1, had = st and 1 or 0, restored = 0, deleted = 0, delete_rejected = 0, listed = 0 }
   if not st then return out end
   V495C = nil
   if st.TU.save_building_template_screenshot == st.fn then
      st.TU.save_building_template_screenshot = st.inner
      out.restored = 1
   end
   -- the selection as it was; when it was one of the cell's own buildings (the client picked it as its first), any
   -- other building of the player, else none, as before the first building
   local target = st.original
   if target == st.a or target == st.b or target == st.e then
      target = nil
      pcall(function()
         for id, b in svc._buildings:each() do
            if id ~= st.a and id ~= st.b and id ~= st.e and radiant.entities.get_player_id(b) == _radiant.client.get_player_id() then target = id break end
         end
      end)
   end
   if target ~= nil then
      svc:_update_current_building(target)
   else
      pcall(svc._set_building_selected, svc, svc._current_building_id, false)
      svc._current_building_id = nil
      svc._sv.current_building = nil
      svc.__saved_variables:mark_changed()
   end
   out.current = svc:get_current_building_id()
   for tid in tostring(arg and arg.templates or ''):gmatch('[^,]+') do
      local response = { resolve = function() out.deleted = out.deleted + 1 end, reject = function() out.delete_rejected = out.delete_rejected + 1 end }
      pcall(svc.delete_template_command, svc, {}, response, tid)
      local okc, listed = pcall(function() return svc._sv.custom_templates:contains(tid) end)
      if okc and listed then out.listed = out.listed + 1 end
   end
   return out
end

-- PASTE INTO aoc/patches/v1992_cell.lua (CLIENT endpoint, route aoc:drive_v1992), before the final `return M`.
-- V-520 client preview (tools/cells/v520preview.ps1). The template was written by the server cell
-- (aoc:drive_v520 'preview_setup'). This runs the call the build menu makes for a template
-- (building_client_service.lua:907: template_utils.load_template_as_temp(id, get_next_bid())) on the live module
-- table, reads the finished TempBuilding's region and its temp structures' own regions, and destroys the temp
-- building as the placement tool does. arg: { template_id, hole_x, hole_y, hole_z } (the hole cube's world minimum
-- in the template's frame). Replies carry numbers and short strings.
function M.v520_preview(arg)
   local V = _req('patches.v520_previewhole')
   local TU = radiant.mods.require('stonehearth.lib.building.template_utils')
   local svc = stonehearth.building
   assert(type(TU) == 'table' and type(TU.load_template_as_temp) == 'function', 'template_utils missing')
   assert(type(arg) == 'table' and arg.template_id, 'template_id missing')
   local Region3, Cube3 = _radiant.csg.Region3, _radiant.csg.Cube3
   local out = { answered = 1, installed = (rawget(TU, '_aoc_v520p') == true) and 1 or 0 }
   local s0 = (V and V.state) and V.state() or {}
   local bid0 = svc:get_next_bid()
   out.bid_before = bid0
   if V then V._cell_active = true end
   local ok, building = pcall(TU.load_template_as_temp, tostring(arg.template_id), bid0)
   if V then V._cell_active = false end
   out.load_ok = (ok and building ~= nil) and 1 or 0
   out.err = ok and '' or (tostring(building):gsub('[\r\n]+', ' ')):sub(-200)
   local s1 = (V and V.state) and V.state() or {}
   for _, k in ipairs({ 'loads', 'stairs_seen', 'kept', 'cell_kept', 'already', 'no_json_hole', 'empty_json_hole', 'restore_errors', 'delivered' }) do
      out['d_' .. k] = (s1[k] or 0) - (s0[k] or 0)
   end
   out.depth = s1.depth or 0
   if out.load_ok ~= 1 then return out end
   out.bid_after = svc:get_next_bid()
   local bc = building:get('stonehearth:build2:temp_building')
   local region, offset = bc:get_region(), bc:get_offset()
   out.area = region:get_area()
   local b = region:get_bounds()
   out.bounds = tostring(b.min) .. '/' .. tostring(b.max)
   out.offset = tostring(offset)
   -- the hole cube inside the preview region: 1 = the stairs are whole there, 0 = the hole is shown
   local p = Point3(tonumber(arg.hole_x), tonumber(arg.hole_y), tonumber(arg.hole_z)) + offset
   out.hole_cell_in_preview = region:intersect_region(Region3(Cube3(p, p + Point3(1, 1, 1)))):get_area()
   -- what is drawn: the temp structures' own destination regions (-1 when they cannot be read)
   out.native_area, out.children = -1, 0
   pcall(function()
      local ec = building:get_component('entity_container')
      local sum, count = 0, 0
      for _, child in ec:each_child() do
         count = count + 1
         local dst = child:get_component('destination')
         if dst then sum = sum + dst:get_region():get():get_area() end
      end
      out.native_area, out.children = sum, count
   end)
   -- finish unregisters every data entry (temp_building.lua:127-132): nothing of this load may stay registered
   local registered = 0
   for bid = bid0, out.bid_after + 8 do
      local okh, has = pcall(function() return svc:has_data(bid) end)
      if okh and has then registered = registered + 1 end
   end
   out.registered = registered
   radiant.entities.destroy_entity(building)
   out.entity_valid_after = building:is_valid() and 1 or 0
   return out
end

-- V-1102 (tools/cells/sixreal.ps1): the live MiningZoneRenderer on a REAL mining zone the server cell designated.
-- arm puts a pass-through recorder on the class's _update (the fix's replica in the fix leg, ACE's body with
-- v1102_fix=false): it calls what was installed, unchanged, and reads beside it. The first time a renderer is seen a
-- sync trace is put on its own boxed terrain-cut region, so every real change notice of that region is counted in
-- both legs. The updates themselves come from the game: the datastore trace (the server's suspend/resume) and
-- stonehearth:ui_mode_changed (the HUD view the zone and mining tools use).
--   minecut {op='arm'}            the recorder; remembers the view mode
--   minecut {op='mode', mode}     stonehearth.renderer:set_ui_mode
--   minecut {op='read', zone}     that zone's updates, HUD updates and change notices (the engine delivers a
--                                 notice after the update call has returned, so they are counted, not paired),
--                                 whether the cut equalled the designated region and the outline existed after each
--                                 HUD update, the cut's area now; V-1102's counters since arm (every zone's)
--   minecut {op='stop'}           the class method and the view mode put back, the traces destroyed
local MC = nil
function M.minecut(arg)
   local op = tostring(type(arg) == 'table' and arg.op)
   local MZR = radiant.mods.require('stonehearth.renderers.mining_zone.mining_zone_renderer')
   assert(type(MZR) == 'table' and type(MZR._update) == 'function', 'MiningZoneRenderer missing')
   local V = _req('patches.v1102_cutkeep')
   local c = V and V.counters or {}
   if op == 'arm' then
      assert(MC == nil, 'minecut already armed')
      local SYNC = _radiant.dm.TraceCategories.SYNC_TRACE
      local prev = MZR._update
      local st = { prev = prev, zones = {}, traces = {}, seen = setmetatable({}, { __mode = 'k' }),
                   mode0 = stonehearth.renderer:get_ui_mode(),
                   c0 = { updates = c.updates or 0, kept = c.kept or 0, copied = c.copied or 0, clear_kept = c.clear_kept or 0,
                          cleared = c.cleared or 0, faults = c.faults or 0 } }
      st.rec = function(self, ...)
         local z = st.seen[self]
         if not z then
            z = { updates = 0, hud = 0, notices = 0, hud_equal = 0, hud_outline = 0, last_area = -1, last_hud = -1 }
            st.seen[self] = z
            pcall(function()
               st.zones[self._entity:get_id()] = z
               -- the callback holds only the counter table, never the trace
               st.traces[#st.traces + 1] = self._boxed_region:trace('aoc cell v1102', SYNC)
                  :on_changed(function()
                        z.notices = z.notices + 1
                     end)
            end)
         end
         z.updates = z.updates + 1
         local r = { pcall(prev, self, ...) }
         pcall(function()
            local hud = self:_in_hud_mode()
            z.last_hud = hud and 1 or 0
            local box = self._boxed_region:get()
            z.last_area = box:get_area()
            if hud then
               z.hud = z.hud + 1
               local location = radiant.entities.get_world_grid_location(self._entity)
               local want = self._datastore:get_data().region:get():translated(location)
               if box:equals(want) then z.hud_equal = z.hud_equal + 1 end
               if self._outline_node then z.hud_outline = z.hud_outline + 1 end
            end
         end)
         if not r[1] then error(r[2], 0) end
         return unpack(r, 2)
      end
      MZR._update = st.rec
      if V then V._cell_active = true end
      MC = st
      return { armed = 1, mode = tostring(st.mode0), installed = (V and V.orig) and 1 or 0 }
   end
   assert(MC, 'minecut not armed')
   if op == 'mode' then
      stonehearth.renderer:set_ui_mode(tostring(arg.mode))
   elseif op == 'stop' then
      if MZR._update == MC.rec then MZR._update = MC.prev end
      for _, t in ipairs(MC.traces) do
         pcall(function() t:destroy() end)
      end
      pcall(function() stonehearth.renderer:set_ui_mode(MC.mode0 or 'normal') end)
      if V then V._cell_active = false end
      MC = nil
      return { stopped = 1 }
   elseif op ~= 'read' then
      error('minecut: unknown op ' .. op)
   end
   local z = MC.zones[tonumber(type(arg) == 'table' and arg.zone) or -1] or {}
   local c0 = MC.c0
   return {
      mode = tostring(stonehearth.renderer:get_ui_mode()), seen = z.updates and 1 or 0, updates = z.updates or 0, hud = z.hud or 0,
      notices = z.notices or 0, hud_equal = z.hud_equal or 0, hud_outline = z.hud_outline or 0,
      last_area = z.last_area or -1, last_hud = z.last_hud or -1, installed = (V and V.orig) and 1 or 0,
      fix_updates = (c.updates or 0) - c0.updates, kept = (c.kept or 0) - c0.kept, copied = (c.copied or 0) - c0.copied,
      clear_kept = (c.clear_kept or 0) - c0.clear_kept, cleared = (c.cleared or 0) - c0.cleared, faults = (c.faults or 0) - c0.faults,
   }
end

-- G-1340 (tools/cells/rendedge.ps1), V-1274: a switch back to the game's Water stage that fails, and whose repair
-- fails too, is owed until it succeeds. STAGED, at the module's engine seam: the call that puts the game's Water stage
-- on raises twice (a transient failure); every call that goes through reaches the real engine. The unmixed sky is
-- V-1001's word, spoken here by the cell (W.sky(false)), twice: at the first the switch and its repair fail, at the
-- second the engine answers again. The game's own sky updates then continue (mixing), and the pass comes back on.
function M.waterowed()
   local W = _req('patches.v1274_waterpass')
   assert(W and W.lab and W._env and W.sky, 'v1274 module missing')
   local out = {}
   local s0 = W.lab('state')
   out.pass0, out.mixed0, out.fix, out.lab0 = s0.pass_n, s0.mixed_n, s0.fix_n, tostring(s0.lab)
   if s0.pass_n ~= 1 or s0.lab ~= '' then
      out.err = 'the pass is not on (or a lab mode holds the stages): no carrier'
      return out
   end
   local real, thrown, calls = W._env.set_stage, 0, {}
   W._env.set_stage = function(id, on)
      calls[#calls + 1] = id .. '=' .. (on and '1' or '0')
      if id == W.LOOP and on and thrown < 2 then
         thrown = thrown + 1
         error('staged transient stage failure', 0)
      end
      return real(id, on)
   end
   local ok, err = pcall(function()
      W.sky(false)
      local s1 = W.lab('state')
      out.owed1, out.pass1, out.thrown1, out.calls1 = s1.owed_n or -1, s1.pass_n, thrown, #calls
      W.sky(false)
      local s2 = W.lab('state')
      out.owed2, out.pass2, out.recovered2 = s2.owed_n or -1, s2.pass_n, s2.recovered or -1
   end)
   W._env.set_stage = real
   out.calls = table.concat(calls, ' ')
   out.faults = W.counters.faults
   if not ok then out.err = tostring(err) end
   return out
end

-- G-1340, V-1256: the LOD 0 stages are AOC's only while the materials that carry their context are. The certificate
-- itself is read on the game's real manifests (cert). refuse STAGES the answer another mod's voxel material would
-- give, at the module's seam, and runs the module's own run(): the stage set it writes goes to the real engine.
-- restore puts the seam back and runs again.
local LM = nil
function M.lod0mat(arg)
   local op = tostring(type(arg) == 'table' and arg.op)
   local V = _req('patches.v1256_lod0')
   assert(V and V._deps and V.state and V.run, 'v1256 module missing')
   local out = {}
   if op == 'refuse' then
      assert(LM == nil, 'already refused')
      assert(type(V._deps.materials) == 'function', 'the module has no materials seam')
      LM = { real = V._deps.materials }
      V._cell_active = true
      V._deps.materials = function() return false, 'another mod overrides the voxel material (staged by the cell)' end
      local ok, st = pcall(V.run)
      out.ran = ok and tostring(st) or ('fault ' .. tostring(st))
   elseif op == 'restore' then
      assert(LM, 'nothing staged')
      V._deps.materials = LM.real
      LM = nil
      local ok, st = pcall(V.run)
      V._cell_active = false
      out.ran = ok and tostring(st) or ('fault ' .. tostring(st))
   elseif op ~= 'state' then
      error('lod0mat: unknown op ' .. op)
   end
   local s = V.state()
   out.state, out.on, out.refused, out.faults, out.asserts, out.lod0, out.stock = tostring(s.state), s.on, s.refused or -1, s.faults, s.asserts, s.lod0, s.stock
   out.staged = LM and 1 or 0
   local PC = _req('lib.pipeline_cert')
   out.cert, out.cert_why = -1, ''
   if PC and type(PC.aoc_lod0) == 'function' then
      local okc, yes, why = pcall(PC.aoc_lod0)
      out.cert = (okc and yes == true) and 1 or 0
      out.cert_why = tostring(okc and why or yes)
   end
   return out
end

-- V-1207 (tools/cells/g1438.ps1; addendum CR-889 on V-120's zone gate): a REAL ZoneRenderer made on the real render
-- entity of the entity the server cell placed; its nodes are drawn by the game's own bodies. STAGED: the next
-- designation draw raises once (a node gone mid-draw) at the instance's own _regenerate_designation_node; every other
-- call reaches the real method. The same size, and later the same colors, are then asked again: with the addendum the
-- retry reaches the game's draw (the failed values were not remembered); with the diagnosis bit off the gate answers
-- from the values it wrote before the call. Identical calls afterwards are still skipped. The renderer is destroyed.
function M.zonefail(arg)
   local V = _req('patches.v120_client')
   local ZR = radiant.mods.require('stonehearth.renderers.zone_renderer')
   local P2, C4 = _radiant.csg.Point2, _radiant.csg.Color4
   local out = { gate = rawget(ZR, '_sperf_old_set_size') and 1 or 0, publish_after = (V and V.publish_after) and 1 or 0 }
   local e = radiant.entities.get_entity(tonumber(type(arg) == 'table' and arg.id) or -1)
   assert(e and e:is_valid(), 'no client entity for the id')
   local re = _radiant.client.get_render_entity(e)
   assert(re, 'no render entity')
   local retried0 = (V and V.c1207) and V.c1207.retried or 0
   local zr = ZR(re)
   local real = ZR._regenerate_designation_node
   local draws, throws, armed = 0, 0, false
   rawset(zr, '_regenerate_designation_node', function(self, ...)
      draws = draws + 1
      if armed then
         armed = false
         throws = throws + 1
         error('staged: the designation node is gone mid-draw', 0)
      end
      return real(self, ...)
   end)
   local ok, err = pcall(function()
      zr:set_designation_colors(C4(10, 20, 30, 40), C4(50, 60, 70, 80))
      zr:set_size(P2(3, 3))
      out.first_draws = draws
      armed = true
      out.size_raised = pcall(zr.set_size, zr, P2(4, 4)) and 0 or 1
      local d1 = draws
      zr:set_size(P2(4, 4))
      out.size_retry_draws = draws - d1
      armed = true
      out.color_raised = pcall(zr.set_designation_colors, zr, C4(11, 21, 31, 41), C4(51, 61, 71, 81)) and 0 or 1
      local d2 = draws
      zr:set_designation_colors(C4(11, 21, 31, 41), C4(51, 61, 71, 81))
      out.color_retry_draws = draws - d2
      local d3 = draws
      zr:set_size(P2(4, 4))
      zr:set_designation_colors(C4(11, 21, 31, 41), C4(51, 61, 71, 81))
      out.same_after_draws = draws - d3
   end)
   out.throws = throws
   out.retried = ((V and V.c1207) and V.c1207.retried or 0) - retried0
   pcall(function() (zr.destroy or zr.__user_destroy)(zr) end)
   if not ok then out.err = tostring(err) end
   return out
end

-- V-716 (tools/cells/g1438.ps1; addendum CR-889 on V-117): the live FishTrapRenderer of the real fish trap the server
-- cell places AFTER arm. arm puts pass-through recorders on the class's _update and _on_ui_mode_changed (each calls
-- the installed body unchanged; a renderer made after arm holds the recorder as its ui_mode_changed listener). The
-- HUD view is switched with the game's own set_ui_mode; V-117's _on_ui_mode_changed makes the trace, whose state push
-- may arrive during push_object_state. Only draws made inside a mode change are attributed to it, so the pit's water
-- spreading in between adds nothing. read: per trap the draws of each entry and exit, whether it shows an outline
-- and has a water region, and V-117's counters since arm. stop puts the class methods and the view mode back.
local FH = nil
local FH_KEYS = { 'entries', 'exits', 'traces_created', 'traces_destroyed', 'entry_sync', 'merged' }
function M.fishhud(arg)
   local op = tostring(type(arg) == 'table' and arg.op)
   local FTR = radiant.mods.require('stonehearth_ace.renderers.fish_trap.fish_trap_renderer')
   assert(type(FTR) == 'table' and type(FTR._update) == 'function', 'FishTrapRenderer missing')
   local V = _req('patches.v117_fishtrap')
   local c = V and V.counters or {}
   if op == 'arm' then
      assert(FH == nil, 'fishhud already armed')
      local st = { prev = FTR._update, prev_mode = FTR._on_ui_mode_changed, traps = {}, inst = setmetatable({}, { __mode = 'v' }),
                   mode0 = stonehearth.renderer:get_ui_mode(), c0 = {}, depth = 0, inside = 0 }
      for _, k in ipairs(FH_KEYS) do st.c0[k] = c[k] or 0 end
      local function trap(self)
         local id = -1
         pcall(function() id = self._entity:get_id() end)
         local t = st.traps[id]
         if not t then t = { draws = 0, entry = {}, exit = {} }; st.traps[id] = t end
         st.inst[id] = self
         return t
      end
      st.rec = function(self, ...)
         local t = trap(self)
         t.draws = t.draws + 1
         if st.depth > 0 then st.inside = st.inside + 1 end
         return st.prev(self, ...)
      end
      st.rec_mode = function(self, ...)
         local t = trap(self)
         local before, d0 = rawget(self, '_ui_view_mode'), st.inside
         st.depth = st.depth + 1
         local r = { pcall(st.prev_mode, self, ...) }
         st.depth = st.depth - 1
         local after = rawget(self, '_ui_view_mode')
         if before ~= after then
            local list = (after == 'hud') and t.entry or t.exit
            list[#list + 1] = st.inside - d0
         end
         if not r[1] then error(r[2], 0) end
         return unpack(r, 2)
      end
      FTR._update = st.rec
      FTR._on_ui_mode_changed = st.rec_mode
      FH = st
      return { armed = 1, mode = tostring(st.mode0), installed = rawget(FTR, '_sperf_v117') and 1 or 0, merge = (V and V.merge) and 1 or 0 }
   end
   assert(FH, 'fishhud not armed')
   if op == 'mode' then
      stonehearth.renderer:set_ui_mode(tostring(arg.mode))
      return { mode = tostring(arg.mode) }
   elseif op == 'stop' then
      if FTR._update == FH.rec then FTR._update = FH.prev end
      if FTR._on_ui_mode_changed == FH.rec_mode then FTR._on_ui_mode_changed = FH.prev_mode end
      pcall(function() stonehearth.renderer:set_ui_mode(FH.mode0 or 'normal') end)
      FH = nil
      return { stopped = 1 }
   elseif op ~= 'read' then
      error('fishhud: unknown op ' .. op)
   end
   local id = tonumber(arg.trap) or -1
   local t = FH.traps[id] or { draws = 0, entry = {}, exit = {} }
   local out = { mode = tostring(stonehearth.renderer:get_ui_mode()), draws = t.draws,
                 entry_draws = table.concat(t.entry, ','), exit_draws = table.concat(t.exit, ','),
                 installed = rawget(FTR, '_sperf_v117') and 1 or 0, merge = (V and V.merge) and 1 or 0,
                 seen = FH.inst[id] and 1 or 0, outline = -1, region = -1, trace = -1 }
   for _, k in ipairs(FH_KEYS) do out[k] = (c[k] or 0) - (FH.c0[k] or 0) end
   local f = FH.inst[id]
   if f then
      pcall(function()
         out.outline = f._water_region_node and 1 or 0
         out.trace = f._datastore_trace and 1 or 0
         local data = f._datastore._sv or f._datastore:get_data()
         out.region = (data and data.water_region) and 1 or 0
      end)
   end
   return out
end

return M
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 1b82a8c3
