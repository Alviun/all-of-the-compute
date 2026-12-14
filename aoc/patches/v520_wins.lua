--[[
   Read-only counters for residual server costs.

   These counters expose call frequency and state shape without changing gameplay.
   Release builds must gate the diagnostic bundle explicitly.
]]

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v520'))

local V520 = {}

local _installed = false
local _c = {
   z40_next_calls = 0,        -- errand attempts (V530 installs first and
                              -- already removed the two O(n) scans)
   z40_err = 0,
   z41_players = 0,           -- players with a connections controller
   z41_buckets = 0,           -- connector_locations buckets
   z41_empty_buckets = 0,     -- empty buckets retained by the connection map
   z41_entity_connectors = 0, -- entries visited by the dead sweep
   z41_sweeps = 0,            -- completed sweeps
   z41_err = 0,
   -- Wilderness restore reconciliation.
   z43_listeners_restored = 0, -- value listeners restored for saved entries
   z43_stale_removed = 0,      -- dead entity IDs removed from _wilderness_values
   z43_err = 0,
}

function V520.install(ctx)
   if ctx ~= 'server' or _installed then
      return
   end
   _installed = true

   -- Count calls only during diagnostics.
   local ok40, err40 = pcall(function()
      assert(require('lib.telemetry_gate').enabled(), 'disabled via config telemetry_enabled')
      local RD = radiant.mods.require('stonehearth.services.server.inventory.restock_director')
      assert(type(RD) == 'table', 'RestockDirector class is missing')
      assert(type(RD._get_next_restockable_item) == 'function', '_get_next_restockable_item is missing')
      assert(rawget(RD, '_sperf_z40') == nil, 'already patched')
      RD._sperf_z40 = true
      local old = RD._get_next_restockable_item
      RD._get_next_restockable_item = function(self, ...)
         _c.z40_next_calls = _c.z40_next_calls + 1
         return old(self, ...)
      end
   end)
   log:always('PATCH z40_restock_callrate %s%s', ok40 and 'INSTALLED' or 'SKIPPED',
      ok40 and '' or (' err=' .. tostring(err40)))

   -- Sample the connection graph only during diagnostics.
   -- V301-EXEMPT: diagnostic census; absence is observable as missing
   -- z41 rows in the counter stream.
   local ok41 = pcall(function()
      assert(require('lib.telemetry_gate').enabled(), 'disabled via config telemetry_enabled')
      local ace = rawget(_G, 'stonehearth_ace')
      assert(ace, 'ACE is required for the connection graph')
      radiant.set_realtime_interval('sperf z41 connection census', 60000, function()
         local ok = pcall(function()
            local svc = stonehearth_ace.connection
            local conns = svc and svc._sv and svc._sv.connections
            if type(conns) ~= 'table' then return end
            -- Read private connection tables directly without autovivification.
            local players, buckets, empty, ecs = 0, 0, 0, 0
            for player_id, pc in pairs(conns) do
               players = players + 1
               local ct = pc and rawget(pc, '_connection_tables')
               if type(ct) == 'table' then
                  for conn_type, tbl in pairs(ct) do
                     if type(tbl) == 'table' then
                        local locs = tbl.connector_locations
                        if type(locs) == 'table' then
                           for _, bucket in pairs(locs) do
                              if type(bucket) == 'table' then
                                 buckets = buckets + 1
                                 if next(bucket) == nil then
                                    empty = empty + 1
                                 end
                              end
                           end
                        end
                        local e = tbl.entity_connectors
                        if type(e) == 'table' then
                           for _ in pairs(e) do
                              ecs = ecs + 1
                           end
                        end
                     end
                  end
               end
            end
            _c.z41_players = players
            _c.z41_buckets = buckets
            _c.z41_empty_buckets = empty
            _c.z41_entity_connectors = ecs
            -- Track completed sweeps separately from measured zero.
            _c.z41_sweeps = _c.z41_sweeps + 1
         end)
         if not ok then _c.z41_err = _c.z41_err + 1 end
      end)
   end)
   log:always('PATCH z41_connection_census %s', ok41 and 'INSTALLED' or 'SKIPPED (vanilla)')

   -- Restore saved wilderness values by recreating listeners for live entities
   -- and removing dead IDs from the aggregate. Preserve legitimate zero values.
   local ok43 = pcall(function()
      local WS = radiant.mods.require('stonehearth_ace.components.signals.wilderness_signal_component')
      assert(type(WS) == 'table', 'WildernessSignal class is missing')
      assert(type(WS.post_activate) == 'function', 'post_activate is missing')
      assert(type(WS._create_wild_listener) == 'function', '_create_wild_listener is missing')
      assert(rawget(WS, '_sperf_z43') == nil, 'already patched')
      WS._sperf_z43 = true
      local old_pa = WS.post_activate
      WS.post_activate = function(self, ...)
         local ret = old_pa(self, ...)
         local ok = pcall(function()
            if self._is_create then
               return   -- _reset already built state on the create path.
            end
            local vals = self._sv and self._sv._wilderness_values
            if type(vals) ~= 'table' then return end
            local changed = false
            for entity_id, value in pairs(vals) do
               local ent = radiant.entities.get_entity(entity_id)
               if ent and ent:is_valid() then
                  if not self._wild_listeners[entity_id] then
                     self:_create_wild_listener(entity_id, ent)
                     _c.z43_listeners_restored = _c.z43_listeners_restored + 1
                  end
               else
                  vals[entity_id] = nil
                  self._sv.wilderness_value = (self._sv.wilderness_value or 0) - (value or 0)
                  _c.z43_stale_removed = _c.z43_stale_removed + 1
                  changed = true
               end
            end
            if changed then
               self.__saved_variables:mark_changed()
               self:_trigger_changed_event()
            end
         end)
         if not ok then _c.z43_err = _c.z43_err + 1 end
         return ret
      end
   end)
   log:always('PATCH z43_wilderness_restore_reconcile %s', ok43 and 'INSTALLED' or 'SKIPPED (vanilla)')

   pcall(function()
      local PC = require 'lib.perf_counters'
      PC.register('v520', _c)
   end)
end

return V520
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file f3c2cec0
