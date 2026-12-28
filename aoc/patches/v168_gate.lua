
local V168Gate = {}

local RF = require 'lib.runtime_fault'
local _installed = false
local floor = math.floor
local format = string.format
local CHUNK_DIVISOR = 1 / 10
-- V-1306 (v1306_fix, default on): a chunk key is one number, x * 2^32 + z, instead of the text 'x,z' made with
-- string.format on every probe. Set once at install, before the first key; outside the exact range a key stays text,
-- so every chunk still has exactly one key.
local NUMKEY = false
local TWO32 = 4294967296
local function _key(x, z)
   if NUMKEY and x > -2097152 and x < 2097152 and z > -2147483648 and z < 2147483648 then
      return x * TWO32 + z
   end
   return format('%d,%d', x, z)
end

local _chunks = {}
local _trusted = false
local _failed = false
local _shadow = false
local _registry = setmetatable({}, { __mode = 'k' })
local _covered = setmetatable({}, { __mode = 'k' })   -- V-1098: water component -> { chunks table, x0, x1, z0, z1 }
local _c = { would_skip = 0, skips = 0, stock_true = 0, false_skip = 0,
             chunk_adds = 0, attach = 0, detach = 0, index_err = 0, unit = 0 }
V168Gate.counters = _c

-- Exposed primitives used by the fixture and shadow verdict.
-- tests read the index with text keys
function V168Gate._chunks_table()
   if not NUMKEY then return _chunks end
   local t = {}
   for k, v in pairs(_chunks) do
      if type(k) == 'number' then
         local x = floor((k + 2147483648) / TWO32)
         t[format('%d,%d', x, k - x * TWO32)] = v
      else
         t[k] = v
      end
   end
   return t
end
function V168Gate._is_trusted() return _trusted end
function V168Gate.numkey() return NUMKEY end
function V168Gate._set_trusted(v) _trusted = v and true or false end
function V168Gate._reset()
   _chunks = {}
   _failed = false
   for k in pairs(_c) do _c[k] = 0 end
end

function V168Gate._add_bounds(min, max)
   local min_x = floor((min.x + 1) * CHUNK_DIVISOR)
   local max_x = floor(max.x * CHUNK_DIVISOR)
   local min_z = floor((min.z + 1) * CHUNK_DIVISOR)
   local max_z = floor(max.z * CHUNK_DIVISOR)
   for x = min_x, max_x do
      for z = min_z, max_z do
         local key = _key(x, z)
         if not _chunks[key] then
            _chunks[key] = true
            if _shadow then
               _c.chunk_adds = _c.chunk_adds + 1
            end
         end
      end
   end
end

function V168Gate._cube_hits(min, max)
   local min_x = floor((min.x + 1) * CHUNK_DIVISOR)
   local max_x = floor(max.x * CHUNK_DIVISOR)
   local min_z = floor((min.z + 1) * CHUNK_DIVISOR)
   local max_z = floor(max.z * CHUNK_DIVISOR)
   for x = min_x, max_x do
      for z = min_z, max_z do
         if _chunks[_key(x, z)] then
            return true
         end
      end
   end
   return false
end

local function _fail_index()
   _failed = true
   _trusted = false
   if _shadow then
      _c.index_err = _c.index_err + 1
   end
end

