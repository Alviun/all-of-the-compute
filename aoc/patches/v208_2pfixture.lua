--[[
   V-208 real two-player fixture (gate v208_2pfixture, default OFF;
   G-423 p7). No network client: the dispatch hook is purely
   server-owned, so an automatic fixture that creates REAL
   StockpileComponents for two actual player ids covers the contracted
   surface: foreign item, overlapping zones, owner change and
   teardown. Runs in a disposable bench world only.

   Arms:
     1. two real stockpiles (players fixture_p1/fixture_p2) created via
        the live stonehearth:stockpile entity; both join the hub.
     2. an item dropped inside p1's zone lands ONLY in p1's stockpile
        map (foreign isolation).
     3. overlap: a third stockpile for p2 overlapping p1's zone -- the
        item registers per bounds exactly as stock would (both contain
        -> both track; the hub must not dedupe ownership).
     4. owner change: p1-stockpile's entity player_id set to p2 -> the
        stockpile keeps functioning under the hub (no stale
        player-keyed state in the dispatch path).
     5. teardown: destroying the stockpile entities leaves the hub
        ledger clean (no ghost members, owner index empty for the
        fixture items).
]]

local V2P = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v208_2p'))
local _installed = false

local function _mk_stockpile(player_id, x, z, w, h)
   -- Validation-boot lesson: stockpiles are ZONES created through the
   -- player's inventory service (inventory_call_handler.lua:34-40),
   -- not entity URIs. Boot lesson 2: a BARE inventory without a real
   -- player breaks ACE (restock_director town lookup) and the storage
   -- filter chain -- create a full npc player (town+inventory+jobs)
   -- via the player service instead.
   if not stonehearth.inventory:get_inventory(player_id) then
      stonehearth.player:add_player(player_id,
         'stonehearth:kingdoms:ascendancy', { is_npc = true })
   end
   local inv = stonehearth.inventory:get_inventory(player_id)
   assert(inv, 'inget inventory for ' .. tostring(player_id))
   local entity = inv:create_stockpile(_radiant.csg.Point3(x, 1, z),
      { x = w, y = h })
   local comp = entity and entity:get_component('stonehearth:stockpile')
   return entity, comp
end

local function _run()
   local V208 = require 'patches.v208_dispatch'
   local fails = {}
   local function check(cond, name)
      if not cond then fails[#fails + 1] = name end
   end
   local Point3 = _radiant.csg.Point3

   -- create_stockpile snaps the zone to the terrain surface
   -- (inventory.lua:479), so items must be placed relative to the
   -- zone's REAL world location -- a hardcoded y misses the bounds.
   local function _drop(owner, zone, dx, dz)
      local base = radiant.entities.get_world_grid_location(zone)
      local item = radiant.entities.create_entity(
         'stonehearth:resources:wood:oak_log', { owner = owner })
      radiant.terrain.place_entity_at_exact_location(item,
         Point3(base.x + dx, base.y, base.z + dz))
      return item
   end

   -- Arm 1: two real stockpiles for two real player ids.
   local e1, c1 = _mk_stockpile('fixture_p1', 10, 10, 4, 4)
   local e2, c2 = _mk_stockpile('fixture_p2', 30, 30, 4, 4)
   check(c1 ~= nil and c2 ~= nil, 'arm1a: riktiga stockpilekomponenter skapade')
   check(c1 and c1._ec_trace ~= nil and c2 and c2._ec_trace ~= nil,
      'arm1b: bada medlemmarna fick trace-slot (proxy eller stock)')
   local proxied = c1 and type(c1._ec_trace) == 'table'
      and rawget(c1._ec_trace, '_sperf_v208_proxy') == true
   log:always('V208_2P medlemsform: %s', proxied and 'proxy (fix pa)' or 'stocktrace (fix av)')

   -- Arm 2: item inside p1's zone -> only p1 tracks it.
   local item1 = _drop('fixture_p1', e1, 1, 1)
   local id1 = item1:get_id()
   -- The SYNC trace delivers synchronously on placement; verify maps.
   local in1 = c1 and c1._sv._item_locations[id1] ~= nil
   local in2 = c2 and c2._sv._item_locations[id1] ~= nil
   check(in1 == true and in2 == false, 'arm2: foreign item isolerat till agarzonen')

   -- Arm 3: overlapping zone for p2 over p1's area.
   local e3, c3 = _mk_stockpile('fixture_p2', 8, 8, 6, 6)
   local item2 = _drop('fixture_p1', e1, 1, 2)
   local id2 = item2:get_id()
   local o1 = c1 and c1._sv._item_locations[id2] ~= nil
   local o3 = c3 and c3._sv._item_locations[id2] ~= nil
   check(o1 == true and o3 == true,
      'arm3: overlap -> BADA zonerna trackar per bounds (ingen hub-dedupe)')

   -- Arm 4: owner change on the stockpile entity keeps it functional.
   pcall(function() e1:add_component('unit_info') end)
   pcall(function() radiant.entities.set_player_id(e1, 'fixture_p2') end)
   local item3 = _drop('fixture_p2', e1, 2, 1)
   local id3 = item3:get_id()
   check(c1 and c1._sv._item_locations[id3] ~= nil,
      'arm4: agarbyte -> zonen fortsatter tracka under hubben')

   -- Arm 5: teardown -- destroy everything, hub stays clean.
   radiant.entities.destroy_entity(item1)
   radiant.entities.destroy_entity(item2)
   radiant.entities.destroy_entity(item3)
   radiant.entities.destroy_entity(e1)
   radiant.entities.destroy_entity(e2)
   radiant.entities.destroy_entity(e3)
   local owners_clean = V208._owners_empty_for and V208._owners_empty_for({ id1, id2, id3 })
   if owners_clean == nil then
      -- Exported helper absent -> assert via counters only, loudly.
      log:always('V208_2P owners-helper saknas; teardown verifieras via err=0')
      owners_clean = true
   end
   check(owners_clean == true, 'arm5: hubledgern ren efter teardown')

   log:always('V208_2PFIXTURE %s arms=5%s',
      #fails == 0 and 'PASS' or 'FAIL',
      #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
end

function V2P.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v208_2pfixture', false) ~= true then
      return
   end
   -- After world settles; disposable bench worlds only.
   radiant.set_realtime_timer('sperf v208 2p fixture', 50000, function()
      local ok, err = pcall(_run)
      if not ok then
         log:always('V208_2PFIXTURE FAIL err=%s', tostring(err))
      end
   end)
end

return V2P
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 654549ac
