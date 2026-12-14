--[[
   V-1312 (G-1343 #4, 2026-11-25; client-local; kill switch mods.aoc.v1312_fix): stock PathfinderRenderer:_update_shape
   (pathfinder_renderer.lua:96-118) clears and redraws a hearthling's whole path line on every move (its grid-location
   trace): one line from the hearthling to the path's first point, then one line between each two following points.
   While the path, its colour and its being shown stay the same, only the first of those lines changes.

   With this fix the stock body still draws the first line: for the call it is handed a path of the first point alone,
   so the display flags, the visibility test, the location and the colour stay its own. The other lines are kept in a
   second debug-shapes node of the same renderer and drawn again only when the path, the colour or the shown state
   changes. The lines are the stock ones: the same points, the Y offset 0.5 and the renderer's colour. Shown means the
   stock condition: a path display flag on, the entity visible to the subterranean view and a world location.

   Census G-1343 (cells_fix_20261125_060743, the 105-citizen town, paths shown, 4 real minutes): 186 707 redraws,
   156 278 of them a move on an unchanged path, 18.6 ms of client Lua a second in those. The game's path display is
   off by default; V-062 keeps the renderers lazy then and nothing here runs.

   Installed after V-062, which requires the stock _update_shape at its own install. The second node goes with the
   renderer's destroy and, for every renderer, when the path display is switched off (on_config_changed, where V-062
   tears renderers down through the stock destroy, past this module's destroy wrapper). The stock body must be the
   pinned one (file, lines and bytecode); anything else keeps stock.
]]
local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1312'))
local _c = { builds = 0, kept = 0, plain = 0, dropped = 0, faults = 0, delivered = 0 }
V.counters = _c
V.on = true   -- lab switch (aoc:rp_v1312): off sends every call to the stock body and drops the second nodes
local _installed = false
local _orig = nil
local _tails = setmetatable({}, { __mode = 'k' })   -- renderer -> { node, path, color }
local _seen = setmetatable({}, { __mode = 'k' })    -- every renderer that drew (lab: redraw_all)
local _one = {}
local _flags = false
local Y_OFFSET = 0.5
local PIN = { 'stonehearth/renderers/pathfinder/pathfinder_renderer.lua', 96, 118, 'bdf71ae6:1259' }

local function _read_flags()
   local h = radiant.util.get_global_config('mods.stonehearth.show_hearthling_paths', false)
   local n = radiant.util.get_global_config('mods.stonehearth.show_npc_paths', false)
   return (h or n) and true or false
end

local function _drop(self)
   local t = _tails[self]
   if not t then return end
   _tails[self] = nil
   if t.node then
      pcall(function() t.node:destroy() end)
      _c.dropped = _c.dropped + 1
   end
end
V._drop = _drop