-- Add a water component's current world bounds to the superset.
local function _ingest(wc)
   V168Gate.generation = V168Gate.generation + 1; local ok, ierr = pcall(function()   -- V-845: one line, V-408 pins the span below
      local entity = wc._entity
      local loc = radiant.entities.get_world_grid_location(entity)
      if not loc then
         return
      end
      local region = wc._sv.region and wc._sv.region:get()
      if not region or region:empty() then
         return
      end
      local b = region:get_bounds()
      local min, max = b.min + loc, b.max + loc
      -- V-1098: keys are only ever added until _reset replaces the table, so a covered rectangle needs no new walk
      local x0, x1 = floor((min.x + 1) * CHUNK_DIVISOR), floor(max.x * CHUNK_DIVISOR)
      local z0, z1 = floor((min.z + 1) * CHUNK_DIVISOR), floor(max.z * CHUNK_DIVISOR)
      local c = _covered[wc]
      if not (c and c[1] == _chunks and x0 >= c[2] and x1 <= c[3] and z0 >= c[4] and z1 <= c[5]) then
         V168Gate._add_bounds(min, max)
         _covered[wc] = { _chunks, x0, x1, z0, z1 }
      end
   end)
   if not ok then
      _fail_index()
      RF.once('v168.ingest', ierr)
   end
end
V168Gate._ingest = _ingest

local function _detach(wc)
   V168Gate.generation = V168Gate.generation + 1; _registry[wc] = nil   -- V-845
   if wc._sperf_v168_region_trace then
      pcall(function() wc._sperf_v168_region_trace:destroy() end)
      wc._sperf_v168_region_trace = nil
   end
   if wc._sperf_v168_transform_trace then
      pcall(function() wc._sperf_v168_transform_trace:destroy() end)
      wc._sperf_v168_transform_trace = nil
      if _shadow then
         _c.detach = _c.detach + 1
      end
   end
end

local function _fail_global()
   _fail_index()
   for wc in pairs(_registry) do
      _detach(wc)
   end
end
V168Gate._fail_global = _fail_global

local function _attach(wc)
   if wc._sperf_v168_transform_trace then
      return true
   end
   local ok, err = pcall(function()
      if wc._sv.region then
         wc._sperf_v168_region_trace = wc._sv.region:trace('sperf v168 chunk index', _radiant.dm.TraceCategories.SYNC_TRACE)
            :on_changed(function()
               _ingest(wc)
            end)
      end
      wc._sperf_v168_transform_trace = wc._entity:add_component('mob'):trace_transform('sperf v168 chunk index', _radiant.dm.TraceCategories.SYNC_TRACE)
         :on_changed(function()
            _ingest(wc)
         end)
   end)
   if not ok then
      _detach(wc)
      _fail_index()
      RF.once('v168.attach', err)
      return false
   end
   _registry[wc] = true
   if _shadow then
      _c.attach = _c.attach + 1
   end
   _ingest(wc)
   return not _failed
end
V168Gate._attach = _attach

