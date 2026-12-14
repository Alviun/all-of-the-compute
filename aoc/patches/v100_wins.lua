--[[
   Server value gates for building and AI state.

   Writes are skipped only when the resulting region or state is identical.
   ACE-only targets self-gate and version-lock their replicas.
]]

local Point2 = _radiant.csg.Point2
local Point3 = _radiant.csg.Point3
local Cube3 = _radiant.csg.Cube3

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v100'))
local MPGate = require 'lib.mp_gate'

local V100 = {}

local _installed = false
local ACE_VERSION_LOCK = '0.9.6.22/0.9.6.22b'   -- lib/ace_version.lua decides

-- V-267 piggyback census (C-315 direction): input-point digest per
-- update inside the already installed _update_required_ladders replica.
-- Read-only; gate v267_census.
local _v267 = { updates = 0, equal_inputs = 0, diff_inputs = 0,
                requests = 0, destroys = 0 }
V100.v267_counters = _v267
local _v267_on = false

-- G-1130 private piggyback (same gate, read-only, inside the g2 replica): separate compute / request / release wall on
-- the certified host clock (or SKIP), and the effective mapping each update leaves: for every kept handle its point,
-- builder id, terrain-dependent base, climb-to, the builder's handle count (refcount), build mode and category, plus
-- the ladder mask. State is a module-local weak table keyed by the scaffolding (no instance field, so no other census
-- can collide with it, the micro_boot7 digest collision).
local _v267map = setmetatable({}, { __mode = 'k' })
local _v267s = { updates = 0, same_points = 0, same_map = 0, diff_map = 0, points_same_map_diff = 0, masked = 0,
                 kept = 0, dropped = 0, new_builders = 0, release_moves = 0,
                 compute_us = 0, request_us = 0, release_us = 0, max_compute_us = 0, max_request_us = 0,
                 max_release_us = 0, faults = 0, rows = 0 }
V100.v267_shadow = _v267s
local _v267_clock = nil   -- lib.host_clock once certified; nil leaves every wall unbooked (SKIP)

local function _v267_p(p) return p and string.format('%d,%d,%d', p.x, p.y, p.z) or 'nil' end

