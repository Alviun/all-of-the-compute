--[[
   V-667 client probe (endpoint client, gated by mods.aoc.drive_rpc; harness only). Creates
   a disposable stairs widget entity in the client VM -- the same create path the building
   editor uses -- reads its mob ignore_gravity flag and destroys it. The fix leg reports the
   flag set (cell counter of v667_stairsgravity), the control leg the shipped false.
   The reply carries numeric mirrors only (V-360 rule), never the key `n`.
]]

local V667Handler = class()

local WIDGET = 'stonehearth:build2:entities:stairs_widget'

function V667Handler:v667_probe(...)
   local _, response = ...
   -- Client-endpoint replies carry no booleans at all: the degraded remoting encoder turns
   -- `true` into an empty JSON value (batch130 control leg), which breaks the whole reply.
   if radiant.util.get_config('drive_rpc', false) ~= true then
      response:resolve({ ok_n = 0, reason = 'drive_rpc off' })
      return
   end
   local V = require 'patches.v667_stairsgravity'
   V._cell_active = true
   local ok, r = pcall(function()
      local e = radiant.entities.create_entity(WIDGET)
      local mob = e:add_component('mob')
      local flag = mob and mob:get_ignore_gravity()
      local widget = e:get_component('stonehearth:build2:stairs_widget')
      local has_widget = widget and 1 or 0
      -- Outside the editor no blueprint trace was attached; StairsWidget:destroy (:32) indexes it
      -- unconditionally, so give this throwaway widget an inert one before destroying it.
      if widget and rawget(widget, '_blueprint_trace') == nil then
         rawset(widget, '_blueprint_trace', { destroy = function() end })
      end
      radiant.entities.destroy_entity(e)
      return { ignore_gravity_n = (flag == true) and 1 or 0, has_widget_component_n = has_widget }
   end)
   V._cell_active = false
   if not ok then
      response:resolve({ ok_n = 0, err = tostring(r) })
      return
   end
   local c = V.counters or {}
   r.ok_n = 1
   r.creates = c.creates or 0; r.corrected = c.corrected or 0; r.cell_corrected = c.cell_corrected or 0; r.delivered = c.delivered or 0; r.fix_err = c.err or 0
   response:resolve(r)
end

return V667Handler
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file c9e3a251
