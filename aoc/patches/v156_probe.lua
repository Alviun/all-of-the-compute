--[[
   Install a transient field context around ACE _check_sky_visibility
   (ace_farmer_field_component.lua:823-839). While it is active,
   RaycastLib.shoot_ray_filtered is wrapped and the
   caller's blocked_fn is replaced by a thin counter that increments one
   cell per callback and delegates exactly. Wall time is measured only around
   the whole field callback using the host microsecond clock. Reports
   per depth bucket: callbacks, rays, cells, blocked, visibility changes,
   total us. The instrument itself adds one Lua call per cell, so this is
   sampled and disabled by default; instrumented time is not benchmark evidence.
   Raw-ray replacement, staggered checks and sparse checks remain outside the
   experiment until this distribution is known.
   Live chain read 2026-08-16: _check_sky_visibility@823 ->
   terrain get_sky_visibility (ace_terrain_service.lua:34-56, per-angle
   is_sight_blocked) -> RaycastLib.shoot_ray_filtered
   (stonehearth/ai/lib/raycast_lib.lua:27, vanilla-owned; ACE only wraps
   is_sight_blocked). Gate v156_probe, default off.
]]

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v156'))

local V156 = {}

local _installed = false
local _depth = {}   -- depth -> { cb, rays, cells, blocked, vischanges, us }
local _c = { callbacks = 0, err = 0, no_clock = 0 }

local function _bucket(d)
   local b = _depth[d]
   if not b then
      b = { cb = 0, rays = 0, cells = 0, blocked = 0, vischanges = 0, us = 0 }
      _depth[d] = b
   end
   return b
end

local function _probe()
   local FF = require 'stonehearth.components.farmer_field.farmer_field_component'
   assert(type(FF) == 'table', 'FarmerField missing')
   assert(type(FF._check_sky_visibility) == 'function', '_check_sky_visibility missing')
   local di = debug.getinfo(FF._check_sky_visibility, 'S')
   -- Accept the ACE original OR our own v156_fix latch wrapper (which
   -- delegates exactly); any unknown owner still refuses.
   assert((di.short_src:find('ace_farmer_field_component', 1, true)
         and (di.linedefined == 823 or di.linedefined == 826))   -- 826: ACE 0.9.6.22c moved it three lines down
      or di.short_src:find('aoc/patches/', 1, true),
      'ACE body moved: ' .. tostring(di.short_src) .. '@' .. tostring(di.linedefined))
   local RL = require 'stonehearth.ai.lib.raycast_lib'
   assert(type(RL.shoot_ray_filtered) == 'function', 'shoot_ray_filtered missing')
   local dr = debug.getinfo(RL.shoot_ray_filtered, 'S')
   assert(dr.short_src:find('raycast_lib', 1, true) and dr.linedefined == 27,
      'shoot_ray_filtered moved: ' .. tostring(dr.short_src) .. '@' .. tostring(dr.linedefined))
   assert(rawget(FF, '_sperf_v156') == nil, 'already installed')
   FF._sperf_v156 = true

   local host = rawget(_G, '_host')
   local now_us = host and host.get_realtime_us and function()
      return host:get_realtime_us()
   end or nil
   if not now_us then
      _c.no_clock = 1
   end

   local ctx = nil   -- active field context bucket

   local old_ray = RL.shoot_ray_filtered
   RL.shoot_ray_filtered = function(start, finish, blocked_fn, ...)
      if not ctx then
         return old_ray(start, finish, blocked_fn, ...)
      end
      ctx.rays = ctx.rays + 1
      local my = ctx
      -- Thin counting delegate: one cell per callback, exact delegation.
      local counting_fn = function(...)
         my.cells = my.cells + 1
         local blocked = blocked_fn(...)
         if blocked then
            my.blocked = my.blocked + 1
         end
         return blocked
      end
      return old_ray(start, finish, counting_fn, ...)
   end

   local old_check = FF._check_sky_visibility
   FF._check_sky_visibility = function(self, ...)
      local depth = 0
      pcall(function()
         depth = self._sv and self._sv.size and self._sv.size.y or 0
      end)
      local b = _bucket(depth)
      local vis0 = self._sky_visibility
      ctx = b
      local t0 = now_us and now_us() or nil
      local rets = { old_check(self, ...) }
      if t0 then
         b.us = b.us + (now_us() - t0)
      end
      ctx = nil
      b.cb = b.cb + 1
      _c.callbacks = _c.callbacks + 1
      if self._sky_visibility ~= vis0 then
         b.vischanges = b.vischanges + 1
      end
      return unpack(rets)
   end
end

--[[
   The first optimization phase targets on_field_created, which runs
   _create_climate_listeners (whose install does a synchronous full sky
   pass, :757-760) and then IMMEDIATELY repeats the identical pass (:282)
   with no terrain mutation in between. Skip exactly that second call via
   a latch set after _create_climate_listeners and cleared on the same
   game loop -- the other callsite (:96, restore path) has no following
   check, so loop-once expiry keeps timer-phase checks untouched. Timer
   cadence, ray angles, weights and climate order remain unchanged.
   Kill switch v156_fix (default ON).
]]
local _fix_c = { dup_skipped = 0, latch_expired = 0, err = 0 }