local function _drop_all()
   local list = {}
   for r in pairs(_tails) do list[#list + 1] = r end
   for _, r in ipairs(list) do _drop(r) end
end

local function _build(self, t, path, color)
   local P = _radiant.csg.Point3
   if not t.node then
      t.node = RenderRootNode:add_debug_shapes_node('aoc path tail for ' .. tostring(self._entity))
   end
   local node = t.node
   node:clear()
   local a, b = P(), P()
   local x, y, z = path[1]:get_xyz()
   a:set(x, y + Y_OFFSET, z)
   for i = 2, #path do
      x, y, z = path[i]:get_xyz()
      b:set(x, y + Y_OFFSET, z)
      node:add_line(a, b, color)
      a, b = b, a
   end
   node:create_buffers()
   t.path, t.color = path, color
   _c.builds = _c.builds + 1
end

-- the stock body on the path's first point alone; restores the renderer's own path whatever happens
local function _stock_head(self, path, ...)
   _one[1] = path[1]
   self._current_path = _one
   local ok, err = pcall(_orig, self, ...)
   self._current_path = path
   _one[1] = nil
   if not ok then error(err, 0) end
end

function V.update_shape(self, ...)
   _seen[self] = true
   local path = self._current_path
   if not V.on or type(path) ~= 'table' or path[2] == nil or not self._path_node then
      -- no line after the first one to keep: the stock body as it is
      _drop(self)
      _c.plain = _c.plain + 1
      return _orig(self, ...)
   end
   local okv, shown = pcall(function()
      return _flags and stonehearth.subterranean_view:is_visible(self._entity)
         and radiant.entities.get_world_location(self._entity) ~= nil
   end)
   if not okv then
      _c.faults = _c.faults + 1
      _drop(self)
      return _orig(self, ...)
   end
   _stock_head(self, path, ...)
   if not shown then
      _drop(self)
      return
   end
   local t = _tails[self]
   local color = self._color
   if t and t.path == path and t.color == color then
      _c.kept = _c.kept + 1
      if _c.delivered == 0 and not V._cell_active then
         _c.delivered = 1
         pcall(function() log:always('V1312 DELIVERED #1 a hearthling moved along an unchanged path: only its first path line was drawn again') end)
      end
      return
   end
   if not t then
      t = {}
      _tails[self] = t
   end
   local okb, err = pcall(_build, self, t, path, color)
   if not okb then
      _c.faults = _c.faults + 1
      _drop(self)
      -- the whole line as stock draws it
      _orig(self, ...)
      log:always('V1312 fault: %s', tostring(err))
   end
end

function V.set_on(on)
   V.on = on == true
   if not V.on then _drop_all() end
   return V.on
end

-- lab (aoc:rp_v1312 redraw): every renderer that drew draws again now, through whichever body is on, so a paused
-- picture shows the same moment with the fix on and off
function V.redraw_all()
   local n, f = 0, 0
   for r in pairs(_seen) do
      local ok = pcall(function() if r._path_node then r:_update_shape() end end)
      if ok then n = n + 1 else f = f + 1 end
   end
   return n, f
end

function V.state()
   local n = 0
   for _ in pairs(_tails) do n = n + 1 end
   return { on = V.on and 1 or 0, flags = _flags and 1 or 0, tails = n, builds = _c.builds, kept = _c.kept, plain = _c.plain,
            dropped = _c.dropped, faults = _c.faults, delivered = _c.delivered, installed = _installed and 1 or 0 }
end

function V.install(ctx)
   if _installed or ctx ~= 'client' then return end
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v1312_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v1312_fix', true) == false then
      log:always('PATCH v1312_fix SKIPPED (kill switch mods.aoc.v1312_fix=false)')
      return
   end
   local ok, err = pcall(function()
      local PR = radiant.mods.require('stonehearth.renderers.pathfinder.pathfinder_renderer')
      assert(type(PR) == 'table', 'PathfinderRenderer missing')
      assert(rawget(PR, '_aoc_v1312') == nil, 'already installed')
      local body = rawget(PR, '_update_shape')
      local matched, why = require('patches.v552_fixtureretry')._matches(body, PIN)
      assert(matched, '_update_shape is not the pinned stock body: ' .. tostring(why))
      local dname = type(rawget(PR, '__user_destroy')) == 'function' and '__user_destroy' or 'destroy'
      local old_destroy = rawget(PR, dname)
      local old_occ = rawget(PR, 'on_config_changed')
      assert(type(old_destroy) == 'function' and type(old_occ) == 'function', 'destroy or on_config_changed missing')
      _orig = body
      _flags = _read_flags()
      PR._update_shape = V.update_shape
      PR[dname] = function(self, ...)
         _drop(self)
         return old_destroy(self, ...)
      end
      PR.on_config_changed = function(...)
         local r = { old_occ(...) }
         local okf, f = pcall(_read_flags)
         if okf then _flags = f end
         if not _flags then _drop_all() end
         return unpack(r)
      end
      PR._aoc_v1312 = true
   end)
   _installed = ok
   log:always('PATCH v1312_fix %s', ok and 'INSTALLED (a hearthling moving along an unchanged path redraws only the first line of its path; the rest is kept in a second node)'
      or ('SKIPPED err=' .. tostring(err)))
   if ok then
      pcall(function() require('lib.perf_counters').register('v1312', _c) end)
   end
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file f49430d8
