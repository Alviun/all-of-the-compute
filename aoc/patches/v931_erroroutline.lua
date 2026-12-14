--[[
   V-931 A stuck building's warning drawn as a thin steady outline (gate v931_fix, default on since Alviun accepted the
   look 2026-11-01; kill switch mods.aoc.v931_fix=false; client-local).

   Stock BuildingMonitorRenderer:_update_shape (building_monitor_renderer.lua:37-53) draws the monitor's whole
   unreachable_region, the active chunk or scaffolding part, as a voxel volume in
   materials/strobe_glowy_voxel.material.json (emissive strobe, additive); the region comes in Color4(32,0,0,255)
   (building_monitor.lua:221), so a stuck section flashes as a bright red block.

   Fix: a pinned replica that draws the same region as a region outline node in the depth-tested form ACE uses for
   mining designations (ace_mining_call_handler.lua:233): solid red edges and a light red tint, steady, no glow and no
   strobe, no shadow and no query. Depth-tested, so only the edges and faces the camera can see are drawn (the nodepth
   form showed every hidden wall and roof edge through the building; Alviun 2026-11-01). The outline is built on a copy
   of the region grown by INFLATE: a region that is already built would otherwise lie exactly on its own surfaces and
   lose the depth test (the first depth-tested version vanished into a built wall). The region, its trace, the
   server's checks, the warning icon and the sound are unchanged. An outline node that cannot be built falls back to
   the stock voxel node; a drifted body keeps stock.
]]

local V931 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v931'))
local _installed = false
local _c = { draws = 0, clears = 0, fallback = 0 }
V931.counters = _c

local PATH = 'stonehearth.components.building2.building_monitor_renderer'
local FILE = 'components/building2/building_monitor_renderer'
V931.PIN = { 37, 53, '70782b10:724' }
V931.STOCK_MATERIAL = 'materials/strobe_glowy_voxel.material.json'
V931.FACE_MATERIAL = 'materials/transparent_box.material.json'
V931.EDGE_MATERIAL = 'materials/debug_shape.material.json'
V931.INFLATE = 0.06
V931.FACE_ALPHA = 90   -- the tint Alviun picked from the 40/90 pair (benchmarks/proof/v931_20261101_162613)

-- Lua 5.1 dump without the top-level source string (the v643 form): code, constants, line info and names.
function V931.body_hash(fn)
   if type(fn) ~= 'function' or type(string.dump) ~= 'function' then return nil end
   local ok, d = pcall(require('lib.body_dump').dump, fn)
   if not ok or type(d) ~= 'string' or #d < 21 then return nil end
   local sizet = d:byte(9)
   if sizet ~= 4 and sizet ~= 8 then return nil end
   local len = 0
   for i = sizet, 1, -1 do len = len * 256 + d:byte(12 + i) end
   local body = d:sub(12 + sizet + len + 1)
   if #body == 0 then return nil end
   local h = 5381
   for i = 1, #body do h = (h * 33 + body:byte(i)) % 4294967296 end
   return string.format('%08x:%d', h, #body)
end

local function _colors()
   local Color4 = _radiant.csg.Color4
   return Color4(255, 40, 40, 255), Color4(255, 30, 30, V931.FACE_ALPHA)
end

-- a new region (inflated returns one), so the datastore's region that stock compares against stays untouched
local function _outline_region(region)
   local e = V931.INFLATE
   local r = region:inflated(_radiant.csg.Point3(e, e, e))
   r:optimize('v931 outline')
   return r
end

-- building_monitor_renderer.lua:37-53 with the voxel volume replaced by an outline
local function _update_shape(self)
   local region = self._datastore:get_data().unreachable_region

   if region:equals(self._region) then
      return
   end

   self._region = region
   if self._shape_node then
      self._shape_node:destroy()
      self._shape_node = nil
   end
   if region:get_area() == 0 then
      _c.clears = _c.clears + 1
      return
   end
   local edge, face = _colors()
   local ok, node = pcall(function()
      return _radiant.client.create_region_outline_node(self._entity_node, _outline_region(region), edge, face,
         V931.FACE_MATERIAL, V931.EDGE_MATERIAL, 1)
   end)
   if ok and node then
      pcall(function()
         node:set_casts_shadows(false)
         node:set_can_query(false)
      end)
      self._shape_node = node
      _c.draws = _c.draws + 1
      return
   end
   _c.fallback = _c.fallback + 1
   self._shape_node = _radiant.client.create_voxel_node(self._entity_node, region, V931.STOCK_MATERIAL, _radiant.csg.Point3(0.5, 0, 0.5))
end
V931._update_shape = _update_shape

local function _install()
   local R = radiant.mods.require(PATH)
   assert(type(R) == 'table', 'BuildingMonitorRenderer missing')
   assert(rawget(R, '_aoc_v931') == nil, 'already patched')
   local old = rawget(R, '_update_shape')
   assert(type(old) == 'function', '_update_shape missing')
   local d = debug.getinfo(old, 'S')
   assert(tostring(d.source):gsub('\\', '/'):find(FILE, 1, true) and d.linedefined == V931.PIN[1] and d.lastlinedefined == V931.PIN[2],
      '_update_shape moved: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   local h = V931.body_hash(old)
   assert(h == V931.PIN[3], '_update_shape body differs: read ' .. tostring(h) .. ' pinned ' .. V931.PIN[3])
   V931.stock = old   -- the before/after picture cell switches back to it for one shot
   rawset(R, '_aoc_v931', true)
   rawset(R, '_update_shape', _update_shape)
end

function V931.install(ctx)
   if _installed or ctx ~= 'client' then return end
   _installed = true
   if radiant.util.get_config('v931_fix', true) == false then
      log:always('PATCH v931_fix SKIPPED (kill switch mods.aoc.v931_fix=false)')
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v931_fix %s', ok and 'INSTALLED (a stuck building is outlined in thin steady red, only its visible edges, instead of a strobing glow volume)'
      or ('SKIPPED err=' .. tostring(err)))
   if ok then pcall(function() require('lib.perf_counters').register('v931', _c) end) end
end

return V931
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 24c5f3be
