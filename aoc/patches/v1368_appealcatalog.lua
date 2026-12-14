--[[
   V-1368 the stock appeal heatmap reads the client's own catalog instead of asking the server for a copy (gate
   v1368_fix, default on; kill switch mods.aoc.v1368_fix=false; census mods.aoc.v1368_verify; client only).

   Stock's client service appeal_heatmap is created in every session (client SERVICE_CREATION_ORDER). Its initialize
   (stonehearth/services/client/appeal_heatmap/appeal_heatmap_service.lua:11-42) registers a radiant:client:server_ready
   handler (:29-39) that asks the server for the player's town and for the WHOLE catalog
   (stonehearth:get_all_catalog_data, call_handlers/catalog_call_handler.lua:14-21), and keeps the answer in
   _catalog_data. The only reader is the heatmap's probe (:225), for the vitality town bonus: catalog_data.category ==
   'plants'. ACE removed the heatmap's button (stonehearth_ace terrain_vision.js:10, :64). Measured 2026-11-25 (load
   map): the server serialises the catalog (11 750 entries in a town with 59 mods) for 0.3-0.9 s per call, two calls
   per start and load, the client unpacks it and keeps the copy for the session.

   The client builds the same catalog from the same files with the same library (catalog_client_service.lua:5-12,
   catalog_lib.load_catalog; V-1124 records both): while stock's own handler runs, the catalog call is answered with
   the client's catalog table, synchronously; the town call and everything else in the handler are stock's. The
   handler is caught when the pinned initialize registers it (a pass-through on radiant.events.listen for that one
   call). Nothing on the server changes: the appeal hearthlings feel is the server's appeal component and is not read
   or written here. When the client catalog is missing, the handler is not the known one or the global call slot
   cannot be swapped, stock's call goes to the server as before.

   Installed from AOC's catalog-build seam (v791_templates.lua), before the heatmap service is created.
]]

local V1368 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1368'))

V1368.MODULE = 'stonehearth.services.client.appeal_heatmap.appeal_heatmap_service'
V1368.FILE = 'stonehearth/services/client/appeal_heatmap/appeal_heatmap_service.lua'
V1368.PIN_INIT = { 11, 42 }
V1368.PIN_HANDLER = { 29, 39 }
V1368.ROUTE = 'stonehearth:get_all_catalog_data'
V1368.EVENT = 'radiant:client:server_ready'

local _c = { installed = 0, caught = 0, answered = 0, stock = 0, delivered = 0, verify_equal = 0, verify_diff = 0 }
V1368.counters = _c
local _installed = false

V1368._deps = {
   catalog = function()
      local cc = stonehearth.catalog_client
      return cc and cc._sv and cc._sv.catalog
   end,
   verify = function()
      local v = radiant.util.get_config('v1368_verify', false)
      return v == true
   end,
   now_us = function() return require('lib.clock_us').now_us() end,
}

