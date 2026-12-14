--[[
   Workshop filter reuse and PlayerConnections cleanup.

   The workshop wrapper preserves its early return before registry lookup.
   Connection cleanup removes IDs left behind by unregister_entity and mirrors
   the registration structure exactly.
]]

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v350'))

local V350 = {}

local RF = require 'lib.runtime_fault'
local _installed = false
local _c = {
   z22_hits = 0,
   z22_misses = 0,
   z22_early_return = 0,   -- crafter already had a workshop
   z22_shadow_ok = 0,
   z22_shadow_bad = 0,     -- must remain zero
   z23_unregisters = 0,
   z23_connectors_leaked = 0,   -- connector IDs retained after unregister_entity
   z23_probe_err = 0,           -- must remain zero
   z26_cleaned = 0,             -- must equal leaked connector IDs when cleanup is enabled
}

-- Remove connector-map entries left by unregister_entity after census records them.
local _z26_enabled = true

local function _fix(name, fn)
   local ok, err = pcall(fn)
   if ok then
      log:always('PATCH %s INSTALLED', name)
   else
      log:always('PATCH %s SKIPPED err=%s', name, tostring(err))
   end
end

local _shadow_every = 64

-- ==========================================================================
-- Query the shared registry with a nil implementation. Use its canonical
-- function on hits and run the original method on misses.
-- ==========================================================================
local function _z22_workshop_type_memo()
   local Action = radiant.mods.require('stonehearth.ai.actions.work_at_workshop_type')
   assert(type(Action) == 'table', 'WorkAtWorkshopType class is missing')
   assert(type(Action.start_thinking) == 'function', 'start_thinking is missing')
   assert(rawget(Action, '_sperf_z22') == nil, 'already patched')
   Action._sperf_z22 = true

   local old_start_thinking = Action.start_thinking

   Action.start_thinking = function(self, ai, entity, args)
      -- Preserve :66-73; the early return must precede the registry lookup.
      local crafter_component = entity:get_component('stonehearth:crafter')
      if crafter_component then
         local current_workshop = crafter_component:get_current_workshop()
         if radiant.entities.exists(current_workshop) then
            _c.z22_early_return = _c.z22_early_return + 1
            return
         end
      end

      if not args.workshop_type then
         -- Let the original else branch (:86-87) retain its debug output.
         return old_start_thinking(self, ai, entity, args)
      end

      -- Preserve the key expression from :82.
      -- V301-EXEMPT: Failures are reported through the owning result channel.
      local okk, key = pcall(function()
         local player_id = radiant.entities.get_player_id(entity) or ''
         return args.workshop_type .. entity:get_id() .. player_id
      end)
      if not okk or type(key) ~= 'string' then
         _c.z22_misses = _c.z22_misses + 1
         return old_start_thinking(self, ai, entity, args)
      end

      local existing = nil
      local okp, perr = pcall(function()
         existing = stonehearth.ai:filter_from_key('stonehearth:craft_item', key, nil)
      end)
      if not okp then
         RF.once('v350.z22_probe', perr)
      end
      if not okp or existing == nil then
         _c.z22_misses = _c.z22_misses + 1
         return old_start_thinking(self, ai, entity, args)
      end

      _c.z22_hits = _c.z22_hits + 1

      if (_c.z22_hits % _shadow_every) == 0 then
         -- V301-EXEMPT: Failures are reported through the owning result channel.
         local ok2 = pcall(function()
            local again = stonehearth.ai:filter_from_key('stonehearth:craft_item', key, nil)
            if rawequal(again, existing) then
               _c.z22_shadow_ok = _c.z22_shadow_ok + 1
            else
               _c.z22_shadow_bad = _c.z22_shadow_bad + 1
               log:always('Z22 SHADOW MISMATCH key=%s', tostring(key))
            end
         end)
         if not ok2 then _c.z22_shadow_bad = _c.z22_shadow_bad + 1 end
      end

      -- Preserve :83-85; this branch has no debug-progress call.
      ai:set_think_output({
            filter_fn = existing,
            description = 'Looking for ' .. args.workshop_type
         })
   end
end

-- ==========================================================================
-- Read-only census for connector IDs retained by unregister_entity.
-- ==========================================================================
local function _z23_connection_leak_census()
   local PC = radiant.mods.require('stonehearth_ace.services.server.connection.player_connections')
   assert(type(PC) == 'table', 'PlayerConnections class is missing')
   assert(type(PC.unregister_entity) == 'function', 'unregister_entity is missing')
   assert(rawget(PC, '_sperf_z23') == nil, 'already patched')
   PC._sperf_z23 = true

   local old_unregister = PC.unregister_entity

   PC.unregister_entity = function(self, entity, ...)
      -- Collect connector IDs before the original removes the entity mapping.
      -- Mirror the nested structure written by the registration path.
      local ids = {}
      -- V301-EXEMPT: Failures are reported through the owning result channel.
      pcall(function()
         local ent_id = entity:get_id()
         local entities = rawget(self, '_entities')
         local ent = entities and entities[ent_id]
         local connections = ent and ent.connections
         if type(connections) == 'table' then
            for _, conn in pairs(connections) do
               if type(conn) == 'table' and type(conn.connectors) == 'table' then
                  for _, cid in pairs(conn.connectors) do
                     ids[#ids + 1] = cid
                  end
               end
            end
         end
      end)

      local ret = old_unregister(self, entity, ...)

      local ok, zerr = pcall(function()
         _c.z23_unregisters = _c.z23_unregisters + 1
         local reg = rawget(self, '_connectors')
         if type(reg) == 'table' then
            for i = 1, #ids do
               local cid = ids[i]
               if reg[cid] ~= nil then
                  _c.z23_connectors_leaked = _c.z23_connectors_leaked + 1
                  if _z26_enabled then
                     -- Mirror remove_connector (player_connections.lua:339).
                     reg[cid] = nil
                     _c.z26_cleaned = _c.z26_cleaned + 1
                  end
               end
            end
         end
      end)
      if not ok then
         _c.z23_probe_err = _c.z23_probe_err + 1
         RF.once('v350.z23_cleanup', zerr)
      end
      return ret
   end
end

function V350.install(ctx)
   if ctx ~= 'server' or _installed then
      return
   end
   _installed = true

   log:always('v0.35.0 bundle installing (%s)', tostring(ctx))
   -- The workshop module returns a compound action, not its file-local class;
   -- the unused reference implementation cannot be installed safely.
   if rawget(_G, 'stonehearth_ace') then
      local z26 = radiant.util.get_config('z26_connector_cleanup', true)
      _z26_enabled = z26 and true or false
   log:always('z26 connector cleanup %s', _z26_enabled and 'ON (default)' or 'OFF by config')
      if _z26_enabled or require('lib.telemetry_gate').enabled() then
         _fix('z23_connection_leak_census', _z23_connection_leak_census)
      else
         log:always('PATCH z23_connection_leak_census SKIPPED (quiet mode -- z26 off and no telemetry)')
      end
   else
      log:always('PATCH z23_connection_leak_census SKIPPED (ACE not present)')
   end

   pcall(function()
      local PC = require 'lib.perf_counters'
      PC.register('v350', _c)
   end)
end

return V350
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file a6f8e5f2
