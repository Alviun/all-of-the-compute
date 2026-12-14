--[[
   V-775 immortal spatial cache cell (route aoc:drive_v775 via call_handlers/cell_dispatch_handler.lua, gated by
   mods.aoc.drive_rpc; harness only). Every NearbyItemSearch (stonehearth_ace/services/server/inventory/
   nearby_item_search.lua:75-92) keys its native spatial cache by tostring(filter_fn), so a search with a fresh
   closure creates a new native cache, and caches are immortal (restock_director.lua:387, "a no-op, since caches are
   immortal"). R334 already keeps such closures out of AiService.SPATIAL_CACHES; what the native side keeps is the
   open question. This cell measures it with private caches of its own:
     create{n}        n fresh closures, each counting its calls in a shared table and rejecting every entity, through
                      the same native call (_radiant.sim.create_spatial_cache, unique keys)
     calls            the filters' call total and how many distinct filters were called since the last read
     churn{k}         k disposable logs created and destroyed near the landing point (entity changes for every cache)
     drop             the cell's references to the closures released and two full Lua collections run; the counters
                      table stays, so a filter the native side still holds keeps counting
     lua_mem          collectgarbage('count') in KB
   The host reads the process memory between the steps. Nothing outside the cell's own caches and logs is touched.
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v775_cell'))
local Point3 = _radiant.csg.Point3

local fx = { counts = {}, fns = {}, n = 0, nonce = nil, last_total = 0, last_seen = {} }

local function _total()
   local t, seen = 0, 0
   for i = 1, fx.n do
      local c = fx.counts[i] or 0
      t = t + c
      if c ~= (fx.last_seen[i] or 0) then seen = seen + 1 end
   end
   return t, seen
end

function CELL.create(arg)
   local n = tonumber(arg and arg.n) or 100
   fx.nonce = fx.nonce or tostring(math.floor(radiant.gamestate.now()))
   local base = fx.n
   for k = 1, n do
      local i = base + k
      fx.counts[i] = 0
      local counts = fx.counts
      local fn = function(entity) counts[i] = counts[i] + 1; return false end
      fx.fns[i] = fn
      _radiant.sim.create_spatial_cache(fn, string.format('aoc_v775_%s_%d', fx.nonce, i), 'aoc v775 cell')
   end
   fx.n = base + n
   log:always('V775CELL create n=%d total_caches=%d', n, fx.n)
   return { created = n, caches = fx.n }
end

function CELL.calls(arg)
   local t, seen = _total()
   local out = { total = t, delta = t - fx.last_total, filters_called = seen, caches = fx.n }
   fx.last_total = t
   for i = 1, fx.n do fx.last_seen[i] = fx.counts[i] end
   return out
end

-- churn places k logs and keeps them (the native filler sees the additions on its own schedule); unchurn destroys them
function CELL.churn(arg)
   local k = tonumber(arg and arg.k) or 40
   local o
   pcall(function() o = stonehearth.town:get_town('player_1'):get_landing_location() end)
   assert(o, 'no landing location')
   fx.logs = fx.logs or {}
   for j = 1, k do
      local e = radiant.entities.create_entity('stonehearth:resources:wood:oak_log', { owner = 'player_1' })
      local p = radiant.terrain.get_point_on_terrain(Point3(o.x + 6 + (j % 5), 0, o.z + 6 + math.floor(j / 5) % 5))
      radiant.terrain.place_entity(e, p)
      fx.logs[#fx.logs + 1] = e
   end
   return { placed = k, logs = #fx.logs }
end

function CELL.unchurn(arg)
   local n = 0
   for _, e in ipairs(fx.logs or {}) do
      if e:is_valid() then radiant.entities.destroy_entity(e); n = n + 1 end
   end
   fx.logs = {}
   return { destroyed = n }
end

function CELL.drop(arg)
   fx.fns = {}
   collectgarbage('collect')
   collectgarbage('collect')
   return { dropped = fx.n, lua_kb = math.floor(collectgarbage('count')) }
end

function CELL.lua_mem(arg)
   return { lua_kb = math.floor(collectgarbage('count')) }
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v775_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 6dc44dde
