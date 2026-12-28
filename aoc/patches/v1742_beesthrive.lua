--[[
   V-1742 A thriving bee colony makes its honey faster (gate v1742_fix, default on; kill switch mods.aoc.v1742_fix=false;
   server; ACE only).

   ACE gives a bee skep one of four effects after each round of pollination, and each sets the skep's
   renewable_resource_rate_multiplier, which the time to the next harvest is multiplied by
   (ace_renewable_resource_node_component.lua:429). They are written as floors: 1.15 for a struggling colony, 2 for a
   covered one, 1 for one that does well. The thriving colony's "Resource production is slightly faster" is a floor of
   0.85 under a value that is 1 (herbalist_bee_skep.json), so it changes nothing.

   Fix, the seam of V-1405: at install the effect's JSON, as the game's own cached table that every new and restored
   effect reads, gets "multiply": 0.85 in place of "min": 0.85. No file and no save is written; with the switch off the
   table is not touched, and one that is written in another way (a later ACE) is left alone.
]]

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1742'))
local _installed = false
V.URI = 'stonehearth_ace:buffs:pollinated:pollination:up'
V.ATTRIBUTE = 'renewable_resource_rate_multiplier'

-- exposed for the offline test; returns the share when it was set, nil when the data is not the faulty one
function V._apply(load_json)
   local buff = load_json(V.URI, true)
   assert(type(buff) == 'table' and type(buff.modifiers) == 'table', 'the effect ' .. V.URI .. ' is missing')
   local rate = buff.modifiers[V.ATTRIBUTE]
   assert(type(rate) == 'table', 'the effect does not change ' .. V.ATTRIBUTE)
   local share = rate.min
   if type(share) ~= 'number' or share <= 0 or share >= 1 then return nil end
   for key in pairs(rate) do if key ~= 'min' then return nil end end
   rate.multiply, rate.min = share, nil
   return share
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1742_fix', true) == false then
      log:always('PATCH v1742_fix SKIPPED (kill switch mods.aoc.v1742_fix=false)')
      return
   end
   local ok, r = pcall(V._apply, function(uri, cache) return radiant.resources.load_json(uri, cache) end)
   if ok and r then
      log:always('PATCH v1742_fix INSTALLED (a thriving bee colony waits x%.2f for its next harvest)', r)
   elseif ok then
      log:always('PATCH v1742_fix SKIPPED (the thriving colony\'s effect is written in another way)')
   else
      log:always('PATCH v1742_fix SKIPPED err=%s', tostring(r))
   end
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 9e7d1cbd
