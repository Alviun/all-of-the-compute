--[[
   V-209 read-only census (gate v209_census, DEFAULT OFF; server; ACE; no product change, no receipt).

   Every ACE mining zone carries an i_o dynamic connector over its stonehearth:mining_zone region
   (stonehearth_ace/entities/terrain/mining_zone/mining_zone.json:9-19). ConnectionComponent:activate
   (components/connection/connection_component.lua:94-112) formats it and registers the entity; the component's own
   region trace (:145-242, delivery :210-227) copies the region into the remoted dynamic_connections the client
   overlay draws (the mandatory half) and then calls ConnectionService:update_connector. The zone region is the
   designated volume: mining a block changes the destination, not this region (mining_zone_component.lua:130-172), so
   deliveries follow create/merge/resize. The service half -- register_entity (connection_service.lua:104-115),
   unregister_entity (:117-128), update_connector (:130-144), remove_connector (:146-160), PlayerConnections chunk and
   graph work, and the parent / transform / player-id traces of _start_entity_traces (:285-335) -- is the only part a
   dormant-zone design could skip.

   Instruments (pass-through; each original runs once with its own arguments, returns and errors):
     entries        instance fields on stonehearth_ace.connection for the four entry points: count and inclusive wall,
                    all and for mining zones; zone update_connector calls split by whether the zone already holds a
                    connection of that type (connected_stats read first; unpaired = the dormant candidate)
     trace-driven   PlayerConnections update_entity / remove_entity / register_entity / unregister_entity entered
                    outside every service entry and outside each other: the three service trace callbacks
     mandatory      before each zone update_connector, a read-only replica of the delivery's region copy
                    (Region3(boxed:get())): wall and rect count, a lower bound of the half no design skips
     graphs         _create_new_graph calls
   Rows: V209CENSUS SUMMARY every 60 s and FINAL at benchmark completion. zone_us_per_s is the upper bound of what a
   dormant-zone design could save (all zone service work, paired or not).
   Admission: ACE 0.9.6.22; the bodies above at their pinned spans and compiled-body hashes
   (PlayerConnections.unregister_entity may also be an aoc/patches wrapper: V-350 z23); the service instance has no own
   field on a wrapped name (v067_census wraps the same entry points and is refused).
]]

local Region3 = _radiant.csg.Region3

local V209 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v209census'))
local _installed, _live = false, false

local ACE_VERSION_LOCK = '0.9.6.22/0.9.6.22b'   -- lib/ace_version.lua decides
local CSF = 'services/server/connection/connection_service.lua'
local PCF = 'services/server/connection/player_connections.lua'
local CCF = 'components/connection/connection_component.lua'
local SVC_PINS = {
   register_entity = { CSF, 104, 115, '5c20a779:686' },
   unregister_entity = { CSF, 117, 128, 'f0585688:561' },
   update_connector = { CSF, 130, 144, 'b9b01624:828' },
   remove_connector = { CSF, 146, 160, '33317bd3:727' },
   _start_entity_traces = { CSF, 285, 335, 'd6eaa691:3049' },
}
local PC_PINS = {
   update_entity = { PCF, 105, 129, '2e84ca81:829' },
   remove_entity = { PCF, 131, 141, 'b0e1941e:432' },
   register_entity = { PCF, 150, 220, '9363449d:2772' },
}
local PC_UNREG = { PCF, 280, 308, '2a777540:1251' }
local CC_PINS = {
   activate = { CCF, 94, 112, '609f8b2c:868' },
   _get_region_trace = { CCF, 145, 242, '063d1bfe:4437' },
}
V209.SVC_PINS, V209.PC_PINS, V209.PC_UNREG, V209.CC_PINS = SVC_PINS, PC_PINS, PC_UNREG, CC_PINS

local ENTRIES = { register_entity = 'reg', unregister_entity = 'unreg', update_connector = 'upd', remove_connector = 'rem' }
local _c = { zones = 0, graphs = 0, upd_zone_unpaired = 0, upd_zone_unpaired_us = 0, trace_none = 0,
             mand_copies = 0, mand_copy_us = 0, mand_rects = 0, entry_err = 0, trace_err = 0, kind_err = 0, err = 0 }
for _, k in pairs(ENTRIES) do
   _c[k], _c[k .. '_us'], _c[k .. '_zone'], _c[k .. '_zone_us'] = 0, 0, 0, 0
end
_c.trace, _c.trace_us, _c.trace_zone, _c.trace_zone_us = 0, 0, 0, 0
V209.counters = _c

