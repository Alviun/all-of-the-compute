--[[
   V-671 host cell on demand (route aoc:drive_v671 via call_handlers/cell_dispatch_handler.lua,
   gated by mods.aoc.drive_rpc; harness only). Creates a disposable rabbit (stock
   stonehearth:rabbit_biped:female_1 root, no placement in the world) and sets the fur style
   through ACE's own change_customization: the fix leg records the AOC copy path in the
   style info (cell counter), the control leg the stock path; a non-mapped style keeps the
   stock path in both legs. The entity is destroyed afterwards; nothing persists.
     probe   brown2_path, brown_path, counters
]]

local CELL = {}
local STOCK_BROWN2 = '/stonehearth/data/materials/material_maps/rabbit_biped_fur_brown2_material_map.json'

function CELL.probe()
   local V = require 'patches.v671_rabbitmaps'
   V._cell_active = true
   local ok, r = pcall(function()
      local e = radiant.entities.create_entity('stonehearth:rabbit_biped:female_1', { owner = 'player_1' })
      local cc = e:get_component('stonehearth:customization')
      assert(cc, 'customization component missing on the rabbit')
      local out = {}
      -- The rabbit index (female_customizations.json) keeps the fur maps under subcategory skin_color.
      cc:change_customization('skin_color', 'brown_2')
      local s = cc:get_added_styles('skin_color')
      out.brown2_path = s and tostring(s.file_path) or ''
      out.brown2_style = s and tostring(s.style) or ''
      cc:change_customization('skin_color', 'brown')
      local s2 = cc:get_added_styles('skin_color')
      out.brown_path = s2 and tostring(s2.file_path) or ''
      out.aoc_copy_loads_n = (type(radiant.resources.load_json(V.MAP[STOCK_BROWN2])) == 'table') and 1 or 0
      radiant.entities.destroy_entity(e)
      return out
   end)
   V._cell_active = false
   if not ok then return { ok = false, ok_n = 0, err = tostring(r) } end
   local c = V.counters or {}
   r.ok = true; r.ok_n = 1
   r.adds = c.adds or 0; r.substituted = c.substituted or 0; r.cell_substituted = c.cell_substituted or 0; r.delivered = c.delivered or 0; r.fix_err = c.err or 0
   r.expected_aoc_path = V.MAP[STOCK_BROWN2]
   return r
end

function CELL.drive(cmd, arg)
   local fn = cmd and CELL[cmd]
   assert(cmd ~= 'drive' and type(fn) == 'function', 'unknown command')
   return fn(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 1610c213
