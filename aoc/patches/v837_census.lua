--[[
   V-837 census (investigate; gate mods.aoc.v837_census, default off; observation only). Alviun 2026-10-27: a miner who
   gets hungry walks home empty-handed and the ore he mined is hauled separately later; he should take material along.

   Every second, for each non-NPC citizen in the world, the AI status key is compared with the previous sample. A change
   from any other status to a need status (eat, eat_item, drink, sleep_in_bed, sleep_on_ground) is a departure; the
   citizen still stands at the place it left. A departure is bucketed by the distance to the nearest public storage
   (what a trip home costs a carried item; the town's banner says little in a large town): under 16, 16-48, 48-96 and
   over 96 blocks. Per bucket: departures, an empty ACE backpack, something carried, and the restockable items lying
   within R blocks (the restock director's own predicate through fast_call_filter_fn, in the world, outside storage).
   The ids of those items are kept; each summary counts how many still lie loose in the world, by their own distance to
   storage (over 48 blocks). V837SUM once a minute. Nothing is changed.
]]

local V837 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v837'))
local _installed = false
local R = 8
local BUCKETS = { { 'b16', 16 }, { 'b48', 48 }, { 'b96', 96 }, { 'bmore', math.huge } }
local NEED = { eat = true, eat_item = true, drink = true, sleep_in_bed = true, sleep_on_ground = true }
local _c = { departures = 0, unlocated = 0, items_near = 0, err = 0 }
for _, b in ipairs(BUCKETS) do
   for _, f in ipairs({ 'n', 'empty', 'carrying', 'with_items' }) do _c[b[1] .. '_' .. f] = 0 end
end
V837.counters = _c
local _last = {}          -- citizen id -> last status (short)
local _seen_items = {}    -- item id -> player id, nearby at some departure 16 or more blocks from storage

local function _short(key)
   return (tostring(key or ''):gsub('^stonehearth[_%w]*:ai%.actions%.status_text%.', ''))
end

-- the distance in blocks from loc to the player's nearest public storage (nil without one)
local function _storage_dist(inv, loc)
   local best = nil
   for _, s in pairs(inv:get_all_public_storage() or {}) do
      local p = s:is_valid() and radiant.entities.get_world_grid_location(s)
      if p then
         local dx, dy, dz = p.x - loc.x, p.y - loc.y, p.z - loc.z
         local d2 = dx * dx + dy * dy + dz * dz
         if not best or d2 < best then best = d2 end
      end
   end
   return best and math.sqrt(best)
end

local function _bucket(d)
   for _, b in ipairs(BUCKETS) do
      if d < b[2] then return b[1] end
   end
end

local function _predicate(inv)
   for _, d in pairs(rawget(inv, '_restock_directors') or {}) do
      local p = rawget(d, '_is_restockable_predicate')
      if p then return p end
   end
end

local function _nearby(inv, player_id, loc, keep)
   local pred = _predicate(inv)
   if not pred then return 0 end
   local cube = _radiant.csg.Cube3(_radiant.csg.Point3(loc.x - R, loc.y - R, loc.z - R), _radiant.csg.Point3(loc.x + R + 1, loc.y + R + 1, loc.z + R + 1))
   local n = 0
   for id, item in pairs(radiant.terrain.get_entities_in_cube(cube)) do
      if item:is_valid() and not inv:container_for(item) and stonehearth.ai:fast_call_filter_fn(pred, item) then
         n = n + 1
         if keep then _seen_items[id] = player_id end
      end
   end
   return n
end

local function _departure(e, player_id)
   _c.departures = _c.departures + 1
   local inv = stonehearth.inventory:get_inventory(player_id)
   local loc = radiant.entities.get_world_grid_location(e)
   local d = inv and loc and _storage_dist(inv, loc)
   if not d then _c.unlocated = _c.unlocated + 1; return end
   local b = _bucket(d)
   _c[b .. '_n'] = _c[b .. '_n'] + 1
   local bp = e:get_component('stonehearth:storage')
   if not bp or bp:num_items() == 0 then _c[b .. '_empty'] = _c[b .. '_empty'] + 1 end
   local cc = e:get_component('stonehearth:carry_block')
   if cc and cc:is_carrying() then _c[b .. '_carrying'] = _c[b .. '_carrying'] + 1 end
   local n = _nearby(inv, player_id, loc, d >= 16)
   _c.items_near = _c.items_near + n
   if n > 0 then _c[b .. '_with_items'] = _c[b .. '_with_items'] + 1 end
end

local function _sample()
   for player_id, pop in pairs(stonehearth.population:get_all_populations()) do
      if not pop:is_npc() then
         for id, e in pop:get_citizens():each() do
            if e:is_valid() and radiant.entities.exists_in_world(e) then
               local ai = e:get_component('stonehearth:ai')
               local s = _short(ai and ai:get_status_text_key())
               local prev = _last[id]
               _last[id] = s
               if prev ~= nil and NEED[s] and not NEED[prev] then
                  if not pcall(_departure, e, player_id) then _c.err = _c.err + 1 end
               end
            end
         end
      end
   end
end

-- items seen near a departure that still lie loose in the world, and those of them over 48 blocks from storage
local function _loose()
   local n, loose, far = 0, 0, 0
   for id, player_id in pairs(_seen_items) do
      n = n + 1
      local item = radiant.entities.get_entity(id)
      local loc = item and item:is_valid() and radiant.entities.get_world_grid_location(item)
      local inv = stonehearth.inventory:get_inventory(player_id)
      if loc and inv and not inv:container_for(item) then
         loose = loose + 1
         local d = _storage_dist(inv, loc)
         if d and d >= 48 then far = far + 1 end
      end
   end
   return n, loose, far
end

local function _row()
   local parts = {}
   for _, b in ipairs(BUCKETS) do
      local k = b[1]
      parts[#parts + 1] = string.format('%s[n=%d empty=%d carrying=%d with_items=%d]', k, _c[k .. '_n'], _c[k .. '_empty'], _c[k .. '_carrying'], _c[k .. '_with_items'])
   end
   local n, loose, far = _loose()
   return string.format('V837SUM departures=%d unlocated=%d %s items_near=%d distinct_items=%d still_loose=%d still_loose_48=%d err=%d',
      _c.departures, _c.unlocated, table.concat(parts, ' '), _c.items_near, n, loose, far, _c.err)
end
V837._row = _row

function V837.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v837_census', false) ~= true then return end   -- no row when off
   radiant.set_realtime_interval('v837 census sample', 1000, function()
      if not pcall(_sample) then _c.err = _c.err + 1 end
   end)
   radiant.set_realtime_interval('v837 census summary', 60000, function()
      pcall(function() log:always('%s', _row()) end)
   end)
   log:always('PATCH v837_census INSTALLED (need departures by distance to the nearest storage, the restockable items left within %d blocks; observation only)', R)
end

return V837
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 0c2b8d69