-- the kept handles as sorted entries "point>builder@base^climb#refcount!mode~category", the builder ids and the count
local function _v267_mapping(self)
   local entries, builders = {}, {}
   for key, lh in self._sv._ladders:each() do
      local b = lh._sv and lh._sv.ladder_builder
      local bid, base, refc, mode, cat = -1, 'nil', -1, 'nil', 'nil'
      if b and b._sv then
         bid = b._sv.id or -1
         base = _v267_p(b._sv.base)
         refc = type(b.get_num_handles) == 'function' and b:get_num_handles() or -1
         mode = tostring(b._sv._build_mode)
         cat = tostring(b._sv.category)
      end
      builders[bid] = true
      entries[#entries + 1] = string.format('%d,%d>%s@%s^%s#%s!%s~%s', key.x, key.y, tostring(bid), base,
         _v267_p(lh._sv and lh._sv.to), tostring(refc), mode, cat)
   end
   table.sort(entries)
   local mask = {}
   for key in self._sv._ladder_mask:each() do mask[#mask + 1] = string.format('%d,%d', key.x, key.y) end
   table.sort(mask)
   return table.concat(entries, ';') .. '|mask=' .. table.concat(mask, ';'), builders, #entries
end

local function _v267_now()
   if _v267_clock then return _v267_clock.now_us() end
   return nil
end
local function _v267_try(fn)
   local ok, a, b, c = pcall(fn)
   if ok then return a, b, c end
   _v267s.faults = _v267s.faults + 1
   return nil
end
local function _v267_wall(name, us)
   if not us then return end
   _v267s[name .. '_us'] = _v267s[name .. '_us'] + us
   if us > _v267s['max_' .. name .. '_us'] then _v267s['max_' .. name .. '_us'] = us end
end

-- one update's booking: walls, the post-release mapping against the scaffolding's previous one, and a bounded row for
-- each update whose candidate points were identical while its effective mapping was not
local function _v267_book(self, digest, pre_map, masked, needed, t0, t_req, req_us, t_rel0, t_rel1)
   local prev = _v267map[self]
   local same_points = prev ~= nil and prev.points == digest
   _v267s.updates = _v267s.updates + 1
   if t0 and t_req then _v267_wall('compute', t_req - t0) end
   if t_req then _v267_wall('request', req_us) end
   if t_rel0 and t_rel1 then _v267_wall('release', t_rel1 - t_rel0) end
   local post_map, builders, kept = _v267_try(function() return _v267_mapping(self) end)
   if not post_map then return end
   _v267s.masked = _v267s.masked + masked
   _v267s.kept = _v267s.kept + kept
   _v267s.dropped = _v267s.dropped + math.max(0, needed - masked - kept)
   -- the release moved a refcount or a build mode of a kept handle's builder
   if pre_map and pre_map ~= post_map then _v267s.release_moves = _v267s.release_moves + 1 end
   if same_points then _v267s.same_points = _v267s.same_points + 1 end
   if prev and prev.map == post_map then
      _v267s.same_map = _v267s.same_map + 1
   else
      _v267s.diff_map = _v267s.diff_map + 1
      if prev then
         for bid in pairs(builders) do
            if not prev.builders[bid] then _v267s.new_builders = _v267s.new_builders + 1 end
         end
      end
      if same_points then
         _v267s.points_same_map_diff = _v267s.points_same_map_diff + 1
         if _v267s.rows < 6 then
            _v267s.rows = _v267s.rows + 1
            log:always('V267SHADOW SAME_POINTS_MAP_DIFF points=%s before=%s after=%s', digest, prev.map, post_map)
         end
      end
   end
   _v267map[self] = { points = digest, map = post_map, builders = builders }
end

local _aoc_pin_name; local function _fix(name, fn)   -- _aoc_pin_name: the fix being installed, for its code pins (lib/ace_pins.lua)
   _aoc_pin_name = name; local ok, err = pcall(fn); _aoc_pin_name = nil; require('lib.ace_pins').finish(name)
   if ok then
      log:always('PATCH %s INSTALLED', name)
   else
      log:always('PATCH %s SKIPPED err=%s', name, tostring(err))
   end
   return ok
end

local function _assert_ace_version()
   assert(rawget(_G, 'stonehearth_ace'), 'ACE not present (vanilla mode)')
   local info = radiant.resources.load_json('/stonehearth_ace/version.json')
   local version = info and tostring(info.version)
   assert(require('lib.ace_version').known(version, _aoc_pin_name),
      string.format('ACE %s != locked %s', tostring(version), ACE_VERSION_LOCK))
end

-- g1a (G1a): no-op guard on the chunk destination write.
local function _g1a_chunk_dst_guard()
   local Chunk = require 'stonehearth.components.building2.plan.chunk'
   assert(type(Chunk._update_destination) == 'function', '_update_destination missing')
   assert(rawget(Chunk, '_sperf_old__update_destination') == nil, 'already patched')

   Chunk._sperf_old__update_destination = Chunk._update_destination
   Chunk._update_destination = function(self, new_dest_l)
      -- optimize first (the original's first step, idempotent) so the
      -- comparison sees the same representation the original would store
      new_dest_l:optimize_by_merge('chunk dst')
      if self._dst:get_region():get():equals(new_dest_l) then
         -- Preserve the progress event even when the destination region is unchanged.
         radiant.events.trigger_async(self._entity, 'stonehearth:build2:chunk_dst_updated')
         return
      end
      return self:_sperf_old__update_destination(new_dest_l)
   end
end

-- V-913 (gate v913_fix, default on; kill switch mods.aoc.v913_fix=false; SP only via lib.mp_gate). Stock gives every
-- separate top segment of a scaffolding one ladder at the segment's min corner (scaffolding.lua:336-343). When the
-- scaffolding grows or its top region is split into cubes differently, that corner moves: the old ladder is released
-- and torn down (ACE's teardown_ladder task, priority 0.6, outranks building at 0.2) and a new one is built a block or
-- two away, and later often back at the old base (build world: ladders are 11-12 % of all citizen time, about 80 of
-- ~400 per run rebuilt on a base that had one). With the gate on, an old ladder whose top still lies on this segment's
-- top layer, outside the ladder mask, keeps serving the segment; only a segment without one gets a new request at its
-- min corner as in stock. One ladder per segment as in stock; the reach of the segment is the same from any cell of its
-- top layer.
local _v913_on = false
local _v913c = { updates = 0, kept = 0, requested = 0, mp = 0, err = 0, delivered = 0 }
V100.v913_counters = _v913c
V100._v913_cell_active = false

-- an old handle that can serve the segment `cube` (its top layer), marked kept and put back in the ladder map
local function _v913_keep(self, old_handles, kept, cube)
   for idx, lh in ipairs(old_handles) do
      if not kept[idx] then
         local ok, to = pcall(function() return lh:is_valid() and lh:get_climb_to() end)
         if ok and to and to.y == cube.min.y and to.x >= cube.min.x and to.x < cube.max.x
               and to.z >= cube.min.z and to.z < cube.max.z
               and not self._sv._ladder_mask:contains(Point2(to.x, to.z)) then
            kept[idx] = true
            self._sv._ladders:add(Point2(to.x, to.z), lh)
            _v913c.kept = _v913c.kept + 1
            if not V100._v913_cell_active and _v913c.delivered == 0 then
               _v913c.delivered = 1
               pcall(function() log:always('V913 DELIVERED #1 a scaffolding segment kept its standing ladder instead of a new one at its corner') end)
            end
            return true
         end
      end
   end
   return false
end
V100._v913_keep = _v913_keep
V100._v913_set = function(on) _v913_on = on == true end

-- Request-first ladder update. Replicates scaffolding.lua:290-344 except for
-- the documented handle reorder below (and V-913's keep step).
local function _g2_ladder_request_first()
   local Scaffolding = require 'stonehearth.components.building2.scaffolding.scaffolding'
   assert(type(Scaffolding._update_required_ladders) == 'function', '_update_required_ladders missing')
   assert(type(Scaffolding._clear_ladders) == 'function', '_clear_ladders missing')
   assert(type(Scaffolding._request_ladder_to) == 'function', '_request_ladder_to missing')

   Scaffolding._update_required_ladders = function(self)
      local t0_compute = _v267_on and _v267_now() or nil
      local tangent
      if self._sv.normal.x ~= 0 then
         tangent = 'z'
      else
         tangent = 'x'
      end
      local function to_ordered_cubes(region)
         local result = {}
         for cube in region:each_cube() do
            local min = cube.min.x
            if tangent == 'z' then
               min = cube.min.z
            end
            table.insert(result, {
               cube = cube,
               min = min,
            })
         end

         table.sort(result, function(a, b)
               return a.min < b.min
            end)
         return result
      end
      local function needs_ladder(cur_cube, last_cube)
         if last_cube.cube.min.y > cur_cube.cube.min.y + 1 or last_cube.cube.min.y + 1 < cur_cube.cube.min.y then
            return true
         end

         local cur_max = cur_cube.cube.max.x
         if tangent == 'z' then
            cur_max = cur_cube.cube.max.z
         end

         return cur_max ~= last_cube.min
      end
      local origin = radiant.entities.get_world_grid_location(self._entity)
      local top = self._entity:get_component('region_collision_shape'):get_region():get():peel(Point3(0, -1, 0)):translated(origin)
      local top_cubes = to_ordered_cubes(top)
      table.insert(top_cubes, {
         cube = Cube3(Point3(999998, 999998, 999998), Point3(999999, 999999, 999999)),
         min = 9999999,
         })

      -- Request replacements before releasing old handles so shared ladder
      -- reference counts never reach zero during an unchanged update.
      local old_handles = {}
      for _, lh in self._sv._ladders:each() do
         table.insert(old_handles, lh)
      end
      self._sv._ladders:clear()

      local v267_pts = _v267_on and {} or nil
      local t_req = v267_pts and _v267_now() or nil
      local req_us, masked = 0, 0
      local v913 = _v913_on and not MPGate.latched()
      if _v913_on and not v913 then _v913c.mp = _v913c.mp + 1 end
      if v913 then _v913c.updates = _v913c.updates + 1 end
      local kept = {}
      for i = 1, #top_cubes - 1 do
         local cur_cube = top_cubes[i]
         if needs_ladder(cur_cube, top_cubes[i + 1]) then
            local p = cur_cube.cube.min
            local point = Point3(p.x, p.y, p.z)
            local okk, k = true, false
            if v913 then
               okk, k = pcall(_v913_keep, self, old_handles, kept, cur_cube.cube)
               if not okk then _v913c.err = _v913c.err + 1; k = false end
               if not k then _v913c.requested = _v913c.requested + 1 end
            end
            if k then
               -- V-913: the segment keeps its standing ladder
            elseif v267_pts then
               v267_pts[#v267_pts + 1] = string.format('%d,%d,%d', p.x, p.y, p.z)
               if _v267_try(function() return self._sv._ladder_mask:contains(Point2(p.x, p.z)) end) then masked = masked + 1 end
               local r0 = _v267_now()
               self:_request_ladder_to(point)
               local r1 = _v267_now()
               if r0 and r1 then req_us = req_us + (r1 - r0) end
            else
               self:_request_ladder_to(point)
            end
         end
      end
      local pre_map = v267_pts and _v267_try(function() return (_v267_mapping(self)) end) or nil

      local t_rel0 = v267_pts and _v267_now() or nil
      for idx, lh in ipairs(old_handles) do
         if not kept[idx] then
            lh:destroy()
         end
      end
      local t_rel1 = v267_pts and _v267_now() or nil
      if v267_pts then
         _v267.updates = _v267.updates + 1
         _v267.requests = _v267.requests + #v267_pts
         _v267.destroys = _v267.destroys + #old_handles
         local digest = table.concat(v267_pts, ';')
         local prev = _v267map[self]
         if prev and prev.points == digest then
            _v267.equal_inputs = _v267.equal_inputs + 1
         else
            _v267.diff_inputs = _v267.diff_inputs + 1
         end
         _v267_book(self, digest, pre_map, masked, #v267_pts, t0_compute, t_req, req_us, t_rel0, t_rel1)
      end
   end
end

V100._g2_install = _g2_ladder_request_first   -- offline test hook

-- Diagnose whether plain require and the live mod-host table share identity.
local IDENTITY_PATHS = {
   'stonehearth.components.attributes.attributes_component',
   'stonehearth.services.server.conversation.conversation_service',
   'stonehearth.components.storage.storage_component',
   'stonehearth.services.server.inventory.restock_director',
   'stonehearth.components.happiness.happiness_component',
   'stonehearth.ai.actions.put_another_restockable_item_into_backpack_action',
   'stonehearth.components.building2.plan.chunk',
   'stonehearth.components.building2.scaffolding.scaffolding',
   'stonehearth.components.mining_zone.mining_zone_component',
   'stonehearth.ai.actions.check_stuck_when_idle_action',
   -- Additional patched classes.
   'stonehearth.services.server.mining.mining_service',
   'stonehearth.components.shepherd_pasture.shepherd_pasture_component',
   'stonehearth.components.score.score_component',
   'stonehearth.ai.observers.find_healable_target_observer',
   'stonehearth_ace.components.herbalist_planter.herbalist_planter_component',
   'stonehearth_ace.services.server.connection.connection_service',
}

local function _require_identity_diag()
   for _, path in ipairs(IDENTITY_PATHS) do
      -- V301-EXEMPT: Failures are reported through the owning result channel.
      local ok, same = pcall(function()
         return radiant.mods.require(path) == require(path)
      end)
      log:always('REQUIRE-IDENTITY %s host==plain -> %s', path, ok and tostring(same) or ('ERR ' .. tostring(same)))
   end
end

-- Disabled reference implementation. Sampling only at think time misses
-- movement events and changes ACE's stuck-check timing. A lossless replacement
-- requires a real movement signal. unclasslib exposes destroy as __user_destroy.
local function _t1_check_stuck_no_trace()
   _assert_ace_version()
   local CheckStuck = radiant.mods.require('stonehearth.ai.actions.check_stuck_when_idle_action')
   assert(type(CheckStuck.start_thinking) == 'function', 'start_thinking missing')
   -- ACE exposes destroy as __user_destroy through unclasslib.
   assert(type(CheckStuck.__user_destroy) == 'function', '__user_destroy missing (ACE variant expected)')
   assert(rawget(CheckStuck, '_sperf_old_start_thinking') == nil, 'already patched')

   CheckStuck._sperf_old_start_thinking = CheckStuck.start_thinking
   CheckStuck.start_thinking = function(self, ai, entity, args)
      if not self._cooldown then
         self._cooldown = stonehearth.calendar:parse_duration(stonehearth.constants.ai.STUCK_CHECK_INTERVAL)
         self._last_check = stonehearth.calendar:get_elapsed_time()
         self._sperf_cooldown_reset = self._cooldown
            - stonehearth.calendar:parse_duration(stonehearth.constants.ai.STUCK_CHECK_RESET_PERIOD)
      end
      if self._sperf_cooldown_reset == nil then
         -- Backfill instances created before this patch.
         self._sperf_cooldown_reset = self._cooldown
            - stonehearth.calendar:parse_duration(stonehearth.constants.ai.STUCK_CHECK_RESET_PERIOD)
      end

      local now = stonehearth.calendar:get_elapsed_time()

      -- Sample movement at think time and preserve ACE's cooldown arithmetic.
      local location = radiant.entities.get_world_grid_location(entity)
      if location then
         local last = rawget(self, '_sperf_last_location')
         if last and (location.x ~= last.x or location.y ~= last.y or location.z ~= last.z) then
            self._last_check = now - self._sperf_cooldown_reset
         end
         rawset(self, '_sperf_last_location', location)
      end

      if now - self._last_check >= self._cooldown then
         self._last_check = now
         if stonehearth.physics:is_stuck(entity) then
            ai:set_think_output()
         end
      end
   end
   -- Keep ACE's destroy method so pre-patch instances still release traces.
end

-- t2a (T2a): replica of ACE's _on_region_changed minus the eager log loop.
local function _t2a_mining_region_log_strip()
   _assert_ace_version()
   local MiningZone = require 'stonehearth.components.mining_zone.mining_zone_component'
   assert(type(MiningZone._on_region_changed) == 'function', '_on_region_changed missing')
   assert(type(MiningZone._update_ladder_regions) == 'function', '_update_ladder_regions missing (ACE method)')
   assert(type(MiningZone._update_unsupported) == 'function', '_update_unsupported missing (ACE method)')

   MiningZone._on_region_changed = function(self)
      self._sv.region:modify(function(cursor)
         cursor:set_tag(0)
         cursor:force_optimize('mining zone region changed')
         -- Omit the eager per-cube debug loop from the stock method.
      end)
      self.__saved_variables:mark_changed()

      if self._sv.region:get():get_bounds():get_size().y > 4 then
         self._sv._should_have_ladders = true
      end
      self:_update_ladder_regions()

      self:_update_unsupported()
      self:_update_destination()
      self:_update_designation()
   end
end

function V100.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true

   log:always('v0.10.0 bundle installing (%s)', tostring(ctx))
   _require_identity_diag()
   _fix('g1a_chunk_dst_guard', _g1a_chunk_dst_guard)
   local g2 = _fix('g2_ladder_request_first', _g2_ladder_request_first)
   -- V-913 lives in the g2 replica
   if not g2 then
      log:always('PATCH v913_fix SKIPPED (g2_ladder_request_first not installed)')
   elseif radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v913_fix SKIPPED (patches disabled -- baseline mode)')
   elseif radiant.util.get_config('v913_fix', true) == false then
      log:always('PATCH v913_fix SKIPPED (kill switch mods.aoc.v913_fix=false)')
   else
      _v913_on = true
      pcall(function() require('lib.perf_counters').register('v913', _v913c) end)
      log:always('PATCH v913_fix INSTALLED (a scaffolding segment keeps a standing ladder on its top layer instead of a new one at its corner; MP keeps stock)')
   end
   if rawget(_G, 'stonehearth_ace') then
      -- The sampled stuck-check implementation remains disabled.
      _fix('t2a_mining_region_log_strip', _t2a_mining_region_log_strip)
   end

   -- V-267 piggyback census inside the g2 replica (read-only).
   _v267_on = radiant.util.get_config('v267_census', false) == true
   if _v267_on then
      -- a plain call inside a closure (not pcall(require, ...)): an uncertified clock leaves every wall unbooked
      local okc, Clock = pcall(function()
         local m = require('lib.host_clock')
         return m
      end)
      if okc and type(Clock) == 'table' and type(Clock.certify) == 'function' and Clock.certify() then _v267_clock = Clock end
      log:always('PATCH v267_census INSTALLED (input digest and the G-1130 compute/request/release + effective-mapping piggyback in the ladder replica; clock %s)',
         _v267_clock and 'certified' or 'SKIP')
      local ticks = 0
      local done = false
      local interval = nil
      interval = radiant.set_realtime_interval('sperf v267 census', 5000, function()
         if done then return end
         ticks = ticks + 1
         local sp = rawget(_G, 'aoc')
         local finished = sp and sp.benchmark_done == true
         if finished or ticks % 12 == 0 then
            log:always('V267CENSUS %s updates=%d equal_inputs=%d diff_inputs=%d requests=%d destroys=%d',
               finished and 'FINAL' or 'SUMMARY',
               _v267.updates, _v267.equal_inputs, _v267.diff_inputs,
               _v267.requests, _v267.destroys)
            local s = _v267s
            log:always('V267SHADOW %s updates=%d same_points=%d same_map=%d diff_map=%d points_same_map_diff=%d masked=%d kept=%d dropped=%d new_builders=%d release_moves=%d compute_us=%d request_us=%d release_us=%d max_compute_us=%d max_request_us=%d max_release_us=%d clock=%s res_us=%s faults=%d',
               finished and 'FINAL' or 'SUMMARY', s.updates, s.same_points, s.same_map, s.diff_map, s.points_same_map_diff,
               s.masked, s.kept, s.dropped, s.new_builders, s.release_moves, s.compute_us, s.request_us, s.release_us,
               s.max_compute_us, s.max_request_us, s.max_release_us, _v267_clock and 'host_clock' or 'SKIP',
               tostring(_v267_clock and _v267_clock.resolution_us and _v267_clock.resolution_us() or 'n/a'), s.faults)
         end
         if finished then
            done = true
            if interval then interval:destroy(); interval = nil end
         end
      end)
   end
end

return V100
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file f2d21335
