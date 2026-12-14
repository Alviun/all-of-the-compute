--[[
   V-1405 A pollinated crop's buff runs out after four game days, like a pollinated plant's (gate v1405_fix, default
   on; kill switch mods.aoc.v1405_fix=false; server; ACE 0.9.6.22 only; Alviun 2026-11-27: "4 dagar som andra växter").

   ACE 0.9.6.22's crop buff (data/buffs/pollination/pollinated_crop_buff.json) has no duration, while the plant buff
   next to it has "4d" (pollinated_buff.json:8), and ACE's changelog describes a buff that runs out before the next
   pollination. Without a duration the buff, and the looping sparkle of its effect, stays until the crop is harvested,
   and a skep never pollinates that crop again.

   Fix, an owned seam (G-897: no static data override): at install the buff's JSON, as the game's own cached table
   that every new and restored buff reads (radiant.resources.load_json with caching; buff.lua :40 and
   buffs_component.lua :43), gets "duration": "4d" when it has none. A buff saved without an expiry gets its four days
   from the load, as stock gives any buff whose data has a duration. Nothing is written to a file or a save; with the
   switch off the table is not touched. A JSON that already has a duration (a later ACE) is left alone.
]]

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1405'))
local _installed = false
V.URI = 'stonehearth_ace:buffs:pollinated:crop'
V.PLANT_URI = 'stonehearth_ace:buffs:pollinated'
V.DURATION = '4d'

-- exposed for the offline test; returns what was done
function V._apply(load_json)
   local crop = load_json(V.URI, true)
   assert(type(crop) == 'table', 'the crop buff ' .. V.URI .. ' is missing')
   assert(crop.effect == 'stonehearth_ace:effects:bee_skep:pollinated_crop', 'the crop buff is not ACE 0.9.6.22\'s')
   if crop.duration ~= nil then return 'has_duration' end
   local plant = load_json(V.PLANT_URI, true)
   assert(type(plant) == 'table' and plant.duration == V.DURATION, 'the plant buff does not last ' .. V.DURATION)
   crop.duration = V.DURATION
   return 'set'
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1405_fix', true) == false then
      log:always('PATCH v1405_fix SKIPPED (kill switch mods.aoc.v1405_fix=false)')
      return
   end
   local ok, r = pcall(V._apply, function(uri, cache) return radiant.resources.load_json(uri, cache) end)
   if ok and r == 'set' then
      log:always('PATCH v1405_fix INSTALLED (a pollinated crop\'s buff and its sparkle run out after %s, like a pollinated plant\'s)', V.DURATION)
   elseif ok then
      log:always('PATCH v1405_fix SKIPPED (the crop buff already has a duration)')
   else
      log:always('PATCH v1405_fix SKIPPED err=%s', tostring(r))
   end
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 59ff0a74