local function from_file(fn, first, last)
   if type(fn) ~= 'function' then return false end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   return src:sub(-#V1368.FILE) == V1368.FILE and d.linedefined == first and d.lastlinedefined == last
end
V1368._from_file = from_file

-- An answer object for the stock handler's `_radiant.call(route):done(fn)`.
local function answered(catalog)
   local a = {}
   function a:done(fn)
      fn(catalog)
      return self
   end
   function a:fail() return self end
   function a:always(fn)
      fn()
      return self
   end
   function a:progress() return self end
   return a
end

-- Census: the server's copy against the client's catalog, alias by alias (the category is what the heatmap reads; the
-- key set too), with the round trip and the copy's size in the client's Lua heap.
function V1368._verify(real_call, catalog)
   local t0 = V1368._deps.now_us()
   local ok = pcall(function()
      real_call(V1368.ROUTE):done(function(copy)
         local ms = (V1368._deps.now_us() - t0) / 1000
         local n, same, diff, missing, extra, plants, first = 0, 0, 0, 0, 0, 0, nil
         for alias, entry in pairs(copy) do
            n = n + 1
            local mine = catalog[alias]
            local cat = type(entry) == 'table' and entry.category or nil
            if cat == 'plants' then plants = plants + 1 end
            if mine == nil then
               missing = missing + 1
               first = first or alias
            elseif (type(mine) == 'table' and mine.category or nil) == cat then
               same = same + 1
            else
               diff = diff + 1
               first = first or alias
            end
         end
         for alias in pairs(catalog) do
            if copy[alias] == nil then
               extra = extra + 1
               first = first or alias
            end
         end
         collectgarbage('collect')
         local held = collectgarbage('count')
         copy = nil
         collectgarbage('collect')
         local kb = held - collectgarbage('count')
         local equal = (n > 0 and diff == 0 and missing == 0 and extra == 0)
         if equal then _c.verify_equal = _c.verify_equal + 1 else _c.verify_diff = _c.verify_diff + 1 end
         log:always('V1368VERIFY equal=%d aliases=%d same_category=%d diff=%d missing_on_client=%d extra_on_client=%d plants=%d rpc_ms=%.1f copy_kb=%d first=%s',
                    equal and 1 or 0, n, same, diff, missing, extra, plants, ms, math.floor(kb + 0.5), tostring(first))
      end)
   end)
   if not ok then log:always('V1368VERIFY failed to ask the server') end
end

-- The stock handler with the catalog call answered from the client's catalog.
function V1368._wrap_handler(handler)
   return function(...)
      local catalog = V1368._deps.catalog()
      local R = _radiant
      local real_call = type(R) == 'table' and rawget(R, 'call') or nil
      if type(catalog) ~= 'table' or type(real_call) ~= 'function' then
         _c.stock = _c.stock + 1
         return handler(...)
      end
      local swapped = pcall(function()
         R.call = function(route, ...)
            if route == V1368.ROUTE and select('#', ...) == 0 then
               _c.answered = _c.answered + 1
               return answered(catalog)
            end
            return real_call(route, ...)
         end
      end)
      if not swapped then
         _c.stock = _c.stock + 1
         return handler(...)
      end
      local ok, err = pcall(handler, ...)
      R.call = real_call
      if not ok then error(err, 0) end
      if _c.delivered == 0 and _c.answered > 0 then
         _c.delivered = 1
         local n = 0
         for _ in pairs(catalog) do n = n + 1 end
         pcall(function()
            log:always('V1368 DELIVERED #1 the appeal heatmap got the client\'s own catalog (%d entries) instead of the server\'s copy', n)
         end)
      end
      if V1368._deps.verify() then V1368._verify(real_call, catalog) end
   end
end

function V1368._install_on(S)
   assert(type(S) == 'table', 'appeal heatmap service class missing')
   assert(rawget(S, '_aoc_v1368') == nil, 'already patched')
   local init = rawget(S, 'initialize')
   assert(from_file(init, V1368.PIN_INIT[1], V1368.PIN_INIT[2]), 'initialize is not at its known lines')
   S.initialize = function(self, ...)
      local events = radiant.events
      local real_listen = events.listen
      local hook
      hook = function(object, event, ...)
         local a, b = ...
         if events.listen == hook and object == radiant and event == V1368.EVENT and b == nil
            and from_file(a, V1368.PIN_HANDLER[1], V1368.PIN_HANDLER[2]) then
            events.listen = real_listen
            _c.caught = _c.caught + 1
            return real_listen(object, event, V1368._wrap_handler(a))
         end
         return real_listen(object, event, ...)
      end
      events.listen = hook
      local ok, err = pcall(init, self, ...)
      if events.listen == hook then events.listen = real_listen end
      if not ok then error(err, 0) end
   end
   rawset(S, '_aoc_v1368', { original = init })
end

function V1368._reset()
   _installed = false
   for k in pairs(_c) do _c[k] = 0 end
end

function V1368.install()
   if _installed or radiant.is_server then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v1368_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v1368_fix', true) == false then
      log:always('PATCH v1368_fix SKIPPED (kill switch mods.aoc.v1368_fix=false)')
      return
   end
   local ok, err = pcall(function() V1368._install_on(radiant.mods.require(V1368.MODULE)) end)
   if ok then _c.installed = 1 end
   log:always('PATCH v1368_fix %s', ok and 'INSTALLED (the appeal heatmap reads the client\'s own catalog instead of asking the server for a copy at every start and load)'
      or ('SKIPPED err=' .. tostring(err)))
end

return V1368
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file e3919054
