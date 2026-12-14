--[[
   V-1444 The physics service's drain of dirty tiles asks each tile once (gate v1444_fix, default on; kill switch
   mods.aoc.v1444_fix=false; server; MPGate first).

   PhysicsService:_update_dirty_tiles (the game's services/server/physics/physics_service.lua:66-92) asks the physics for
   the entities in every dirty tile and in the tile above it, so two dirty tiles on top of each other ask for the same
   tile twice (a stack of 64: 128 questions instead of 65, Codex G-1381); in Cyber's town 1 276 of 9 488 tile questions
   were repeats (13 %, about 7 a second, CR-670). Both questions run in the same call on the same physics, so a repeat
   adds no entity, and the entities are first inserted in the same order: the set that is unstuck and the order pairs()
   gives it are the game's. This copy keeps the tiles it asked in this drain (by the point's key_value, the key the
   game's own dirty-tile notice uses) and skips a repeat; an empty drain returns before its two new tables. Nothing is
   kept between drains. Pinned to the game's body (span and body hash); ACE does not change it.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1444'))
local Point3 = _radiant.csg.Point3
local _installed = false
local _c = { calls = 0, empty = 0, asked = 0, repeats = 0, mp = 0, delivered = 0, cell_calls = 0 }
V.counters = _c
V._cell_active = false
V.PIN = { 'physics_service.lua', 66, 92, '3ef31bcb:1261' }

function V._pinned(fn)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or d.short_src or ''):gsub('\\', '/'):lower()
   local h = require('patches.thought_icon_guard').body_hash(fn)
   local p = V.PIN
   if src:sub(-#p[1]) == p[1] and d.linedefined == p[2] and d.lastlinedefined == p[3] and h == p[4] then return true end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(h)
end

-- the game's body, each tile asked once per drain
local function update_dirty_tiles(self)
   local dirty_tiles = self._dirty_tiles
   if next(dirty_tiles) == nil then
      _c.empty = _c.empty + 1
      return
   end
   self._dirty_tiles = {}
   local all_entities = {}
   local asked = {}
   local repeats = 0

   for _, pt in pairs(dirty_tiles) do
      local k = pt:key_value()
      if asked[k] then
         repeats = repeats + 1
      else
         asked[k] = true
         local entities = _physics:get_physics_entities_in_tile(pt, 0)
         for id, entity in pairs(entities) do
            all_entities[id] = entity
         end
      end

      local up = pt + Point3.unit_y
      local ku = up:key_value()
      if asked[ku] then
         repeats = repeats + 1
      else
         asked[ku] = true
         local entities = _physics:get_physics_entities_in_tile(up, 0)
         for id, entity in pairs(entities) do
            all_entities[id] = entity
         end
      end
   end

   all_entities[radiant._root_entity_id] = nil

   for _, entity in pairs(all_entities) do
      self:unstick_entity(entity)
   end

   if repeats > 0 then
      _c.repeats = _c.repeats + repeats
      if _c.delivered == 0 and not V._cell_active then
         _c.delivered = 1
         pcall(function() log:always('V1444 DELIVERED #1 a physics drain asked %d repeated tiles once', repeats) end)
      end
   end
end
V._replica = update_dirty_tiles

function V._wrap(old)
   return function(self)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return old(self)
      end
      if V._cell_active then _c.cell_calls = _c.cell_calls + 1 else _c.calls = _c.calls + 1 end
      return update_dirty_tiles(self)
   end
end

-- exposed for the offline test
function V._install(C)
   assert(type(C) == 'table', 'PhysicsService missing')
   assert(rawget(C, '_aoc_v1444_installed') == nil, 'already patched')
   local ok, why = V._pinned(C._update_dirty_tiles)
   assert(ok, '_update_dirty_tiles is not the game\'s pinned body: ' .. tostring(why))
   -- the engine's Point3 is a userdata class: ask for the field, not the type
   local okU, unit = pcall(function() return Point3.unit_y end)
   assert(Point3 ~= nil and okU and unit ~= nil, 'Point3.unit_y missing')
   rawset(C, '_aoc_v1444_installed', true)
   V._original = C._update_dirty_tiles
   C._update_dirty_tiles = V._wrap(C._update_dirty_tiles)
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1444_fix', true) == false then
      log:always('PATCH v1444_fix SKIPPED (kill switch mods.aoc.v1444_fix=false)')
      return
   end
   local ok, err = pcall(function()
      V._install(radiant.mods.require('stonehearth.services.server.physics.physics_service'))
   end)
   if ok then pcall(function() require('lib.perf_counters').register('v1444', _c) end) end
   log:always('PATCH v1444_fix %s', ok and 'INSTALLED (a physics drain asks each tile once)'
      or ('SKIPPED err=' .. tostring(err)))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 4abe19f8
