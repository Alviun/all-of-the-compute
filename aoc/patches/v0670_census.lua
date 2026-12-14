--[[
   Green-census pack, wave 2026-08-21: read-only counters for green
   findings whose next Roadmap gate is a logged census. Sections gate
   independently; nothing changes behavior (G-332 style).

   V-067 (gate v067_census): every ACE mining zone runs the connection
   pipeline with no possible first-party counterpart. Count register/
   unregister/update calls, connector candidates and graph formations
   ("matches") per connection type with hi-res wall; a type with
   positive traffic and zero graphs is the fix basis.
   Surfaces: ConnectionService register_entity :104, unregister_entity
   :117, update_connector :130, _create_new_graph :240.

   V-132 (gate v132_census): every player citizen opens sight-sensor
   traces per observer family. Count live observer instances, sensor
   callback fanout (_on_sensor_contents_changed :397) and teardowns.
   Surface: ACE find_target_observer (live override).
]]

local V0670 = {}

local _installed = false
local _c = {
   -- v067
   c_register = 0, c_unregister = 0, c_update = 0,
   c_connectors = 0, c_graphs = 0, c_wall_us = 0, c_err = 0,
   -- v132
   s_instances = 0, s_destroys = 0, s_sensor_fires = 0, s_err = 0,
   -- v133
   o_lists = 0, o_invalidations = 0, o_wall_us = 0,
   -- v165
   r_rates = 0, r_wall_us_sampled = 0, r_samples = 0, r_max_us = 0,
   -- v159
   ci_builds = 0, ci_wall_us = 0, ci_formats = 0, ci_players = 0,
   ci_identical_pairs = 0, ci_distinct = 0,
}
V0670.counters = _c

local _types = {}   -- conn_type -> { reg=0, upd=0, graphs=0 }
local function _ty(t)
   local k = tostring(t)
   local e = _types[k]
   if e == nil then
      e = { reg = 0, upd = 0, graphs = 0 }
      _types[k] = e
   end
   return e
end

-- pick_clock's now() is in SECONDS (host_us/1e6, sub_profiler.lua:28).
-- Mega6 lesson: treating it as microseconds floors every wall to 0.
-- _clock() here returns MICROSECONDS.
local _clock = nil
pcall(function()
   local SP = require 'lib.sub_profiler'
   local picked = SP.pick_clock()
   local now = nil
   if type(picked) == 'table' and type(picked.now) == 'function' then
      now = picked.now
   elseif type(picked) == 'function' then
      now = picked
   end
   if now then
      _clock = function() return now() * 1000000 end
   end
end)

local function _install_v067(log)
   local CS = stonehearth_ace.connection
   assert(type(CS) == 'table', 'connection service saknas')
   for _, name in ipairs({ 'register_entity', 'unregister_entity',
                           'update_connector', '_create_new_graph' }) do
      assert(type(CS[name]) == 'function', name .. ' saknas')
   end
   assert(rawget(CS, '_sperf_v067') == nil, 'already censused')
   CS._sperf_v067 = true

   local old_reg = CS.register_entity
   CS.register_entity = function(self, entity, connections, ...)
      _c.c_register = _c.c_register + 1
      local t0 = _clock and _clock() or 0
      pcall(function()
         for conn_type, conn in pairs(connections or {}) do
            local e = _ty(conn_type)
            e.reg = e.reg + 1
            local n = 0
            if type(conn) == 'table' and type(conn.connectors) == 'table' then
               for _ in pairs(conn.connectors) do n = n + 1 end
            end
            _c.c_connectors = _c.c_connectors + n
         end
      end)
      local r = { old_reg(self, entity, connections, ...) }
      if _clock then _c.c_wall_us = _c.c_wall_us + (_clock() - t0) end
      return unpack(r)
   end

   local old_unreg = CS.unregister_entity
   CS.unregister_entity = function(self, ...)
      _c.c_unregister = _c.c_unregister + 1
      local t0 = _clock and _clock() or 0
      local r = { old_unreg(self, ...) }
      if _clock then _c.c_wall_us = _c.c_wall_us + (_clock() - t0) end
      return unpack(r)
   end

   local old_upd = CS.update_connector
   CS.update_connector = function(self, entity, conn_type, ...)
      _c.c_update = _c.c_update + 1
      pcall(function() _ty(conn_type).upd = _ty(conn_type).upd + 1 end)
      return old_upd(self, entity, conn_type, ...)
   end

   local old_graph = CS._create_new_graph
   CS._create_new_graph = function(self, conn_type, ...)
      _c.c_graphs = _c.c_graphs + 1
      pcall(function() _ty(conn_type).graphs = _ty(conn_type).graphs + 1 end)
      return old_graph(self, conn_type, ...)
   end
