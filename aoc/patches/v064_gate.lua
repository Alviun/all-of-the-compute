
local V064G = {}

local _installed = false
local _c = { gated_out = 0, kept = 0 }
V064G.counters = _c

local _count_on = false
local _log = nil          -- set by install; the one receipt row
local _receipt = false
V064G._cell_active = false

local function _get_class()
   local WSC = radiant.mods.require('stonehearth_ace.components.signals.wilderness_signal_component')
   assert(type(WSC) == 'table', 'WildernessSignalComponent saknas')
   return WSC
end

local function _get_util()
   local wu = radiant.mods.require('stonehearth_ace.lib.wilderness.wilderness_util')
   assert(type(wu) == 'table', 'wilderness_util saknas')
   return wu
end

local function _guard(fn, file, from, to, name)
   local d = debug.getinfo(fn, 'S')
   assert(d.short_src:find(file, 1, true)
      and d.linedefined == from and d.lastlinedefined == to,
      name .. ' moved/wrapped: ' .. tostring(d.short_src)
      .. '@' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
end

local function _is_kept(entity, wu)
   if entity:get_component('stonehearth_ace:wilderness') then
      return true
   end
   if entity:get_component('stonehearth:build2:structure') then
      return true   -- Negative contributor.
   end
   local catalog_data = wu.default_catalog_fn(entity:get_uri())
   if catalog_data == nil then
      return true   -- Unknown catalog entry; fail open to stock behavior.
   end
   if catalog_data.player_id == 'animals' or catalog_data.category == 'plants' then
      return true
   end
   return false
end
V064G._is_kept = _is_kept

local function _install(WSC, wu)
   assert(rawget(WSC, '_sperf_z13') == nil, 'z13 aktiv -- kor inte census och fix samtidigt')
   assert(radiant.util.get_config('z13_wilderness_gate', false) ~= true,
      'z13_wilderness_gate=true -- census-gaten maste vara av for fixen')

   _guard(WSC._add_entity, 'wilderness_signal_component', 146, 151, '_add_entity')
   _guard(wu.get_value_from_entity, 'wilderness_util', 11, 62, 'get_value_from_entity')
   _guard(wu.default_catalog_fn, 'wilderness_util', 7, 9, 'default_catalog_fn')

   -- V-1263: the mod list is asked for only with mods.aoc.v1263_fix=false. _is_kept mirrors the four conditions under
   -- which the pinned get_value_from_entity (:11-62) returns anything but 0, for an entity of any mod.
   local V211 = require 'patches.v211_leases'
   assert(type(V211._census_ok) == 'function' and type(V211.census_required) == 'function', 'V211._census_ok saknas')
   if V211.census_required() then
      local ok_census, unknown = V211._census_ok(radiant.resources.get_mod_list(), nil)
      assert(ok_census, 'okänd mod i stacken: ' .. tostring(unknown))
   end

   V064G._stock_add = WSC._add_entity

   WSC._add_entity = function(self, entity_id, entity)
      if not self._sv._wilderness_values[entity_id] then
         local okc, kept = pcall(_is_kept, entity, wu)
         if not okc then
            require('lib.runtime_fault').once('v064_fix.classify', kept)
         end
         if okc and kept == false then
            if _count_on then
               _c.gated_out = _c.gated_out + 1
            end
            -- V-1267: one bounded receipt at the first real gated entity (the cell's own entities do not spend it)
            if not _receipt and not V064G._cell_active and _log then
               _receipt = true
               _log:always('V064 DELIVERED #1 an entity that cannot count for a wilderness signal got no zero entry and no listener')
            end
            return false
         end
         if _count_on then
            _c.kept = _c.kept + 1
         end
         return self:_set_entity_value(entity) ~= 0
      end
      return false
   end
end

-- ==== Telemetry ==========================================================
local function _start_telemetry(log)
   local done = false
   local interval = nil
   interval = radiant.set_realtime_interval('v064g telemetry', 60000, function()
      if done then
         return
      end
      local sp = rawget(_G, 'aoc')
      local finished = sp and sp.benchmark_done == true
      log:always('V064GCOUNTERS %s gated_out=%d kept=%d',
         finished and 'FINAL' or 'SUMMARY', _c.gated_out, _c.kept)
      if finished then
         done = true
         if interval then
            interval:destroy()
            interval = nil
         end
      end
   end)
end

-- ==== Cell ================================================================
local function _find_catalog_uris()
   local catalog = stonehearth.catalog:get_catalog()
   local animal, plant, other = nil, nil, nil
   for uri, data in pairs(catalog) do
      if animal == nil and data.player_id == 'animals' then
         animal = uri
      end
      if plant == nil and data.category == 'plants' then
         plant = uri
      end
      if other == nil and data.player_id ~= 'animals' and data.category ~= nil
         and data.category ~= 'plants' then
         other = uri
      end
      if animal and plant and other then
         break
      end
   end
   return animal, plant, other
end

local function _mk_entity(uri, comps)
   return {
      get_id = function() return 4711 end,
      get_uri = function() return uri end,
      get_component = function(_, name)
         return comps and comps[name] or nil
      end,
      is_valid = function() return true end,
   }
end

local function _mk_wsc(WSC, listeners)
   local f = setmetatable({
      _sv = { _wilderness_values = {}, wilderness_value = 0, signal_region = nil },
      _wild_listeners = {},
   }, { __index = WSC })
   f._create_wild_listener = function(self, entity_id, entity)
      listeners.n = listeners.n + 1
   end
   f._remove_wild_listener = function(self, entity_id)
      listeners.n = listeners.n - 1
   end
   return f
end

local function _run_cell(k)
   local WSC = _get_class()
   local wu = _get_util()
   local stock = V064G._stock_add
   if not stock then
      return
   end
   local animal_uri, plant_uri, other_uri = _find_catalog_uris()

   local function run_both(entity)
      local lP = { n = 0 }
      local fP = _mk_wsc(WSC, lP)
      local okP, rP = pcall(function() return fP:_add_entity(4711, entity) end)
      local lS = { n = 0 }
      local fS = _mk_wsc(WSC, lS)
      fS._add_entity = stock
      local okS, rS = pcall(function() return fS:_add_entity(4711, entity) end)
      return { okP = okP, rP = rP, vP = fP._sv._wilderness_values[4711],
               aggP = fP._sv.wilderness_value, lP = lP.n, fP = fP,
               okS = okS, rS = rS, vS = fS._sv._wilderness_values[4711],
               aggS = fS._sv.wilderness_value, lS = lS.n, fS = fS }
   end

   local r1 = run_both(_mk_entity(other_uri))
   k.gate_zero = (other_uri ~= nil and r1.okP and r1.okS
      and r1.rP == false and r1.rS == false
      and r1.vP == nil and r1.vS == 0
      and r1.lP == 0 and r1.lS == 1
      and r1.aggP == r1.aggS) and 1 or 0

   local ok2 = true
   for _, val in ipairs({ 0, 5 }) do
      local comp = { ['stonehearth_ace:wilderness'] = {
         get_wilderness_value = function() return val end } }
      local r = run_both(_mk_entity('aoc:cell:wilderness', comp))
      if not (r.okP and r.okS and r.rP == r.rS and r.vP == r.vS
         and r.lP == 1 and r.lS == 1 and r.aggP == r.aggS
         and r.vP == val and r.rP == (val ~= 0)) then
         ok2 = false
      end
   end
   k.wilderness_kept = ok2 and 1 or 0

   local ok3 = true
   local b2 = { ['stonehearth:build2:structure'] = {} }
   for _, e in ipairs({ _mk_entity('aoc:cell:building', b2),
                        animal_uri and _mk_entity(animal_uri) or nil,
                        plant_uri and _mk_entity(plant_uri) or nil }) do
      local r = run_both(e)
      if not (r.okP and r.okS and r.rP == r.rS and r.vP == r.vS
         and r.lP == r.lS and r.aggP == r.aggS) then
         ok3 = false
      end
   end
   k.contributors_kept = (ok3 and animal_uri ~= nil and plant_uri ~= nil) and 1 or 0

   local r4 = run_both(_mk_entity('aoc:cell:not:in:catalog'))
   k.nil_catalog_stock = (r4.okP and r4.okS and r4.rP == false and r4.rS == false
      and r4.vP == 0 and r4.vS == 0 and r4.lP == 1 and r4.lS == 1) and 1 or 0

   local bomb = { get_id = function() return 4711 end,
                  get_uri = function() return 'x' end,
                  get_component = function() error('cellbomb') end }
   local r5 = run_both(bomb)
   k.error_parity = (r5.okP == false and r5.okS == false) and 1 or 0

   local r6 = run_both(_mk_entity(other_uri))
   local dupP = r6.fP:_add_entity(4711, _mk_entity(other_uri))
   local dupS = stock(r6.fS, 4711, _mk_entity(other_uri))
   local remP = r6.fP:_remove_entity(4711)
   local remS = r6.fS:_remove_entity(4711)
   k.dup_remove = (dupP == false and dupS == false
      and remP == false and remS == false
      and r6.fP._sv.wilderness_value == r6.fS._sv.wilderness_value
      and r6.fS._sv._wilderness_values[4711] == nil) and 1 or 0

   local comp5 = { ['stonehearth_ace:wilderness'] = {
      get_wilderness_value = function() return 5 end } }
   local eD = _mk_entity('aoc:cell:wilderness', comp5)
   local lD = { n = 0 }
   local fD = _mk_wsc(WSC, lD)
   fD._add_entity = function() return false end   -- Fault injection: reject every entity.
   local okD, rD = pcall(function() return fD:_add_entity(4711, eD) end)
   local lS2 = { n = 0 }
   local fS2 = _mk_wsc(WSC, lS2)
   fS2._add_entity = stock
   local okS2, rS2 = pcall(function() return fS2:_add_entity(4711, eD) end)
   local defect_parity = okD and okS2 and rD == rS2
      and fD._sv._wilderness_values[4711] == fS2._sv._wilderness_values[4711]
      and lD.n == lS2.n
      and fD._sv.wilderness_value == fS2._sv.wilderness_value
   k.control_seen = (not defect_parity) and 1 or 0
end

function V064G.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v064g'))
   if rawget(_G, 'stonehearth_ace') == nil then
      log:always('PATCH v064_fix SKIPPED (ACE absent)')
      return
   end

   -- Modstack guard as a PLANNED skip (fail-closed by design; the
   -- assert form read as an unplanned error when player content mods
   -- joined the stack, field 2026-08-22).
   do
      -- Plain require: the sandboxed require resolves module names via
      -- the CALLING frame, so pcall(require, ...) returns nil (field
      -- crash 2026-08-22 at :264).
      local V211 = require 'patches.v211_leases'
      if V211 and type(V211._census_ok) == 'function' and type(V211.census_required) == 'function' and V211.census_required() then
         local okC, unknown = V211._census_ok(radiant.resources.get_mod_list(), nil)
         if not okC then
            log:always('PATCH v064_fix SKIPPED (modstack-guard, fail-closed by design: %s)', tostring(unknown))
            return
         end
      end
   end

   if radiant.util.get_config('v064_fix', true) == true then
      _log = log
      local ok, err = pcall(function()
         _install(_get_class(), _get_util())
      end)
      log:always('PATCH v064_fix %s%s',
         ok and 'INSTALLED (structural zero gate, hardened)' or 'SKIPPED',
         ok and '' or (' err=' .. tostring(err)))
      if ok then
         local tele = radiant.util.get_config('v064_telemetry', false) == true
         _count_on = tele or require('lib.telemetry_gate').enabled()
         -- read by cells through the telemetry counter stream (published only in telemetry sessions)
         pcall(function() require('lib.perf_counters').register('v064g', _c) end)
         if tele then
            _start_telemetry(log)
         end
      end
   else
      log:always('PATCH v064_fix SKIPPED (kill switch)')
   end

   if radiant.util.get_config('v064_cell', false) == true then
      local nonce = tostring(radiant.util.get_config('v064_nonce', 'none'))
      radiant.set_realtime_timer('v064g cell start', 25000, function()
         local k = { gate_zero = -1, wilderness_kept = -1, contributors_kept = -1,
                     nil_catalog_stock = -1, error_parity = -1, dup_remove = -1,
                     control_seen = -1, err = 0 }
         V064G._cell_active = true
         local okc, errc = pcall(_run_cell, k)
         V064G._cell_active = false
         if not okc then
            k.err = k.err + 1
            log:always('V064GCELL korfel: %s', tostring(errc))
         end
         log:always('V064GCELL RESULT nonce=%s schema=2 gate_zero=%d wilderness_kept=%d contributors_kept=%d nil_catalog_stock=%d error_parity=%d dup_remove=%d control_seen=%d err=%d',
            nonce, k.gate_zero, k.wilderness_kept, k.contributors_kept,
            k.nil_catalog_stock, k.error_parity, k.dup_remove, k.control_seen, k.err)
      end)
   end
end

return V064G
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 29bd16dd
