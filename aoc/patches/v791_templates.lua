--[[
   V-791 default building templates collected after the game screen appears (DEFAULT OFF since V-815/CR-50,
   mods.aoc.v791_fix=true enables it; census mods.aoc.v791_verify). Reopens R-177 on the pre-init seam it named as
   missing.

   V-815: with the deferral on, an in-game load or a return to the main menu crashed most sessions (lua_thread.cpp:530
   status != Running, or a lua panic), also minutes after the collection had finished; with it off, every in-game
   load completed (4/4). The collection's writes (default_templates:add, mark_changed) run inside a Lua coroutine,
   which most likely leaves engine state tied to that coroutine for the client host's teardown (inferred, not
   proven natively). The 0.37 s it saved in the client phase does not outweigh that.

   BuildingClientService:initialize (stonehearth/services/client/building/building_client_service.lua:90-141) calls
   _collect_default_templates (:233-275) in the client's radiant:init: it loads the full JSON of every indexed default
   template (67 files, 8.4 MB) and publishes only their headers into the remoted string map default_templates, which
   only the build mode's template list reads (template_list.js:153-204, a data trace that rebuilds on every change).
   The client's init holds the session's critical path (the server waits on the resource lock meanwhile), and the
   title screen session never shows build mode.

   Seam: AOC's catalog_scripts mixinto loads this module inside the client catalog build, i.e. before the building
   service is created (client SERVICE_CREATION_ORDER: catalog_client before building). The pinned class method is
   replaced by a wrapper that, for exactly the call from initialize (line 100 of the pinned file), leaves the map
   empty (as initialize allocated it) and starts the same collection when the client's UI screen becomes the game
   screen: a body replica of :233-275 run as a coroutine on a 16 ms realtime interval, about 4 ms of work per tick,
   in the stock iteration order with the stock writes and the stock final mark_changed. Any other call runs the
   original (and supersedes a pending collection for the same service). A fault in the replica runs the original
   unprotected, so an error the original raises surfaces as a Script Error as in stock. Client-local; no server state.

   V-1217 (gate v1217_fix, default on; kill switch false; client; installed when v791_fix is off, the default): the same
   collection kept every template's whole JSON in radiant.resources' cache for the session, although only the headers
   are used (measured 2026-11-18 on Cyber's town, cells_fix_20261118_165827: the client's JSON cache reached 643 000
   tables, 119 MB of the client's 388 MB of Lua). While the pinned original runs, radiant.resources.load_json reads the
   template files without caching (the index stays cached as in stock) and the engine's own cached copy of each file
   is dropped; the headers, the add order and the final mark_changed are the original's. A template the player places
   later is read again from disk then. The swap is undone before the call returns, also when the original raises.
]]

local V791 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v791'))
local BCS_FILE = 'stonehearth/services/client/building/building_client_service.lua'
V791.PIN_COLLECT = { 233, 275, '28d0f2f0:2209' }
V791.INIT_CALL_LINE = 100
V791.BUDGET_US = 4000

local _c = { deferred = 0, collected = 0, templates = 0, ticks = 0, superseded = 0, census_ok = 0, census_bad = 0 }
V791.counters = _c
local _installed = false

