--[[
   Two bugs players reported on Steam (Codex G-1349, CR-620; server, with ACE; one kill switch each, default on;
   MPGate.latched_for first). Narrow wrappers, no body replica.

   V-1343 (v1343_fix): a terrain edit that removes a water body's whole top layer. ACE's
   AceWaterComponent:_remove_from_region_impl (ace_water_component.lua 489-538) then lowers _top_layer_index but leaves
   _sv.height above it, and the next stock _normalize (water_component.lua 546, assert height <= index + 1) raises from
   ACE's evaporation. After the body returns, a height above index + 1 is set to index + 1 (the lower layer full, as
   _normalize expects). Nothing the body calls after the lowering reads the height (_update_wetting_layer,
   _update_destination, _move_to_new_origin, the channel manager's region update). V-408's writer wrapper (default
   off) may sit in the slot: it calls ACE's body, so this wrapper goes around it.
   Addendum (V-1638, 2026-12-21): a town saved before 0.98.1 can hold that state; the next terrain edit beside the
   water then stops at :546 (a 1.0.0.2 report 56 s after the load of a 112-day town). ACE's restore
   (ace_water_component.lua 12-19) is wrapped too: a saved height above index + 1 is set to index + 1 before the
   body runs, the same rule.

   V-1345 (v1345_fix): StorageComponent:_filter_item (storage_component.lua 533-539) puts a rejected item in
   _filtered_items under item:get_id(); for an entity no longer valid the inventory's predicate rejects it and get_id
   raises. In set_filter that happens after both derived tables were cleared, so the filter change stops halfway (no
   AI reconsideration, no change events; reported with release 949 when unchecking Wealth). An item that is no longer
   valid is now left out of both tables; valid items are filtered as before.
]]
local MPGate = require 'lib.mp_gate'
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1343'))

local V = {}
local _installed = false
local _c = { removals = 0, heights_clamped = 0, saved_clamped = 0, filtered = 0, dead_skipped = 0, delivered_v1343 = 0, delivered_v1345 = 0 }
V.counters = _c
V._cell_active = false
V.on = {}
V.orig = {}

local function _receipt(key, msg)
   if V._cell_active or _c['delivered_' .. key] ~= 0 then return end
   _c['delivered_' .. key] = 1
   pcall(function() log:always('%s DELIVERED #1 %s', key:upper(), msg) end)
end
local function _pin(fn, file, first, last)
   local info = type(fn) == 'function' and debug.getinfo(fn, 'S') or nil
   if not info then return false, 'not a function' end
   local src = tostring(info.short_src or ''):lower():gsub('\\', '/')
   if not src:find(file, 1, true) or info.linedefined ~= first or info.lastlinedefined ~= last then
      return false, src .. ':' .. tostring(info.linedefined) .. '-' .. tostring(info.lastlinedefined)
   end
   return true
end

local function _wrap_remove(orig)
   return function(self, ...)
      local a, b = orig(self, ...)
      if not MPGate.latched_for('v1343_fix') then
         _c.removals = _c.removals + 1
         local sv = self._sv
         local h, i = sv.height, sv._top_layer_index
         if type(h) == 'number' and type(i) == 'number' and h > i + 1 then
            sv.height = i + 1
            _c.heights_clamped = _c.heights_clamped + 1
            _receipt('v1343', 'a water body whose whole top layer was removed got its height lowered with the layer')
         end
      end
      return a, b
   end
end

-- V-1638: the state a pre-0.98.1 removal left in a save, lowered before ACE's restore reads the layers
local function _wrap_restore(orig)
   return function(self, ...)
      if not MPGate.latched_for('v1343_fix') then
         local sv = self._sv
         local h, i = sv and sv.height, sv and sv._top_layer_index
         if type(h) == 'number' and type(i) == 'number' and h > i + 1 then
            sv.height = i + 1
            _c.saved_clamped = _c.saved_clamped + 1
            pcall(function() self.__saved_variables:mark_changed() end)
            _receipt('v1343', 'a saved water body whose level stood above its top layer got its height lowered to that layer on load')
         end
      end
      return orig(self, ...)
   end
end
V._wrap_restore = _wrap_restore

local function _wrap_filter(orig)
   return function(self, item, ...)
      if not MPGate.latched_for('v1345_fix') and item ~= nil then
         _c.filtered = _c.filtered + 1
         local ok, valid = pcall(item.is_valid, item)
         if ok and valid == false then
            _c.dead_skipped = _c.dead_skipped + 1
            _receipt('v1345', 'a storage filter change skipped an item that no longer exists instead of stopping halfway')
            return
         end
      end
      return orig(self, item, ...)
   end
end

local TEXT = {
   v1343_fix = 'a water body whose whole top layer is removed by a terrain edit, or that was saved that way, gets its height lowered with the layer',
   v1345_fix = 'a storage filter change skips an item that no longer exists instead of stopping halfway',
}

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   local keys = { 'v1343_fix', 'v1345_fix' }
   if radiant.util.get_config('patches_enabled', true) == false then
      for _, k in ipairs(keys) do log:always('PATCH %s SKIPPED (patches disabled -- baseline mode)', k) end
      return
   end
   local err = {}
   local want = {}
   for _, k in ipairs(keys) do want[k] = radiant.util.get_config(k, true) ~= false end
   if want.v1343_fix then
      local ok, why = pcall(function()
         local WC = radiant.mods.require('stonehearth.components.water.water_component')
         assert(type(WC) == 'table', 'WaterComponent class missing')
         local f = rawget(WC, '_remove_from_region_impl')
         if rawget(WC, '_aoc_v408') ~= true then
            local okp, got = _pin(f, 'ace_water_component.lua', 489, 538)
            assert(okp, '_remove_from_region_impl is not ACE\'s 489-538 (read ' .. tostring(got) .. ')')
         end
         assert(type(f) == 'function', '_remove_from_region_impl missing')
         local r = rawget(WC, 'restore')
         local okr, gotr = _pin(r, 'ace_water_component.lua', 12, 19)
         assert(okr, 'restore is not ACE\'s 12-19 (read ' .. tostring(gotr) .. ')')
         V.orig.remove = f
         V.orig.restore = r
         WC._remove_from_region_impl = _wrap_remove(f)
         WC.restore = _wrap_restore(r)
      end)
      if not ok then err.v1343_fix = tostring(why) else V.on.v1343_fix = true end
   end
   if want.v1345_fix then
      local ok, why = pcall(function()
         local SC = radiant.mods.require('stonehearth.components.storage.storage_component')
         assert(type(SC) == 'table', 'StorageComponent class missing')
         local f = rawget(SC, '_filter_item')
         local okp, got = _pin(f, 'storage_component.lua', 533, 539)
         assert(okp, '_filter_item is not the game\'s 533-539 (read ' .. tostring(got) .. ')')
         V.orig.filter = f
         SC._filter_item = _wrap_filter(f)
      end)
      if not ok then err.v1345_fix = tostring(why) else V.on.v1345_fix = true end
   end
   for _, k in ipairs(keys) do
      if not want[k] then
         log:always('PATCH %s SKIPPED (kill switch mods.aoc.%s=false)', k, k)
      elseif err[k] then
         log:always('PATCH %s SKIPPED err=%s', k, err[k])
      else
         log:always('PATCH %s INSTALLED (%s)', k, TEXT[k])
      end
   end
   pcall(function() require('lib.perf_counters').register('v1343', _c) end)
end

function V.state()
   local o = {}
   for k, v in pairs(_c) do o[k] = v end
   for k, v in pairs(V.on) do o['on_' .. k] = v and 1 or 0 end
   return o
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file dab973b8
