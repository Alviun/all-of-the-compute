--[[
   V-067 SP05-H1 part (gate v067_fix, default on; kill switch mods.aoc.v067_fix=false; SP only via lib.mp_gate; Codex
   G-1226, Alviun 2026-10-30 "allt som går att göra ifrån codex"). ACE's PlayerConnections:_find_best_potential_connectors
   (services/server/connection/player_connections.lua:940-990) walks every chunk-region key the connector's region
   touches and, for each connector listed under that key, tests and intersects the two regions again: a pair that
   shares many keys (a 20x10x20 region spans 75 five-block keys) runs intersects_region, intersect_region and get_area
   once per shared key. The result records (one per key, duplicates included) and their order are what callers sort.

   Fix: the body becomes a replica (span and body hash pinned) with a memo local to the call: the two geometry answers
   for a target connector are reused when the same connector object comes up under another key and its trans_region is
   the same object as when it was measured, the connector is a plain table and its trans_region a plain field. Every
   gate (ignored ids, max_connections, region presence and area, both thresholds) is evaluated per key exactly as in
   stock, and every qualifying key adds its own record in stock order. The memo starts empty on every call.
]]

local MPGate = require 'lib.mp_gate'

local V067 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v067'))
local _installed = false
local _c = { calls = 0, pairs_measured = 0, reused = 0, mp = 0, delivered = 0 }
V067.counters = _c
V067._cell_active = false

local CLASS = 'stonehearth_ace.services.server.connection.player_connections'
local SRC = 'services/server/connection/player_connections.lua'
-- stonehearth_ace 0.9.6.22: span and string.dump body hash (V-630's body_hash form)
local PIN = { 940, 990, 'b3180d80:1682' }

local function _plain(conn)
   if getmetatable(conn) ~= nil then return false end
   local d = rawget(conn, 'trans_region')
   return d ~= nil
end

-- the replica of :940-990
function V067._make(orig)
   return function(self, connector, entity_id_to_ignore)
      if MPGate.latched_for('v067_fix') then
         _c.mp = _c.mp + 1
         return orig(self, connector, entity_id_to_ignore)
      end
      _c.calls = _c.calls + 1
      local result = {}
      local ids_to_ignore = {}
      ids_to_ignore[connector.entity_id] = true
      if entity_id_to_ignore then
         ids_to_ignore[entity_id_to_ignore] = true
      end

      if connector.trans_region then
         local r = connector.trans_region
         local conn_locs = self:get_connections(connector.connection).connector_locations
         local memo = {}   -- conn -> { region, intersects, area }; this call only

         -- we only need to check other connectors that are in region chunks that this one intersects
         for _, crk in ipairs(connector.chunk_region_keys) do
            for id, _ in pairs(conn_locs[crk]) do
               local conn = self._connectors[id]
               if not ids_to_ignore[conn.entity_id]
                     and conn.max_connections > 0
                     and conn.trans_region
                     and conn.region_area > 0 then

                  -- the region object read before measuring is the memo key; a region replaced during the measurement
                  -- is never stored under the new object
                  local tr = rawget(conn, 'trans_region')
                  local m = memo[conn]
                  local intersects, intersection
                  if m and tr ~= nil and m.region == tr then
                     _c.reused = _c.reused + 1
                     intersects, intersection = m.intersects, m.area
                  else
                     _c.pairs_measured = _c.pairs_measured + 1
                     intersects = r:intersects_region(conn.trans_region)
                     if intersects then
                        intersection = r:intersect_region(conn.trans_region):get_area()
                     end
                     if _plain(conn) and tr ~= nil and rawget(conn, 'trans_region') == tr then
                        memo[conn] = { region = tr, intersects = intersects, area = intersection }
                     end
                  end
                  if intersects then
                     if intersection > 0 then
                        -- rank potential connectors by how closely their regions intersect
                        local rank_connector = intersection / connector.region_area
                        local rank_conn = intersection / conn.region_area
                        -- the rank has to meet the threshold for each connector
                        if rank_connector >= connector.region_intersection_threshold and rank_conn >= conn.region_intersection_threshold then
                           table.insert(result, {
                              connector = connector,
                              target_connector = conn,
                              this_rank = rank_connector,
                              target_rank = rank_conn
                           })
                        end
                     end
                  end
               end
            end
         end
         if _c.reused > 0 and _c.delivered == 0 and not V067._cell_active then
            _c.delivered = 1
            log:always('V067 DELIVERED #1 a connector search reused the geometry of a pair it had already measured under another region key')
         end
      end

      return result
   end
end

local function _pin(fn)
   assert(type(fn) == 'function', '_find_best_potential_connectors missing')
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source):gsub('\\', '/')
   assert(src:sub(-#SRC) == SRC and d.linedefined == PIN[1] and d.lastlinedefined == PIN[2],
      '_find_best_potential_connectors drifted: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   local h, why = require('patches.v630_legacylist').body_hash(fn)
   assert(h == PIN[3], '_find_best_potential_connectors body differs: read ' .. tostring(h or why) .. ' pinned ' .. tostring(PIN[3]))
end

function V067._wrap(C)
   assert(type(C) == 'table', 'PlayerConnections missing')
   assert(rawget(C, '_aoc_v067') == nil, 'already patched')
   local orig = rawget(C, '_find_best_potential_connectors')
   _pin(orig)
   rawset(C, '_aoc_v067', true)
   rawset(C, '_find_best_potential_connectors', V067._make(orig))
   V067.orig = orig
end

function V067.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v067_fix', true) == false then
      log:always('PATCH v067_fix SKIPPED (kill switch mods.aoc.v067_fix=false)')
      return
   end
   local ok, err = pcall(function() V067._wrap(radiant.mods.require(CLASS)) end)
   if not ok then
      log:always('PATCH v067_fix SKIPPED (fault: %s)', tostring(err))
      return
   end
   pcall(function() require('lib.perf_counters').register('v067', _c) end)
   log:always('PATCH v067_fix INSTALLED (a connector search measures each target pair once per call instead of once per shared region key; records and order unchanged; MP keeps stock)')
end

return V067
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 98d3af5e
