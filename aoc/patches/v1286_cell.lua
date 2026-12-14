--[[
   V-286 targeted HOST cell (CLIENT route aoc:drive_v1286 via call_handlers/cell_dispatch_handler.lua, pseudo-id 1286;
   gated by mods.aoc.drive_rpc; harness only). Module under test: patches/v286_rulerrebuild.lua.

   'run' drives one real ACE XYZRulerWidget (the class the range selector builds its rulers from) on real render nodes
   in one call, with the module in cell mode (V286._in_cell) so a skip books cell_skipped and never the receipt.
   Observations are identity facts read in the VM (rawequal on the node slots), not tostring tokens:
     repeat_same      identical set_points x3 kept the same render and text node (fix 3, stock 0)
     str_rebuilt/str_text, nil_rebuilt/nil_text   label '6' -> 'nil' -> nil: both rebuild, the text node is gone at nil
     color_rebuilt    a new Color4 rebuilds
     hidden_cleared, show_built, after_show_same   hide tears down, show rebuilds, an identical call after it reuses
     base_a_rebuilt/base_a_same/base_b_rebuilt     two real group nodes as bases: each switch rebuilds, a repeat reuses
   plus the forms the production snapshot admits (RenderRootNode and node types) and the module counter deltas.
   'render' { id, ref } (read only) reports the client's view of two entity ids: store, uri, parent, location, render
   entity -- the V-286 carrier research for range_selector.lua:893.
   'screen' { id, from, to } (read only) gives the screen positions of the voxels along an extensible object's first
   rotation for the natural delivery's real cursor.
]]

local CELL = {}
local CLASS = 'stonehearth_ace.services.client.selection.xyz_ruler_widget'

local function v286()
   -- a plain call inside a closure (not pcall(require, ...), not a tail call): env.lua resolves the mod from the frame
   local ok, M = pcall(function()
      local m = require('patches.v286_rulerrebuild')
      return m
   end)
   return ok and type(M) == 'table' and M or nil
end

local function delta(c, c0, k)
   return (c[k] or 0) - (c0[k] or 0)
end