local function body_hash(fn)
   if type(fn) ~= 'function' or type(string.dump) ~= 'function' then return nil end
   local ok, d = pcall(require('lib.body_dump').dump, fn)
   if not ok or type(d) ~= 'string' or #d < 21 then return nil end
   local sizet = d:byte(9)
   if sizet ~= 4 and sizet ~= 8 then return nil end
   local len = 0
   for k = sizet, 1, -1 do len = len * 256 + d:byte(12 + k) end
   local body = d:sub(12 + sizet + len + 1)
   if #body == 0 then return nil end
   local h = 5381
   for k = 1, #body do h = (h * 33 + body:byte(k)) % 4294967296 end
   return string.format('%08x:%d', h, #body)
end
V791.body_hash = body_hash

local function from_file(info, tail)
   local src = tostring(info and info.source or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   return src:sub(-#tail) == tail
end

-- replica of _collect_default_templates (:233-275) as a coroutine body; yields between templates when asked.
-- `adds` (census only) records the add sequence: category key and header count.
local function collect(self, should_yield, adds)
   self._sv.default_templates:clear()
   local building_template_index = radiant.resources.load_json('stonehearth:building_templates:index') or {}
   if building_template_index.template_tabs then
      for tab, tab_data in pairs(building_template_index.template_tabs) do
         for category_name, category_data in pairs(tab_data.categories) do
            local template_headers = {}

            for template_short_name, template_data in pairs(category_data.templates) do
               local template_path
               local template_json
               if type(template_data) == 'string' then
                  template_path = template_data
               else
                  template_path = template_data.file
               end

               template_json = radiant.resources.load_json(template_path)
               _c.templates = _c.templates + 1
               if template_json and template_json.header.version then
                  template_json.header.full_path = template_path
                  local mod_name = tab_data.required_kingdom or ''
                  mod_name = string.gsub(mod_name, ':', '%.')
                  mod_name = string.gsub(mod_name, '%.', ':', 1)
                  template_json.header.mod_name = mod_name
                  table.insert(template_headers, template_json.header)
               end
               if should_yield() then coroutine.yield() end
            end

            if not radiant.empty(template_headers) then
               local cd = radiant.deep_copy(category_data)
               cd.template_headers = template_headers
               cd.required_kingdom = tab_data.required_kingdom
               local category_key = category_name
               if cd.required_kingdom then
                  category_key = cd.required_kingdom .. '_' .. category_name
               end
               self._sv.default_templates:add(category_key, cd)
               if adds then adds[#adds + 1] = category_key .. '#' .. #template_headers end
            end
         end
      end
   end
   self.__saved_variables:mark_changed()
end
V791.collect = collect

-- the add sequence the original produces, into a scratch map (census only)
local function stock_adds(orig)
   local adds = {}
   local probe = { _sv = { default_templates = {
                      clear = function() end,
                      add = function(_, k, v) adds[#adds + 1] = k .. '#' .. #(v.template_headers or {}) end } },
                   __saved_variables = { mark_changed = function() end } }
   orig(probe)
   return adds
end
V791.stock_adds = stock_adds

-- V-1217
-- The client's template pass runs before lib/fix_status.lua hooks this VM's log, so its rows never reached the
-- settings page or the voluntary diagnostics (V1217 from 0 of 74 installs, 2026-11-22): each row is handed over too.
local function row(fmt, ...)
   local args = { ... }
   log:always(fmt, ...)
   pcall(function()
      local FS = require('lib.fix_status')
      FS.early(string.format(fmt, unpack(args)))
   end)
end
local _c17 = { calls = 0, templates = 0, delivered = 0 }
V791.v1217_counters = _c17
V791.INDEX_URI = 'stonehearth:building_templates:index'

-- V-1367 (gate v1367_fix, default on; kill switch mods.aoc.v1367_fix=false; census mods.aoc.v1367_verify; client;
-- inside V-1217's wrapper). The collection's result is a function of the mods' files: the template index and each
-- template's header. Its adds (category key and the table added) are recorded, bound to V-1124's binding (every
-- mod's content hash, type and order; AOC is one of the mods), and the next session makes the same calls on the
-- service -- clear, each add in the recorded order, mark_changed -- with tables decoded by lib/tree_codec (the
-- construction radiant.deep_copy performs; arrays keep their order, the pairs order inside an object is not
-- certified: the reader, template_list.js:153-204, reads by name). Recording runs the original on a scratch
-- service and then makes its very calls on the real one; a fault on the scratch service runs the original on the
-- real one, so an error surfaces from the same place as in stock. The record lives in AOC's saved_objects.
local _c67 = { replays = 0, records = 0, stock = 0, record_failed = 0, verify_equal = 0, verify_diff = 0, delivered = 0 }
V791.v1367_counters = _c67
V791.V1367_OBJECT = 'v1367_templates_client'
V791.V1367_SCHEMA = 1
V791._deps67 = {
   binding = function() return require('patches.v1124_catalogrecord').binding_now() end,
   read = function(name)
      local obj = nil
      -- radiant.mods.read_object names the calling mod from a Lua frame of this file (V-790's note)
      local ok = pcall(function()
         obj = radiant.mods.read_object(name)
      end)
      return ok and obj or nil
   end,
   write = function(name, obj)
      radiant.mods.write_object(name, obj)
   end,
   now_us = function() return require('lib.clock_us').now_us() end,
   verify = function()
      local v = radiant.util.get_config('v1367_verify', false)
      return v == true
   end,
}

-- the original's adds on a scratch service, in order: { category_key, table }
local function scratch_adds(run)
   local adds = {}
   local probe = { _sv = { default_templates = {
                      clear = function() adds = {} end,
                      add = function(_, k, v) adds[#adds + 1] = { k, v } end } },
                   __saved_variables = { mark_changed = function() end } }
   run(probe)
   return adds
end
V791.scratch_adds = scratch_adds

-- the original's calls on the service, from a list of adds
local function apply(self, adds)
   self._sv.default_templates:clear()
   for i = 1, #adds do self._sv.default_templates:add(adds[i][1], adds[i][2]) end
   self.__saved_variables:mark_changed()
end

-- every add as text with object keys sorted (array order kept): what the census compares
local function canon(adds)
   local function ser(v, depth)
      if type(v) ~= 'table' then return type(v) .. ':' .. tostring(v) end
      if depth > 40 then error('a tree deeper than 40 levels') end
      local keys = {}
      for k in pairs(v) do keys[#keys + 1] = k end
      table.sort(keys, function(a, b)
         if type(a) ~= type(b) then return type(a) < type(b) end
         return a < b
      end)
      local parts = {}
      for _, k in ipairs(keys) do parts[#parts + 1] = type(k) .. ':' .. tostring(k) .. '=' .. ser(v[k], depth + 1) end
      return '{' .. table.concat(parts, ',') .. '}'
   end
   local out = {}
   for i = 1, #adds do out[i] = tostring(adds[i][1]) .. '=' .. ser(adds[i][2], 0) end
   return out
end
V791.canon = canon

local function headers_of(adds)
   local n = 0
   for i = 1, #adds do
      local h = type(adds[i][2]) == 'table' and adds[i][2].template_headers
      if type(h) == 'table' then n = n + #h end
   end
   return n
end

-- the record of a list of adds
local function encode67(adds, binding)
   local Codec = require 'lib.tree_codec'
   local keys, counts, tokens = {}, {}, {}
   for i = 1, #adds do
      local k = adds[i][1]
      if type(k) ~= 'string' then error('a category key of type ' .. type(k)) end
      local list = Codec.encode(adds[i][2])
      keys[i] = k
      counts[i] = #list
      for j = 1, #list do tokens[#tokens + 1] = list[j] end
   end
   return { schema = V791.V1367_SCHEMA, binding = binding, count = #adds, tokens = #tokens,
            pack = require('lib.scalar_pack').pack({ k = keys, c = counts, x = tokens }) }
end
V791.encode67 = encode67

-- the adds of this binding's record; nil when there is none or it does not read back
local function decode67(obj, binding)
   if type(obj) ~= 'table' or obj.schema ~= V791.V1367_SCHEMA or obj.binding ~= binding or type(obj.count) ~= 'number'
      or type(obj.tokens) ~= 'number' then
      return nil
   end
   local adds = nil
   local ok = pcall(function()
      local Codec = require 'lib.tree_codec'
      local reader = require('lib.scalar_pack').open(obj.pack)
      local keys, counts, tokens = reader.list('k'), reader.list('c'), reader.list('x')
      if #keys ~= obj.count or #counts ~= obj.count or #tokens ~= obj.tokens then error('the record does not add up') end
      local out, at = {}, 1
      for i = 1, #keys do
         local c = counts[i]
         if type(keys[i]) ~= 'string' or type(c) ~= 'number' or c < 1 then error('a damaged add') end
         out[i] = { keys[i], Codec.decode(tokens, nil, at, at + c - 1) }
         at = at + c
      end
      if at ~= #tokens + 1 then error('the record does not add up') end
      adds = out
   end)
   return ok and adds or nil
end
V791.decode67 = decode67

-- The collection from this binding's record or recorded from the original (true), or nothing done (false: the caller
-- runs the original as V-1217 does).
function V791._v1367(self, run)
   local D = V791._deps67
   local okb, binding, why = pcall(D.binding)
   if not okb or type(binding) ~= 'string' then
      _c67.stock = _c67.stock + 1
      if _c67.stock == 1 then pcall(function() row('V1367 STOCK (no binding: %s)', tostring(okb and why or binding)) end) end
      return false
   end
   local t0 = D.now_us()
   local adds = decode67(D.read(V791.V1367_OBJECT), binding)
   if adds ~= nil then
      if D.verify() then
         local replay_us = D.now_us() - t0
         local okp, stock = pcall(scratch_adds, run)
         if not okp then return false end
         local a, b = canon(adds), canon(stock)
         local first = nil
         for i = 1, math.max(#a, #b) do
            if a[i] ~= b[i] then first = i; break end
         end
         if first == nil then _c67.verify_equal = _c67.verify_equal + 1 else _c67.verify_diff = _c67.verify_diff + 1 end
         pcall(function() row('V1367VERIFY equal=%d categories=%d/%d headers=%d/%d replay_ms=%.1f first_diff=%s', first == nil and 1 or 0,
                              #adds, #stock, headers_of(adds), headers_of(stock), replay_us / 1000,
                              tostring(first and string.sub(tostring(a[first] or b[first]), 1, 80))) end)
         apply(self, stock)
         return true
      end
      apply(self, adds)
      local us = D.now_us() - t0
      _c67.replays = _c67.replays + 1
      if _c67.delivered == 0 then
         _c67.delivered = 1
         pcall(function() row('V1367 DELIVERED #1 %d template categories (%d default templates) from the record in %.1f ms; no template file read',
                              #adds, headers_of(adds), us / 1000) end)
      end
      return true
   end
   local okp, stock = pcall(scratch_adds, run)
   if not okp then return false end
   apply(self, stock)
   local okw, err = pcall(function() D.write(V791.V1367_OBJECT, encode67(stock, binding)) end)
   if okw then
      _c67.records = _c67.records + 1
      pcall(function() row('V1367 RECORDED %d template categories (%d default templates) for the next start', #stock, headers_of(stock)) end)
   else
      _c67.record_failed = _c67.record_failed + 1
      pcall(function() row('V1367 RECORD FAILED (%s)', tostring(err)) end)
   end
   return true
end

local function _install_v1217()
   if radiant.util.get_config('v1217_fix', true) == false then
      row('PATCH v1217_fix SKIPPED (kill switch mods.aoc.v1217_fix=false)')
      return
   end
   local BS = radiant.mods.require('stonehearth.services.client.building.building_client_service')
   assert(type(BS) == 'table', 'BuildingClientService class missing')
   if rawget(BS, '__v1217') ~= nil then return end
   local orig = rawget(BS, '_collect_default_templates')
   local d = type(orig) == 'function' and debug.getinfo(orig, 'S')
   if not (d and from_file(d, BCS_FILE) and d.linedefined == V791.PIN_COLLECT[1] and d.lastlinedefined == V791.PIN_COLLECT[2]
           and body_hash(orig) == V791.PIN_COLLECT[3]) then
      row('PATCH v1217_fix SKIPPED (_collect_default_templates drifted from stock)')
      return
   end
   local res = radiant.resources
   -- the original with the template files read without caching; returns the number of template files read
   local function uncached(self, ...)
      local load = res.load_json
      local n = 0
      -- the original's template reads pass only the uri; the index (and any explicit call) keeps stock caching
      res.load_json = function(uri, enable_caching, report)
         if enable_caching == nil and report == nil and uri ~= V791.INDEX_URI then
            n = n + 1
            local json = load(uri, false)
            pcall(_radiant.res.remove_from_json_cache, uri)
            return json
         end
         return load(uri, enable_caching, report)
      end
      local ok, err = pcall(orig, self, ...)
      res.load_json = load
      if not ok then error(err, 0) end
      _c17.calls = _c17.calls + 1
      _c17.templates = _c17.templates + n
      if _c17.delivered == 0 and n > 0 then
         _c17.delivered = 1
         pcall(function() row('V1217 DELIVERED #1 %d default building templates read without keeping their files', n) end)
      end
      return n
   end
   local v1367 = radiant.util.get_config('v1367_fix', true) ~= false
   BS._collect_default_templates = function(self, ...)
      if v1367 and select('#', ...) == 0 and V791._v1367(self, uncached) then return end
      uncached(self, ...)
   end
   rawset(BS, '__v1217', { original = orig, mod = V791 })
   row('PATCH v1217_fix INSTALLED (default building templates are read for their headers without keeping the files)')
   if v1367 then
      row('PATCH v1367_fix INSTALLED (the default templates\' headers come from a record bound to the mods; the files are read once after any change)')
   else
      row('PATCH v1367_fix SKIPPED (kill switch mods.aoc.v1367_fix=false)')
   end
end

local function _install()
   if radiant.is_server then return end
   -- AOC's master switch; this module installs from the catalog build, outside aoc_client's install lists
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v791_fix SKIPPED (mods.aoc.patches_enabled=false)')
      row('PATCH v1217_fix SKIPPED (mods.aoc.patches_enabled=false)')
      return
   end
   if radiant.util.get_config('v791_fix', false) ~= true then
      log:always('PATCH v791_fix SKIPPED (default off since V-815; mods.aoc.v791_fix=true enables it)')
      local ok, err = pcall(_install_v1217)
      if not ok then
         pcall(function()
            local BS = radiant.mods.require('stonehearth.services.client.building.building_client_service')
            local reg = type(BS) == 'table' and rawget(BS, '__v1217')
            if type(reg) == 'table' and reg.mod == V791 then
               BS._collect_default_templates = reg.original
               rawset(BS, '__v1217', nil)
            end
         end)
         pcall(function() row('PATCH v1217_fix SKIPPED (fault: %s)', tostring(err)) end)
      end
      return
   end
   row('PATCH v1217_fix SKIPPED (v791_fix owns the collection)')
   local BS = radiant.mods.require('stonehearth.services.client.building.building_client_service')
   assert(type(BS) == 'table', 'BuildingClientService class missing')
   if rawget(BS, '__v791') ~= nil then return end   -- the instance that patched the class owns it
   local orig = rawget(BS, '_collect_default_templates')
   local d = type(orig) == 'function' and debug.getinfo(orig, 'S')
   if not (d and from_file(d, BCS_FILE) and d.linedefined == V791.PIN_COLLECT[1] and d.lastlinedefined == V791.PIN_COLLECT[2]
           and body_hash(orig) == V791.PIN_COLLECT[3]) then
      log:always('PATCH v791_fix SKIPPED (_collect_default_templates drifted from stock)')
      return
   end
   local HC = nil
   pcall(function()
      local m = require 'lib.host_clock'   -- not a tail call: env.lua resolves the requiring module from this frame
      if m.certify() then HC = m end
   end)
   local verify = radiant.util.get_config('v791_verify', false) == true
   local pending = nil      -- { svc, co, interval, listener }

   local function stop(p)
      if p.interval then pcall(function() p.interval:destroy() end); p.interval = nil end
      if p.listener then pcall(function() p.listener:destroy() end); p.listener = nil end
   end

   local function run(p)
      -- per-tick budget, shared with the coroutine through p.budget
      p.budget = p.budget or {}
      p.budget.t0, p.budget.n = HC and HC.now_us(), 0
      if not p.co then
         local b = p.budget
         local function should_yield()
            b.n = b.n + 1
            if b.t0 then
               local t = HC.now_us()
               return t == nil or (t - b.t0) >= V791.BUDGET_US
            end
            return b.n >= 2
         end
         p.adds = verify and {} or nil
         p.co = coroutine.create(function() collect(p.svc, should_yield, p.adds) end)
      end
      _c.ticks = _c.ticks + 1
      local ok, err = coroutine.resume(p.co)
      if not ok then
         stop(p)
         pending = nil
         log:always('V791 collection failed (%s); running the original', tostring(err))
         -- not under pcall: an error the original raises surfaces as stock's would (here as the timer's Script Error),
         -- never as a silently partial list
         orig(p.svc)
         return
      end
      if coroutine.status(p.co) == 'dead' then
         stop(p)
         pending = nil
         _c.collected = _c.collected + 1
         if verify then
            -- census: the original's add sequence (keys, header counts, order) must equal the replica's
            local okc = pcall(function()
               local s = stock_adds(orig)
               if table.concat(s, '|') == table.concat(p.adds or {}, '|') then _c.census_ok = _c.census_ok + 1
               else _c.census_bad = _c.census_bad + 1 end
            end)
            if not okc then _c.census_bad = _c.census_bad + 1 end
            log:always('V791CENSUS collected=%d templates=%d ticks=%d census_ok=%d census_bad=%d', _c.collected, _c.templates,
                       _c.ticks, _c.census_ok, _c.census_bad)
         else
            log:always('V791 DELIVERED #1 default building templates collected after the game screen (%d templates over %d ticks)',
                       _c.templates, _c.ticks)
         end
      end
   end

   local function start_when_game_screen(p)
      local function maybe_start()
         if pending ~= p or p.interval then return end
         local okS, screen = pcall(function() return _radiant.client.get_current_ui_screen() end)
         if okS and screen == 'game_screen' then
            p.interval = radiant.set_realtime_interval('v791 default templates', 16, function()
               if pending == p then run(p) end
            end)
         end
      end
      p.listener = radiant.events.listen(radiant, 'radiant:client:ui_screen_changed', function() pcall(maybe_start) end)
      maybe_start()
   end

   BS._collect_default_templates = function(self, ...)
      local caller = debug.getinfo(2, 'Sl')
      if caller and caller.currentline == V791.INIT_CALL_LINE and from_file(caller, BCS_FILE) and select('#', ...) == 0 then
         if pending then stop(pending) end
         pending = { svc = self }
         _c.deferred = _c.deferred + 1
         start_when_game_screen(pending)
         return
      end
      -- owner-exact: only a call for the same service supersedes its pending collection
      if pending and rawequal(pending.svc, self) then
         stop(pending)
         pending = nil
         _c.superseded = _c.superseded + 1
      end
      return orig(self, ...)
   end
   rawset(BS, '__v791', { original = orig, mod = V791 })
   _installed = true
   log:always('PATCH v791_fix INSTALLED (default building templates collected after the game screen appears)')
end

function V791.install()
   if _installed then return end
   local ok, err = pcall(_install)
   if not ok then
      pcall(function()
         local BS = radiant.mods.require('stonehearth.services.client.building.building_client_service')
         local reg = type(BS) == 'table' and rawget(BS, '__v791')
         if type(reg) == 'table' and reg.mod == V791 then
            BS._collect_default_templates = reg.original
            rawset(BS, '__v791', nil)
         end
      end)
      pcall(function() log:always('PATCH v791_fix SKIPPED (fault: %s)', tostring(err)) end)
   end
end

V791.install()
-- V-1368 installs from this same seam: the client's catalog is built, the appeal heatmap service not yet created
pcall(function()
   local m = require 'patches.v1368_appealcatalog'   -- not a tail call: env.lua resolves the requiring module from this frame
   m.install()
end)
return V791
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file b28d94b8
