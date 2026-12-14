--[[
   V-531 A dead beehive gives its extra honey (gate v531_fix, default on; kill switch mods.aoc.v531_fix=false; server,
   with ACE).

   ACE's dead beehive (entities/critters/beehive_dead/beehive_dead.json:36-49) lists its 0-1 extra wild honey under
   stonehearth:resource_node.additional_items, a field no harvest reads: ACE's _place_spawned_items
   (ace_resource_node_component.lua:222-259) and AOC's automatic-harvest replica of it (V-579) read resource_loot_table
   and resource only, so every harvest gives the one base honey. The living beehive has the same table under
   resource_loot_table (0-2) and drops it.

   Fix: at install, the dead beehive's cached resource node data (the table every harvest reads through
   radiant.entities.get_json -> load_json(uri, cache)) gets resource_loot_table = its own additional_items table, only
   when the shape is exactly ACE 0.9.6.22's (no resource_loot_table, an extra_honey entry of 0-1 wild honey). Every
   harvest path then rolls it as ACE rolls the living hive's. Any other shape leaves the data as it is (SKIPPED).
]]

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v531'))
local _installed = false
V.URI = 'stonehearth_ace:beehive:dead'
V.HONEY = 'stonehearth_ace:food:honey:wild'

-- the resource node table of the dead hive when it has ACE 0.9.6.22's shape, else nil and why
function V.node(json)
   local rn = type(json) == 'table' and type(json.components) == 'table' and json.components['stonehearth:resource_node']
   if type(rn) ~= 'table' then return nil, 'no resource node' end
   if rn.resource_loot_table ~= nil then return nil, 'it already has a resource_loot_table' end
   local add = rn.additional_items
   local e = type(add) == 'table' and type(add.entries) == 'table' and add.entries.extra_honey
   local n = type(e) == 'table' and e.num_rolls
   local it = type(e) == 'table' and type(e.items) == 'table' and e.items.honey
   if not (type(n) == 'table' and n.min == 0 and n.max == 1 and type(it) == 'table' and it.uri == V.HONEY) then
      return nil, 'additional_items is not the 0-1 extra honey'
   end
   for k in pairs(add.entries) do if k ~= 'extra_honey' then return nil, 'more than the extra honey entry' end end
   return rn
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v531_fix', true) == false then
      log:always('PATCH v531_fix SKIPPED (kill switch mods.aoc.v531_fix=false)')
      return
   end
   local ok, res = pcall(function()
      local json = radiant.resources.load_json(V.URI, true, false)
      local rn, why = V.node(json)
      if not rn then error(why, 0) end
      rn.resource_loot_table = rn.additional_items
      return 'ok'
   end)
   log:always('PATCH v531_fix %s', ok and 'INSTALLED (the dead beehive\'s 0-1 extra honey is its resource loot table)'
      or ('SKIPPED (' .. tostring(res) .. ')'))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 68d246ba
