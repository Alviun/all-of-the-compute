--[[
   V-993 The camera-attached weather effect's anchor is not moved to the place it already stands (gate v993_fix,
   default on; kill switch mods.aoc.v993_fix=false; client-local, so no MP gate).

   For rain, snow and the other camera-attached weathers, the weather render service's frame callback
   (ace_weather_render_service.lua:56-67, stock weather_render_service.lua:126-137) restarts the effect if needed and
   then calls radiant.entities.move_to_absolute(self._camera_anchor, camera position + forward * 50) every frame. With
   a still camera that is the anchor's current place, and the move still runs the native transform mutation and its
   trace publication (mob::move_to chain 0x1816c8b40 -> 0x18037bab0).

   Fix: the service's _on_weather_changed is wrapped only to learn its anchor entity, and move_to_absolute skips the
   move for exactly that entity when its mob already stands at the target (the same location - parent origin stock
   would move it to, compared on the current position, so a move from outside is corrected on the next frame). Every
   other call, a failed or missing read, and every other entity take the original. The callback itself, the effect
   start/readiness retry and ACE's disable setting are untouched.
]]

local V993 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v993'))
local _installed = false
local _c = { skipped = 0, moved = 0, fallback = 0, anchors = 0, delivered = 0 }
V993.counters = _c
V993._cell_active = false
V993._anchor = nil

local PINS = {
   { 'stonehearth_ace/monkey_patches/ace_weather_render_service.lua', 3, 69 },
   { 'stonehearth/services/client/weather_render/weather_render_service.lua', 75, 139 },
}
-- the client's radiant.entities is client_entities.lua (same body: parent world origin, then mob:move_to(location -
-- origin)); entities.lua is the server's and the offline test's
local MOVE_PINS = { { 'radiant/modules/client_entities.lua', 179, 182 }, { 'radiant/modules/entities.lua', 501, 504 } }

local function _src(fn)
   local d = debug.getinfo(fn, 'S')
   return tostring(d.source or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower(), d.linedefined, d.lastlinedefined
end

local function _pinned(fn, pins)
   if type(fn) ~= 'function' then return false, 'missing' end
   local src, a, b = _src(fn)
   for _, p in ipairs(pins) do
      if src:sub(-#p[1]) == p[1] and a == p[2] and b == p[3] then return true end
   end
   return false, src .. ':' .. tostring(a) .. '-' .. tostring(b)
end

-- true when the anchor's mob already stands where stock would move it
function V993._same_place(entity, location)
   local parent = radiant.entities.get_parent(entity)
   if not parent then return false end
   local origin = radiant.entities.get_world_location(parent)
   local mob = entity:get_component('mob')
   if not (origin and mob) then return false end
   local cur = mob:get_location()
   if not cur then return false end
   return cur.x == location.x - origin.x and cur.y == location.y - origin.y and cur.z == location.z - origin.z
end

function V993._install(WRS, entities)
   assert(type(WRS) == 'table' and type(entities) == 'table', 'classes missing')
   assert(rawget(WRS, '_aoc_v993') == nil, 'already patched')
   local orig_changed = WRS._on_weather_changed
   local ok, why = _pinned(orig_changed, PINS)
   assert(ok, '_on_weather_changed is not the pinned ACE/stock body: ' .. tostring(why))
   local orig_move = rawget(entities, 'move_to_absolute')
   ok, why = _pinned(orig_move, MOVE_PINS)
   assert(ok, 'move_to_absolute is not the pinned radiant body: ' .. tostring(why))

   rawset(WRS, '_aoc_v993', true)
   rawset(WRS, '_on_weather_changed', function(self, ...)
      local r = { orig_changed(self, ...) }
      local anchor = rawget(self, '_camera_anchor')
      if anchor ~= nil and not rawequal(anchor, V993._anchor) then
         V993._anchor = anchor
         _c.anchors = _c.anchors + 1
      end
      return unpack(r)
   end)
   rawset(entities, 'move_to_absolute', function(entity, location, ...)
      local anchor = V993._anchor
      if anchor ~= nil and rawequal(entity, anchor) and select('#', ...) == 0 then
         local okp, same = pcall(V993._same_place, entity, location)
         if okp and same then
            _c.skipped = _c.skipped + 1
            if not V993._cell_active and _c.delivered == 0 and _c.skipped >= 60 then
               _c.delivered = 1
               pcall(function() log:always('V993 DELIVERED #1 a still camera: 60 frames of the weather effect anchor were not moved to the place it already stood') end)
            end
            return
         end
         if okp then _c.moved = _c.moved + 1 else _c.fallback = _c.fallback + 1 end
      end
      return orig_move(entity, location, ...)
   end)
end

function V993.install(ctx)
   if _installed or ctx ~= 'client' then return end
   _installed = true
   if radiant.util.get_config('v993_fix', true) == false then
      log:always('PATCH v993_fix SKIPPED (kill switch mods.aoc.v993_fix=false)')
      return
   end
   local ok, err = pcall(function()
      V993._install(radiant.mods.require('stonehearth.services.client.weather_render.weather_render_service'), radiant.entities)
   end)
   if ok then pcall(function() require('lib.perf_counters').register('v993', _c) end) end
   log:always('PATCH v993_fix %s', ok and 'INSTALLED (the weather effect anchor is not moved to the place it already stands)'
      or ('SKIPPED err=' .. tostring(err)))
end

return V993
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file e70a557a
