--[[
   V-1000 A ladder rebuild scales its origin once instead of once per rung (gate v1000_fix, default on; kill switch
   mods.aoc.v1000_fix=false; client-local, so no MP gate).

   LadderRenderer:_rebuild_ladder_nodes (ladder_renderer.lua:116-146) moves every rung through _move_node (:105-108),
   which computes self._origin:scaled(.1) + pt for each one, so a 32-rung ladder makes 32 equal scaled copies per
   rebuild.

   Fix: replicas of the two pinned stock bodies. _move_node takes an optional, already scaled origin (direct calls,
   _create_node's among them, still compute it), and the rebuild computes it once after creating any missing nodes and
   passes it to every rung. Node creation, the move, material and visibility calls keep stock's order and arguments; no
   value is kept between rebuilds.
]]

local V1000 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1000'))
local _installed = false
local _c = { rebuilds = 0, rungs = 0, delivered = 0 }
V1000.counters = _c
V1000._cell_active = false

local Point3 = _radiant.csg.Point3
local SRC = 'stonehearth/renderers/ladder/ladder_renderer.lua'
-- { linedefined, lastlinedefined, compiled-body hash of the replaced bodies (thought_icon_guard.body_hash, x64) }
local PINS = { _move_node = { 105, 108, '16ab8f24:398' }, _rebuild_ladder_nodes = { 116, 146, 'ede7dfba:1472' },
               _create_node = { 110, 114 } }

-- ladder_renderer.lua:105-108 with an optional precomputed self._origin:scaled(.1)
function V1000._move_node(self, node, pt, scaled_origin)
   local offset = (scaled_origin or self._origin:scaled(.1)) + pt
   node:set_transform(offset.x, offset.y, offset.z, 0, self._rotation, 0, self._scale, self._scale, self._scale)
end

-- ladder_renderer.lua:116-146; the origin is scaled once, after the missing nodes exist
function V1000._rebuild_ladder_nodes(self, points, ghost_points)
   local num_points = #points + #ghost_points
   local needed = num_points - #self._ladder_nodes
   for _ = 1, needed do
      table.insert(self._ladder_nodes, self:_create_node(Point3(0, 0, 0), 'ladder'))
   end

   local scaled_origin = self._origin:scaled(.1)
   _c.rebuilds = _c.rebuilds + 1
   local ladder_size = #self._ladder_nodes
   local i = 1
   for _, pt in ipairs(points) do
      local node = self._ladder_nodes[i]
      self:_move_node(node, pt, scaled_origin)
      node:set_material('materials/voxel.material.json')
      node:set_visible(true)
      i = i + 1
   end

   for _, pt in ipairs(ghost_points) do
      local node = self._ladder_nodes[i]
      self:_move_node(node, pt, scaled_origin)
      node:set_material('materials/ghost_item.json')
      node:set_visible(true)
      i = i + 1
   end
   _c.rungs = _c.rungs + (i - 1)

   while i <= ladder_size do
      self._ladder_nodes[i]:set_visible(false)
      i = i + 1
   end
end

function V1000._install(LR, body_hash)
   assert(type(LR) == 'table', 'LadderRenderer missing')
   assert(rawget(LR, '_aoc_v1000') == nil, 'already patched')
   for name, pin in pairs(PINS) do
      local fn = rawget(LR, name)
      assert(type(fn) == 'function', name .. ' missing')
      local d = debug.getinfo(fn, 'S')
      local src = tostring(d.source or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
      assert(src:sub(-#SRC) == SRC and d.linedefined == pin[1] and d.lastlinedefined == pin[2],
         name .. ' is not the pinned stock body: ' .. src .. ':' .. tostring(d.linedefined))
      if pin[3] then
         local h = body_hash and body_hash(fn)
         assert(h == pin[3], name .. ' body differs: ' .. tostring(h) .. ' pinned ' .. pin[3])
      end
   end
   rawset(LR, '_aoc_v1000', true)
   rawset(LR, '_move_node', V1000._move_node)
   rawset(LR, '_rebuild_ladder_nodes', V1000._rebuild_ladder_nodes)
end

function V1000.install(ctx)
   if _installed or ctx ~= 'client' then return end
   _installed = true
   if radiant.util.get_config('v1000_fix', true) == false then
      log:always('PATCH v1000_fix SKIPPED (kill switch mods.aoc.v1000_fix=false)')
      return
   end
   local ok, err = pcall(function()
      V1000._install(radiant.mods.require('stonehearth.renderers.ladder.ladder_renderer'),
         require('patches.thought_icon_guard').body_hash)
   end)
   if ok then pcall(function() require('lib.perf_counters').register('v1000', _c) end) end
   log:always('PATCH v1000_fix %s', ok and 'INSTALLED (a ladder rebuild scales its origin once)'
      or ('SKIPPED err=' .. tostring(err)))
end

return V1000
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 07668c4e
