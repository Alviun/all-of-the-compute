
local V255 = {}

local _installed = false
local _c = { new_region_calls = 0, area_fastpaths = 0, shadow_checks = 0,
             shadow_mismatch = 0 }
V255.counters = _c

local Region3 = _radiant.csg.Region3
local Cube3 = _radiant.csg.Cube3
local Point3 = _radiant.csg.Point3

local _shadow_on = false

local function _guard(fn, file, from, to, name)
   local d = debug.getinfo(fn, 'S')
   assert(d.short_src:find(file, 1, true)
      and d.linedefined == from and d.lastlinedefined == to,
      name .. ' moved/wrapped: ' .. tostring(d.short_src)
      .. '@' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
end

local function _install_v255()
   local SC = radiant.mods.require('stonehearth.components.building2.scaffolding.scaffolding')
   assert(type(SC) == 'table', 'Scaffolding saknas')
   _guard(SC.compute_new_region, 'scaffolding', 192, 214, 'compute_new_region')
   V255._stock_compute_new_region = SC.compute_new_region

   SC.compute_new_region = function(self, region_id, new_region_w, diff)
      _c.new_region_calls = _c.new_region_calls + 1

      local old_total_w = Region3()
      for _, r in pairs(self._sv._regions) do
         old_total_w:add_region(r)
      end

      self._sv._regions[region_id] = self._sv._regions[region_id] - diff

      local new_total_w = Region3()
      for _, r in pairs(self._sv._regions) do
         new_total_w:add_region(r)
      end


      if new_total_w:get_area() ~= old_total_w:get_area() then
         local diff = old_total_w - new_total_w
         return diff
      end

      return nil
   end
end

local function _install_v256()
   local Chunk = radiant.mods.require('stonehearth.components.building2.plan.chunk')
   local SR = radiant.mods.require('stonehearth.components.building2.scaffolding.scaffolding_region')
   assert(type(Chunk) == 'table' and type(SR) == 'table', 'build2-klasser saknas')
   _guard(Chunk.get_completed, 'chunk', 248, 250, 'get_completed')
   _guard(SR._on_chunk_dst_updated, 'scaffolding_region', 100, 125, '_on_chunk_dst_updated')
   assert(rawget(Chunk, 'get_completed_area') == nil, 'get_completed_area upptagen')
   V255._stock_dst_updated = SR._on_chunk_dst_updated

   local log = require('lib.quiet_log').wrap(radiant.log.create_logger('build.scaffolding.region'))

   Chunk.get_completed_area = function(self)
      return self._sv._material_region_l:get_area() - self._sv._remaining_l:get_area()
   end
   V255._get_completed_area = Chunk.get_completed_area

   SR._on_chunk_dst_updated = function(self)
      local completed_area = self._chunk_c:get_completed_area()
      _c.area_fastpaths = _c.area_fastpaths + 1
      if _shadow_on then
         _c.shadow_checks = _c.shadow_checks + 1
         local real = self._chunk_c:get_completed():get_area()
         if real ~= completed_area then
            _c.shadow_mismatch = _c.shadow_mismatch + 1
            log:error('v256 shadow mismatch: arithmetic=%d real=%d', completed_area, real)
         end
      end
      if self._sv._final_region:get_area() == completed_area then
         log:info('done.')
         radiant.events.trigger_async(self._entity, 'stonehearth:build2:scaffolding_region_done', self._entity:get_id())
      end

      local remaining_bounds = self._building_chunk_c:get_remaining():get_bounds()   -- V-1089: one read per update
      if remaining_bounds:get_area() == 0 then
         return
      end

      -- Adjust the desired scaffolding region only after the remaining building
      -- region moves beyond the current reach.
      local remaining_min_y = remaining_bounds.min.y + self._sv._building_chunk_origin.y
      if remaining_min_y <= self._sv._current_height_w + (self._sv._build_height - 1) then
         return
      end

      local remaining_max_y = remaining_bounds.max.y + self._sv._building_chunk_origin.y

      if remaining_max_y - remaining_min_y > self._sv._build_height then
         self._sv._current_height_w = remaining_min_y
      else
         self._sv._current_height_w = remaining_max_y - self._sv._build_height
      end
      self:_update_desired_region()
   end
end

-- ==== Telemetry ==========================================================
local function _start_telemetry(log)
   local done = false
   local interval = nil
   interval = radiant.set_realtime_interval('v255 telemetry', 60000, function()
      if done then
         return
      end
      local sp = rawget(_G, 'aoc')
      local finished = sp and sp.benchmark_done == true
      log:always('V255COUNTERS %s new_region_calls=%d area_fastpaths=%d shadow_checks=%d shadow_mismatch=%d',
         finished and 'FINAL' or 'SUMMARY',
         _c.new_region_calls, _c.area_fastpaths, _c.shadow_checks, _c.shadow_mismatch)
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
local function _run_cell(k)
   if V255._stock_compute_new_region then
      local SC = radiant.mods.require('stonehearth.components.building2.scaffolding.scaffolding')
      local saved_gwl = radiant.entities.get_world_location
      local ok, err = pcall(function()
         radiant.entities.get_world_location = function() return Region3() end
         local function mk(regions)
            local fake_entity = {
               get_component = function()
                  return { get_region = function()
                     return { get = function() return Region3() end }
                  end }
               end,
            }
            local copy = {}
            for id, r in pairs(regions) do
               copy[id] = Region3(r)
            end
            return setmetatable({ _sv = { _regions = copy }, _entity = fake_entity },
               { __index = SC })
         end
         local r1 = Region3(Cube3(Point3(0, 0, 0), Point3(4, 1, 4)))
         local r2 = Region3(Cube3(Point3(10, 0, 0), Point3(12, 1, 2)))
         local diff_hit = Region3(Cube3(Point3(0, 0, 0), Point3(2, 1, 1)))
         local diff_overlap = Region3(Cube3(Point3(10, 0, 0), Point3(12, 1, 2)))

         local parity_ok = true
         for _, case in ipairs({
            { id = 'a', diff = diff_hit },       -- A shrinking area returns the difference.
            { id = 'b', diff = diff_overlap },
            { id = 'a', diff = Region3() },      -- An empty difference returns nil.
         }) do
            local regions = { a = r1, b = r2 }
            local fP = mk(regions)
            local fS = mk(regions)
            fS.compute_new_region = V255._stock_compute_new_region
            local dP = fP:compute_new_region(case.id, nil, case.diff)
            local dS = fS:compute_new_region(case.id, nil, case.diff)
            local same_ret = (dP == nil) == (dS == nil)
            if same_ret and dP ~= nil then
               same_ret = dP:equals(dS)
            end
            if not same_ret
               or not fP._sv._regions.a:equals(fS._sv._regions.a)
               or not fP._sv._regions.b:equals(fS._sv._regions.b) then
               parity_ok = false
            end
         end
         k.region_parity = parity_ok and 1 or 0
      end)
      radiant.entities.get_world_location = saved_gwl
      if not ok then
         error(err, 0)
      end
   end

   -- V-256 area identity and callback parity.
   if V255._stock_dst_updated then
      local Chunk = radiant.mods.require('stonehearth.components.building2.plan.chunk')
      local material = Region3(Cube3(Point3(0, 0, 0), Point3(5, 2, 5)))
      local cases = {
         Region3(),                                             -- Fully complete.
         Region3(Cube3(Point3(0, 0, 0), Point3(5, 1, 5))),      -- Partially complete.
         Region3(material),                                     -- Nothing complete.
         Region3(Cube3(Point3(2, 0, 2), Point3(4, 2, 4))),      -- Interior block.
      }
      local ident_ok = true
      for _, remaining in ipairs(cases) do
         local fake = setmetatable({ _sv = { _material_region_l = material,
                                             _remaining_l = remaining } },
            { __index = Chunk })
         local arith = fake:get_completed_area()
         local real = fake:get_completed():get_area()
         if arith ~= real then
            ident_ok = false
         end
      end
      k.area_identity = ident_ok and 1 or 0

      local half = Region3(Cube3(Point3(0, 0, 0), Point3(5, 1, 5)))
      local fakeC = setmetatable({ _sv = { _material_region_l = material,
                                           _remaining_l = half } },
         { __index = Chunk })
      local defect_arith = material:get_area()
      local real_c = fakeC:get_completed():get_area()
      k.control_seen = (defect_arith ~= real_c) and 1 or 0

      local SR = radiant.mods.require('stonehearth.components.building2.scaffolding.scaffolding_region')
      local saved_trigger = radiant.events.trigger_async
      local ok2, err2 = pcall(function()
         local fired = { n = 0 }
         radiant.events.trigger_async = function(obj, event, ...)
            if event == 'stonehearth:build2:scaffolding_region_done' then
               fired.n = fired.n + 1
            end
         end
         local function mk_sr(final_area_matches, chunk_remaining)
            local mat = Region3(Cube3(Point3(0, 0, 0), Point3(3, 1, 3)))
            local rem = chunk_remaining or Region3()
            local final = final_area_matches
               and Region3(Cube3(Point3(0, 0, 0), Point3(3, 1, 3)))
               or Region3(Cube3(Point3(0, 0, 0), Point3(2, 1, 2)))
            if final_area_matches then
               rem = Region3()
            else
               rem = Region3()
            end
            return setmetatable({
               _sv = { _final_region = final, _building_chunk_origin = Point3(0, 0, 0),
                       _current_height_w = 0, _build_height = 4 },
               _entity = { get_id = function() return 4711 end },
               _chunk_c = setmetatable({ _sv = { _material_region_l = mat,
                                                 _remaining_l = rem } }, { __index = Chunk }),
               _building_chunk_c = { get_remaining = function()
                  return Region3()   -- Empty region: zero bounds area triggers the early return.
               end },
            }, { __index = SR })
         end
         fired.n = 0
         local fP = mk_sr(true)
         fP:_on_chunk_dst_updated()
         local fix_match = fired.n
         fired.n = 0
         local fS = mk_sr(true)
         fS._on_chunk_dst_updated = V255._stock_dst_updated
         fS:_on_chunk_dst_updated()
         local stock_match = fired.n
         fired.n = 0
         local fP2 = mk_sr(false)
         fP2:_on_chunk_dst_updated()
         local fix_nomatch = fired.n
         fired.n = 0
         local fS2 = mk_sr(false)
         fS2._on_chunk_dst_updated = V255._stock_dst_updated
         fS2:_on_chunk_dst_updated()
         k.done_parity = (fix_match == 1 and stock_match == 1
            and fix_nomatch == 0 and fired.n == 0) and 1 or 0
      end)
      radiant.events.trigger_async = saved_trigger
      if not ok2 then
         error(err2, 0)
      end
   end
end

function V255.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v255'))

   if radiant.util.get_config('v255_fix', true) == true then
      local ok, err = pcall(_install_v255)
      log:always('PATCH v255_fix %s%s',
         ok and 'INSTALLED (dead world-region read removed)' or 'SKIPPED',
         ok and '' or (' err=' .. tostring(err)))
   else
      log:always('PATCH v255_fix SKIPPED (kill switch)')
   end

   if radiant.util.get_config('v256_fix', true) == true then
      _shadow_on = radiant.util.get_config('v256_shadow', false) == true
      local ok, err = pcall(_install_v256)
      log:always('PATCH v256_fix %s%s',
         ok and ('INSTALLED (completed area arithmetic' .. (_shadow_on and ', shadow ON' or '') .. ')')
            or 'SKIPPED',
         ok and '' or (' err=' .. tostring(err)))
   else
      log:always('PATCH v256_fix SKIPPED (kill switch)')
   end

   if radiant.util.get_config('v255_telemetry', false) == true then
      _start_telemetry(log)
   end

   if radiant.util.get_config('v255_cell', false) == true then
      local nonce = tostring(radiant.util.get_config('v255_nonce', 'none'))
      radiant.set_realtime_timer('v255 cell start', 25000, function()
         local k = { region_parity = -1, area_identity = -1, done_parity = -1,
                     control_seen = -1, err = 0 }
         local okc, errc = pcall(_run_cell, k)
         if not okc then
            k.err = k.err + 1
            log:always('V255CELL korfel: %s', tostring(errc))
         end
         log:always('V255CELL RESULT nonce=%s schema=2 region_parity=%d area_identity=%d done_parity=%d control_seen=%d err=%d',
            nonce, k.region_parity, k.area_identity, k.done_parity, k.control_seen, k.err)
      end)
   end
end

return V255
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 6fc2af6e
