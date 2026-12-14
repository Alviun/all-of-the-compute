--[[
   V-488 hover probe (client VM, aoc:drive_v488; harness boots only through drive_rpc).
   The selection outline is itself a hilight request (selection_service.lua:268), and the hover hilight
   (hilight_service.lua:103) uses the same native hilight_entity. This probe finds a static hoverable entity with the
   hilight service's own scene query, then lets the host toggle one hilight request and the HQ Selected stage
   directly, so paired screenshots can show whether hover outlines are drawn by that stage. Cleanup releases the
   request and writes back the stage state V-488 last confirmed (stock's always-on when the fix is off).
]]

local V488 = require 'patches.v488_selectedstage'

local M = {}
local _target = nil
local _req = nil

local function stage(on)
   _radiant.renderer.set_pipeline_stage_enabled('Selected', on == true)
end

local function release()
   if _req then
      local r = _req
      _req = nil
      r:destroy()
   end
end

local function find(w, h)
   local root = radiant._root_entity_id
   local flag = _radiant.renderer.QueryFlags.UNSELECTABLE
   local best, bx, by, bd = nil, 0, 0, math.huge
   local cx, cy = w / 2, h / 2
   for y = math.floor(h * 0.25), math.floor(h * 0.75), 24 do
      for x = math.floor(w * 0.25), math.floor(w * 0.75), 24 do
         local results = _radiant.client.query_scene(x, y)
         for r in results:each_result() do
            local e = r.entity
            if e and e:is_valid() and e:get_id() ~= root then
               local re = _radiant.client.get_render_entity(e)
               if re and not re:has_query_flag(flag) then
                  -- static only: citizens and animals carry attributes and may walk out of the crop
                  if not e:get_component('stonehearth:attributes') then
                     local d = (x - cx) * (x - cx) + (y - cy) * (y - cy)
                     if d < bd then best, bx, by, bd = e, x, y, d end
                  end
                  break
               end
            end
         end
      end
   end
   return best, bx, by
end

function M.drive(cmd, arg)
   arg = type(arg) == 'table' and arg or {}
   if cmd == 'find' then
      release()
      if stonehearth.selection:get_selected() ~= nil then
         stonehearth.selection:select_entity(nil)
      end
      local e, x, y = find(tonumber(arg.w) or 0, tonumber(arg.h) or 0)
      _target = e
      -- the mouse hover is a separate hilight request; it must not sit on the target
      local hov = stonehearth.hilight:get_hilighted()
      local hov_id = (hov and hov:is_valid()) and hov:get_id() or 0
      return {
         found = e ~= nil, id = e and e:get_id() or 0, uri = e and e:get_uri() or '', x = x, y = y, hovered_id = hov_id,
         selected_nil = stonehearth.selection:get_selected() == nil,
         v488_armed = V488._armed == true, v488_stage_on = V488._stage_on == true,
      }
   elseif cmd == 'hilight' then
      assert(_target and _target:is_valid(), 'no target')
      if arg.on == true then
         if not _req then _req = stonehearth.hilight:hilight_entity(_target) end
      else
         release()
      end
      return { hilight = _req ~= nil, stage_on = V488._stage_on == true }
   elseif cmd == 'stage' then
      stage(arg.on)
      return { stage = arg.on == true }
   elseif cmd == 'state' then
      local row = V488.row and V488.row('STATE') or ''
      return { stage_on = V488._stage_on == true, armed = V488._armed == true, row = row,
         selected_nil = stonehearth.selection:get_selected() == nil }
   elseif cmd == 'select' then
      -- through the real selection service, as a click does
      assert(_target and _target:is_valid(), 'no target')
      stonehearth.selection:select_entity(arg.on == true and _target or nil)
      return { selected = stonehearth.selection:get_selected() ~= nil, stage_on = V488._stage_on == true }
   elseif cmd == 'cleanup' then
      release()
      stage(V488._stage_on ~= false)
      _target = nil
      return { restored_stage = V488._stage_on ~= false }
   end
   error('unknown command ' .. tostring(cmd))
end

return M
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file fbb1cee3
