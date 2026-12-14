
local V321 = {}

local _installed = false
local _telemetry_on = false   -- G-311: the reduction counter is gated by telemetry.
local _c = { calls = 0, desire_probes = 0, stock_iters_avoided = 0,
             stock_fallbacks = 0 }
V321.counters = _c

local function _get_class()
   local DT = radiant.mods.require('stonehearth.services.server.inventory.desires_tracker')
   assert(type(DT) == 'table', 'DesiresTracker saknas')
   return DT
end

local function _install(DT)
   local d = debug.getinfo(DT.get_needed_item_or_resource_count, 'S')
   assert(d.source:find('desires_tracker', 1, true)
      and d.linedefined == 124 and d.lastlinedefined == 139,
      'get_needed_item_or_resource_count moved/wrapped: ' .. tostring(d.source)
      .. '@' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   assert(type(DT.get_needed_item_count) == 'function'
      and type(DT.get_needed_material_count) == 'function', 'metodform saknas')
   assert(rawget(DT, '_sperf_v321') == nil, 'already patched')
   DT._sperf_v321 = true
   V321._stock = DT.get_needed_item_or_resource_count

   DT.get_needed_item_or_resource_count = function(self, item_uri)
      local count = self:get_needed_item_count(item_uri)

      local catalog = stonehearth.catalog:get_catalog_data(item_uri)
      if catalog and catalog.materials then
         local material = stonehearth.catalog:get_material_object(catalog.materials)
         local subsets = material and rawget(material, 'material_subsets')
         if type(subsets) ~= 'table' or type(self._material_desires) ~= 'table' then
            -- G-312: fix-only mode is silent, including counters.
            if _telemetry_on then
               _c.stock_fallbacks = _c.stock_fallbacks + 1
            end
            return V321._stock(self, item_uri)
         end
         if _telemetry_on then
            _c.calls = _c.calls + 1
         end
         local probes = 0
         for material_id in pairs(self._material_desires) do
            probes = probes + 1
            if subsets[material_id] then
               local material_count = self:get_needed_material_count(material_id)
               if material_count > count then
                  count = material_count
               end
            end
         end
         if _telemetry_on then
            _c.desire_probes = _c.desire_probes + probes
         end
         if _telemetry_on and type(material.get_num_subparts) == 'function' then
            -- V301-EXEMPT: Failures are reported through the owning result channel.
            local okN, nsub = pcall(material.get_num_subparts, material)
            if okN and type(nsub) == 'number' and nsub > probes then
               _c.stock_iters_avoided = _c.stock_iters_avoided + (nsub - probes)
            end
         end
      end

      return count
   end
end

-- ==== V-1009: the need score stops counting at its cap ====================
-- Stock get_item_or_resource_need_score (desires_tracker.lua:151-154) is min(MAX_RELEVANT_COUNT, count) /
-- MAX_RELEVANT_COUNT over the exact count above, and only the harvest raters read it (stock and ACE
-- harvest_resource_node and harvest_renewable_resource, ACE harvest_herbalist_planter). A count at or above the cap
-- gives exactly 1 whatever the remaining material desires say. The score therefore runs R-321's count with two early
-- returns: the item count at or above the cap (after R-321's material shape check, so its stock fallback and that
-- fallback's errors are kept) and the first material count at or above it; otherwise the same expression.
-- get_needed_item_or_resource_count stays exact and untouched. Gate v1009_fix, default on; kill switch
-- mods.aoc.v1009_fix=false keeps the stock score body.
-- The game VM has no debug.getupvalue, so the cap is not read from the stock body: the pinned body is asked for the
-- scores of 0, 1, cap - 1, cap and cap + 1 at install and must answer as min(cap, n) / cap does for SCORE_CAP.
-- Per call the score stands down to the stock body when the session is latched multiplayer, when telemetry counts
-- R-321's probes, or when the instance resolves one of the three count methods to anything but R-321's wrapper and
-- the two pinned stock bodies: only for those are the skipped calls known to be reads without effects. A count the
-- early return skips can no longer raise its own error.
local MPGate = require 'lib.mp_gate'

local _s = { asked = 0, item_capped = 0, material_capped = 0, full = 0, stood_down = 0, mp = 0 }
V321.counters_v1009 = _s
V321.SCORE_CAP = 40   -- MAX_RELEVANT_COUNT, desires_tracker.lua:5
local DT_FILE = 'stonehearth/services/server/inventory/desires_tracker.lua'
V321.PIN_SCORE = { DT_FILE, 151, 154, '37771324:297' }
V321.PIN_ITEM_COUNT = { DT_FILE, 96, 104, '7f83150d:559' }
V321.PIN_MATERIAL_COUNT = { DT_FILE, 107, 122, '9a4c29d7:864' }
V321._deps = {
   body_hash = function(fn) return require('patches.thought_icon_guard').body_hash(fn) end,
}

local function _source(fn)
   return (tostring(debug.getinfo(fn, 'S').source or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower())
end

local function _pinned(fn, pin)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = _source(fn)
   local h = V321._deps.body_hash(fn)
   if src:sub(-#pin[1]) == pin[1] and d.linedefined == pin[2] and d.lastlinedefined == pin[3] and h == pin[4] then return true end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(h)
end

-- prev: the pinned stock score; count_fn: R-321's wrapper; item_fn, material_fn: the pinned stock counts
function V321._score(prev, count_fn, item_fn, material_fn, cap)
   return function(self, item_uri)
      if MPGate.latched() then
         _s.mp = _s.mp + 1
         return prev(self, item_uri)
      end
      if _telemetry_on or self.get_needed_item_or_resource_count ~= count_fn
         or self.get_needed_item_count ~= item_fn or self.get_needed_material_count ~= material_fn then
         _s.stood_down = _s.stood_down + 1
         return prev(self, item_uri)
      end
      _s.asked = _s.asked + 1
      local count = self:get_needed_item_count(item_uri)

      local catalog = stonehearth.catalog:get_catalog_data(item_uri)
      if catalog and catalog.materials then
         local material = stonehearth.catalog:get_material_object(catalog.materials)
         local subsets = material and rawget(material, 'material_subsets')
         if type(subsets) ~= 'table' or type(self._material_desires) ~= 'table' then
            count = V321._stock(self, item_uri)
         elseif count >= cap then
            _s.item_capped = _s.item_capped + 1
            return 1
         else
            for material_id in pairs(self._material_desires) do
               if subsets[material_id] then
                  local material_count = self:get_needed_material_count(material_id)
                  if material_count > count then
                     count = material_count
                     if count >= cap then
                        _s.material_capped = _s.material_capped + 1
                        return 1
                     end
                  end
               end
            end
         end
      end

      _s.full = _s.full + 1
      return math.min(cap, count) / cap
   end
end

function V321._install_score(DT)
   assert(type(DT) == 'table' and rawget(DT, '_aoc_v1009') == nil, 'class missing or already patched')
   local cap = V321.SCORE_CAP
   assert(type(cap) == 'number' and cap >= 2 and cap < math.huge and cap == math.floor(cap), 'SCORE_CAP')
   local prev = DT.get_item_or_resource_need_score
   local ok, why = _pinned(prev, V321.PIN_SCORE)
   assert(ok, 'get_item_or_resource_need_score is not the pinned stock body: ' .. tostring(why))
   local item_fn, material_fn = DT.get_needed_item_count, DT.get_needed_material_count
   ok, why = _pinned(item_fn, V321.PIN_ITEM_COUNT)
   assert(ok, 'get_needed_item_count is not the pinned stock body: ' .. tostring(why))
   ok, why = _pinned(material_fn, V321.PIN_MATERIAL_COUNT)
   assert(ok, 'get_needed_material_count is not the pinned stock body: ' .. tostring(why))
   local count_fn = DT.get_needed_item_or_resource_count
   assert(rawget(DT, '_sperf_v321') == true and type(V321._stock) == 'function' and type(count_fn) == 'function'
      and count_fn ~= V321._stock and _source(count_fn):find('patches/v321_desires', 1, true) ~= nil,
      'R-321 does not own get_needed_item_or_resource_count')
   -- the pinned body's cap, asked for instead of read (see above)
   for _, n in ipairs({ 0, 1, cap - 1, cap, cap + 1 }) do
      local got = prev({ get_needed_item_or_resource_count = function() return n end }, 'aoc:v1009_probe')
      assert(got == math.min(cap, n) / cap, 'the stock score of ' .. n .. ' is ' .. tostring(got) .. ', not that of cap ' .. cap)
   end
   DT._aoc_v1009 = true
   DT.get_item_or_resource_need_score = V321._score(prev, count_fn, item_fn, material_fn, cap)
   return cap
end

-- DT: the class R-321 just patched, or nil with the reason it did not (no reason: its kill switch)
function V321._install_v1009(log, DT, why)
   if radiant.util.get_config('v1009_fix', true) == false then
      log:always('PATCH v1009_fix SKIPPED (kill switch mods.aoc.v1009_fix=false)')
      return
   end
   if not DT then
      log:always('PATCH v1009_fix SKIPPED %s', why and ('err=' .. tostring(why)) or '(v321_fix is off: the score shortens its count)')
      return
   end
   local ok, err = pcall(V321._install_score, DT)
   if ok then pcall(function() require('lib.perf_counters').register('v1009', _s) end) end
   log:always('PATCH v1009_fix %s', ok and ('INSTALLED (the harvest need score stops counting once it is at its cap of ' .. tostring(err) .. '; the exact count is unchanged; MP keeps stock)') or ('SKIPPED err=' .. tostring(err)))
end

-- ==== Telemetry ==========================================================
local function _start_telemetry(log)
   local done = false
   local interval = nil
   interval = radiant.set_realtime_interval('v321 telemetry', 60000, function()
      if done then
         return
      end
      local sp = rawget(_G, 'aoc')
      local finished = sp and sp.benchmark_done == true
      log:always('V321COUNTERS %s calls=%d desire_probes=%d stock_iters_avoided=%d stock_fallbacks=%d',
         finished and 'FINAL' or 'SUMMARY',
         _c.calls, _c.desire_probes, _c.stock_iters_avoided, _c.stock_fallbacks)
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
local ITEM_URI = 'stonehearth:resources:wood:oak_log'

local function _mk_dt(DT)
   local empty_tracking = {
      contains = function() return false end,
      get = function() return nil end,
   }
   local tracker = { get_tracking_data = function() return empty_tracking end }
   return setmetatable({
      _item_desires = {}, _material_desires = {},
      _item_tracker = tracker, _material_tracker = tracker,
   }, { __index = DT })
end

local function _run_cell(k)
   local DT = _get_class()
   local stock = V321._stock
   if not stock then
      return
   end
   local catalog = stonehearth.catalog:get_catalog_data(ITEM_URI)
   assert(catalog and catalog.materials, 'cell: oak_log saknar catalog.materials')

   local cases = {
      { desires = {}, items = 0 },
      { desires = { { 'wood', 5 } }, items = 0 },
      { desires = { { 'stone', 9 } }, items = 0 },
      { desires = { { 'wood', 3 }, { 'resource', 7 } }, items = 0 },
      { desires = { { 'wood', 2 } }, items = 6 },
   }
   local parity_ok = true
   local results = {}
   for ci, case in ipairs(cases) do
      local fP = _mk_dt(DT)
      local fS = _mk_dt(DT)
      fS.get_needed_item_or_resource_count = stock
      for _, f in ipairs({ fP, fS }) do
         for _, dpair in ipairs(case.desires) do
            f:request_material(dpair[1], dpair[2])
         end
         if case.items > 0 then
            f._item_desires[ITEM_URI] = case.items
         end
      end
      local rP = fP:get_needed_item_or_resource_count(ITEM_URI)
      local rS = fS:get_needed_item_or_resource_count(ITEM_URI)
      local sP = fP:get_item_or_resource_need_score(ITEM_URI)
      local sS = fS:get_item_or_resource_need_score(ITEM_URI)
      results[ci] = { rP = rP, rS = rS }
      if rP ~= rS or sP ~= sS then
         parity_ok = false
      end
   end
   k.parity = (parity_ok and results[2].rS == 5 and results[3].rS == 0
      and results[4].rS == 7 and results[5].rS == 6) and 1 or 0

   local saved_gmo = stonehearth.catalog.get_material_object
   local ok2, err2 = pcall(function()
      local weird_calls = 0
      stonehearth.catalog.get_material_object = function(self, mat)
         weird_calls = weird_calls + 1
         if weird_calls == 1 then
            return setmetatable({}, { __index = function() return nil end })
         end
         return saved_gmo(self, mat)
      end
      local f = _mk_dt(DT)
      local fb0 = _c.stock_fallbacks
      local r = f:get_needed_item_or_resource_count(ITEM_URI)
      k.unknown_shape = (_c.stock_fallbacks == fb0 + 1 and r == 0) and 1 or 0
   end)
   stonehearth.catalog.get_material_object = saved_gmo
   if not ok2 then
      error(err2, 0)
   end

   -- LEG 3: one desire targets the oak_logs material object.
   local material = stonehearth.catalog:get_material_object(catalog.materials)
   local nsub = material:get_num_subparts()
   local f3 = _mk_dt(DT)
   f3:request_material('wood', 1)
   local av0 = _c.stock_iters_avoided
   local probes0 = _c.desire_probes
   f3:get_needed_item_or_resource_count(ITEM_URI)
   local probes = _c.desire_probes - probes0
   k.reduction = (nsub > 1 and probes == 1
      and _c.stock_iters_avoided == av0 + (nsub - probes)) and 1 or 0

   local saved_gmo2 = stonehearth.catalog.get_material_object
   local ok4, err4 = pcall(function()
      local real = saved_gmo2(stonehearth.catalog, catalog.materials)
      local fF = _mk_dt(DT)
      fF:request_material('wood', 4)
      local foreign_calls = 0
      stonehearth.catalog.get_material_object = function(self, mat)
         foreign_calls = foreign_calls + 1
         if foreign_calls == 1 then
            return { material_subsets = rawget(real, 'material_subsets') }
         end
         return saved_gmo2(self, mat)
      end
      local rF = fF:get_needed_item_or_resource_count(ITEM_URI)
      stonehearth.catalog.get_material_object = saved_gmo2
      local fFS = _mk_dt(DT)
      fFS:request_material('wood', 4)
      fFS.get_needed_item_or_resource_count = stock
      local rFS = fFS:get_needed_item_or_resource_count(ITEM_URI)
      k.foreign_shape = (rF == rFS and rF == 4) and 1 or 0
   end)
   stonehearth.catalog.get_material_object = saved_gmo2
   if not ok4 then
      error(err4, 0)
   end

   local saved_tel = _telemetry_on
   local okQ, errQ = pcall(function()
      _telemetry_on = false
      local c0, p0, f0 = _c.calls, _c.desire_probes, _c.stock_fallbacks
      local fQ = _mk_dt(DT)
      fQ:request_material('wood', 2)
      fQ:get_needed_item_or_resource_count(ITEM_URI)
      local saved_g = stonehearth.catalog.get_material_object
      local qcalls = 0
      stonehearth.catalog.get_material_object = function(self2, mat)
         qcalls = qcalls + 1
         if qcalls == 1 then
            return setmetatable({}, { __index = function() return nil end })
         end
         return saved_g(self2, mat)
      end
      local fQ2 = _mk_dt(DT)
      fQ2:get_needed_item_or_resource_count(ITEM_URI)
      stonehearth.catalog.get_material_object = saved_g
      k.quiet_counters = (_c.calls == c0 and _c.desire_probes == p0
         and _c.stock_fallbacks == f0) and 1 or 0
   end)
   _telemetry_on = saved_tel
   if not okQ then
      error(errQ, 0)
   end

   local fD = _mk_dt(DT)
   fD:request_material('stone', 9)
   fD.get_needed_item_or_resource_count = function(self, item_uri)
      local count = self:get_needed_item_count(item_uri)
      for material_id in pairs(self._material_desires) do
         local material_count = self:get_needed_material_count(material_id)
         if material_count > count then
            count = material_count
         end
      end
      return count
   end
   local fDS = _mk_dt(DT)
   fDS:request_material('stone', 9)
   fDS.get_needed_item_or_resource_count = stock
   local rD = fD:get_needed_item_or_resource_count(ITEM_URI)
   local rDS = fDS:get_needed_item_or_resource_count(ITEM_URI)
   k.control_seen = (rD ~= rDS) and 1 or 0
end

function V321.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v321'))

   _telemetry_on = radiant.util.get_config('v321_telemetry', false) == true
      or radiant.util.get_config('v321_cell', false) == true

   if radiant.util.get_config('v321_fix', true) == true then
      local DT_ok, DT = pcall(_get_class)
      local ok, err
      if DT_ok then
         ok, err = pcall(_install, DT)
      else
         ok, err = false, DT
      end
      log:always('PATCH v321_fix %s%s',
         ok and 'INSTALLED (desires-first material max)' or 'SKIPPED',
         ok and '' or (' err=' .. tostring(err)))
      V321._install_v1009(log, ok and DT or nil, 'v321_fix did not install')
   else
      log:always('PATCH v321_fix SKIPPED (kill switch)')
      V321._install_v1009(log, nil)
   end

   if radiant.util.get_config('v321_telemetry', false) == true then
      _start_telemetry(log)
   end

   if radiant.util.get_config('v321_cell', false) == true then
      local nonce = tostring(radiant.util.get_config('v321_nonce', 'none'))
      radiant.set_realtime_timer('v321 cell start', 25000, function()
         local k = { parity = -1, unknown_shape = -1, reduction = -1,
                     foreign_shape = -1, quiet_counters = -1,
                     control_seen = -1, err = 0 }
         local okc, errc = pcall(_run_cell, k)
         if not okc then
            k.err = k.err + 1
            log:always('V321CELL korfel: %s', tostring(errc))
         end
         log:always('V321CELL RESULT nonce=%s schema=3 parity=%d unknown_shape=%d reduction=%d foreign_shape=%d quiet_counters=%d control_seen=%d err=%d',
            nonce, k.parity, k.unknown_shape, k.reduction, k.foreign_shape, k.quiet_counters, k.control_seen, k.err)
      end)
   end
end

return V321
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 878b7cb0