end

local function _install_v132(log)
   local FT = radiant.mods.require('stonehearth.ai.observers.find_target_observer')
   assert(type(FT) == 'table', 'FindTargetObserver saknas')
   assert(type(FT.initialize) == 'function'
      and type(FT._on_sensor_contents_changed) == 'function',
      'observerform driftad')
   assert(rawget(FT, '_sperf_v132') == nil, 'already censused')
   FT._sperf_v132 = true

   local old_init = FT.initialize
   FT.initialize = function(self, ...)
      _c.s_instances = _c.s_instances + 1
      return old_init(self, ...)
   end
   local dname = type(rawget(FT, '__user_destroy')) == 'function'
      and '__user_destroy' or 'destroy'
   local old_destroy = FT[dname]
   if type(old_destroy) == 'function' then
      FT[dname] = function(self, ...)
         _c.s_destroys = _c.s_destroys + 1
         return old_destroy(self, ...)
      end
   end
   local old_fire = FT._on_sensor_contents_changed
   FT._on_sensor_contents_changed = function(self, ...)
      _c.s_sensor_fires = _c.s_sensor_fires + 1
      return old_fire(self, ...)
   end
end

-- V-133 (gate v133_census): every inventory item add/update/remove
-- fires _on_inventory_changed on EVERY craft order list
-- (craft_order_list.lua:44-46 listeners, :277 handler). Count live
-- lists, invalidation fanout and hi-res wall.
local _lists = setmetatable({}, { __mode = 'k' })
local function _install_v133(log)
   local COL = radiant.mods.require('stonehearth.components.workshop.craft_order_list')
   assert(type(COL) == 'table', 'CraftOrderList saknas')
   assert(type(COL._on_inventory_changed) == 'function', '_on_inventory_changed saknas')
   assert(rawget(COL, '_sperf_v133') == nil, 'already censused')
   COL._sperf_v133 = true
   local old = COL._on_inventory_changed
   COL._on_inventory_changed = function(self, ...)
      if not _lists[self] then
         _lists[self] = true
         _c.o_lists = _c.o_lists + 1
      end
      _c.o_invalidations = _c.o_invalidations + 1
      local t0 = _clock and _clock() or 0
      local r = { old(self, ...) }
      if _clock then _c.o_wall_us = _c.o_wall_us + (_clock() - t0) end
      return unpack(r)
   end
end

-- V-165 (gate v165_census): sampled wall for the dominant restock
-- helper _rate_storage_for_item (restock_director.lua:708). Every 16th
-- call is timed into a bounded reservoir; percentiles at FINAL.
local _res = {}
local RES_CAP = 512
local function _install_v165(log)
   local RD = radiant.mods.require('stonehearth.services.server.inventory.restock_director')
   assert(type(RD) == 'table', 'RestockDirector saknas')
   assert(type(RD._rate_storage_for_item) == 'function', '_rate_storage_for_item saknas')
   assert(rawget(RD, '_sperf_v165') == nil, 'already censused')
   RD._sperf_v165 = true
   local old = RD._rate_storage_for_item
   RD._rate_storage_for_item = function(self, ...)
      _c.r_rates = _c.r_rates + 1
      if _clock and _c.r_rates % 16 == 0 then
         local t0 = _clock()
         local r = { old(self, ...) }
         local dt = _clock() - t0
         _c.r_wall_us_sampled = _c.r_wall_us_sampled + dt
         _c.r_samples = _c.r_samples + 1
         if dt > _c.r_max_us then _c.r_max_us = dt end
         if #_res < RES_CAP then _res[#_res + 1] = dt end
         return unpack(r)
      end
      return old(self, ...)
   end
