--[[
   Harvest counters for the eight measure-first questions left from the
   0.57 round: personality-log growth, hydrology merge passes, inventory
   tracker lifecycle balance, patrol wakeup fanout, transform eligibility
   waste and the connection graph's per-type population. Read-only
   wrappers and interval sweeps; gameplay is never changed.
]]

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v580census'))

local V580Census = {}

local _installed = false
local _c = {
   v106_citizens = 0,
   v106_entries_total = 0,
   v106_entries_max = 0,
   v114_each_link_calls = 0,
   v114_merge_checks = 0,
   v114_merges = 0,
   v114_equalize_calls = 0,
   v071_created = 0,
   v071_restored = 0,
   v071_destroyed = 0,
   v129_wakeups_own = 0,
   v129_wakeups_foreign = 0,
   v129_wakeups_unknown = 0,
   v078_pred_calls = 0,
   v078_pred_false = 0,
   v067_conn_types = 0,
}
local _conn_type_counts = {}

-- The personality log grows without a cap (personality_component.lua:161-170);
-- measure entry counts per sweep instead of wrapping the writer.
local function _v106_sweep()
   local citizens, total, max = 0, 0, 0
   for _, pop in pairs(stonehearth.population:get_all_populations()) do
      local ok = pcall(function()
         for _, citizen in pop:get_citizens():each() do
            if citizen and citizen:is_valid() then
               local pc = citizen:get_component('stonehearth:personality')
               local entries = pc and pc._sv and pc._sv._log and #pc._sv._log or 0
               if pc then
                  citizens = citizens + 1
                  total = total + entries
                  if entries > max then max = entries end
               end
            end
         end
      end)
      if not ok then
         -- Some populations expose citizens as a plain table.
         pcall(function()
            for _, citizen in pairs(pop:get_citizens()) do
               if citizen and citizen.is_valid and citizen:is_valid() then
                  local pc = citizen:get_component('stonehearth:personality')
                  local entries = pc and pc._sv and pc._sv._log and #pc._sv._log or 0
                  if pc then
                     citizens = citizens + 1
                     total = total + entries
                     if entries > max then max = entries end
                  end
               end
            end
         end)
      end
   end
   _c.v106_citizens = citizens
   _c.v106_entries_total = total
   _c.v106_entries_max = max
end

local function _v114()
   local CM = radiant.mods.require('stonehearth.services.server.hydrology.channel_manager')
   assert(type(CM) == 'table', 'ChannelManager class is missing')
   assert(type(CM.each_link) == 'function', 'each_link is missing')
   assert(rawget(CM, '_sperf_v114') == nil, 'already probed')
   CM._sperf_v114 = true
   local old_each = CM.each_link
   CM.each_link = function(self, ...)
      _c.v114_each_link_calls = _c.v114_each_link_calls + 1
      return old_each(self, ...)
   end

   local HS = radiant.mods.require('stonehearth.services.server.hydrology.hydrology_service')
   assert(type(HS) == 'table', 'HydrologyService class is missing')
   assert(type(HS.can_merge_water_bodies) == 'function', 'can_merge_water_bodies is missing')
   assert(type(HS.merge_water_bodies) == 'function', 'merge_water_bodies is missing')
   local old_check = HS.can_merge_water_bodies
   HS.can_merge_water_bodies = function(self, ...)
      _c.v114_merge_checks = _c.v114_merge_checks + 1
      return old_check(self, ...)
   end
   local old_merge = HS.merge_water_bodies
   HS.merge_water_bodies = function(self, ...)
      _c.v114_merges = _c.v114_merges + 1
      return old_merge(self, ...)
   end
   if type(HS._can_equalize_water_levels) == 'function' then
      local old_eq = HS._can_equalize_water_levels
      HS._can_equalize_water_levels = function(self, ...)
         _c.v114_equalize_calls = _c.v114_equalize_calls + 1
         return old_eq(self, ...)
      end
   end
end

local function _v071()
   local IT = radiant.mods.require('stonehearth.services.server.inventory.inventory_tracker')
   assert(type(IT) == 'table', 'InventoryTracker class is missing')
   assert(rawget(IT, '_sperf_v071') == nil, 'already probed')
   IT._sperf_v071 = true
   if type(IT.create) == 'function' then
      local old_create = IT.create
      IT.create = function(self, ...)
         _c.v071_created = _c.v071_created + 1
         return old_create(self, ...)
      end
   end
   if type(IT.restore) == 'function' then
      local old_restore = IT.restore
      IT.restore = function(self, ...)
         _c.v071_restored = _c.v071_restored + 1
         return old_restore(self, ...)
      end
   end
   -- Controllers pass unclasslib, which renames destroy to __user_destroy.
   local dname = nil
   if type(IT.__user_destroy) == 'function' then
      dname = '__user_destroy'
   elseif type(IT.destroy) == 'function' then
      dname = 'destroy'
   end
   assert(dname, 'inventory tracker: destroy and __user_destroy are both missing')
   local old_destroy = IT[dname]
   IT[dname] = function(self, ...)
      _c.v071_destroyed = _c.v071_destroyed + 1
      return old_destroy(self, ...)
   end
end

