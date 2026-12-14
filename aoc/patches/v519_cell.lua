--[[
   V-519 cell (route aoc:drive_v519, CLIENT endpoint, via call_handlers/cell_dispatch_handler.lua; gated by
   mods.aoc.drive_rpc; harness only).

   The page opens a fresh building and starts the REAL stairs tool the way the palette does (tool_palette.js:118-124
   -> _issueToolCommand :38-52 -> radiant.call_obj('stonehearth.building', 'do_tool_command',
   'draw_new_stairs_command') -> BuildingService:draw_new_stairs_command, building_client_service.lua:1007-1010).
   This cell only stands in for the input devices, on that live tool:
     keys   a synthetic keyboard event through the tool's own InputCapture:_dispatch (input_capture.lua:47-63), the
            hop a native key takes after InputService:_dispatch_input (input_service.lua:51-87). The engine's
            Bindings class has no setter (actions_for_combo / is_action_active / any_actions_active only), so the
            pressed action is answered by a scripted stand-in through V519._cell_bindings, raised only around each
            dispatch. The stock body (control leg) reads the native binding system and therefore sees no key.
     mouse  synthetic mouse events through the same capture at a screen point whose real scene query hits flat
            terrain: preview (move), commit (left click) and cancel (right click).
   The tool is marked _aoc_v519_cell, so every call on it books cell counters and the receipt is never consumed.
   Commits are recorded by a read-only pass-through on the client service instance's add_stairs.
   Replies carry numbers and strings only, never the key `n`.
     probe                         composition, pins, current building, counters
     attach                        the live tool: class identity, capture order, start facing; marks it
     observe                       the live tool without marking it (delivery: a real key press stays natural)
     key{presses,start,lock}       presses 'left,right,none,...' (empty: only set the start facing)
     find{w,h}                     a screen point over flat terrain (no mutation)
     mouse{kind,x,y}               move | click | cancel
     spy{on}                       commit recorder on/off
     state                         readings
     destroy{building}             the fixture building through the client service's own server handle
     cleanup                       lower the seam, remove the recorder, unmark
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v519_cell'))

local CLASS = 'stonehearth.services.client.building.stairs_tool'
local DATA = 'stonehearth.lib.building.stairs_data'
local ACTIONS = { left = 'build:rotate:left', right = 'build:rotate:right' }

local rl = { commits = {}, own_mouse = {} }

local function V()
   local m = require 'patches.v519_stairsrotate'   -- not a tail call: env.lua resolves the requiring module from this frame
   return m
end

local function nm(f)
   return V().facing_name(f)
end

local function p3s(p)
   if p == nil then return 'nil' end
   return string.format('%d,%d,%d', p.x, p.y, p.z)
end

local function counters(out)
   for k, v in pairs(V().counters) do out['v519_' .. k] = v end
   out.v519_seam_n = (V()._cell_bindings ~= nil) and 1 or 0
end

local function tool()
   local t = rl.tool
   assert(t ~= nil, 'attach has not run')
   return t
end

local function tool_state(out)
   local t = rl.tool
   if not t then out.tool_n = 0; return end
   out.tool_n = 1
   out.facing = nm(t._facing)
   out.state = tostring(t._state)
   out.valid_n = t:is_valid() and 1 or 0
   out.start_pos = p3s(t._start_pos)
   out.end_pos = p3s(t._end_pos)
   out.height = tonumber(t._height) or -1
   out.box_n = (t._boxid ~= nil) and 1 or 0
   out.capture_live_n = (t._input_capture ~= nil and not t._input_capture:_is_destroyed()) and 1 or 0
   local los = rawget(t, '_last_on_start')
   out.preview_src = (los == nil) and 'none' or (rl.own_mouse[los] and 'cell' or 'native')
   out.commits = #rl.commits
   local last = rl.commits[#rl.commits]
   out.commit_facing = last and last.facing or 'none'
   out.commit_start = last and last.start or 'none'
   out.commit_end = last and last.finish or 'none'
   out.commit_height = last and last.height or -1
end

local function run(fn)
   local out = { ok_n = 0 }
   local ok, err = pcall(fn, out)
   if ok then out.ok_n = 1 else out.err = tostring(err) end
   return out
end

function CELL.probe()
   return run(function(out)
      local M = V()
      local C = radiant.mods.require(CLASS)
      local live = rawget(C, '_on_keyboard_event')
      out.wrapped_n = rawget(C, '_aoc_v519') == true and 1 or 0
      out.replica_n = (live == M.on_keyboard_event) and 1 or 0
      local stock = (out.replica_n == 1) and M.orig or live
      local d = debug.getinfo(stock, 'S')
      out.stock_span = tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined)
      out.stock_hash = tostring(M.body_hash(stock))
      out.stock_pin = M.PINS.on_keyboard_event[4]
      out.stock_pin_n = (out.stock_hash == out.stock_pin and out.stock_span == '243-268') and 1 or 0
      out.building = tonumber(stonehearth.building:get_current_building_id()) or -1
      local active = rawget(stonehearth.building, '_tool')
      out.active_tool = (active == nil) and 'none' or ((getmetatable(active) == C) and 'stairs' or 'other')
      counters(out)
   end)
end

function CELL.attach()
   return run(function(out)
      local C = radiant.mods.require(CLASS)
      local SD = radiant.mods.require(DATA)
      local t = rawget(stonehearth.building, '_tool')
      out.found_n = (t ~= nil) and 1 or 0
      assert(t ~= nil, 'no active building tool')
      out.class_n = (getmetatable(t) == C) and 1 or 0
      assert(out.class_n == 1, 'the active tool is not a StairsTool')
      -- the live tool's own facing constant is the one the replica's StairsData holds (same module table)
      out.fresh_const_n = rawequal(t._facing, SD.EAST) and 1 or 0
      local cap = t._input_capture
      out.capture_n = (cap ~= nil) and 1 or 0
      local stack = stonehearth.input._stack or {}
      local top = nil
      for i = #stack, 1, -1 do
         if not stack[i]:_is_destroyed() then top = stack[i]; break end
      end
      out.capture_top_n = (top ~= nil and rawequal(top, cap)) and 1 or 0
      out.stack_len = #stack
      rawset(t, '_aoc_v519_cell', true)
      out.marked_n = 1
      rl.tool = t
      rl.cap = cap
      tool_state(out)
      counters(out)
      log:always('V519CELL attach class=%d top=%d facing=%s', out.class_n, out.capture_top_n, out.facing)
   end)
end

-- The delivery path: reads the live tool WITHOUT marking it, so a real key press on it is natural traffic.
function CELL.observe()
   return run(function(out)
      local C = radiant.mods.require(CLASS)
      local t = rawget(stonehearth.building, '_tool')
      out.found_n = (t ~= nil) and 1 or 0
      out.class_n = (t ~= nil and getmetatable(t) == C) and 1 or 0
      out.marked_n = (t ~= nil and rawget(t, '_aoc_v519_cell') == true) and 1 or 0
      if out.class_n == 1 then
         rl.tool = t
         rl.cap = t._input_capture
         tool_state(out)
      end
      out.building = tonumber(stonehearth.building:get_current_building_id()) or -1
      counters(out)
   end)
end

local function key_event()
   return { type = _radiant.client.Input.KEYBOARD, keyboard = { key = 0, mods = 0, down = true } }
end

function CELL.key(arg)
   arg = type(arg) == 'table' and arg or {}
   return run(function(out)
      local t = tool()
      local SD = radiant.mods.require(DATA)
      assert(rl.cap ~= nil and not rl.cap:_is_destroyed(), 'the tool capture is gone')
      -- isolate the key arms from a native hover: only the cell's own mouse event may drive the preview
      local los = rawget(t, '_last_on_start')
      out.native_hover_n = (los ~= nil and not rl.own_mouse[los]) and 1 or 0
      if out.native_hover_n == 1 then t._last_on_start = nil end
      if arg.start then
         local f = SD[tostring(arg.start)]
         assert(f ~= nil, 'unknown start facing ' .. tostring(arg.start))
         t._facing = f
      end
      out.start = nm(t._facing)
      local prev_lock = rawget(t, '_rotation_disabled')
      if tonumber(arg.lock) == 1 then t._rotation_disabled = true end
      local M = V()
      local seq, cons = {}, {}
      local consumed = 0
      local err = nil
      for press in tostring(arg.presses or ''):gmatch('[^,]+') do
         local action = ACTIONS[press]
         assert(action ~= nil or press == 'none', 'unknown press ' .. press)
         M._cell_bindings = { is_action_active = function(_, a) return action ~= nil and a == action end }
         local okd, r = pcall(function() return rl.cap:_dispatch(key_event()) end)
         M._cell_bindings = nil
         if not okd then err = tostring(r); break end
         if r == true then consumed = consumed + 1 end
         cons[#cons + 1] = (r == true) and '1' or '0'
         seq[#seq + 1] = nm(t._facing)
      end
      t._rotation_disabled = prev_lock
      assert(err == nil, err)
      out.seq = table.concat(seq, ',')
      out.consumed_seq = table.concat(cons, ',')
      out.consumed = consumed
      out.own_preview_n = (rawget(t, '_last_on_start') ~= nil and rl.own_mouse[rawget(t, '_last_on_start')]) and 1 or 0
      tool_state(out)
      counters(out)
   end)
end

-- First result the stairs tool itself would take (stairs_tool.lua:53-79 with ignore_blueprints false), accepted
-- only on flat terrain whose stairs base is the climb point (the horizontal branch, :209-224).
local function flat_hit(x, y, build_util)
   local results = _radiant.client.query_scene(x, y)
   for r in results:each_result() do
      local e = r.entity
      if e and e:is_valid() and e:get_uri() ~= 'stonehearth:terrain:water' then
         if e:get_id() ~= radiant._root_entity_id then return nil end
         local nrm = r.normal
         if not (nrm and nrm.x == 0 and nrm.y == 1 and nrm.z == 0) then return nil end
         local climb = r.brick + nrm
         local base = build_util.get_stairs_base(climb)
         if base == nil or not (base == climb) then return nil end
         return r.brick
      end
   end
   return nil
end

local function scan(w, h, build_util)
   local cx, cy = w / 2, h / 2
   local best, bx, by, bd = nil, 0, 0, math.huge
   for y = math.floor(h * 0.3), math.floor(h * 0.7), 16 do
      for x = math.floor(w * 0.3), math.floor(w * 0.7), 16 do
         local brick = flat_hit(x, y, build_util)
         if brick then
            local d = (x - cx) * (x - cx) + (y - cy) * (y - cy)
            if d < bd then best, bx, by, bd = brick, x, y, d end
         end
      end
   end
   return best, bx, by
end

function CELL.find(arg)
   arg = type(arg) == 'table' and arg or {}
   return run(function(out)
      local w, h = tonumber(arg.w) or 0, tonumber(arg.h) or 0
      assert(w > 64 and h > 64, 'page size too small (' .. tostring(w) .. 'x' .. tostring(h) .. '); a minimized window has no scene')
      local build_util = radiant.mods.require('stonehearth.lib.build_util')
      local brick, x, y = scan(w, h, build_util)
      out.found_n = (brick ~= nil) and 1 or 0
      out.x, out.y = x, y
      out.brick = p3s(brick)
      rl.point = brick and { x = x, y = y } or nil
   end)
end

local function mouse_event(x, y, downs, ups, held)
   local m = { x = x, y = y, dx = 0, dy = 0, wheel = 0 }
   function m:down(i) return downs ~= nil and downs[i] == true end
   function m:up(i) return ups ~= nil and ups[i] == true end
   function m:button(i) return held ~= nil and held[i] == true end
   rl.own_mouse[m] = true
   return { type = _radiant.client.Input.MOUSE, mouse = m }
end

function CELL.mouse(arg)
   arg = type(arg) == 'table' and arg or {}
   return run(function(out)
      tool()
      assert(rl.cap ~= nil and not rl.cap:_is_destroyed(), 'the tool capture is gone')
      local x, y = tonumber(arg.x), tonumber(arg.y)
      assert(x and y, 'no screen point')
      local kind = tostring(arg.kind)
      local cap = rl.cap
      if kind == 'move' then
         cap:_dispatch(mouse_event(x, y))
      elseif kind == 'click' then
         cap:_dispatch(mouse_event(x, y, { [1] = true }, nil, { [1] = true }))
         cap:_dispatch(mouse_event(x, y, nil, { [1] = true }))
      elseif kind == 'cancel' then
         cap:_dispatch(mouse_event(x, y, { [2] = true }, nil, { [2] = true }))
         cap:_dispatch(mouse_event(x, y, nil, { [2] = true }))
      else
         error('unknown mouse kind ' .. kind)
      end
      out.kind = kind
      tool_state(out)
      counters(out)
   end)
end

function CELL.spy(arg)
   arg = type(arg) == 'table' and arg or {}
   return run(function(out)
      local BS = stonehearth.building
      if tonumber(arg.on) == 1 then
         assert(rawget(BS, 'add_stairs') == nil, 'add_stairs already shadowed on the service instance')
         local real = BS.add_stairs
         assert(type(real) == 'function', 'add_stairs missing')
         rl.commits = {}
         rawset(BS, 'add_stairs', function(self, p1, p2, height, stride, style, facing, brush)
            rl.commits[#rl.commits + 1] = { facing = nm(facing), start = p3s(p1), finish = p3s(p2), height = tonumber(height) or -1 }
            return real(self, p1, p2, height, stride, style, facing, brush)
         end)
         rl.spy = true
      else
         rawset(BS, 'add_stairs', nil)
         rl.spy = nil
      end
      out.spy_n = rl.spy and 1 or 0
   end)
end

function CELL.state()
   return run(function(out)
      tool_state(out)
      out.building = tonumber(stonehearth.building:get_current_building_id()) or -1
      counters(out)
   end)
end

function CELL.destroy(arg)
   arg = type(arg) == 'table' and arg or {}
   return run(function(out)
      local id = tonumber(arg.building)
      assert(id and id > 0, 'no building id')
      local BS = stonehearth.building
      out.exists_before_n = BS:get_building(id) and 1 or 0
      if out.exists_before_n == 1 then
         _radiant.call_obj(BS._build_service, 'destroy_building_command', id)
      end
      out.building = id
   end)
end

function CELL.gone(arg)
   arg = type(arg) == 'table' and arg or {}
   return run(function(out)
      local id = tonumber(arg.building) or -1
      out.exists_n = (id > 0 and stonehearth.building:get_building(id)) and 1 or 0
   end)
end

function CELL.cleanup()
   return run(function(out)
      local M = V()
      M._cell_bindings = nil
      if rawget(stonehearth.building, 'add_stairs') ~= nil then rawset(stonehearth.building, 'add_stairs', nil) end
      if rl.tool then rawset(rl.tool, '_aoc_v519_cell', nil) end
      out.spy_left_n = (rawget(stonehearth.building, 'add_stairs') ~= nil) and 1 or 0
      tool_state(out)
      counters(out)
      rl = { commits = {}, own_mouse = {} }
   end)
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v519_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 78950b3a