local function _install()
   assert(rawget(_G, 'stonehearth_ace'), 'ACE not present')
   local info = radiant.resources.load_json('/stonehearth_ace/version.json')
   assert(info and require('lib.ace_version').known(info.version, 'v168_gate'), require('lib.ace_version').why('v168_gate'))

   local SS = radiant.mods.require('stonehearth.services.server.swimming.swimming_service')
   assert(type(SS) == 'table', 'SwimmingService saknas')
   assert(rawget(SS, '_sperf_v168gate') == nil, 'already patched')
   local ds = debug.getinfo(SS._is_swimming, 'S')
   assert(ds.short_src:find('swimming_service', 1, true)
      and ds.linedefined == 127 and ds.lastlinedefined == 161,
      '_is_swimming moved/wrapped: ' .. tostring(ds.short_src)
      .. '@' .. tostring(ds.linedefined) .. '-' .. tostring(ds.lastlinedefined))

   local WC = radiant.mods.require('stonehearth.components.water.water_component')
   assert(type(WC) == 'table', 'WaterComponent saknas')
   assert(rawget(WC, '_sperf_v168gate') == nil, 'water already patched')
   local dact = debug.getinfo(WC.activate, 'S')
   assert(dact.short_src:find('ace_water_component', 1, true) and dact.linedefined == 22,
      'activate moved: ' .. tostring(dact.short_src) .. '@' .. tostring(dact.linedefined))
   local dset = debug.getinfo(WC.set_region, 'S')
   assert(dset.short_src:find('ace_water_component', 1, true) and dset.linedefined == 137,
      'set_region moved: ' .. tostring(dset.linedefined))
   local ddname = type(rawget(WC, '__user_destroy')) == 'function' and '__user_destroy' or 'destroy'
   local dd = debug.getinfo(WC[ddname], 'S')
   assert(dd.short_src:find('ace_water_component', 1, true) and dd.linedefined == 30,
      'destroy moved: ' .. tostring(dd.linedefined))

   SS._sperf_v168gate = true
   WC._sperf_v168gate = true

   -- WaterComponent lifecycle chain.
   local old_activate = WC.activate
   WC.activate = function(self, ...)
      local rets = { old_activate(self, ...) }
      -- V301-EXEMPT: Failures are reported through the owning result channel.
      pcall(_attach, self)
      return unpack(rets)
   end
   local old_set_region = WC.set_region
   WC.set_region = function(self, ...)
      local rets = { old_set_region(self, ...) }
      local okR, rerr = pcall(function()
         if self._sperf_v168_region_trace then
            pcall(function() self._sperf_v168_region_trace:destroy() end)
            self._sperf_v168_region_trace = nil
         end
         self._sperf_v168_region_trace = self._sv.region:trace('sperf v168 chunk index', _radiant.dm.TraceCategories.SYNC_TRACE)
            :on_changed(function()
               _ingest(self)
            end)
         _ingest(self)
      end)
      if not okR then
         _fail_global()
         RF.once('v168.rebind', rerr)
      end
      return unpack(rets)
   end
   local old_destroy = WC[ddname]
   WC[ddname] = function(self, ...)
      _detach(self)
      return old_destroy(self, ...)
   end

   -- V-948 (v948_fix, default on): the trusted probe is one stable function called with its arguments, not a new
   -- closure per movement probe. Stock's mob shape is a unit column (swimming_service.lua:90-101); at an integer grid
   -- cell it covers exactly one chunk key, read without a translated cube. Other shapes and locations keep the cube.
   local v948 = radiant.util.get_config('v948_fix', true) ~= false
   V168Gate.v948 = v948
   -- Beside the answer for a unit column: the place and the shape's corners it read, for the query (V-845)
   local function _probe(self, entity, location, cube_only)
      if not entity or not entity:is_valid() then
         return false   -- Stock behavior handles this case.
      end
      local loc = location
      if not loc then
         loc = radiant.entities.get_world_grid_location(entity)
      end
      if not loc then
         return false
      end
      local mob_shape = self._cached_mob_shapes[entity:get_id()]
      if not mob_shape then
         return false
      end
      if not cube_only then
         local mn, mx = mob_shape.min, mob_shape.max
         local x, z = loc.x, loc.z
         if mn.x == 0 and mn.z == 0 and mx.x == 1 and mx.z == 1 and type(x) == 'number' and type(z) == 'number'
            and x == floor(x) and z == floor(z) and x > -1e7 and x < 1e7 and z > -1e7 and z < 1e7 then
            _c.unit = _c.unit + 1
            return not _chunks[_key(floor((x + 1) * CHUNK_DIVISOR), floor((z + 1) * CHUNK_DIVISOR))], loc, mob_shape, mn, mx
         end
      end
      local cube = mob_shape:translated(loc)
      return not V168Gate._cube_hits(cube.min, cube.max)
   end
   V168Gate._probe = _probe

   -- Gate _is_swimming.
   local old_is_swimming = SS._is_swimming
   SS._is_swimming = function(self, entity, location)
      local loc, shape, mn, mx
      if _trusted then
         local ok, skip
         if v948 then
            ok, skip, loc, shape, mn, mx = pcall(_probe, self, entity, location, false)
         else
            local res = false
            ok, skip = pcall(function() res = _probe(self, entity, location, true) end)
            if ok then skip = res end
         end
         if not ok then
            _fail_index()
            RF.once('v168.swim_gate', skip)
         elseif skip then
            if _shadow then
               local real = old_is_swimming(self, entity, location)
               _c.would_skip = _c.would_skip + 1
               if real == true then
                  _c.false_skip = _c.false_skip + 1
                  _failed = true
                  _trusted = false
               end
               if real then
                  _c.stock_true = _c.stock_true + 1
               end
               return real
            end
            return false
         end
      end
      local real
      local query = V168Gate._query
      if query then
         real = query(self, entity, location, old_is_swimming, loc, shape, mn, mx)
      else
         real = old_is_swimming(self, entity, location)
      end
      if _shadow and real == true then
         _c.stock_true = _c.stock_true + 1
      end
      return real
   end

   local all_ok = true
   local okB, berr = pcall(function()
      for _, body in pairs(stonehearth.hydrology:get_water_bodies()) do
         local wc = body:get_component('stonehearth:water')
         if wc then
            if _attach(wc) ~= true then
               all_ok = false
            end
         end
      end
   end)
   if okB and all_ok and not _failed then
      _trusted = true
   else
      _fail_index()
      if not okB then
         RF.once('v168.bootstrap', berr)
      end
   end
