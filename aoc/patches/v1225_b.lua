--[[
   V-1225 parts autocraft and connection (installed by patches/v1225_acelatent.lua; server; MP runs stock via
   lib.mp_gate as the first branch of each replaced body).

   autocraft    ACE AutoCraftComponent:_try_crafting (auto_craft_component.lua:420-466) reads the never-assigned
                global `order_list` at :435; the replica reads `entry.order_list`, every other line is ACE's.
   connection   ACE ConnectionComponent:set_connected_stats (connection_component.lua:378-416) falls back to
                `prev_status.threshold` at :395 when a call carries a graph id and no threshold; for a connection
                that has no previous status the local (:394) is nil and the call raises. (Until 0.9.6.21b the read
                came before the local, a nil global, and every such call raised; 0.9.6.22 swapped the two lines.)
                The replica reads `prev_status and prev_status.threshold`.

   Each body is pinned (source, lines, body hash, taken from the real module); another shape is refused.
]]

local MPGate = require 'lib.mp_gate'
local TIG = require 'patches.thought_icon_guard'

-- file-local of connection_component.lua:46, re-created for the replica
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('connection_component'))

local B = {}
B.counters = { autocraft = 0, connection = 0 }

B.PIN_AUTOCRAFT = { 'stonehearth_ace/components/auto_craft/auto_craft_component.lua', 420, 466, '9c7c0e70:1967' }
B.PIN_CONNECTION = { 'stonehearth_ace/components/connection/connection_component.lua', 378, 416, 'e70e4ca0:2084' }

-- auto_craft_component.lua:420-466, :435 with entry.order_list
function B._wrap_autocraft(orig)
   return function(self, ...)
      if MPGate.latched() then return orig(self, ...) end
      local workshop = self._entity:get_component('stonehearth:workshop')
      -- if we're currently crafting, we can't start crafting something else
      if not workshop or workshop:get_crafting_progress_controller() then
         return
      end

      -- if we actually *can* craft right now (e.g., have enough mechanical power so the modifier > 0)
      if workshop:get_crafting_time_modifier() ~= 0 and workshop:available_for_work(self._entity) and #self._sv.enabled_recipes > 0 then
         -- try to find a recipe for which we have all the ingredients and have room for the products
         -- check each enabled recipe in order to see if one is available
         local possible_orders = {}
         for job, entry in pairs(self._craft_order_listeners) do
            -- make sure this order list doesn't have secondary orders paused
            if self._enabled_orders[job] and not entry.order_list:is_secondary_list_paused() then
               B.counters.autocraft = B.counters.autocraft + 1
               for _, order in ipairs(entry.order_list:get_all_auto_craft_orders()) do
                  local recipe = order:get_recipe()
                  if self._enabled_orders[job][recipe.recipe_key] then
                     local job_orders = possible_orders[job]
                     if not job_orders then
                        job_orders = {}
                        possible_orders[job] = job_orders
                     end
                     job_orders[recipe.recipe_key] = order
                  end
               end
            end
         end

         -- if we have any possible orders, pick one and start crafting it
         if next(possible_orders) then
            for _, enabled_recipe in ipairs(self._sv.enabled_recipes) do
               local job_orders = possible_orders[enabled_recipe.job]
               if job_orders then
                  local order = job_orders[enabled_recipe.recipe_key]
                  if order then
                     self:_start_crafting(order)
                     return
                  end
               end
            end
         end
      end

      local crafter_comp = self._entity:get_component('stonehearth:crafter')
      crafter_comp:set_current_order(nil)
   end
end

-- connection_component.lua:378-416, :395 with a nil-safe previous threshold
function B._wrap_connection(orig)
   return function(self, conn_type, conn_name, connected_to_id, graph_id, threshold, ...)
      if MPGate.latched() then return orig(self, conn_type, conn_name, connected_to_id, graph_id, threshold, ...) end
      log:debug('[%s]:set_connected_stats(%s, %s, %s, %s, %s)', self._entity, conn_type, tostring(conn_name), tostring(connected_to_id), tostring(graph_id), tostring(threshold))
      local type_data = self._sv.connected_stats[conn_type]
      if not type_data then
         type_data = {connectors = {}, num_connections = 0, max_connections = self._connections[conn_type].max_connections}
         self._sv.connected_stats[conn_type] = type_data
      end

      if conn_name then
         local conn_data = type_data.connectors[conn_name]
         if not conn_data then
            conn_data = {connected_to = {}, num_connections = 0, max_connections = self._connections[conn_type].connectors[conn_name].max_connections}
            type_data.connectors[conn_name] = conn_data
         end

         if connected_to_id then
            local prev_status = conn_data.connected_to[connected_to_id]
            -- the call shape ACE's body raises on: a graph id without a threshold and no previous status
            if graph_id and not threshold and prev_status == nil then B.counters.connection = B.counters.connection + 1 end
            local new_status = (graph_id or threshold) and {graph_id = graph_id, threshold = threshold or (prev_status and prev_status.threshold)}
            conn_data.connected_to[connected_to_id] = new_status
            if (prev_status ~= nil) ~= (new_status ~= nil) then
               local conn_modifier = (new_status and 1) or -1
               conn_data.num_connections = conn_data.num_connections + conn_modifier
               type_data.num_connections = type_data.num_connections + conn_modifier
            end
         end
      elseif graph_id then
         for name, connector in pairs(type_data.connectors) do
            for id, prev_status in pairs(connector.connected_to) do
               threshold = threshold or 0
               if radiant.util.is_a(prev_status, 'table') then
                  threshold = prev_status.threshold
               end
               connector.connected_to[id] = {graph_id = graph_id, threshold = threshold}
            end
         end
      end

      self.__saved_variables:mark_changed()
   end
end

local function _install(C, label, name, pin, marker, wrap)
   assert(type(C) == 'table', label .. ' missing')
   assert(rawget(C, marker) == nil, 'already patched')
   local orig = rawget(C, name)
   local ok, why = TIG._matches(orig, pin)
   assert(ok, name .. ' is not the pinned ACE body: ' .. tostring(why))
   C[marker] = true
   C[name] = wrap(orig)
   return 'ok'
end

function B.install_autocraft(C)
   return _install(C, 'AutoCraftComponent', '_try_crafting', B.PIN_AUTOCRAFT, '_aoc_v1225_autocraft', B._wrap_autocraft)
end

function B.install_connection(C)
   return _install(C, 'ConnectionComponent', 'set_connected_stats', B.PIN_CONNECTION, '_aoc_v1225_connection', B._wrap_connection)
end

return B
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file c0ac03dd