function V209.body_hash(fn)
   if type(fn) ~= 'function' or type(string.dump) ~= 'function' then return nil, 'no dump' end
   local ok, d = pcall(require('lib.body_dump').dump, fn)
   if not ok or type(d) ~= 'string' or #d < 21 then return nil, 'dump failed' end
   local sizet = d:byte(9)
   if sizet ~= 4 and sizet ~= 8 then return nil, 'unexpected size_t ' .. tostring(sizet) end
   local len = 0
   for k = sizet, 1, -1 do len = len * 256 + d:byte(12 + k) end
   local body = d:sub(12 + sizet + len + 1)
   if #body == 0 then return nil, 'empty body' end
   local h = 5381
   for k = 1, #body do
      h = (h * 33 + body:byte(k)) % 4294967296
   end
   return string.format('%08x:%d', h, #body)
end

local function _src(fn)
   local d = debug.getinfo(fn, 'S')
   return tostring(d.source or d.short_src or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower(), d
end

local function _ends_with_path(src, suffix)
   if src == suffix then return true end
   local n = #suffix
   return #src > n and src:sub(-n) == suffix and src:sub(-n - 1, -n - 1) == '/'
end

local function _matches(fn, p)
   if type(fn) ~= 'function' then return false, 'missing' end
   local src, d = _src(fn)
   if not (_ends_with_path(src, p[1]) and d.linedefined == p[2] and d.lastlinedefined == p[3]) then
      return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined)
   end
   local h, why = V209.body_hash(fn)
   if h ~= p[4] then return false, 'body ' .. tostring(h or why) .. ' pinned ' .. p[4] end
   return true
end
V209._matches = _matches

local function _now_us()
   local h = rawget(_G, '_host')
   if h and type(h.get_realtime_us) == 'function' then return h:get_realtime_us() end
   return radiant.get_realtime() * 1000000
end

local function _game_now()
   local ok, v = pcall(function() return stonehearth.calendar:get_elapsed_time() end)
   return (ok and tonumber(v)) or nil
end

------------------------------------------------------------------------------------------------------------------------
local _kinds = {}           -- entity id -> 'zone' | 'other' (connection entities only; a handful per world)
local _depth, _tdepth = 0, 0
local _orig = {}
local _t_install, _g_install = 0, nil

local function _kind(entity)
   local id = entity:get_id()
   local k = _kinds[id]
   if k == nil then
      k = (entity:get_component('stonehearth:mining_zone') ~= nil) and 'zone' or 'other'
      _kinds[id] = k
      if k == 'zone' then _c.zones = _c.zones + 1 end
   end
   return k
end

local function _has_connection(entity, conn_type)
   local cc = entity:get_component('stonehearth_ace:connection')
   local st = cc and cc._sv and cc._sv.connected_stats
   local t = st and st[conn_type]
   return t ~= nil and (tonumber(t.num_connections) or 0) > 0
end

-- connection_component.lua:188-207: region:get(), then one Region3 copy per connector of the trace
local function _mand(entity)
   local mz = entity:get_component('stonehearth:mining_zone')
   local boxed = mz and mz:get_region()
   if not boxed then return end
   local t0 = _now_us()
   local copy = Region3(boxed:get())
   local dt = _now_us() - t0
   _c.mand_copies = _c.mand_copies + 1
   _c.mand_copy_us = _c.mand_copy_us + dt
   _c.mand_rects = _c.mand_rects + (tonumber(copy:get_num_rects()) or 0)
end

local function _pre_entry(key, entity, conn_type)
   local kind = _kind(entity)
   local unpaired = false
   if key == 'upd' and kind == 'zone' then
      unpaired = not _has_connection(entity, conn_type)
      _mand(entity)
   end
   return kind, unpaired
end

local function _book_entry(key, kind, unpaired, ok, dt)
   _c[key] = _c[key] + 1
   _c[key .. '_us'] = _c[key .. '_us'] + dt
   if kind == 'zone' then
      _c[key .. '_zone'] = _c[key .. '_zone'] + 1
      _c[key .. '_zone_us'] = _c[key .. '_zone_us'] + dt
      if unpaired then
         _c.upd_zone_unpaired = _c.upd_zone_unpaired + 1
         _c.upd_zone_unpaired_us = _c.upd_zone_unpaired_us + dt
      end
   end
   if not ok then _c.entry_err = _c.entry_err + 1 end
end

local function _entry(key, orig)
   return function(self, entity, ...)
      local okK, kind, unpaired = pcall(_pre_entry, key, entity, (...))
      if not okK then
         _c.kind_err = _c.kind_err + 1
         kind, unpaired = 'other', false
      end
      _depth = _depth + 1
      local t0 = _now_us()
      local r = { pcall(orig, self, entity, ...) }
      local dt = _now_us() - t0
      _depth = _depth - 1
      if not pcall(_book_entry, key, kind, unpaired, r[1], dt) then _c.err = _c.err + 1 end
      if not r[1] then error(r[2], 0) end
      return unpack(r, 2, table.maxn(r))
   end
end

local function _pc_kind(self, a, by_id)
   if by_id then
      local es = self._entities and self._entities[a]
      if not es then return 'none' end
      return _kind(es.entity)
   end
   return _kind(a)
end

local function _book_trace(kind, ok, dt)
   _c.trace = _c.trace + 1
   _c.trace_us = _c.trace_us + dt
   if kind == 'zone' then
      _c.trace_zone = _c.trace_zone + 1
      _c.trace_zone_us = _c.trace_zone_us + dt
   elseif kind == 'none' then
      _c.trace_none = _c.trace_none + 1
   end
   if not ok then _c.trace_err = _c.trace_err + 1 end
end

-- A PlayerConnections entry reached outside every service entry is a service trace callback (:291-331).
local function _traced(orig, by_id)
   return function(self, a, ...)
      if _depth > 0 or _tdepth > 0 then
         return orig(self, a, ...)
      end
      local okK, kind = pcall(_pc_kind, self, a, by_id)
      if not okK then
         _c.kind_err = _c.kind_err + 1
         kind = 'other'
      end
      _tdepth = _tdepth + 1
      local t0 = _now_us()
      local r = { pcall(orig, self, a, ...) }
      local dt = _now_us() - t0
      _tdepth = _tdepth - 1
      if not pcall(_book_trace, kind, r[1], dt) then _c.err = _c.err + 1 end
      if not r[1] then error(r[2], 0) end
      return unpack(r, 2, table.maxn(r))
   end
end

-- deps = { service = live instance, service_class, pc_class, cc_class, version }
function V209.arm(deps)
   local svc, CS, PC, CC = deps.service, deps.service_class, deps.pc_class, deps.cc_class
   assert(require('lib.ace_version').known(deps.version, 'v209_census'), 'ACE ' .. tostring(deps.version) .. ' != locked ' .. ACE_VERSION_LOCK)
   assert(type(svc) == 'table' and type(CS) == 'table' and type(PC) == 'table' and type(CC) == 'table', 'connection classes missing')
   assert(getmetatable(svc) == CS, 'stonehearth_ace.connection is not an instance of the pinned ConnectionService')
   assert(rawget(svc, '_aoc_v209census') == nil, 'already installed')
   assert(rawget(svc, '_sperf_v067') == nil, 'v067 census wrappers present')
   for name, p in pairs(SVC_PINS) do
      assert(rawget(svc, name) == nil, 'service instance already carries an own ' .. name)
      local ok, why = _matches(rawget(CS, name), p)
      assert(ok, 'ConnectionService.' .. name .. ' is not the pinned body: ' .. tostring(why))
   end
   assert(rawget(svc, '_create_new_graph') == nil, 'service instance already carries an own _create_new_graph')
   for name, p in pairs(PC_PINS) do
      local ok, why = _matches(rawget(PC, name), p)
      assert(ok, 'PlayerConnections.' .. name .. ' is not the pinned body: ' .. tostring(why))
   end
   local unreg = rawget(PC, 'unregister_entity')
   local okU, whyU = _matches(unreg, PC_UNREG)
   if not okU and type(unreg) == 'function' and (_src(unreg)):find('aoc/patches/', 1, true) then okU = true end
   assert(okU, 'PlayerConnections.unregister_entity is neither the pinned body nor an aoc wrapper: ' .. tostring(whyU))
   for name, p in pairs(CC_PINS) do
      local ok, why = _matches(rawget(CC, name), p)
      assert(ok, 'ConnectionComponent.' .. name .. ' is not the pinned body: ' .. tostring(why))
   end

   for name, key in pairs(ENTRIES) do
      _orig[name] = svc[name]
      svc[name] = _entry(key, _orig[name])
   end
   local graph = svc._create_new_graph
   _orig._create_new_graph = graph
   svc._create_new_graph = function(...)
      _c.graphs = _c.graphs + 1
      return graph(...)
   end
   for name, by_id in pairs({ update_entity = true, remove_entity = true, register_entity = false, unregister_entity = false }) do
      local f = rawget(PC, name)
      _orig['pc_' .. name] = f
      PC[name] = _traced(f, by_id)
   end
   rawset(svc, '_aoc_v209census', true)
   _live = true
   _t_install = _now_us()
   _g_install = _game_now()
end

function V209.is_live() return _live end

function V209.snapshot()
   local out = {}
   for k, v in pairs(_c) do out[k] = v end
   return out
end

function V209.report(tag)
   local real_s = (_now_us() - _t_install) / 1000000
   local g = _game_now()
   local game_s = (g and _g_install) and (g - _g_install) or -1
   local svc_us = _c.reg_us + _c.unreg_us + _c.upd_us + _c.rem_us + _c.trace_us
   local zone_us = _c.reg_zone_us + _c.unreg_zone_us + _c.upd_zone_us + _c.rem_zone_us + _c.trace_zone_us
   local per = real_s > 0 and (1 / real_s) or 0
   -- every key is unique in the row (the cell parses key=value pairs); a/b[/c] = all/zone[/unpaired or none]
   log:always('V209CENSUS %s real_s=%d game_s=%d zones=%d reg=%d/%d unreg=%d/%d upd=%d/%d/%d rem=%d/%d trace=%d/%d/%d graphs=%d reg_us=%d unreg_us=%d upd_us=%d rem_us=%d trace_us=%d zone_entry_us=%d zone_trace_us=%d unpaired_upd_us=%d mand_copies=%d mand_copy_us=%d mand_rects=%d svc_us=%d zone_us=%d svc_us_per_s=%.3f zone_us_per_s=%.3f entry_err=%d trace_err=%d kind_err=%d err=%d',
      tostring(tag), math.floor(real_s + 0.5), math.floor(game_s + 0.5), _c.zones, _c.reg, _c.reg_zone, _c.unreg, _c.unreg_zone,
      _c.upd, _c.upd_zone, _c.upd_zone_unpaired, _c.rem, _c.rem_zone, _c.trace, _c.trace_zone, _c.trace_none, _c.graphs,
      math.floor(_c.reg_us + 0.5), math.floor(_c.unreg_us + 0.5), math.floor(_c.upd_us + 0.5), math.floor(_c.rem_us + 0.5),
      math.floor(_c.trace_us + 0.5), math.floor(zone_us - _c.trace_zone_us + 0.5), math.floor(_c.trace_zone_us + 0.5),
      math.floor(_c.upd_zone_unpaired_us + 0.5), _c.mand_copies, math.floor(_c.mand_copy_us + 0.5), _c.mand_rects,
      math.floor(svc_us + 0.5), math.floor(zone_us + 0.5), svc_us * per, zone_us * per, _c.entry_err, _c.trace_err,
      _c.kind_err, _c.err)
end

function V209.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v209_census', false) ~= true then
      log:always('PATCH v209_census SKIPPED (default off; census only)')
      return
   end
   if radiant.util.get_config('v067_census', false) == true then
      log:always('PATCH v209_census SKIPPED (v067_census requested: it wraps the same service entry points)')
      return
   end
   local ok, err = pcall(function()
      local ace = rawget(_G, 'stonehearth_ace')
      assert(ace, 'ACE not present (vanilla mode)')
      local info = radiant.resources.load_json('/stonehearth_ace/version.json')
      V209.arm({
         service = ace.connection,
         service_class = radiant.mods.require('stonehearth_ace.services.server.connection.connection_service'),
         pc_class = radiant.mods.require('stonehearth_ace.services.server.connection.player_connections'),
         cc_class = radiant.mods.require('stonehearth_ace.components.connection.connection_component'),
         version = info and tostring(info.version),
      })
   end)
   log:always('PATCH v209_census %s', ok and 'INSTALLED (read-only: connection service entries and trace-driven PlayerConnections work by mining zone / other, zone pairing, mandatory region copy replica, graphs; originals untouched)'
      or ('SKIPPED err=' .. tostring(err)))
   if not ok then return end
   pcall(function() require('lib.perf_counters').register('v209census', _c) end)
   local ticks, done, interval = 0, false, nil
   interval = radiant.set_realtime_interval('aoc v209 census summary', 5000, function()
      if done then return end
      ticks = ticks + 1
      local sp = rawget(_G, 'aoc')
      local finished = sp and sp.benchmark_done == true
      if finished then
         pcall(V209.report, 'FINAL')
         done = true
         if interval then interval:destroy(); interval = nil end
      elseif ticks % 12 == 0 then
         pcall(V209.report, 'SUMMARY')
      end
   end)
end

return V209
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 8cf946dd