end

function V168Gate.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v168gate'))
   if radiant.util.get_config('v168_fix', true) ~= true then
      log:always('PATCH v168_fix SKIPPED (kill switch mods.aoc.v168_fix=false)')
      return
   end
   _shadow = radiant.util.get_config('v168_shadow', false) == true
   NUMKEY = radiant.util.get_config('v1306_fix', true) ~= false
   local ok, err = pcall(_install)
   log:always('PATCH v168_fix %s%s',
      ok and ('INSTALLED (monotone chunk-superset gate' .. (_shadow and ', SHADOW' or '') .. ')') or 'SKIPPED',
      ok and '' or (' err=' .. tostring(err)))
   if not ok then
      return
   end
   V168Gate._active = true
   if V168Gate.v948 then
      log:always('PATCH v948_fix INSTALLED (swimming probes run one stable function; a unit column reads its one chunk key)')
   else
      log:always('PATCH v948_fix SKIPPED (kill switch mods.aoc.v948_fix=false)')
   end
   log:always('PATCH v1306_chunkkey %s', NUMKEY and 'INSTALLED (the swimming gate keys its chunk index by one number, no string.format per probe)'
      or 'SKIPPED (kill switch mods.aoc.v1306_fix=false)')

   if _shadow then
      local ticks = 0
      local done = false
      local interval = nil
      interval = radiant.set_realtime_interval('sperf v168gate shadow', 5000, function()
         if done then return end
         ticks = ticks + 1
         local sp = rawget(_G, 'aoc')
         local finished = sp and sp.benchmark_done == true
         if finished or ticks % 12 == 0 then
            log:always('V168GATE %s trusted=%s would_skip=%d skips=%d stock_true=%d false_skip=%d chunks=%d attach=%d detach=%d idxerr=%d',
               finished and 'FINAL' or 'SUMMARY', tostring(_trusted),
               _c.would_skip, _c.skips, _c.stock_true, _c.false_skip,
               _c.chunk_adds, _c.attach, _c.detach, _c.index_err)
         end
         if finished then
            done = true
            if interval then interval:destroy(); interval = nil end
         end
      end)
   end
end

-- V-845 seam (kept after every pinned span, V-408 pins set_region by line): the generation moves on every ingest (a
-- traced water region or transform change, an attach) and every detach, so a cache keyed on it never outlives a water
-- change; the query, when set, answers the calls the gate does not skip and receives the stock function as fallback.
V168Gate.generation = 0
V168Gate._query = nil
V168Gate._active = false
function V168Gate.set_query(fn) V168Gate._query = fn end
function V168Gate.is_active() return V168Gate._active == true end

return V168Gate
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 86238ff9