local function _fas1()
   local FF = require 'stonehearth.components.farmer_field.farmer_field_component'
   assert(type(FF) == 'table', 'FarmerField missing')
   assert(rawget(FF, '_sperf_v156fix') == nil, 'fix already installed')
   -- (0.9.6.22c: both three lines down, text unchanged)
   for name, want in pairs({ _create_climate_listeners = { 739, 742 },
                             _check_sky_visibility = { 823, 826 } }) do
      local fn = FF[name]
      assert(type(fn) == 'function', name .. ' missing')
      local di = debug.getinfo(fn, 'S')
      local v261_body = name == '_create_climate_listeners'
         and rawget(FF, '_sperf_v261') == true
         and di.short_src:find('v254_field', 1, true) ~= nil
      assert(v261_body or (di.short_src:find('ace_farmer_field_component', 1, true)
         and (di.linedefined == want[1] or di.linedefined == want[2])),
         name .. ' moved: ' .. tostring(di.short_src) .. '@' .. tostring(di.linedefined))
   end
   FF._sperf_v156fix = true

   local old_create = FF._create_climate_listeners
   FF._create_climate_listeners = function(self, ...)
      local rets = { old_create(self, ...) }
      -- The install body already ran its own synchronous full pass.
      self._sperf_v156_latch = true
      local ok = pcall(function()
         radiant.on_game_loop_once('sperf v156 latch expiry', function()
            if self._sperf_v156_latch then
               self._sperf_v156_latch = nil
               _fix_c.latch_expired = _fix_c.latch_expired + 1
            end
         end)
      end)
      if not ok then
         self._sperf_v156_latch = nil
         _fix_c.err = _fix_c.err + 1
      end
      return unpack(rets)
   end

   local old_check = FF._check_sky_visibility
   FF._check_sky_visibility = function(self, ...)
      if self._sperf_v156_latch then
         self._sperf_v156_latch = nil
         _fix_c.dup_skipped = _fix_c.dup_skipped + 1
         return
      end
      return old_check(self, ...)
   end
end

function V156.install(ctxName)
   if _installed or ctxName ~= 'server' then
      return
   end
   _installed = true

   local fix_on = radiant.util.get_config('v156_fix', true) == true
   if fix_on then
      local okf, errf = pcall(_fas1)
      log:always('PATCH v156_fix %s%s',
         okf and 'INSTALLED (duplicate post-listener sky pass skipped)' or 'SKIPPED',
         okf and '' or (' err=' .. tostring(errf)))
   else
      log:always('PATCH v156_fix SKIPPED (kill switch)')
   end

   local enabled = radiant.util.get_config('v156_probe', false)
   if enabled ~= true then
      log:always('PATCH v156_probe SKIPPED (gate off)')
      if fix_on then
         -- Fix counters still get a FINAL line via their own interval.
         local ticks2 = 0
         local done2 = false
         local iv2 = nil
         iv2 = require('lib.telemetry_gate').enabled() and radiant.set_realtime_interval('sperf v156fix summary', 5000, function()
            if done2 then return end
            ticks2 = ticks2 + 1
            local sp = rawget(_G, 'aoc')
            local finished = sp and sp.benchmark_done == true
            if finished or ticks2 == 1 or ticks2 % 12 == 0 then
               log:always('V156FIX %s dup_skipped=%d latch_expired=%d err=%d',
                  finished and 'FINAL' or 'SUMMARY',
                  _fix_c.dup_skipped, _fix_c.latch_expired, _fix_c.err)
            end
            if finished then
               done2 = true
               if iv2 then iv2:destroy(); iv2 = nil end
            end
         end)
      end
      return
   end

   local ok, err = pcall(_probe)
   log:always('PATCH v156_probe %s%s',
      ok and 'INSTALLED (field-context ray/cell counters; never a benchmark dom)' or 'SKIPPED',
      ok and '' or (' err=' .. tostring(err)))
   if not ok then
      return
   end

   local ticks = 0
   local done = false
   local interval = nil
   interval = require('lib.telemetry_gate').enabled() and radiant.set_realtime_interval('sperf v156 summary', 5000, function()
      if done then
         return
      end
      ticks = ticks + 1
      local sp = rawget(_G, 'aoc')
      local finished = sp and sp.benchmark_done == true
      if finished or ticks == 1 or ticks % 12 == 0 then
         local parts = {}
         for d, b in pairs(_depth) do
            parts[#parts + 1] = string.format('d%d=[cb=%d rays=%d cells=%d blocked=%d vischg=%d ms=%.2f]',
               d, b.cb, b.rays, b.cells, b.blocked, b.vischanges, b.us / 1000)
         end
         log:always('V156PROBE %s callbacks=%d err=%d %s',
            finished and 'FINAL' or 'SUMMARY',
            _c.callbacks, _c.err, table.concat(parts, ' '))
      end
      if finished then
         done = true
         if interval then
            interval:destroy()
            interval = nil
         end
      end
   end)
end

return V156
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 0f9c47ad
