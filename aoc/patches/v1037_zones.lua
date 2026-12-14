--[[
   V-1037 The wilderness heatmap values an entity that lies inside its sampling cube without the region intersection
   (gate v1037_fix, default on; kill switch mods.aoc.v1037_fix=false; client-local, so no MP gate; with ACE only).

   ACE's wilderness heatmap (services/client/heatmap/data/wilderness_heatmap.lua:56-58) values every sampled entity
   through wilderness_util.get_value_from_entity (lib/wilderness/wilderness_util.lua:11-62), which scales the value by
   the share of the entity's region inside the sampling region with a native intersection (:49-58), also when the whole
   region lies inside the sampling cube. The engine clips each piece of a region per axis and keeps the pieces in order,
   so a contained region comes back unchanged and value * intersection:get_area() / region:get_area() equals
   value * region:get_area() / region:get_area() (CR-346: 218 of 533 live samples contained, all equal).

   Fix: the heatmap's own settings object for the builtin wilderness map (what HeatmapService._import_settings,
   heatmap_service.lua:37-60, hands to show) gets a private valuation: a replica of :11-62 that skips the intersection
   only when the sampling region is a single cube (get_num_rects() == 1; a region with holes keeps stock's path) and the
   entity's non-empty region lies inside its bounds, with stock's order of multiplication and division. Partial,
   outside, empty and multi-cube cases run stock's intersection. The shared wilderness_util is not changed (R-064 pins
   it on the server), and R-137's sampling and highlight wrappers are untouched (its shared sampling region is one cube).

   Cell (gate v1037_cell, default off; tools/cells/batch2_fields.ps1): traffic is booked as cell traffic, every sample
   is also valued by the original valuation of the same settings object (the stock heat value and the shared
   get_value_from_entity) on the same entity and sampling region and compared (raw value and heat value, NaN-aware),
   and every 2 s in which a settings object was handed out or samples were valued one V1037CELL row reports the
   counters (at most 40 rows).
]]

local V1037 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1037'))
local _installed = false
local _c = { imports = 0, adopted = 0, valued = 0, contained = 0, intersected = 0, faults = 0, delivered = 0,
             compared = 0, compared_contained = 0, diff = 0, compare_faults = 0 }
V1037.counters = _c
V1037._cell_active = false
local CELL_ROWS = 40
local _first_diff = nil

