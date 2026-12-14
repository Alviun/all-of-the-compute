
local V068 = {}

local _installed = false
local _c = { buckets_deleted = 0, submaps_deleted = 0, kept_in_graph = 0,
             removed_from_graph = 0 }
V068.counters = _c

local _v068_on = false
local _v102_on = false

local function _get_class()
   local PC = radiant.mods.require('stonehearth_ace.services.server.connection.player_connections')
   assert(type(PC) == 'table', 'PlayerConnections saknas')
   return PC
end

local function _guard(fn, from, to, name)
   local d = debug.getinfo(fn, 'S')
   assert(d.short_src:find('player_connections', 1, true)
      and d.linedefined == from and d.lastlinedefined == to,
      name .. ' moved/wrapped: ' .. tostring(d.short_src)
      .. '@' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
end

local function _install(PC)
   _guard(PC.remove_connector, 331, 353, 'remove_connector')
   _guard(PC._remove_entity_from_graphs, 478, 553, '_remove_entity_from_graphs')
   _guard(PC._update_connector_locations, 992, 1042, '_update_connector_locations')

   local CU = radiant.mods.require('stonehearth_ace.lib.connection.connection_utils')
   local combine_tables = CU.combine_tables
   assert(type(combine_tables) == 'function', 'combine_tables saknas')

   V068._stock_remove_connector = PC.remove_connector
   V068._stock_remove_graphs = PC._remove_entity_from_graphs
   V068._stock_update_locations = PC._update_connector_locations

   PC._remove_entity_from_graphs = function(self, entity_struct, only_type, only_connector)
      local changed_types = {}
      local graphs_changed = {}

      if entity_struct then
         for conn_type, connection in pairs(entity_struct.connections) do
            if not only_type or conn_type == only_type then
               local conn_tbl = self:get_connections(conn_type)
               local graph_id = conn_tbl.entities_in_graphs[entity_struct.id]
               conn_tbl.entities_in_graphs[entity_struct.id] = nil

               local type_graphs = {}
               graphs_changed[conn_type] = type_graphs

               local connected_entities = {}

               for _, connector_id in pairs(connection.connectors) do
                  local connector = self._connectors[connector_id]
                  if not only_connector or connector.name == only_connector then
                     local connected_to = radiant.keys(connector.connected_to)
                     for _, id in ipairs(connected_to) do
                        local connected = self._connectors[id]
                        connected_entities[connected.entity_id] = true
                        local connected_entity_struct = self._entities[connected.entity_id]
                        local changes = self:_try_disconnecting_connectors(connector, connected, true)
                        if changes then
                           if next(changes) then
                              combine_tables(type_graphs, changes)
                           end

                           changed_types[conn_type] = true

                           if conn_tbl.maintain_graphs then
-- Removing this entity may also disconnect its neighbor.
                              if conn_tbl.entities_in_graphs[connected.entity_id] then
                                 local still_in = false
                                 if _v102_on then
                                    local connected_ids = conn_tbl.entity_connectors[connected.entity_id]
                                    if connected_ids then
                                       for _, is_connected_id in pairs(connected_ids) do
                                          local ec = self._connectors[is_connected_id]
                                          if ec and ec.num_connections > 0 then
                                             still_in = true
                                             break
                                          end
                                       end
                                    end
                                 else
                                    for is_connected_id, _ in pairs(conn_tbl.entity_connectors) do
                                       local ec = self._connectors[is_connected_id]
                                       if ec and ec.num_connections > 0 then
                                          still_in = true
                                          break
                                       end
                                    end
                                 end
                                 if not still_in then
                                    conn_tbl.entities_in_graphs[connected.entity_id] = nil
                                    _c.removed_from_graph = _c.removed_from_graph + 1
                                 else
                                    _c.kept_in_graph = _c.kept_in_graph + 1
                                 end
                              end
                           end

                           -- Disconnected neighbors must search for replacements.
                           local _, added_graphs_changed = self:_add_entity_to_graphs(connected_entity_struct, conn_type, entity_struct.id)

                           if added_graphs_changed[conn_type] and next(added_graphs_changed[conn_type]) then
                              combine_tables(type_graphs, added_graphs_changed[conn_type])
                           end
                        end
                     end
                  end
               end

               if graph_id then
                  local graph = stonehearth_ace.connection:get_graph_by_id(graph_id)
                  if graph then
                     local changes = self:_split_graph_deep_disconnected(conn_tbl.graphs, graph, connected_entities)
                     if changes then
                        combine_tables(type_graphs, changes)
                     end
                  end
               end
            end
         end
      end

      return changed_types, graphs_changed
   end

   PC.remove_connector = function(self, entity, conn_type, name)
      local changed_types, graphs_changed
      local entity_id = entity:get_id()
      local entity_struct = self:get_entity_struct(entity_id)
      local id = self:_get_entity_connector_id(entity_id, conn_type, name)
      local c = self:get_entity_connector(id)
      if c then
         changed_types, graphs_changed = self:_remove_entity_from_graphs(entity_struct, conn_type, name)
         self._connectors[id] = nil

         local conn_tbl = self._connection_tables[conn_type]
         if conn_tbl then
            if _v102_on then
               local ec_map = conn_tbl.entity_connectors[entity_id]
               if ec_map then
                  ec_map[id] = nil
                  if next(ec_map) == nil then
                     conn_tbl.entity_connectors[entity_id] = nil
                     _c.submaps_deleted = _c.submaps_deleted + 1
                  end
               end
            else
               conn_tbl.entity_connectors[id] = nil
            end

            for _, chunk_region_key in ipairs(c.chunk_region_keys) do
               local conn_locs = conn_tbl.connector_locations[chunk_region_key]
               conn_locs[id] = nil
               if _v068_on and next(conn_locs) == nil then
                  conn_tbl.connector_locations[chunk_region_key] = nil
                  _c.buckets_deleted = _c.buckets_deleted + 1
               end
            end
         end

         if _v102_on and entity_struct then
            local conn = entity_struct.connections[conn_type]
            if conn then
               conn.connectors[name] = nil
            end
         end
      end

      return self:_get_changes(changed_types, graphs_changed)
   end

   PC._update_connector_locations = function(self, entity_struct, new_location, new_rotation, only_type, only_connector)
      -- Resolve a missing location; false indicates entity removal.
      if new_location == nil then
         new_location = radiant.entities.get_world_grid_location(entity_struct.entity)
      end
      -- Resolve rotation separately so false can bypass get_facing.
      if new_rotation == nil then
         new_rotation = radiant.entities.get_facing(entity_struct.entity)
      end
      new_rotation = (new_rotation and (new_rotation + 360) % 360) or 0

      -- Rotate by the entity's facing, then translate to the new location.

      for conn_type, connection in pairs(entity_struct.connections) do
         if not only_type or conn_type == only_type then
            local conn_locs = self:get_connections(conn_type).connector_locations

            for _, connector_id in pairs(connection.connectors) do
               if not only_connector or only_connector == connector_id then
                  local connector = self._connectors[connector_id]
                  if new_location and connector.region then
                     connector.trans_region = radiant.entities.local_to_world(connector.region, entity_struct.entity)
                  else
                     connector.trans_region = nil
                  end

                  -- remove old connector location keys
                  for _, key in ipairs(connector.chunk_region_keys) do
                     local bucket = conn_locs[key]
                     bucket[connector.id] = nil
                     if _v068_on and next(bucket) == nil then
                        conn_locs[key] = nil
                        _c.buckets_deleted = _c.buckets_deleted + 1
                     end
                  end

                  connector.chunk_region_keys = self:_get_region_keys(connector.trans_region)

                  -- add in new connector location keys
                  for _, key in ipairs(connector.chunk_region_keys) do
                     if not conn_locs[key] then
                        conn_locs[key] = {}
                     end
                     conn_locs[key][connector.id] = true
                  end
               end
            end
         end
      end
   end
end

-- ==== Telemetry ==========================================================
local function _start_telemetry(log)
   local done = false
   local interval = nil
   interval = radiant.set_realtime_interval('v068 telemetry', 60000, function()
      if done then
         return
      end
      local sp = rawget(_G, 'aoc')
      local finished = sp and sp.benchmark_done == true
      log:always('V068COUNTERS %s buckets_deleted=%d submaps_deleted=%d kept_in_graph=%d removed_from_graph=%d',
         finished and 'FINAL' or 'SUMMARY',
         _c.buckets_deleted, _c.submaps_deleted, _c.kept_in_graph, _c.removed_from_graph)
      if finished then
         done = true
         if interval then
            interval:destroy()
            interval = nil
         end
      end
   end)
end

-- ==== Cell ================================================================
local function _mk_pc(PC)
   return setmetatable({
      _entities = {},
      _connectors = {},
      _connection_tables = {},
   }, { __index = PC })
end

local function _keys_sorted(t)
   local ks = {}
   for k in pairs(t or {}) do ks[#ks + 1] = tostring(k) end
   table.sort(ks)
   return table.concat(ks, ',')
end

local function _run_cell(k)
   local PC = _get_class()
   if not V068._stock_remove_connector then
      return
   end
   local TYPE = 't'

   local function mk_world(self)
      local conn_tbl = {
         type = TYPE,
         connector_locations = { ['0,0,0'] = { ['77|t|a'] = true, ['88|t|x'] = true },
                                 ['1,0,0'] = { ['77|t|b'] = true } },
         entity_connectors = { [77] = { ['77|t|a'] = '77|t|a', ['77|t|b'] = '77|t|b' },
                               [88] = { ['88|t|x'] = '88|t|x' } },
         maintain_graphs = true,
         graphs = {},
         entities_in_graphs = { [77] = 1, [88] = 1 },
      }
      self._connection_tables[TYPE] = conn_tbl
      self._connectors = {
         ['77|t|a'] = { id = '77|t|a', name = 'a', entity_id = 77, num_connections = 1,
                        connected_to = {}, chunk_region_keys = { '0,0,0' } },
         ['77|t|b'] = { id = '77|t|b', name = 'b', entity_id = 77, num_connections = 0,
                        connected_to = {}, chunk_region_keys = { '1,0,0' } },
         ['88|t|x'] = { id = '88|t|x', name = 'x', entity_id = 88, num_connections = 1,
                        connected_to = { ['77|t|a'] = 1 }, chunk_region_keys = { '0,0,0' } },
      }
      local e88 = { get_id = function() return 88 end }
      self._entities = {
         [77] = { id = 77, entity = { get_id = function() return 77 end },
                  connections = { [TYPE] = { entity_id = 77, type = TYPE, num_connections = 1,
                                             connectors = { a = '77|t|a', b = '77|t|b' } } } },
         [88] = { id = 88, entity = e88,
                  connections = { [TYPE] = { entity_id = 88, type = TYPE, num_connections = 1,
                                             connectors = { x = '88|t|x' } } } },
      }
      return conn_tbl, e88
   end

   local fP = _mk_pc(PC)
   local tblP = mk_world(fP)
   fP._try_disconnecting_connectors = function() return {} end
   fP._add_entity_to_graphs = function() return {}, {} end
   fP._split_graph_deep_disconnected = function() return nil end
   fP:_remove_entity_from_graphs(fP._entities[88], TYPE)
   local fix_keeps = tblP.entities_in_graphs[77] ~= nil

   local fS = _mk_pc(PC)
   local tblS = mk_world(fS)
   fS._try_disconnecting_connectors = function() return {} end
   fS._add_entity_to_graphs = function() return {}, {} end
   fS._split_graph_deep_disconnected = function() return nil end
   fS._remove_entity_from_graphs = V068._stock_remove_graphs
   fS:_remove_entity_from_graphs(fS._entities[88], TYPE)
   local stock_drops = tblS.entities_in_graphs[77] == nil
   k.graph_keep = (fix_keeps and stock_drops
      and tblP.entities_in_graphs[88] == nil
      and tblS.entities_in_graphs[88] == nil) and 1 or 0

   local f2 = _mk_pc(PC)
   local tbl2 = mk_world(f2)
   f2._try_disconnecting_connectors = function() return {} end
   f2._add_entity_to_graphs = function() return {}, {} end
   f2._split_graph_deep_disconnected = function() return nil end
   f2:remove_connector(f2._entities[77].entity, TYPE, 'b')
   local fix_ok = f2._connectors['77|t|b'] == nil
      and tbl2.entity_connectors[77] ~= nil
      and tbl2.entity_connectors[77]['77|t|b'] == nil
      and tbl2.entity_connectors[77]['77|t|a'] ~= nil
      and f2._entities[77].connections[TYPE].connectors.b == nil
      and f2._entities[77].connections[TYPE].connectors.a == '77|t|a'
      and tbl2.connector_locations['1,0,0'] == nil
      and _keys_sorted(tbl2.connector_locations['0,0,0']) == '77|t|a,88|t|x'

   local f3 = _mk_pc(PC)
   local tbl3 = mk_world(f3)
   f3._try_disconnecting_connectors = function() return {} end
   f3._add_entity_to_graphs = function() return {}, {} end
   f3._split_graph_deep_disconnected = function() return nil end
   f3.remove_connector = V068._stock_remove_connector
   f3._remove_entity_from_graphs = V068._stock_remove_graphs
   f3:remove_connector(f3._entities[77].entity, TYPE, 'b')
   local stock_ok = f3._connectors['77|t|b'] == nil
      and tbl3.entity_connectors[77]['77|t|b'] ~= nil
      and f3._entities[77].connections[TYPE].connectors.b ~= nil
      and tbl3.connector_locations['1,0,0'] ~= nil
      and next(tbl3.connector_locations['1,0,0']) == nil
   k.remove_cleanup = (fix_ok and stock_ok) and 1 or 0

   local f4 = _mk_pc(PC)
   local tbl4 = mk_world(f4)
   f4:_update_connector_locations(f4._entities[88], false, false)
   local c88 = f4._connectors['88|t|x']
   k.loc_removal = (tbl4.connector_locations['0,0,0'] ~= nil
      and _keys_sorted(tbl4.connector_locations['0,0,0']) == '77|t|a'
      and c88.trans_region == nil
      and #c88.chunk_region_keys == 0) and 1 or 0

   f4:_update_connector_locations(f4._entities[77], false, false, TYPE, '77|t|a')
   k.loc_emptied = (tbl4.connector_locations['0,0,0'] == nil
      and tbl4.connector_locations['1,0,0'] ~= nil) and 1 or 0

   local f5 = _mk_pc(PC)
   local tbl5 = mk_world(f5)
   f5._update_connector_locations = V068._stock_update_locations
   f5:_update_connector_locations(f5._entities[88], false, false)
   local f6 = _mk_pc(PC)
   local tbl6 = mk_world(f6)
   f6:_update_connector_locations(f6._entities[88], false, false)
   k.loc_parity = (_keys_sorted(tbl5.connector_locations['0,0,0'])
         == _keys_sorted(tbl6.connector_locations['0,0,0'])
      and _keys_sorted(tbl5.connector_locations['1,0,0'])
         == _keys_sorted(tbl6.connector_locations['1,0,0'])) and 1 or 0

   local f7 = _mk_pc(PC)
   local tbl7 = mk_world(f7)
   f7._update_connector_locations = function(self, entity_struct)
      self._connectors['88|t|x'].chunk_region_keys = {}
      tbl7.connector_locations['0,0,0'] = nil
   end
   f7:_update_connector_locations(f7._entities[88], false, false)
   local d7 = tbl7.connector_locations['0,0,0']
   local s5 = tbl5.connector_locations['0,0,0']
   local differs = (d7 == nil) ~= (s5 == nil)
   if not differs and d7 ~= nil then
      differs = _keys_sorted(d7) ~= _keys_sorted(s5)
   end
   k.control_seen = differs and 1 or 0
end

function V068.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v068'))
   if rawget(_G, 'stonehearth_ace') == nil then
      log:always('PATCH v068_fix SKIPPED (ACE absent)')
      log:always('PATCH v102_fix SKIPPED (ACE absent)')
      return
   end

   _v068_on = radiant.util.get_config('v068_fix', true) == true
   _v102_on = radiant.util.get_config('v102_fix', true) == true

   if not _v068_on and not _v102_on then
      log:always('PATCH v068_fix SKIPPED (kill switch)')
      log:always('PATCH v102_fix SKIPPED (kill switch)')
      return
   end

   local PC_ok, PC = pcall(_get_class)
   local ok, err
   if PC_ok then
      ok, err = pcall(_install, PC)
   else
      ok, err = false, PC
   end
   if not ok then
      _v068_on = false
      _v102_on = false
   end
   log:always('PATCH v068_fix %s%s',
      (ok and _v068_on) and 'INSTALLED (empty connector buckets deleted)'
         or ('SKIPPED' .. (ok and ' (kill switch)' or '')),
      ok and '' or (' err=' .. tostring(err)))
   log:always('PATCH v102_fix %s%s',
      (ok and _v102_on) and 'INSTALLED (graph membership uses correct id space)'
         or ('SKIPPED' .. (ok and ' (kill switch)' or '')),
      ok and '' or (' err=' .. tostring(err)))
   if not ok then
      return
   end

   if radiant.util.get_config('v068_telemetry', false) == true then
      _start_telemetry(log)
   end

   if radiant.util.get_config('v068_cell', false) == true then
      local nonce = tostring(radiant.util.get_config('v068_nonce', 'none'))
      radiant.set_realtime_timer('v068 cell start', 25000, function()
         local k = { graph_keep = -1, remove_cleanup = -1, loc_removal = -1,
                     loc_emptied = -1, loc_parity = -1, control_seen = -1, err = 0 }
         local okc, errc = pcall(_run_cell, k)
         if not okc then
            k.err = k.err + 1
            log:always('V068CELL korfel: %s', tostring(errc))
         end
         log:always('V068CELL RESULT nonce=%s schema=2 graph_keep=%d remove_cleanup=%d loc_removal=%d loc_emptied=%d loc_parity=%d control_seen=%d err=%d',
            nonce, k.graph_keep, k.remove_cleanup, k.loc_removal,
            k.loc_emptied, k.loc_parity, k.control_seen, k.err)
      end)
   end
end

return V068
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file ffbdfb74
