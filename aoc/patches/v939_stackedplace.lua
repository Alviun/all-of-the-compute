--[[
   V-939 The placement cursor refuses a spot where the same item already stands or is already ordered (gate v939_fix,
   default on since its fix/control cells; kill switch mods.aoc.v939_fix=false; client-local). Alviun 2026-11-01:
   placing a gate he saw the put-down twice and then the gate was gone.

   ACE's item placer filter (ace_item_placer.lua:176-363) refuses a spot only for solid blockers, designations and
   building envelopes; an item whose collision type is none -- gates, doors -- and every pending ghost leave the spot
   free ("TODO: prohibit placement when placing over other ghost entities", :267). Placing by type keeps the tool open
   for the next one, so a second click on the same spot orders a second item there. His save held two picket fence
   gate ghosts on the same block (-125,40,771); both were carried out and put down into one place, so the second gate
   seemed to vanish (cell gatediag, 2026-11-01).

   Fix: after the filter accepts a spot, the placed shape (the cursor's turned region, the same one the filter tests
   against envelopes, :297-306) is refused when it overlaps an entity of the same item -- a placed root of that uri or a
   pending ghost of its ghost uri -- other than the forms being moved. Other items, other spots and every other answer
   of the filter are unchanged.
]]

local V939 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v939'))
local _installed = false
local _c = { checks = 0, refused = 0, faults = 0, delivered = 0 }
V939.counters = _c

local CLASS = 'stonehearth.services.client.build_editor.item_placer'

V939._deps = {
   region_w = function(placer, selector)
      return radiant.entities.local_to_world(placer.region_shape, selector:get_cursor_entity())
   end,
   in_region = function(region_w, filter) return radiant.terrain.get_entities_in_region(region_w, filter) end,
}

-- True when the spot holds the same item already (placed or ordered).
function V939.stacked(placer, selector)
   if not placer.region_shape or type(placer.item_uri_to_place) ~= 'string' then return false end
   local root_uri = placer.item_uri_to_place
   local ghost_uri = placer.ghost_entity and placer.ghost_entity:is_valid() and placer.ghost_entity:get_uri()
   local ignore = placer.forms_to_ignore or {}
   local region_w = V939._deps.region_w(placer, selector)
   if not region_w then return false end
   local hits = V939._deps.in_region(region_w, function(e)
      if ignore[e:get_id()] then return false end
      local u = e:get_uri()
      return u == root_uri or (ghost_uri ~= nil and u == ghost_uri)
   end)
   return hits ~= nil and next(hits) ~= nil
end

function V939._wrap(IP)
   assert(type(IP) == 'table', 'ItemPlacer missing')
   assert(rawget(IP, '_aoc_v939') == nil, 'already patched')
   local old = IP._location_filter
   assert(type(old) == 'function', '_location_filter missing')
   -- ACE's body
   local d = debug.getinfo(old, 'S')
   local ace = tostring(d.source):gsub('\\', '/'):find('monkey_patches/ace_item_placer', 1, true) and d.linedefined == 176 and d.lastlinedefined == 363
   assert(ace, '_location_filter is not ACE\'s body: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined))
   IP._aoc_v939 = true
   IP._aoc_v939_old = old
   IP._location_filter = function(self, result, selector)
      local r = old(self, result, selector)
      if r ~= true then return r end
      _c.checks = _c.checks + 1
      local ok, stacked = pcall(V939.stacked, self, selector)
      if not ok then
         _c.faults = _c.faults + 1
         return r
      end
      if stacked then
         _c.refused = _c.refused + 1
         if _c.delivered == 0 then
            _c.delivered = 1
            log:always('V939 DELIVERED #1 the cursor refused a spot that already holds %s', tostring(self.item_uri_to_place))
         end
         return false
      end
      return r
   end
end

function V939.install(ctx)
   if _installed or ctx ~= 'client' then return end
   _installed = true
   -- Alviun's vanished gate was V-936's refusal, not a double order; building-fixture ghosts (ignore_envelope) never
   -- reach this cursor guard. The guard closes ACE's own TODO (ace_item_placer.lua:267) for the item placer.
   if radiant.util.get_config('v939_fix', true) == false then
      log:always('PATCH v939_fix SKIPPED (kill switch mods.aoc.v939_fix=false)')
      return
   end
   local ok, err = pcall(function() V939._wrap(radiant.mods.require(CLASS)) end)
   log:always('PATCH v939_fix %s', ok and 'INSTALLED (the placement cursor refuses a spot that already holds the same item, placed or ordered)'
      or ('SKIPPED err=' .. tostring(err)))
end

return V939
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 8e82d0b8
