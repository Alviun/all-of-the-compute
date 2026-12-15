--[[
   V-1604 Loading a save from inside a game no longer hangs while the old world's buildings are torn down (gate
   v1604_fix, default on; kill switch mods.aoc.v1604_fix=false; server, MPGate first; stock and ACE).

   Codex G-1483 (West Reed, x86 and x64, with and without V-1256): the game's own client:load_game from inside a running
   game stayed for over 100 s in the old world's teardown. Every server stack sample (223 in three runs) was in
   Structure:_pre_destroy (structure.lua:71-114): as each built structure is destroyed it takes its children (the items
   placed on it) off and puts each back on the ground with radiant.terrain.place_entity (:111), which looks for a
   standable point through the nav grid of a world that is being taken apart. The engine announces radiant:shut_down
   right before that teardown (stonehearthd 180781b50/1807841b0 call 180c729a0, the shut_down trigger, then 180782510).

   Fix: after radiant:shut_down, and until radiant:game_loaded says a world is ready again, a structure's pre-destroy
   does nothing: the world it would drop the items into is going away with them. At any other time (a building
   destroyed in play, a structure removed by the planner) the game's body runs unchanged; it already skips the drop
   when the root entity is gone (:74-76). Nothing is saved. Installed only while _pre_destroy is the game's own body.

   V-1606 Demolishing a building whose structure holds another structure no longer freezes the server (gate v1606_fix,
   default on; kill switch mods.aoc.v1606_fix=false; same seam and MPGate). Codex G-1489 and the cell demolishtime on
   Vaan's West Reed (Eateria): with AOC as usual (cells_fix_20261215_163945) and with every AOC fix off
   (cells_fix_20261215_164816) twelve drops took at most 0.1 ms each and the thirteenth never returned in 300 s: a
   child that is itself a structure (stonehearth:build2:entities:structure) dropped through :111, so the engine walks a
   column testing the whole structure's shape for a place to stand. Fix: the game's body below with one change at
   :111: a child that is a structure is put back exactly where it was (place_entity_at_exact_location, no search);
   every other child (the items the player gets back) takes the game's own place_entity as before.
]]

local MPGate = require 'lib.mp_gate'
local Point3 = _radiant.csg.Point3

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1604'))
local _installed = false
local _down = false
local _v1604_on, _v1606_on = false, false
local _c = { skipped = 0, shut_downs = 0, loaded = 0, delegated_mp = 0, delivered = 0, v1606_runs = 0, v1606_exact = 0, v1606_delivered = 0 }
V.counters = _c
V._cell_active = false
V.PIN = { 'stonehearth/components/building2/structure.lua', 71, 114, 'b74b5fe7:2017' }
V.STRUCTURE = 'stonehearth:build2:structure'