-- Read only (V-286 carrier research): what the client holds for one entity id -- whether the client store has it, its
-- uri, parent, location and whether a render entity exists (range_selector.lua:893 indexes get_render_entity's result).
local function _render_facts(id)
   local out = { id = id or -1, client_entity = 0, valid = 0, render = 0, uri = '', parent = -1, loc = '' }
   local e = id and radiant.entities.get_entity(id)
   if not e then return out end
   out.client_entity = 1
   local okV, v = pcall(function() return e:is_valid() end)
   out.valid = (okV and v == true) and 1 or 0
   if out.valid ~= 1 then return out end
   pcall(function() out.uri = e:get_uri() end)
   pcall(function()
      local p = e:get_component('mob') and e:get_component('mob'):get_parent()
      out.parent = p and p:get_id() or -1
   end)
   pcall(function() out.loc = tostring(radiant.entities.get_world_grid_location(e)) end)
   local okR, re = pcall(_radiant.client.get_render_entity, e)
   out.render = (okR and re ~= nil) and 1 or 0
   out.render_err = okR and '' or tostring(re)
   return out
end

-- Read only (V-286 delivery): screen positions of the voxels along an extensible object's first rotation (voxel
-- centres, local -> world as the range selector does, range_selector.lua:645), so the harness can put the real OS
-- cursor on one of them.
local function _screen_points(id, from, to)
   local out = { id = id or -1, points = '', ok_n = 0 }
   local e = id and radiant.entities.get_entity(id)
   if not (e and e:is_valid()) then return out end
   local data = radiant.entities.get_component_data(e, 'stonehearth_ace:extensible_object')
   local rot = data and data.rotations and data.rotations[1]
   if not (rot and rot.origin and rot.direction) then return out end
   local cam = _radiant.renderer.get_camera()
   local P3 = _radiant.csg.Point3
   local o, d = rot.origin, rot.direction
   local pts = {}
   for k = from, to do
      local lp = P3(math.floor(o.x + d.x * k) + 0.5, math.floor(o.y + d.y * k) + 0.5, math.floor(o.z + d.z * k) + 0.5)
      local sp = cam:world_to_screen(radiant.entities.local_to_world(lp, e))
      pts[#pts + 1] = string.format('%d:%.1f:%.1f', k, sp.x, sp.y)
   end
   out.points = table.concat(pts, ',')
   out.ok_n = 1
   return out
end

function CELL.drive(cmd, arg)
   if cmd == 'counters' then
      -- read only: a copy of the module's counters (the delivery cell reports deltas around its real input)
      local M = v286()
      local out = { module_n = M and 1 or 0, in_cell = (M and M._in_cell) and 1 or 0 }
      for k, v in pairs(M and M.counters or {}) do if type(v) == 'number' then out['c_' .. k] = v end end
      -- the active selection tools (stonehearth.selection._all_tools): is the range selector live, and what has its
      -- input done to it so far
      local tools, n = {}, 0
      pcall(function()
         for tool, active in pairs(stonehearth.selection._all_tools or {}) do
            n = n + 1
            if #tools < 4 then
               -- a range selector's cached region, read raw (get_current_region would recalculate and re-render):
               -- nil after an update means no ruler can be drawn (no length or an invalid range)
               local region = string.format('%s/refresh=%s', rawget(tool, '_current_region') ~= nil and 'set' or 'nil',
                  tostring(rawget(tool, '_region_needs_refresh')))
               tools[#tools + 1] = string.format('%s active=%s len=%s rot=%s last_brick=%s capture=%s rulers=%s action=%s region=%s',
                  tostring(rawget(tool, '_reason')), tostring(active), tostring(rawget(tool, '_length')), tostring(rawget(tool, '_rotation')),
                  tostring(rawget(tool, '_last_brick')), tostring(rawget(tool, '_input_capture') ~= nil),
                  tostring(rawget(tool, '_x_ruler') ~= nil), tostring(rawget(tool, '_action')), region)
            end
         end
      end)
      out.tools_n = n
      out.tools = table.concat(tools, ' ; ')
      -- the input service's own gate and its capture stack, newest first (InputService:_dispatch_input drops every
      -- event while _ui_has_capture is set, and the first capture returning true ends the walk)
      pcall(function()
         local input = stonehearth.input
         out.ui_has_capture = tostring(rawget(input, '_ui_has_capture'))
         local stack, rows = rawget(input, '_stack') or {}, {}
         out.stack_n = #stack
         for i = #stack, math.max(1, #stack - 5), -1 do
            local c = stack[i]
            rows[#rows + 1] = string.format('%d:%s%s', i, tostring(rawget(c, 'description')), rawget(c, '_destroyed') and '(destroyed)' or '')
         end
         out.stack = table.concat(rows, ' | ')
      end)
      return out
   end
   if cmd == 'pick' then
      -- read only: every scene-query result under the given screen points, in ray order (selector_util
      -- get_selected_brick takes the first axis-aligned one its filter does not ignore; the range selector accepts
      -- only its own intersection nodes)
      local out = { rows = '' }
      local rows = {}
      for xs, ys in tostring(arg and arg.points or ''):gmatch('([%d%.]+):([%d%.]+)') do
         local x, y = tonumber(xs), tonumber(ys)
         local hits = {}
         pcall(function()
            for res in _radiant.client.query_scene(x, y):each_result() do
               if #hits >= 4 then break end
               local uri = '?'
               pcall(function() uri = res.entity and res.entity:get_uri() or 'nil' end)
               hits[#hits + 1] = string.format('%s "%s" b=%s n=%s', uri, tostring(res.node_name), tostring(res.brick), tostring(res.normal))
            end
         end)
         rows[#rows + 1] = string.format('(%s,%s)=[%s]', xs, ys, table.concat(hits, ' / '))
      end
      out.rows = table.concat(rows, ' ; ')
      return out
   end
   if cmd == 'input_watch' then
      -- cell-scoped pass-through counter on the input service instance (removed by { on = false }): how many real
      -- events reach Lua at all, and how many arrive while the UI capture gate is set
      local input = stonehearth.input
      local on = type(arg) == 'table' and arg.on == true
      if on then
         if rawget(input, '_dispatch_input') == nil then
            local w = { mouse = 0, keyboard = 0, other = 0, ui_gated = 0, handled = 0 }
            CELL._watch = w
            local real = input._dispatch_input
            rawset(input, '_dispatch_input', function(self, e)
               local t = e and e.type
               if t == _radiant.client.Input.MOUSE then w.mouse = w.mouse + 1
               elseif t == _radiant.client.Input.KEYBOARD then w.keyboard = w.keyboard + 1
               else w.other = w.other + 1 end
               if rawget(self, '_ui_has_capture') then w.ui_gated = w.ui_gated + 1 end
               local r = real(self, e)
               if r then w.handled = w.handled + 1 end
               return r
            end)
         end
      else
         rawset(input, '_dispatch_input', nil)
      end
      local out = { on_n = on and 1 or 0, removed_n = rawget(input, '_dispatch_input') == nil and 1 or 0 }
      for k, v in pairs(CELL._watch or {}) do out['w_' .. k] = v end
      return out
   end
   if cmd == 'screen' then
      return _screen_points(tonumber(arg and arg.id), tonumber(arg and arg.from) or 1, tonumber(arg and arg.to) or 6)
   end
   if cmd == 'render' then
      local out = { target = _render_facts(tonumber(arg and arg.id)), ref = _render_facts(tonumber(arg and arg.ref)) }
      return out
   end
   if cmd ~= 'run' then error('unknown command ' .. tostring(cmd)) end
   local RW = radiant.mods.require(CLASS)
   assert(type(RW) == 'table', 'XYZRulerWidget missing')
   local M = v286()
   local c = M and M.counters or {}
   local c0 = {}
   for k, v in pairs(c) do c0[k] = v end
   local out = { fix_installed = rawget(RW, '_sperf_v286') == true and 1 or 0,
                 root_type = type(rawget(_G, 'RenderRootNode')), run_err = '' }
   local P3, C4 = _radiant.csg.Point3, _radiant.csg.Color4
   local w, base_a, base_b
   if M then M._in_cell = true end
   local ok, err = pcall(function()
      local S, F, N = P3(10, 40, 10), P3(16, 40, 10), P3(0, 0, 1)
      local function put(label) w:set_points(S, F, 'x', N, label) end
      local function same(a, b) return rawequal(a, b) and 1 or 0 end

      -- a baseless ruler, as the range selector builds them
      w = RW()
      w:set_color(C4(0, 0, 0, 128))
      put('6')
      local r0, t0 = w._render_node, w._text_node
      out.built = (r0 ~= nil and t0 ~= nil) and 1 or 0
      out.node_type = type(r0)
      out.text_type = type(t0)
      local n = 0
      for _ = 1, 3 do
         put('6')
         if rawequal(w._render_node, r0) and rawequal(w._text_node, t0) then n = n + 1 end
      end
      out.repeat_same = n

      put('nil')
      local r1 = w._render_node
      out.str_rebuilt = 1 - same(r1, r0)
      out.str_text = w._text_node ~= nil and 1 or 0
      put(nil)
      out.nil_rebuilt = 1 - same(w._render_node, r1)
      out.nil_text = w._text_node ~= nil and 1 or 0

      local r2 = w._render_node
      w:set_color(C4(255, 0, 0, 128))
      put(nil)
      out.color_rebuilt = 1 - same(w._render_node, r2)

      w:hide()
      out.hidden_cleared = (w._render_node == nil and w._text_node == nil) and 1 or 0
      w:show()
      local r4 = w._render_node
      out.show_built = r4 ~= nil and 1 or 0
      put(nil)
      out.after_show_same = same(w._render_node, r4)

      base_a = RenderRootNode:add_group_node('aoc v286 cell a')
      base_b = RenderRootNode:add_group_node('aoc v286 cell b')
      out.base_type = type(base_a)
      w:set_base_node(base_a)
      put('6')
      local r5 = w._render_node
      out.base_a_rebuilt = 1 - same(r5, r4)
      put('6')
      out.base_a_same = same(w._render_node, r5)
      w:set_base_node(base_b)
      put('6')
      out.base_b_rebuilt = 1 - same(w._render_node, r5)

      w:destroy()
      out.destroyed = (w._render_node == nil and w._text_node == nil) and 1 or 0
      w = nil
   end)
   if not ok then out.run_err = tostring(err) end
   -- teardown whatever the run left
   local torn = 0
   if w ~= nil then pcall(function() w:destroy() end); torn = torn + 1 end
   for _, b in ipairs({ base_a or false, base_b or false }) do
      if b then
         local okd = pcall(function() b:destroy() end)
         if okd then torn = torn + 1 end
      end
   end
   out.bases_destroyed = torn
   if M then M._in_cell = false end
   out.in_cell_restored = (M == nil or M._in_cell == false) and 1 or 0
   for _, k in ipairs({ 'cell_skipped', 'skipped', 'delivered', 'rebuilt', 'miss_no_sig', 'miss_node', 'no_commit', 'err' }) do
      out['d_' .. k] = delta(c, c0, k)
   end
   return out
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file fb442bf1
