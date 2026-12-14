--[[
   V-520 (gate v520_fix, default ON since G-930 (2026-09-12) after the fix/control/persistence cells; kill switch mods.aoc.v520_fix=false; SP-only via
   lib.mp_gate; P5). A stairs blueprint's hole region (BuildingData.add_hole, building_data.lua:203-211) is
   carried by BuildingData:_init as constructor argument 19 (:46-61: `hole_region or Region3()`), but
   three StairsData paths rebuild the data without that argument and so replace an existing hole with an
   empty region:
     - StairsData:_new (stairs_data.lua:232-276) reads params.hole_region/self.hole_region at :250 and
       never passes it at :255-273 -- every copy (add_hole's own _new, set_style/set_facing, rotate
       :387-391, the template export's _new({}) in template_utils :307) loses the hole;
     - StairsData:dangerous_rotate (:310-355) computes new_hole_region at :334 and re-inits without it;
     - StairsData_FromJson (ACE template_utils.lua:121-150, stock :118-147) reads b.hole_region through
       BuildingData_FromJson and drops it at :139-149 -- every template import loses the hole.

   Form: narrow WRAPPERS, no replica. _new: the stock body runs, then the copy's hole_region is set to
   params.hole_region or self.hole_region (what argument 19 would have stored). dangerous_rotate: the
   rotated hole is computed FIRST with the same pure BuildingData.rotate the body uses (:334), the stock
   body re-inits self, then the rotated hole is set. Import: the game VM has no getfenv/setfenv/
   debug.getupvalue (seam probe, batch167), so the module-environment helper StairsData_FromJson cannot
   be reached; the hole is restored at the placement path instead -- an outer wrapper on
   template_utils.load_template_from_data (ACE :636-769, stock :633-760; the server placement entry
   behind BuildingService.load_building/load_building_from_data) recomputes the template's bid map
   exactly as _bidmap_from_json does (:373-403: every data bid plus room/roof wall ids, sorted, base_id+i)
   and records the JSON hole of every stairs entry under its NEW bid; an inner wrapper on
   Building:add_blueprint (building.lua:482-493), active only inside that call and for that building,
   loads the JSON hole into the freshly imported StairsData before the stock body rotates
   (dangerous_rotate :687-692) and defers the build (:760-764). The client-side temp preview
   (load_template_as_temp, building_client_service.lua:907) stays stock: the preview shows the stairs
   without the hole, the placed building keeps it (documented residual). Every pin (file basename + line
   span) is checked before the first mutation; a foreign wrapper or a drifted body SKIPs; unknown shapes
   run stock; a failing restore is counted and logged, never thrown into the import.

   One bounded `V520 DELIVERED #1` receipt the first time a NON-EMPTY hole is kept where the shipped path
   would have emptied it; cell provenance (V520._cell_active) goes to cell_kept.
]]

local MPGate = require 'lib.mp_gate'

local V520 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v520'))
local _installed = false
local _c = { new_calls = 0, new_kept = 0, rotate_calls = 0, rotate_kept = 0, import_calls = 0, import_kept = 0,
             import_already = 0, import_unmatched = 0, import_errors = 0, map_errors = 0,
             empty_passthrough = 0, cell_kept = 0, delegated_mp = 0, delivered = 0 }
V520.counters = _c
V520._cell_active = false
local STAIRS_URI = 'stonehearth:build2:entities:stairs_blueprint'
local _ctx = {}   -- stack of live load_template_from_data calls { building_id, holes[new bid] = json, pending }

local function _basename(short_src)
   local s = tostring(short_src):gsub('\\', '/')
   return s:match('([^/]+)%.lua$') or s
end

local function _pin(fn, name, src, spans)
   assert(type(fn) == 'function', name .. ' missing')
   local d = debug.getinfo(fn, 'S')
   local base = _basename(d.short_src)
   for _, sp in ipairs(spans) do
      if base == src and d.linedefined == sp[1] and d.lastlinedefined == sp[2] then return fn end
   end
   error(name .. ' drifted: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined), 0)
end

local function _non_empty(region)
   if region == nil then return false end
   local ok, area = pcall(function() return region:get_area() end)
   return ok and type(area) == 'number' and area > 0
end

local function _receipt(where)
   if V520._cell_active then
      _c.cell_kept = _c.cell_kept + 1
      return
   end
   if _c.delivered == 0 then
      _c.delivered = 1
      log:always('V520 DELIVERED #1 a stairs blueprint kept its hole region through %s (the shipped path rebuilt the stairs with an empty hole)', where)
   end
end

-- The template's old-bid -> new-bid map, exactly as template_utils._bidmap_from_json (:386-403) with
-- _collect_bids_from_data (:373-384) builds it: every entry's bid plus room/roof wall ids, sorted ascending,
-- numbered base_id + i.
local function _bidmap(json_root, base_id)
   local seen = {}
   for _, json in pairs(json_root) do
      if type(json) == 'table' then
         seen[tonumber(json.bid)] = true
         if (json.__classname == 'stonehearth:RoomData' or json.__classname == 'stonehearth:RoofData') and json.wall_map and json.wall_map.lookup then
            for pt, walls in pairs(json.wall_map.lookup) do
               if pt ~= 'size' then
                  for _, wall in ipairs(walls) do seen[tonumber(wall.wall_id)] = true end
               end
            end
         end
      end
   end
   local keys = {}
   for k in pairs(seen) do if k ~= nil then keys[#keys + 1] = k end end
   table.sort(keys, function(a, b) return a < b end)
   local map = {}
   for i, k in ipairs(keys) do map[k] = i + base_id end
   return map
end

-- Wraps the three seams; exposed for the offline test. `StairsData`/`BuildingData`/`Building` are the live
-- classes, `TU` the template_utils module table.
function V520._wrap(StairsData, BuildingData, TU, Building)
   assert(type(StairsData) == 'table', 'StairsData missing')
   assert(type(BuildingData) == 'table', 'BuildingData missing')
   assert(type(TU) == 'table', 'template_utils missing')
   assert(type(Building) == 'table', 'Building component class missing')
   assert(rawget(StairsData, '_aoc_v520') == nil and rawget(TU, '_aoc_v520') == nil and rawget(Building, '_aoc_v520') == nil, 'already patched')
   local old_new = _pin(StairsData._new, 'StairsData._new', 'stairs_data', { { 232, 276 } })
   local old_rotate = _pin(StairsData.dangerous_rotate, 'StairsData.dangerous_rotate', 'stairs_data', { { 310, 355 } })
   _pin(BuildingData._init, 'BuildingData._init', 'building_data', { { 46, 61 } })
   -- the pure helper the rotation wrapper calls on its own (G-925): a foreign rotate SKIPs the whole install
   _pin(BuildingData.rotate, 'BuildingData.rotate', 'building_data', { { 37, 44 } })
   local old_load = _pin(TU.load_template_from_data, 'template_utils.load_template_from_data', 'template_utils', { { 636, 769 }, { 633, 760 } })
   local old_add = _pin(Building.add_blueprint, 'Building.add_blueprint', 'building', { { 482, 493 } })
   local Region3 = _radiant.csg.Region3
   assert(Region3, 'Region3 missing')

   StairsData._aoc_v520 = true
   TU._aoc_v520 = true
   Building._aoc_v520 = true
   StairsData._aoc_v520_old = { new = old_new, dangerous_rotate = old_rotate, load_template_from_data = old_load, add_blueprint = old_add }

   -- :232-276 with argument 19: the copy keeps params.hole_region or self.hole_region.
   StairsData._new = function(self, params)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return old_new(self, params)
      end
      _c.new_calls = _c.new_calls + 1
      local hole = (params and params.hole_region) or self.hole_region
      local copy = old_new(self, params)
      if copy ~= nil and hole ~= nil then
         copy.hole_region = hole
         if _non_empty(hole) then
            _c.new_kept = _c.new_kept + 1
            _receipt('a copy (_new)')
         else
            _c.empty_passthrough = _c.empty_passthrough + 1
         end
      end
      return copy
   end

   -- :310-355 with argument 19: the rotated hole (:334, pure) is computed before the re-init and set after it.
   StairsData.dangerous_rotate = function(self, point_w, degrees)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return old_rotate(self, point_w, degrees)
      end
      _c.rotate_calls = _c.rotate_calls + 1
      local _, new_hole_region = BuildingData.rotate(self, point_w, degrees)
      local r = old_rotate(self, point_w, degrees)
      if new_hole_region ~= nil then
         self.hole_region = new_hole_region
         if _non_empty(new_hole_region) then
            _c.rotate_kept = _c.rotate_kept + 1
            _receipt('a rotation in place (dangerous_rotate)')
         else
            _c.empty_passthrough = _c.empty_passthrough + 1
         end
      end
      return r
   end

   -- Placement import: the stock body creates every blueprint (:662-669) and rotates afterwards (:687-692); the
   -- JSON holes are keyed by the new bids the body will assign and restored at add_blueprint below.
   TU.load_template_from_data = function(building, template_id, base_id, offset, rot_point, rotation, template, ...)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return old_load(building, template_id, base_id, offset, rot_point, rotation, template, ...)
      end
      _c.import_calls = _c.import_calls + 1
      local ctx = { building_id = -1, holes = {}, pending = 0 }
      local ok_map, err_map = pcall(function()
         ctx.building_id = building:get_id()
         if type(template) == 'table' and type(template.data) == 'table' then
            local map = _bidmap(template.data, base_id)
            for _, json in pairs(template.data) do
               if type(json) == 'table' and json.__classname == 'stonehearth:StairsData' and json.hole_region ~= nil then
                  local nb = map[tonumber(json.bid)]
                  if nb ~= nil then
                     ctx.holes[nb] = json.hole_region
                     ctx.pending = ctx.pending + 1
                  end
               end
            end
         end
      end)
      if not ok_map then
         _c.map_errors = _c.map_errors + 1
         log:always('V520 template hole map failed, the import runs stock: %s', tostring(err_map))
         ctx.holes = {}
         ctx.pending = 0
      end
      _ctx[#_ctx + 1] = ctx
      local ok, r1, r2 = pcall(old_load, building, template_id, base_id, offset, rot_point, rotation, template, ...)
      _ctx[#_ctx] = nil
      if not ok then error(r1, 0) end
      if ctx.pending > 0 then
         _c.import_unmatched = _c.import_unmatched + ctx.pending
      end
      return r1, r2
   end

   -- :482-493 unchanged; before it runs, an imported stairs whose JSON carried a hole gets it back.
   Building.add_blueprint = function(self, blueprint)
      local ctx = _ctx[#_ctx]
      if ctx ~= nil and not MPGate.latched() then
         local ok, err = pcall(function()
            local ent = rawget(self, '_entity')
            if ent == nil or ent:get_id() ~= ctx.building_id then return end
            local bp_c = blueprint:get('stonehearth:build2:blueprint')
            local data = bp_c and bp_c:get_data()
            if not (data and data.get_uri and data:get_uri() == STAIRS_URI) then return end
            local bid = data:get_bid()
            local json_hole = ctx.holes[bid]
            if json_hole == nil then return end
            ctx.holes[bid] = nil
            ctx.pending = ctx.pending - 1
            if _non_empty(data.hole_region) then
               _c.import_already = _c.import_already + 1
               return
            end
            local r = Region3()
            r:load(json_hole)
            data.hole_region = r
            if _non_empty(r) then
               _c.import_kept = _c.import_kept + 1
               _receipt('a template placement (load_template_from_data)')
            else
               _c.empty_passthrough = _c.empty_passthrough + 1
            end
         end)
         if not ok then
            _c.import_errors = _c.import_errors + 1
            log:always('V520 import hole restore failed, the stock data is kept: %s', tostring(err))
         end
      end
      return old_add(self, blueprint)
   end
end

function V520._context_depth()
   return #_ctx
end

local function _install()
   local StairsData = radiant.mods.require('stonehearth.lib.building.stairs_data')
   local BuildingData = radiant.mods.require('stonehearth.lib.building.building_data')
   local TU = radiant.mods.require('stonehearth.lib.building.template_utils')
   local Building = radiant.mods.require('stonehearth.components.building2.building')
   V520._wrap(StairsData, BuildingData, TU, Building)
end

function V520.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v520_fix', true) == false then
      log:always('PATCH v520_fix SKIPPED (kill switch mods.aoc.v520_fix=false)')
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v520_fix %s', ok and 'INSTALLED (stairs hole region kept through _new copies, in-place rotation and template placement; four pinned wrappers, MP runs stock)' or ('SKIPPED err=' .. tostring(err)))
   if ok then
      pcall(function() require('lib.perf_counters').register('v520', _c) end)
   end
end

return V520
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 2723b211