-- { source suffix, linedefined, lastlinedefined, compiled-body hash (thought_icon_guard.body_hash, x64) }
local PINS = {
   get_value_from_entity = { 'stonehearth_ace/lib/wilderness/wilderness_util.lua', 11, 62, '0a514d5d:1437' },
   fn_get_entity_heat_value = { 'stonehearth_ace/services/client/heatmap/data/wilderness_heatmap.lua', 56, 58, '199fdbd6:335' },
   _import_settings = { 'stonehearth_ace/services/client/heatmap/heatmap_service.lua', 37, 60, '0d57948c:562' },
}
V1037.PINS = PINS
-- keys.json names the file as file(wilderness_heatmap.lua); the game's JSON loader hands it out resolved
-- ('/stonehearth_ace/services/client/heatmap/data/wilderness_heatmap.lua', as V-655 reads catalog icons)
local SETTINGS_RAW, SETTINGS_PATH = 'file(wilderness_heatmap.lua)', 'stonehearth_ace/services/client/heatmap/data/wilderness_heatmap.lua'
local SETTINGS_NAME = 'wilderness_heatmap'
local function _is_settings_file(f)
   if type(f) ~= 'string' then return false end
   if f == SETTINGS_RAW then return true end
   local n = f:gsub('\\', '/'):lower()
   return #n >= #SETTINGS_PATH and n:sub(-#SETTINGS_PATH) == SETTINGS_PATH
         and (#n == #SETTINGS_PATH or n:sub(-#SETTINGS_PATH - 1, -#SETTINGS_PATH - 1) == '/')
end
V1037._is_settings_file = _is_settings_file

local function _pinned(fn, pin, body_hash)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   local h = body_hash and body_hash(fn)
   if src:sub(-#pin[1]) == pin[1] and d.linedefined == pin[2] and d.lastlinedefined == pin[3] and h == pin[4] then
      return true
   end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(h)
end
V1037._pinned = _pinned

-- the sampling region is one cube and the entity's non-empty region lies inside it
local function _contained(region, sampling_region)
   if sampling_region:get_num_rects() ~= 1 or region:empty() then return false end
   local c, b = sampling_region:get_bounds(), region:get_bounds()
   return b.min.x >= c.min.x and b.min.y >= c.min.y and b.min.z >= c.min.z
      and b.max.x <= c.max.x and b.max.y <= c.max.y and b.max.z <= c.max.z
end
V1037._contained = _contained

-- wilderness_util.lua:11-62; the module's own helpers are read from it at call time, as stock does
function V1037.value(W, entity, sampling_region)
   local value = 0
   local region = nil
   local component = entity:get_component('stonehearth_ace:wilderness')

   if component then
      value = component.get_wilderness_value and component:get_wilderness_value() or component:get_data().wilderness_value
   else
      component = entity:get_component('stonehearth:build2:structure')
      if component then
         region = W._get_region(entity)
         if region then
            value = -2 * region:get_area()
         else
            value = -10
         end
      else
         local catalog_fn = W.default_catalog_fn
         local catalog_data = catalog_fn(entity:get_uri())
         if catalog_data then
            if catalog_data.player_id == 'animals' then
               value = 5
            elseif catalog_data.category == 'plants' then
               region = W._get_region(entity)
               if region then
                  value = region:get_area()
               else
                  value = 1
               end
            end
         end
      end
   end

   if sampling_region and value ~= 0 then
      region = region or W._get_region(entity)
      if region then
         local ok, inside = pcall(_contained, region, sampling_region)
         if ok and inside then
            -- a contained region is its own intersection with the cube
            value = value * region:get_area() / region:get_area()
            _c.contained = _c.contained + 1
            if _c.delivered == 0 and not V1037._cell_active then
               _c.delivered = 1
               pcall(function() log:always('V1037 DELIVERED #1 a wilderness heatmap sample inside its sampling cube was valued without the region intersection') end)
            end
         else
            if not ok then _c.faults = _c.faults + 1 end
            local intersection = region:intersect_region(sampling_region)
            _c.intersected = _c.intersected + 1
            if intersection:empty() then
               value = 0
            else
               value = value * intersection:get_area() / region:get_area()
            end
         end
      end
   end

   return value
end

-- the settings object is ACE's builtin wilderness map with its pinned valuation; else false and why
local function _is_builtin(service, key, s, body_hash)
   local kd = type(service._heatmap_keys) == 'table' and service._heatmap_keys[key]
   if not (type(kd) == 'table' and _is_settings_file(kd.settings_file)) then
      return false, 'key ' .. tostring(key) .. ' settings_file=' .. tostring(type(kd) == 'table' and kd.settings_file)
   end
   if not (type(s) == 'table' and s.name == SETTINGS_NAME and type(service._heatmaps) == 'table'
         and rawequal(service._heatmaps[key], s)) then
      return false, 'key ' .. tostring(key) .. ' is not the service\'s own ' .. SETTINGS_NAME .. ' object'
   end
   return _pinned(rawget(s, 'fn_get_entity_heat_value'), PINS.fn_get_entity_heat_value, body_hash)
end

function V1037._install(HS, W, body_hash)
   assert(type(HS) == 'table' and type(W) == 'table', 'classes missing')
   assert(rawget(HS, '_aoc_v1037') == nil, 'already patched')
   local orig = rawget(HS, '_import_settings')
   local ok, why = _pinned(orig, PINS._import_settings, body_hash)
   assert(ok, '_import_settings is not the pinned ACE body: ' .. tostring(why))
   ok, why = _pinned(W.get_value_from_entity, PINS.get_value_from_entity, body_hash)
   assert(ok, 'get_value_from_entity is not the pinned ACE body: ' .. tostring(why))
   local seen = setmetatable({}, { __mode = 'k' })
   local origs = setmetatable({}, { __mode = 'k' })   -- settings object -> its original fn_get_entity_heat_value
   local function heat_value(self, entity, sampling_region)
      _c.valued = _c.valued + 1
      local k0 = _c.contained
      local raw = V1037.value(W, entity, sampling_region)
      local heat = 0.01 * radiant.math.round(100 * raw)
      if V1037._cell_active then
         V1037._compare(W, origs[self], self, entity, sampling_region, raw, heat, _c.contained > k0)
      end
      return heat
   end
   V1037._heat_value = heat_value
   rawset(HS, '_aoc_v1037', true)
   rawset(HS, '_import_settings', function(self, key, settings_key)
      local s = orig(self, key, settings_key)
      _c.imports = _c.imports + 1
      if type(s) == 'table' and not seen[s] then
         seen[s] = true
         local okp, builtin, why2 = pcall(_is_builtin, self, key, s, body_hash)
         if okp and builtin then
            origs[s] = rawget(s, 'fn_get_entity_heat_value')
            rawset(s, 'fn_get_entity_heat_value', heat_value)
            _c.adopted = _c.adopted + 1
            if V1037._cell_active then
               pcall(function() log:always('V1037CELL adopted key=%s imports=%d', tostring(key), _c.imports) end)
            end
         elseif okp and why2 and s.name == SETTINGS_NAME then
            pcall(function() log:always('PATCH v1037_fix the wilderness map is not ACE\'s builtin one (%s); left alone', tostring(why2)) end)
         elseif not okp then
            _c.faults = _c.faults + 1
         end
      end
      return s
   end)
end

local function _same(a, b) return a == b or (a ~= a and b ~= b) end

-- cell only: the original valuation of the same sample, compared with the private one
function V1037._compare(W, orig, settings, entity, sampling_region, raw, heat, shortcut)
   local ok, stock_raw, stock_heat = pcall(function()
      assert(type(orig) == 'function', 'no original valuation for these settings')
      return W.get_value_from_entity(entity, sampling_region), orig(settings, entity, sampling_region)
   end)
   if not ok then
      _c.compare_faults = _c.compare_faults + 1
      return
   end
   _c.compared = _c.compared + 1
   if shortcut then _c.compared_contained = _c.compared_contained + 1 end
   if not (_same(raw, stock_raw) and _same(heat, stock_heat)) then
      _c.diff = _c.diff + 1
      if not _first_diff then
         local oku, uri = pcall(function() return entity:get_uri() end)
         _first_diff = string.format('%s:raw=%.17g/%.17g:heat=%.17g/%.17g', oku and tostring(uri) or '?', raw, tonumber(stock_raw) or -1,
            heat, tonumber(stock_heat) or -1)
      end
   end
end

function V1037.cell_row(k)
   return string.format('V1037CELL n=%d imports=%d adopted=%d valued=%d contained=%d intersected=%d faults=%d compared=%d compared_contained=%d diff=%d compare_faults=%d first_diff=%s',
      k, _c.imports, _c.adopted, _c.valued, _c.contained, _c.intersected, _c.faults, _c.compared, _c.compared_contained, _c.diff,
      _c.compare_faults, tostring(_first_diff or 'none'))
end

function V1037._arm_cell()
   V1037._cell_active = true
   local function mark() return _c.imports .. '/' .. _c.adopted .. '/' .. _c.valued end
   local rows, last = 0, mark()
   local interval
   interval = radiant.set_realtime_interval('aoc v1037 cell', 2000, function()
      if mark() == last or rows >= CELL_ROWS then return end
      last = mark()
      rows = rows + 1
      log:always('%s', V1037.cell_row(rows))
      if rows >= CELL_ROWS and interval then
         interval:destroy()
         interval = nil
      end
   end)
   log:always('V1037CELL armed adopted=%d valued=%d', _c.adopted, _c.valued)
end

function V1037.install(ctx)
   if _installed or ctx ~= 'client' then return end
   _installed = true
   if radiant.util.get_config('v1037_fix', true) == false then
      log:always('PATCH v1037_fix SKIPPED (kill switch mods.aoc.v1037_fix=false)')
      return
   end
   local ok, err = pcall(function()
      V1037._install(radiant.mods.require('stonehearth_ace.services.client.heatmap.heatmap_service'),
         radiant.mods.require('stonehearth_ace.lib.wilderness.wilderness_util'),
         require('patches.thought_icon_guard').body_hash)
   end)
   if ok then pcall(function() require('lib.perf_counters').register('v1037', _c) end) end
   log:always('PATCH v1037_fix %s', ok and 'INSTALLED (the wilderness heatmap values a sample inside its cube without the region intersection)'
      or ('SKIPPED err=' .. tostring(err)))
   if ok and radiant.util.get_config('v1037_cell', false) == true then
      local okc, errc = pcall(V1037._arm_cell)
      if not okc then log:always('V1037CELL FAIL arm err=%s', tostring(errc)) end
   end
end

return V1037
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 8e513b54
