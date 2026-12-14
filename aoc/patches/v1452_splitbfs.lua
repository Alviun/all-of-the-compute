--[[
   V-1452 ACE's mechanical-network split search puts each node in its queue once (gate v1452_fix, default on; kill
   switch mods.aoc.v1452_fix=false; server; MPGate first).

   PlayerConnections:_split_graph_deep_disconnected (ACE services/server/connection/player_connections.lua:848-920)
   runs a breadth-first search from each endpoint of a cut connection and marks a node as checked only when it leaves
   the queue, so a node with several paths to it is queued (and expanded) once per path: an 8 x 8 grid after one cut
   branch took 12 870 queue pops instead of 65 (Codex G-1383). Every neighbour a duplicate's expansion finds was already
   queued by the node's first expansion, so the order of first visits, the early return when every target is found and
   the set of checked nodes (with the same insertion order, so pairs() walks it the same way) do not depend on the
   duplicates: this copy marks a node when it is queued and skips one already queued. The graphs, their ids, the
   connector updates and their order, the changed sets and the caller's target set come out the same (263
   differentials in Codex's probe, tools/tests/v1452_splitbfs.test.lua here). The debug row's table text is built only
   when that logger is at debug level (ACE built it on every call). Pinned to ACE's body (span and body hash).
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1452'))
local plog = require('lib.quiet_log').wrap(radiant.log.create_logger('player_connections'))   -- ACE's own category for the method's debug row
local _installed = false
local _c = { calls = 0, mp = 0, skipped_dupes = 0, delivered = 0, cell_calls = 0 }
V.counters = _c
V._cell_active = false
V.PIN = { 'player_connections.lua', 848, 920, '08c92595:2216' }   -- ACE 0.9.6.21b, 0.9.6.22 and 0.9.6.22b

function V._pinned(fn)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or d.short_src or ''):gsub('\\', '/'):lower()
   local h = require('patches.thought_icon_guard').body_hash(fn)
   local p = V.PIN
   if src:sub(-#p[1]) == p[1] and d.linedefined == p[2] and d.lastlinedefined == p[3] and h == p[4] then return true end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(h)
end

local function _debug_on()
   local ok, on = pcall(function() return plog:is_enabled(radiant.log.DEBUG) end)
   return not ok or on
end

-- ACE's body with the queue marked at insertion
local function split_graph_deep_disconnected(self, graph_indexes, graph, node_ids)
   if _debug_on() then
      plog:debug('_split_graph_deep_disconnected %s, %s', graph.id, radiant.util.table_tostring(node_ids))
   end

   local graphs_changed = {}
   local dupes = 0

   local node_id_seq = radiant.keys(node_ids)
   local total_count = #node_id_seq
   if total_count > 1 then
      local count = total_count
      for i = 1, total_count do
         local node_id = node_id_seq[i]
         if node_ids[node_id] then
            local to_check = {node_id}
            local checked = {}
            local queued = {[node_id] = true}
            local has_nodes = false
            local to_check_index = 0

            while to_check_index < #to_check do
               to_check_index = to_check_index + 1
               local start_node_id = to_check[to_check_index]
               if node_ids[start_node_id] then
                  node_ids[start_node_id] = nil
                  count = count - 1
                  if count < 1 then
                     if dupes > 0 then _c.skipped_dupes = _c.skipped_dupes + dupes end
                     return graphs_changed
                  end
               end

               local n = graph.nodes[start_node_id]
               checked[start_node_id] = n or false
               if n and next(n.connected_nodes) then
                  has_nodes = true

                  for n_id, _ in pairs(n.connected_nodes) do
                     if checked[n_id] == nil then
                        if queued[n_id] then
                           dupes = dupes + 1
                        else
                           queued[n_id] = true
                           table.insert(to_check, n_id)
                        end
                     end
                  end
               end
            end

            if has_nodes then
               local new_graph = stonehearth_ace.connection:_create_new_graph(graph.type, self._sv.player_id)
               graph_indexes[new_graph.id] = true
               for id, node in pairs(checked) do
                  graph.nodes[id] = nil
                  if node then
                     new_graph.nodes[id] = node
                     local e = self._entities[id]
                     if e then
                        self:_update_entity_changes_connector(e.entity, graph.type, nil, nil, new_graph.id)
                     end
                  end
               end
               graphs_changed[graph.id] = true
               graphs_changed[new_graph.id] = true
            end
         end
      end
   end

   if dupes > 0 then _c.skipped_dupes = _c.skipped_dupes + dupes end
   return graphs_changed
end
V._replica = split_graph_deep_disconnected

function V._wrap(old)
   return function(self, graph_indexes, graph, node_ids)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return old(self, graph_indexes, graph, node_ids)
      end
      if V._cell_active then _c.cell_calls = _c.cell_calls + 1 else _c.calls = _c.calls + 1 end
      local before = _c.skipped_dupes
      local r = split_graph_deep_disconnected(self, graph_indexes, graph, node_ids)
      if _c.skipped_dupes > before and _c.delivered == 0 and not V._cell_active then
         _c.delivered = 1
         pcall(function() log:always('V1452 DELIVERED #1 a network split searched each node once (%d repeat queue entries left out)', _c.skipped_dupes - before) end)
      end
      return r
   end
end

-- exposed for the offline test
function V._install(C)
   assert(type(C) == 'table', 'PlayerConnections missing')
   assert(rawget(C, '_aoc_v1452_installed') == nil, 'already patched')
   local ok, why = V._pinned(C._split_graph_deep_disconnected)
   assert(ok, '_split_graph_deep_disconnected is not ACE\'s pinned body: ' .. tostring(why))
   rawset(C, '_aoc_v1452_installed', true)
   V._original = C._split_graph_deep_disconnected   -- ACE's body, for the in-game comparison cell
   C._split_graph_deep_disconnected = V._wrap(C._split_graph_deep_disconnected)
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1452_fix', true) == false then
      log:always('PATCH v1452_fix SKIPPED (kill switch mods.aoc.v1452_fix=false)')
      return
   end
   local ok, err = pcall(function()
      V._install(radiant.mods.require('stonehearth_ace.services.server.connection.player_connections'))
   end)
   if ok then pcall(function() require('lib.perf_counters').register('v1452', _c) end) end
   log:always('PATCH v1452_fix %s', ok and 'INSTALLED (a network split searches each node once)'
      or ('SKIPPED err=' .. tostring(err)))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file cd3275eb
