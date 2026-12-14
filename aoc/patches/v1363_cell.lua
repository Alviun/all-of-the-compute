--[[
   V-363 native pair, client half (CLIENT route aoc:drive_v1363 via call_handlers/cell_dispatch_handler.lua, pseudo-id
   1363; gated by mods.aoc.drive_rpc; harness only). Module under test: patches/v363_fix.lua.

   'arm'      wraps the live DefenseZoneRenderer.initialize (stock, or V-363's owner hook in the fix leg) with a
              capture: each new renderer is recorded by entity id, and its ZoneRenderer instance gets instance-level
              counters on _regenerate_designation_node / _regenerate_ground_node that call the class methods (stock
              set_region and V-363's body both call them through the instance). The V-363 module is put in cell mode
              (V363F._in_cell) so a skip here books cell_skips and never the product receipt.
   'read' {id} the captured renderer of that zone entity: rebuild counts, the designation node's identity token,
              the committed region as raw rects in canonical order, the hud verdict, node presence and the module's
              counters (installed, owned, cell_skips, skipped, rebuilt, delivered)
   'disarm'   restores DefenseZoneRenderer.initialize (only while it is still the capture) and leaves cell mode
]]

local CELL = {}
local DZ_MOD = 'stonehearth.renderers.defense_zone.defense_zone_renderer'
local ZR_MOD = 'stonehearth.renderers.zone_renderer'
local st = nil

local function v363()
   -- a plain call inside a closure (not pcall(require, ...), not a tail call): env.lua resolves the mod from the frame
   local ok, M = pcall(function()
      local m = require('patches.v363_fix')
      return m
   end)
   return ok and type(M) == 'table' and M or nil
end

local function rects_of(region)
   local out = {}
   if region == nil then return 'nil' end
   for r in region:each_cube() do
      out[#out + 1] = { r.min.x, r.min.y, r.max.x, r.max.y }
   end
   table.sort(out, function(a, b)
      for i = 1, 4 do if a[i] ~= b[i] then return a[i] < b[i] end end
      return false
   end)
   local s = {}
   for _, t in ipairs(out) do s[#s + 1] = string.format('%.17g,%.17g,%.17g,%.17g', t[1], t[2], t[3], t[4]) end
   return #s .. ':' .. table.concat(s, ';')
end

function CELL.drive(cmd, arg)
   arg = arg or {}
   if cmd == 'arm' then
      assert(st == nil, 'already armed')
      local DZ = radiant.mods.require(DZ_MOD)
      local ZR = radiant.mods.require(ZR_MOD)
      assert(type(DZ) == 'table' and type(ZR) == 'table', 'renderer classes missing')
      local live = DZ.initialize
      local s = { DZ = DZ, ZR = ZR, live = live, by_id = {}, captured = 0 }
      local capture
      capture = function(self, render_entity, datastore)
         local r = live(self, render_entity, datastore)
         local ok = pcall(function()
            local zr = rawget(self, '_zone_renderer')
            if zr == nil then return end
            local rec = { inst = self, zr = zr, d = 0, g = 0 }
            rawset(zr, '_regenerate_designation_node', function(z) rec.d = rec.d + 1; return ZR._regenerate_designation_node(z) end)
            rawset(zr, '_regenerate_ground_node', function(z) rec.g = rec.g + 1; return ZR._regenerate_ground_node(z) end)
            s.by_id[self._entity:get_id()] = rec
            s.captured = s.captured + 1
         end)
         if not ok then s.capture_err = (s.capture_err or 0) + 1 end
         return r
      end
      s.capture = capture
      DZ.initialize = capture
      local M = v363()
      if M then M._in_cell = true end
      st = s
      return { armed = true, fix_installed = (M and rawget(DZ, '_sperf_v363f') == true) and 1 or 0 }
   elseif cmd == 'read' then
      assert(st, 'not armed')
      local id = tonumber(arg.id)
      local rec = id and st.by_id[id]
      local M = v363()
      local c = M and M.counters or {}
      local out = { found = rec and 1 or 0, captured = st.captured, capture_err = st.capture_err or 0,
                    cell_skips = c.cell_skips or -1, skipped = c.skipped or -1, rebuilt = c.rebuilt or -1,
                    owned = c.owned or -1, delivered = c.delivered or -1 }
      if rec then
         local zr = rec.zr
         out.d = rec.d
         out.g = rec.g
         out.node = tostring(rawget(zr, '_designation_node'))
         out.node_present = rawget(zr, '_designation_node') ~= nil and 1 or 0
         out.hud = zr:_show_hud_view() and 1 or 0
         out.region = rects_of(rawget(zr, '_region'))
         out.owned_by_fix = rawget(zr, '_sperf_v363f_owned') == true and 1 or 0
      end
      return out
   elseif cmd == 'disarm' then
      if not st then return { restored = 0 } end
      local restored = 0
      if st.DZ.initialize == st.capture then st.DZ.initialize = st.live; restored = 1 end
      local M = v363()
      if M then M._in_cell = false end
      st = nil
      return { restored = restored }
   end
   error('unknown command ' .. tostring(cmd))
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file d05dcab8
