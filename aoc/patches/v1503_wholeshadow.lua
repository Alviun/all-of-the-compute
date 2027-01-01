--[[
   V-1503 The whole building casts AOC's shadows, also the parts building vision hides (on by default from 0.99.2,
   an option in 0.98.9-0.99.1; kill switch mods.aoc.v1503_fix=false; client; Alviun 2026-11-30 after B4NTO's
   snow-indoors report, on by default on his word 2026-12-04).
   The game draws a building's shadow from a second node per structure that it parents outside the building, "so that
   hiding the structure doesn't hide its shadow" (structure_renderer.lua:76-93): hide a roof or a wall and its shadow
   and its shade on the lamps inside stay. AOC's shadows (V-1003) take the buildings' heights from the drawn structure
   (structure.material's AOC_HEIGHT, AOC_STRUCT_BOT, AOC_STRUCT_LOW), so a hidden roof lets the sun into the house.
   Each shadow node gets the material aoc_shadow_whole (the game's shadow material plus those three
   contexts) and is put at its entity's exact world location (the game leaves it at the grid location, up to half a
   block off: c256), right after the game (or V-817's wrapper over it) built it, once per node; the drawn structure
   keeps its contexts, so what is shown and what is hidden both cast.
   It was off by default while light dots showed on the floor under some roofs where the game is fully shaded (New
   Sumter, 2026-11-30: AOC's sun model missed the roof over a floor above a cellar; fixed 2026-12-04 in the sun
   shaders). The snow cover under a hidden roof does not need this module: the shadow nodes write the snow map in a
   stage of their own (fow.pipeline.xml AocFowSnowCover) with the default shadow material. aoc_shadow_whole has no
   AOC_SNOW_G context (Codex G-1444 #1, 2026-12-14): its AOC_HEIGHT already writes the node's top into G and the depth
   buffer, so a second draw that passes only strictly above that depth (aoc_snow_g.state, ZFunc Less) wrote nothing.
   The drawn structure does not cast twice (Codex G-1444 #2, 2026-12-14; control bit mods.aoc.v1503_visible=false):
   once its shadow node casts the whole building, the drawn node's own AOC_HEIGHT and AOC_STRUCT_BOT/LOW/BOT2 draws
   repeat what that node already wrote. The drawn node is built from the destination region and the shadow node from
   region_collision_shape (structure_renderer.lua:57-74, 76-93), the four contexts' shaders read only the vertex
   position and normal (no colour), and the shadow node stands at the entity's exact location; so when both regions
   are the same and not empty, and the drawn node is not cut down for RPG vision (:68-70), the drawn node gets
   aoc_structure_nh (structure.material without those four contexts). Anything else, a stock _update_render_node that
   is not the pinned body, or a shadow node this module did not place, keeps the drawn node as the game made it.
   Checked at every node build (V-1503's wrapper runs after on_changed rebuilt the drawn node), never per frame.
]]
local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1503'))
local _installed = false
local _c = { placed = 0, moved = 0, faults = 0, delivered = 0, visible = 0, visible_kept = 0, visible_delivered = 0 }
V.counters = _c
V.MATERIAL = 'materials/aoc_shadow_whole.material.json'
V.VISIBLE_MATERIAL = 'materials/aoc_structure_nh.material.json'
V.STOCK_VISIBLE = 'materials/structure.material.json'
V.PIN_RENDER = { 'stonehearth/renderers/structure/structure_renderer.lua', 57, 74, '074885d6:1016' }
local _placed = setmetatable({}, { __mode = 'k' })   -- shadow node -> true once it has the material and its place
local _visible = setmetatable({}, { __mode = 'k' })  -- drawn node -> true when it got VISIBLE_MATERIAL, false when kept
local _visible_on = false
local _drawn = setmetatable({}, { __mode = 'v' })    -- entity id -> its structure renderer

V._deps = {
   exact = function(entity) return radiant.entities.get_world_location(entity) end,
   grid = function(entity) return radiant.entities.get_world_grid_location(entity) end,
}

function V._place(self)
   local node = self._shadow_node
   if node == nil or _placed[node] then return end
   local loc = V._deps.exact(self._entity)
   local grid = V._deps.grid(self._entity)
   if not loc or not grid then return end
   _placed[node] = true
   _c.placed = _c.placed + 1
   node:set_material(V.MATERIAL)
   if loc.x ~= grid.x or loc.y ~= grid.y or loc.z ~= grid.z then
      node:set_transform(loc.x, loc.y, loc.z, 0, 0, 0, 1.0, 1.0, 1.0)
      _c.moved = _c.moved + 1
   end
   if _c.delivered == 0 then
      _c.delivered = 1
      pcall(function() log:always('V1503 DELIVERED #1 a building\'s shadow node casts AOC\'s shadows') end)
   end
end

-- lab (rp_v1503_material, cells only): every placed shadow node gets `material`; nil puts V.MATERIAL back
function V.lab_material(material)
   local n = 0
   for node in pairs(_placed) do
      if pcall(function() node:set_material(material or V.MATERIAL) end) then n = n + 1 end
   end
   return n
end

V._deps.regions = function(entity)
   return entity:get('destination'):get_region():get(), entity:get('region_collision_shape'):get_region():get()
end

-- the drawn node casts no second time when the shadow node V-1503 placed is the same shape (see the header)
function V._visible(self)
   if not _visible_on then return end
   local node = self._render_node
   if node == nil or _visible[node] ~= nil then return end
   local keep = true
   local shadow = self._shadow_node
   if shadow ~= nil and _placed[shadow] and not (self._vision_mode_listener and self._vision_mode == 'rpg') then
      local dest, rcs = V._deps.regions(self._entity)
      if dest and rcs and not dest:empty() and (dest - rcs):empty() and (rcs - dest):empty() then keep = false end
   end
   if keep then
      _visible[node] = false
      _c.visible_kept = _c.visible_kept + 1
      return
   end
   node:set_material(V.VISIBLE_MATERIAL)
   _visible[node] = true
   _c.visible = _c.visible + 1
   if _c.visible_delivered == 0 then
      _c.visible_delivered = 1
      pcall(function() log:always('V1503 DELIVERED #2 a drawn structure left its casting to its shadow node') end)
   end
end

-- true while the part's drawn node serves the picture alone: its shadow node casts everything (V-1737 leaves such a node
-- out by what is seen of it)
function V.picture_only(id)
   local r = _drawn[id]
   local node = r and r._render_node
   return node ~= nil and _visible[node] == true
end

function V._wrap(old)
   return function(self, ...)
      local r = old(self, ...)
      pcall(function() _drawn[self._entity:get_id()] = self end)
      if not pcall(V._place, self) then _c.faults = _c.faults + 1 end
      if not pcall(V._visible, self) then _c.faults = _c.faults + 1 end
      return r
   end
end

-- lab (rp_v1503_material, cells only): the drawn nodes this module changed get the stock material ('stock') or theirs
function V.lab_visible(mode)
   local n = 0
   for node, changed in pairs(_visible) do
      if changed and pcall(function() node:set_material(mode == 'stock' and V.STOCK_VISIBLE or V.VISIBLE_MATERIAL) end) then n = n + 1 end
   end
   return n
end

function V._install(SR)
   assert(type(SR) == 'table', 'StructureRenderer missing')
   assert(rawget(SR, '_aoc_v1503') == nil, 'already wrapped')
   assert(type(SR._update_shadow_node) == 'function', '_update_shadow_node missing')
   SR._aoc_v1503 = true
   SR._update_shadow_node = V._wrap(SR._update_shadow_node)
   -- the drawn node: only over the pinned stock body, which builds it with structure.material
   local ok = require('patches.thought_icon_guard')._matches(SR._update_render_node, V.PIN_RENDER)
   _visible_on = ok and radiant.util.get_config('v1503_visible', true) ~= false
   return ok
end

-- shadows_wanted: AOC shadows install in this boot (the caller's reading of v1003_fix)
function V.install(ctx, shadows_wanted)
   if _installed or ctx ~= 'client' then return end
   _installed = true
   -- not a tail call: get_config names the mod from this frame
   local v = radiant.util.get_config('v1503_fix', true)
   if v == false then
      log:always('PATCH v1503_fix SKIPPED (kill switch mods.aoc.v1503_fix=false)')
      return
   end
   if not shadows_wanted then
      log:always('PATCH v1503_fix SKIPPED (AOC shadows are off: the game\'s shadow nodes are left as the game makes them)')
      return
   end
   local ok, err = pcall(function() V._install(radiant.mods.require('stonehearth.renderers.structure.structure_renderer')) end)
   if ok then
      pcall(function() require('lib.perf_counters').register('v1503', _c) end)
      log:always('PATCH v1503_fix INSTALLED (a building\'s shadow node casts AOC\'s shadows from its exact location; hidden roofs and walls keep their shadow; the drawn structure casts no second time: %s)',
         _visible_on and 'on' or 'off')
   else
      log:always('PATCH v1503_fix SKIPPED (%s)', tostring(err))
   end
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 49a22b75