end

-- V-159 (gate v159_census): ACE builds a full formatted recipe corpus
-- once per non-NPC player (crafter_info_controller.lua:54-113). Time
-- each _create_maps, count _format_recipe calls, and digest the corpus
-- per player so cross-player identity (the open question) is measured.
local _ci_digests = {}   -- player_id -> digest of latest corpus
local function _install_v159(log)
   local CIC = radiant.mods.require('stonehearth_ace.services.server.crafter_info.crafter_info_controller')
   assert(type(CIC) == 'table', 'CrafterInfoController saknas')
   assert(type(CIC._create_maps) == 'function' and type(CIC._format_recipe) == 'function',
      'controllerform driftad')
   assert(rawget(CIC, '_sperf_v159') == nil, 'already censused')
   CIC._sperf_v159 = true

   local old_fmt = CIC._format_recipe
   CIC._format_recipe = function(self, ...)
      _c.ci_formats = _c.ci_formats + 1
      return old_fmt(self, ...)
   end

   local old_create = CIC._create_maps
   CIC._create_maps = function(self, ...)
      _c.ci_builds = _c.ci_builds + 1
      local t0 = _clock and _clock() or 0
      local r = { old_create(self, ...) }
      if _clock then _c.ci_wall_us = _c.ci_wall_us + (_clock() - t0) end
      pcall(function()
         local pid = self._sv and self._sv.player_id or '?'
         -- djb2 over sorted formatted-recipe keys: cheap, runs only on
         -- (re)build, stable across identical corpora.
         local keys = {}
         for k in pairs(self._formatted_recipes or {}) do
            keys[#keys + 1] = k
         end
         table.sort(keys)
         local h = 5381
         for _, k in ipairs(keys) do
            for i = 1, #k do
               h = (h * 33 + string.byte(k, i)) % 4294967296
            end
         end
         local digest = string.format('%08x:%d', h, #keys)
         if _ci_digests[pid] == nil then
            _c.ci_players = _c.ci_players + 1
         end
         _ci_digests[pid] = digest
         local ident, distinct = 0, {}
         for p1, d1 in pairs(_ci_digests) do
            distinct[d1] = true
            for p2, d2 in pairs(_ci_digests) do
               if p1 < p2 and d1 == d2 then
                  ident = ident + 1
               end
            end
         end
         local nd = 0
         for _ in pairs(distinct) do nd = nd + 1 end
         _c.ci_identical_pairs = ident
         _c.ci_distinct = nd
         log:always('V159CENSUS build player=%s wall_us=%d recipes=%d digest=%s',
            tostring(pid), math.floor(_c.ci_wall_us + 0.5), #keys, digest)
      end)
      return unpack(r)
   end
end

local function _percentile(sorted, p)
   if #sorted == 0 then return 0 end
   local i = math.max(1, math.min(#sorted, math.floor(#sorted * p + 0.5)))
   return math.floor(sorted[i] + 0.5)
end

function V0670.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v0670'))

   local want67 = radiant.util.get_config('v067_census', false) == true
   local want132 = radiant.util.get_config('v132_census', false) == true
   local want133 = radiant.util.get_config('v133_census', false) == true
   local want165 = radiant.util.get_config('v165_census', false) == true
   local want159 = radiant.util.get_config('v159_census', false) == true
   if not want67 and not want132 and not want133 and not want165 and not want159 then
      return
   end
   if want159 then
      local ok, err = pcall(_install_v159, log)
      log:always('PATCH v159_census %s%s',
         ok and 'INSTALLED (per-player recipe corpus wall+digest)' or 'SKIPPED',
         ok and '' or (' err=' .. tostring(err)))
   end
   if want133 then
      local ok, err = pcall(_install_v133, log)
      log:always('PATCH v133_census %s%s',
         ok and 'INSTALLED (craft-order-list invalidation fanout)' or 'SKIPPED',
         ok and '' or (' err=' .. tostring(err)))
   end
   if want165 then
      local ok, err = pcall(_install_v165, log)
      log:always('PATCH v165_census %s%s',
         ok and 'INSTALLED (sampled restock rate-storage wall)' or 'SKIPPED',
         ok and '' or (' err=' .. tostring(err)))
   end
   if want67 then
      local ok, err = pcall(_install_v067, log)
      log:always('PATCH v067_census %s%s',
         ok and 'INSTALLED (connection pipeline census per type)' or 'SKIPPED',
         ok and '' or (' err=' .. tostring(err)))
   end
   if want132 then
      local ok, err = pcall(_install_v132, log)
      log:always('PATCH v132_census %s%s',
         ok and 'INSTALLED (sight-sensor observer census)' or 'SKIPPED',
         ok and '' or (' err=' .. tostring(err)))
   end

   local ticks = 0
   local done = false
   local interval = nil
   interval = radiant.set_realtime_interval('sperf v0670 census', 5000, function()
      if done then return end
      ticks = ticks + 1
      local sp = rawget(_G, 'aoc')
      local finished = sp and sp.benchmark_done == true
      if not finished and ticks % 12 ~= 0 then
         return
      end
      local tag = finished and 'FINAL' or 'SUMMARY'
      if want67 then
         local parts = {}
         for t, e in pairs(_types) do
            parts[#parts + 1] = string.format('%s reg=%d upd=%d graphs=%d', t, e.reg, e.upd, e.graphs)
         end
         log:always('V067CENSUS %s register=%d unregister=%d update=%d connectors=%d graphs=%d wall_us=%d err=%d [%s]',
            tag, _c.c_register, _c.c_unregister, _c.c_update,
            _c.c_connectors, _c.c_graphs,
            math.floor(_c.c_wall_us + 0.5), _c.c_err,
            table.concat(parts, ' | '))
      end
      if want132 then
         log:always('V132CENSUS %s instances=%d destroys=%d sensor_fires=%d err=%d',
            tag, _c.s_instances, _c.s_destroys, _c.s_sensor_fires, _c.s_err)
      end
      if want133 then
         log:always('V133CENSUS %s lists=%d invalidations=%d wall_ms=%d',
            tag, _c.o_lists, _c.o_invalidations,
            math.floor(_c.o_wall_us / 1000 + 0.5))
      end
      if want165 then
         local sorted = {}
         for i, v in ipairs(_res) do sorted[i] = v end
         table.sort(sorted)
         log:always('V165CENSUS %s rates=%d samples=%d p50_us=%d p95_us=%d p99_us=%d max_us=%d avg_us=%d',
            tag, _c.r_rates, _c.r_samples,
            _percentile(sorted, 0.50), _percentile(sorted, 0.95),
            _percentile(sorted, 0.99), math.floor(_c.r_max_us + 0.5),
            _c.r_samples > 0 and math.floor(_c.r_wall_us_sampled / _c.r_samples + 0.5) or 0)
      end
      if want159 then
         log:always('V159CENSUS %s builds=%d wall_us=%d formats=%d players=%d identical_pairs=%d distinct=%d',
            tag, _c.ci_builds, math.floor(_c.ci_wall_us + 0.5), _c.ci_formats,
            _c.ci_players, _c.ci_identical_pairs, _c.ci_distinct)
      end
      if finished then
         done = true
         if interval then interval:destroy(); interval = nil end
      end
   end)
end

return V0670
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 1a661acd