-- The wakeup callback receives the trigger payload as its second argument
-- (events.lua:228); direct calls from start_thinking carry no payload and
-- are not wakeups.
local function _v129()
   local GPR = radiant.mods.require('stonehearth.ai.actions.get_patrol_route_action')
   assert(type(GPR) == 'table', 'GetPatrolRoute class is missing')
   assert(type(GPR._check_for_patrol_route) == 'function', '_check_for_patrol_route is missing')
   assert(rawget(GPR, '_sperf_v129') == nil, 'already probed')
   GPR._sperf_v129 = true
   local old = GPR._check_for_patrol_route
   GPR._check_for_patrol_route = function(self, e, ...)
      if type(e) == 'table' then
         local own_id = self._entity and radiant.entities.get_player_id(self._entity)
         if e.player_id == nil or own_id == nil then
            _c.v129_wakeups_unknown = _c.v129_wakeups_unknown + 1
         elseif e.player_id == own_id then
            _c.v129_wakeups_own = _c.v129_wakeups_own + 1
         else
            _c.v129_wakeups_foreign = _c.v129_wakeups_foreign + 1
         end
      end
      return old(self, e, ...)
   end
end

local function _v078()
   local TC = radiant.mods.require('stonehearth_ace.components.transform.transform_component')
   assert(type(TC) == 'table', 'TransformComponent class is missing')
   assert(type(TC.can_transform_with) == 'function', 'can_transform_with is missing')
   assert(rawget(TC, '_sperf_v078') == nil, 'already probed')
   TC._sperf_v078 = true
   local old = TC.can_transform_with
   TC.can_transform_with = function(self, ...)
      _c.v078_pred_calls = _c.v078_pred_calls + 1
      local result = old(self, ...)
      if not result then
         _c.v078_pred_false = _c.v078_pred_false + 1
      end
      return result
   end
end

-- Fields live in the PRIVATE _connection_tables (V-109 lesson: _sv autovivifies
-- through get_player_connections; read with rawget only).
local function _v067_sweep()
   local svc = rawget(_G, 'stonehearth_ace') and stonehearth_ace.connection
   local conns = svc and svc._sv and svc._sv.connections
   if type(conns) ~= 'table' then return end
   local counts = {}
   for _, pc in pairs(conns) do
      local ct = pc and rawget(pc, '_connection_tables')
      if type(ct) == 'table' then
         for conn_type, tbl in pairs(ct) do
            if type(tbl) == 'table' and type(tbl.entity_connectors) == 'table' then
               local n = 0
               local uris = {}
               for entity_id in pairs(tbl.entity_connectors) do
                  n = n + 1
                  -- Owner-uri sampling: the type census alone cannot tell a
                  -- mining zone's connector from other i_o carriers.
                  if #uris < 3 then
                     local ent = radiant.entities.get_entity(entity_id)
                     if ent and ent:is_valid() then
                        uris[#uris + 1] = tostring(ent:get_uri())
                     end
                  end
               end
               local label = conn_type
               if #uris > 0 then
                  label = conn_type .. '(' .. table.concat(uris, ',') .. ')'
               end
               counts[label] = (counts[label] or 0) + n
            end
         end
      end
   end
   _conn_type_counts = counts
   local types = 0
   for _ in pairs(counts) do types = types + 1 end
   _c.v067_conn_types = types
end

local function _conn_types_string()
   local parts = {}
   for conn_type, n in pairs(_conn_type_counts) do
      parts[#parts + 1] = conn_type .. '=' .. n
   end
   table.sort(parts)
   return table.concat(parts, ' ')
end

function V580Census.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   -- Keep a stack frame around get_config; the API inspects its caller.
   local enabled = radiant.util.get_config('v580_census', false)
   if enabled ~= true then
      -- A silent gate is indistinguishable from a broken one.
      log:always('PATCH v580_census SKIPPED (disabled via config v580_census; read=%s)', tostring(enabled))
      return
   end

   local any = false
   for name, fn in pairs({ v114_hydrology_census = _v114,
                           v071_tracker_census = _v071,
                           v129_patrol_census = _v129,
                           v078_transform_census = _v078 }) do
      local ok, err = pcall(fn)
      log:always('PATCH %s %s%s', name, ok and 'INSTALLED' or 'SKIPPED',
         ok and '' or (' err=' .. tostring(err)))
      any = any or ok
   end
   log:always('PATCH v106_personality_census INSTALLED (sweep)')
   log:always('PATCH v067_connection_type_census INSTALLED (sweep)')

   local ticks = 0
   local done = false
   local interval = nil
   interval = radiant.set_realtime_interval('sperf v580census summary', 5000, function()
      if done then
         return
      end
      ticks = ticks + 1
      local sp = rawget(_G, 'aoc')
      local finished = sp and sp.benchmark_done == true
      if finished or ticks % 12 == 0 then
         pcall(_v106_sweep)
         pcall(_v067_sweep)
         log:always('V580CENSUS %s v106_citizens=%d v106_entries_total=%d v106_entries_max=%d v114_each_link=%d v114_checks=%d v114_merges=%d v114_equalize=%d v071_created=%d v071_restored=%d v071_destroyed=%d v129_own=%d v129_foreign=%d v129_unknown=%d v078_calls=%d v078_false=%d conn=[%s]',
            finished and 'FINAL' or 'SUMMARY',
            _c.v106_citizens, _c.v106_entries_total, _c.v106_entries_max,
            _c.v114_each_link_calls, _c.v114_merge_checks, _c.v114_merges,
            _c.v114_equalize_calls,
            _c.v071_created, _c.v071_restored, _c.v071_destroyed,
            _c.v129_wakeups_own, _c.v129_wakeups_foreign, _c.v129_wakeups_unknown,
            _c.v078_pred_calls, _c.v078_pred_false,
            _conn_types_string())
      end
      if finished then
         done = true
         if interval then
            interval:destroy()
            interval = nil
         end
      end
   end)

   pcall(function()
      local PC = require 'lib.perf_counters'
      PC.register('v580', _c)
   end)
end

-- Read-only export for the V-114 merge fixture (patches/v114_cell.lua).
V580Census.counters = _c

return V580Census
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 3ea50a12