local function _matches(fn, p)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or d.short_src or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   local h = require('patches.thought_icon_guard').body_hash(fn)
   if src:sub(-#p[1]) == p[1] and d.linedefined == p[2] and d.lastlinedefined == p[3] and h == p[4] then return true end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(h)
end

-- the teardown flag, set by radiant:shut_down and cleared by radiant:game_loaded (tests and the cell read it)
function V.down() return _down end
function V._on_shut_down() _down = true; _c.shut_downs = _c.shut_downs + 1 end
function V._on_game_loaded() _down = false; _c.loaded = _c.loaded + 1 end
function V._set(v1604, v1606) _v1604_on, _v1606_on = v1604 == true, v1606 == true end

-- V-1606: structure.lua:71-114 with :111 split; the pin above guarantees the body this copies
function V._pre_destroy_1606(self)
   assert(radiant.is_server)

   if not radiant.entities.exists(radiant._root_entity) then
      return
   end

   local children = {}
   radiant.entities.for_all_children(self._entity, function(c)
         table.insert(children, c)
      end)


   for _, c in ipairs(children) do
      -- This is needed so that stacked items (items whose parent is another item) fall properly
      radiant.entities.remove_all_children(c)
   end

   for _, c in ipairs(children) do
      if radiant.entities.exists(c) then
         local location = radiant.entities.get_world_grid_location(c)
         if not location then
            location = self._sv._origin
         end

         radiant.entities.remove_child(self._entity, c)

         -- This is absurd, but necessary.  This pokes the mob, which updates
         -- the rcs/etc so that the navgrid is refreshed.
         radiant.entities.move_to_grid_aligned(c, Point3.zero)
         radiant.entities.turn_to(c, 0)
         c:get('mob'):set_ignore_gravity(false)

         radiant.events.trigger(c, 'stonehearth:structure:pre_destroy', { fallback_location = location })

         local entity_forms = c:get('stonehearth:entity_forms')
         if entity_forms and entity_forms:get_iconic_entity() then
            c = entity_forms:get_iconic_entity()
         end

         if c:get(V.STRUCTURE) then
            _c.v1606_exact = _c.v1606_exact + 1
            if _c.v1606_delivered == 0 and not V._cell_active then
               _c.v1606_delivered = 1
               pcall(function() log:always('V1606 DELIVERED #1 a structure held by a demolished structure kept its place instead of a search for ground') end)
            end
            radiant.terrain.place_entity_at_exact_location(c, location)
         else
            radiant.terrain.place_entity(c, location)
         end
      end
   end
end

function V._install(Structure)
   assert(type(Structure) == 'table', 'Structure missing')
   assert(rawget(Structure, '_aoc_v1604_installed') == nil, 'already patched')
   local ok, why = _matches(rawget(Structure, '_pre_destroy'), V.PIN)
   assert(ok, '_pre_destroy is not the pinned body: ' .. tostring(why))
   local orig = Structure._pre_destroy
   rawset(Structure, '_aoc_v1604_installed', true)
   -- Structure:activate binds self._pre_destroy when each structure activates, after AOC's install
   Structure._pre_destroy = function(self, ...)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return orig(self, ...)
      end
      if _down and _v1604_on then
         _c.skipped = _c.skipped + 1
         if _c.delivered == 0 and not V._cell_active then
            _c.delivered = 1
            pcall(function() log:always('V1604 DELIVERED #1 a structure torn down with its world left its items where they were') end)
         end
         return
      end
      if _v1606_on then
         _c.v1606_runs = _c.v1606_runs + 1
         return V._pre_destroy_1606(self)
      end
      return orig(self, ...)
   end
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   local on4 = radiant.util.get_config('v1604_fix', true) ~= false
   local on6 = radiant.util.get_config('v1606_fix', true) ~= false
   if not on4 then log:always('PATCH v1604_fix SKIPPED (kill switch mods.aoc.v1604_fix=false)') end
   if not on6 then log:always('PATCH v1606_fix SKIPPED (kill switch mods.aoc.v1606_fix=false)') end
   if not on4 and not on6 then return end
   local ok, err = pcall(function()
      V._install(radiant.mods.require('stonehearth.components.building2.structure'))
      radiant.events.listen(radiant, 'radiant:shut_down', function() V._on_shut_down() end)
      radiant.events.listen(radiant, 'radiant:game_loaded', function() V._on_game_loaded() end)
   end)
   if ok then
      V._set(on4, on6)
      pcall(function() require('lib.perf_counters').register('v1604', _c) end)
   end
   if on4 then
      log:always('PATCH v1604_fix %s', ok and 'INSTALLED (a structure torn down with its world after radiant:shut_down does not drop its items through the nav grid)'
         or ('SKIPPED err=' .. tostring(err)))
   end
   if on6 then
      log:always('PATCH v1606_fix %s', ok and 'INSTALLED (a structure held by a demolished structure is put back where it was, without a search for ground)'
         or ('SKIPPED err=' .. tostring(err)))
   end
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 66d4dbf8
