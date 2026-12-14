--[[
   V-558 cell (CLIENT route aoc:drive_v558 via call_handlers/cell_dispatch_handler.lua, gated by mods.aoc.drive_rpc;
   harness only). The input itself is real: tools/cells/v558.ps1 moves the OS cursor, turns the wheel and clicks over
   the game window, so the engine delivers native mouse events through InputService:_dispatch_input to the build
   editor capture. This module only opens/closes the module's cell window (V558._cell_window: while it is open the
   module books w_* counters and never the receipt), toggles the negative controls and replays the recorded cursor
   coordinates through the same query/walk/lookup the stock handler performs, to measure the discarded work.
     probe    composition: mode, wrapper, pins, the capture's place in the input stack, E11, tool/UI state, counters
     window   { on, alternate } open/close the window (alternate: every second real event takes the stock path)
     tool     { on } a dummy tool registered with the selection service (stock's first guard then returns)
     ui       { on } InputService's UI-capture flag (the dispatch then returns before any capture)
     walk     replays query_scene + the walk to the first selectable + the blueprint/building lookups at the recorded
              coordinates (outside a dispatch, so no E11 memo): iterations, hits, microseconds
     state    counters
     cleanup  { close } alternate, tool and UI flag restored; the window stays open unless close = 1, so OS pointer
              events after the run (cursor parking, window activation) book w_* and cannot print the receipt
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v558_cell'))

local cl = { tool = nil, ui_prev = nil, ui_set = false }

local function V()
   local m = require 'patches.v558_inputquery'   -- not a tail call: env.lua resolves the requiring module from this frame
   return m
end

local function _now_us()
   local h = rawget(_G, '_host')
   if h and type(h.get_realtime_us) == 'function' then
      local ok, v = pcall(h.get_realtime_us, h)
      if ok and type(v) == 'number' then return v end
   end
   return nil
end

local function _counters(out)
   local Vm = V()
   for k, v in pairs(Vm.counters) do out['c_' .. k] = v end
   out.coords = #Vm._coords
end

function CELL.probe(arg)
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      local Vm = V()
      local BES = radiant.mods.require('stonehearth.services.client.build_editor.build_editor_service')
      out.mode = tostring(Vm.mode)
      out.wrapper_live_n = (type(BES) == 'table' and BES._on_mouse_event == Vm.on_mouse_event) and 1 or 0
      out.orig_pinned_n = (Vm.orig ~= nil and Vm._matches(Vm.orig, Vm.PINS.on_mouse_event)) and 1 or 0
      out.live_stock_pinned_n = (type(BES) == 'table' and Vm._matches(rawget(BES, '_on_mouse_event'), Vm.PINS.on_mouse_event)) and 1 or 0
      local stack = stonehearth.input and stonehearth.input._stack or {}
      out.stack_len = #stack
      out.capture_index = -1
      for i, cap in ipairs(stack) do
         if cap.description == 'BuildEditorService wall dragging' then out.capture_index = i end
      end
      out.captures_above = out.capture_index > 0 and (#stack - out.capture_index) or -1
      local IS = radiant.mods.require('stonehearth.services.client.input.input_service')
      out.e11_n = (type(IS) == 'table' and rawget(IS, '_sperf_old__dispatch_input') ~= nil) and 1 or 0
      out.wall_dragging = tostring(radiant.util.get_config('enable_wall_dragging', true))
      out.tool_active_n = stonehearth.selection:is_tool_active() and 1 or 0
      out.ui_capture_n = (stonehearth.input and stonehearth.input._ui_has_capture) and 1 or 0
      out.window_n = Vm._cell_window and 1 or 0
      out.nonce = tostring(radiant.util.get_config('v558_nonce', 'none'))
      _counters(out)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.window(arg)
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      local Vm = V()
      local on = arg and (arg.on == true or arg.on == 1)
      if on and not Vm._cell_window then Vm._coords = {} end
      Vm._cell_window = on and true or false
      Vm._cell_alternate = (on and arg and (arg.alternate == true or arg.alternate == 1)) and true or false
      out.window_n = Vm._cell_window and 1 or 0
      out.alternate_n = Vm._cell_alternate and 1 or 0
      _counters(out)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.tool(arg)
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      local on = arg and (arg.on == true or arg.on == 1)
      if on then
         assert(cl.tool == nil, 'cell tool already registered')
         cl.tool = { destroy = function(self) stonehearth.selection:register_tool(self, false) end }
         stonehearth.selection:register_tool(cl.tool, true)
      elseif cl.tool then
         stonehearth.selection:register_tool(cl.tool, false)
         cl.tool = nil
      end
      out.tool_active_n = stonehearth.selection:is_tool_active() and 1 or 0
      _counters(out)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.ui(arg)
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      local on = arg and (arg.on == true or arg.on == 1)
      local input = stonehearth.input
      if on then
         assert(not cl.ui_set, 'cell UI flag already set')
         cl.ui_prev = rawget(input, '_ui_has_capture')
         cl.ui_set = true
         input._ui_has_capture = true
      elseif cl.ui_set then
         input._ui_has_capture = cl.ui_prev
         cl.ui_set = false
         cl.ui_prev = nil
      end
      out.ui_capture_n = input._ui_has_capture and 1 or 0
      _counters(out)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

-- The stock handler's work at one coordinate (build_editor_service.lua:131-151), timed in two parts.
function CELL.walk(arg)
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      local Vm = V()
      local build_util = radiant.mods.require('stonehearth.lib.build_util')
      assert(type(build_util) == 'table', 'build_util missing')
      local flag = _radiant.renderer.QueryFlags.UNSELECTABLE
      local n, iters, imax, sel, bps, blds, q_us, w_us = 0, 0, 0, 0, 0, 0, 0, 0
      for i, co in ipairs(Vm._coords) do
         if i > 32 then break end
         n = n + 1
         local t0 = _now_us()
         local results = _radiant.client.query_scene(co[1], co[2])
         local t1 = _now_us()
         local selected, it = nil, 0
         for r in results:each_result() do
            it = it + 1
            local re = _radiant.client.get_render_entity(r.entity)
            if re and not re:has_query_flag(flag) then
               selected = r.entity
               break
            end
         end
         local bp, building
         if selected then
            sel = sel + 1
            bp = build_util.get_blueprint_for(selected)
            building = bp and build_util.get_building_for(bp)
         end
         local t2 = _now_us()
         if bp then bps = bps + 1 end
         if building then blds = blds + 1 end
         iters = iters + it
         if it > imax then imax = it end
         if t0 and t1 and t2 then q_us = q_us + (t1 - t0); w_us = w_us + (t2 - t1) end
      end
      out.coords_replayed = n
      out.iterations = iters
      out.iterations_max = imax
      out.selectable = sel
      out.blueprints = bps
      out.buildings = blds
      out.query_us = math.floor(q_us + 0.5)
      out.walk_lookup_us = math.floor(w_us + 0.5)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.state(arg)
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      _counters(out)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.cleanup(arg)
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      local Vm = V()
      if arg and (arg.close == true or arg.close == 1) then Vm._cell_window = false end
      Vm._cell_alternate = false
      if cl.tool then stonehearth.selection:register_tool(cl.tool, false); cl.tool = nil end
      if cl.ui_set then stonehearth.input._ui_has_capture = cl.ui_prev; cl.ui_set = false; cl.ui_prev = nil end
      out.tool_active_n = stonehearth.selection:is_tool_active() and 1 or 0
      out.ui_capture_n = stonehearth.input._ui_has_capture and 1 or 0
      out.window_n = Vm._cell_window and 1 or 0
      _counters(out)
   end)
   if not ok then out.err = tostring(err) end
   out.ok_n = 1
   return out
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v558_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 3f0becdf
