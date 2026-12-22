
local V156Ray = {}

local RF = require 'lib.runtime_fault'
local _installed = false
local _shadow = false
local _depth = 0
local _s = { raw_clear = 0, fallback = 0, fault = 0, mismatch = 0 }
V156Ray.scounters = _s
function V156Ray._get_depth() return _depth end

function V156Ray._preflight(shoot, blocked, source, destination)
   local endpoint = shoot(source, destination)
   if endpoint ~= nil
         and endpoint:to_closest_int() == destination:to_closest_int()
         and blocked(endpoint) == false then
      return true
   end
   return false
end

local function _shoot(source, destination)
   return _physics:shoot_ray(source, destination, true, 0)
end
local function _blocked(p)
   return _physics:is_blocked(p, 0)
end

local function _install()
   assert(rawget(_G, 'stonehearth_ace'), 'ACE not present')
   local info = radiant.resources.load_json('/stonehearth_ace/version.json')
   assert(info and require('lib.ace_version').known(info.version, 'v156_ray'), require('lib.ace_version').why('v156_ray'))

   assert(_physics ~= nil and _physics.shoot_ray ~= nil, '_physics.shoot_ray saknas')
   assert(_physics.is_blocked ~= nil, '_physics.is_blocked saknas')

   local RL = require 'stonehearth.ai.lib.raycast_lib'
   assert(type(RL) == 'table', 'RaycastLib saknas')
   assert(rawget(RL, '_sperf_v156ray') == nil, 'already patched')
   local db = debug.getinfo(RL.is_sight_blocked, 'S')
   assert(db.short_src:find('ace_raycast_lib', 1, true)
      and db.linedefined == 4 and db.lastlinedefined == 27,
      'is_sight_blocked moved/wrapped: ' .. tostring(db.short_src)
      .. '@' .. tostring(db.linedefined) .. '-' .. tostring(db.lastlinedefined))

   local FF = require 'stonehearth.components.farmer_field.farmer_field_component'
   assert(type(FF) == 'table', 'FarmerField saknas')
   assert(rawget(FF, '_sperf_v156ray') == nil, 'field already patched')
   local di = debug.getinfo(FF._check_sky_visibility, 'S')
   assert((di.short_src:find('ace_farmer_field_component', 1, true) and (di.linedefined == 823 or di.linedefined == 826))
      or di.short_src:find('v156_probe', 1, true),
      '_check_sky_visibility okand agare: ' .. tostring(di.short_src)
      .. '@' .. tostring(di.linedefined))
   RL._sperf_v156ray = true
   FF._sperf_v156ray = true

   local old_blocked_check = RL.is_sight_blocked
   RL.is_sight_blocked = function(source, destination, ignore_entity_fn)
      if _depth > 0 then
         local okP, clear = pcall(V156Ray._preflight, _shoot, _blocked, source, destination)
         if not okP then
            RF.once('v156.preflight', clear)
         end
         if _shadow then
            local real = old_blocked_check(source, destination, ignore_entity_fn)
            if okP and clear then
               _s.raw_clear = _s.raw_clear + 1
               if real ~= false then
                  _s.mismatch = _s.mismatch + 1
               end
            elseif not okP then
               _s.fault = _s.fault + 1
            else
               _s.fallback = _s.fallback + 1
            end
            return real
         end
         if okP and clear then
            return false   -- The precheck certifies an unobstructed line of sight.
         end
      end
      return old_blocked_check(source, destination, ignore_entity_fn)
   end

   local old_check = FF._check_sky_visibility
   FF._check_sky_visibility = function(self, ...)
      _depth = _depth + 1
      -- V301-EXEMPT: Failures are reported through the owning result channel.
      local rets = { pcall(old_check, self, ...) }
      _depth = _depth - 1
      if not rets[1] then
         error(rets[2], 0)
      end
      return unpack(rets, 2)
   end
end

-- ==== Cell ================================================================
local function _run_cell(k)
   local Point3 = _radiant.csg.Point3
   local RL = require 'stonehearth.ai.lib.raycast_lib'
   local FF = require 'stonehearth.components.farmer_field.farmer_field_component'
   assert(rawget(RL, '_sperf_v156ray') == true, 'v156_ray ej installerad')

   local dest = Point3(10, 20, 30)

   local ok1 = V156Ray._preflight(function() return Point3(10, 20, 30) end,
      function() return false end, Point3(0, 0, 0), dest)
   k.pf_clear = (ok1 == true) and 1 or 0

   local ok2 = V156Ray._preflight(function() return Point3(10, 20, 30) end,
      function() return true end, Point3(0, 0, 0), dest)
   k.pf_blocked = (ok2 == false) and 1 or 0

   local ok3 = V156Ray._preflight(function() return nil end,
      function() return false end, Point3(0, 0, 0), dest)
   k.pf_nil = (ok3 == false) and 1 or 0

   local ok4 = V156Ray._preflight(function() return Point3(10, 19, 30) end,
      function() return false end, Point3(0, 0, 0), dest)
   k.pf_mismatch = (ok4 == false) and 1 or 0

   local ok5 = pcall(V156Ray._preflight, function() error('v156 injected') end,
      function() return false end, Point3(0, 0, 0), dest)
   k.pf_fault = (ok5 == false) and 1 or 0

   local base = _s.raw_clear + _s.fallback + _s.fault
   local p0 = radiant.terrain.get_point_on_terrain(Point3(0, 0, 0))
   RL.is_sight_blocked(p0 + Point3(0, 1, 0), p0 + Point3(0, 90, 0), nil)
   k.ctx_gate = ((_s.raw_clear + _s.fallback + _s.fault) == base) and 1 or 0

   local fake = setmetatable({
      _sv = { size = { x = 1, y = 1 } },
      _location = radiant.terrain.get_point_on_terrain(Point3(30, 0, 30)),
      _sky_visibility = nil,
      _update_climate = function() end,
   }, { __index = FF })
   local m0 = _s.mismatch
   base = _s.raw_clear + _s.fallback + _s.fault
   FF._check_sky_visibility(fake, nil)
   local counted = (_s.raw_clear + _s.fallback + _s.fault) - base
   k.live_rays = (counted == 5 and _s.mismatch == m0
      and type(fake._sky_visibility) == 'number') and 1 or 0

   local bad = setmetatable({ _sv = {} }, { __index = FF })
   local okE = pcall(function() FF._check_sky_visibility(bad, nil) end)
   k.nest_restore = ((not okE) and V156Ray._get_depth() == 0) and 1 or 0
end

function V156Ray.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v156ray'))
   if radiant.util.get_config('v156_ray', true) ~= true then
      log:always('PATCH v156_ray SKIPPED (kill switch mods.aoc.v156_ray=false)')
      return
   end
   _shadow = radiant.util.get_config('v156_ray_shadow', false) == true
   local ok, err = pcall(_install)
   log:always('PATCH v156_ray %s%s',
      ok and ('INSTALLED (raw clear-sight certificate' .. (_shadow and ', SHADOW' or '') .. ')') or 'SKIPPED',
      ok and '' or (' err=' .. tostring(err)))
   if not ok then
      return
   end

   if _shadow then
      local ticks = 0
      local done = false
      local interval = nil
      interval = radiant.set_realtime_interval('sperf v156ray shadow', 5000, function()
         if done then return end
         ticks = ticks + 1
         local sp = rawget(_G, 'aoc')
         local finished = sp and sp.benchmark_done == true
         if finished or ticks % 12 == 0 then
            log:always('V156RAY %s raw_clear=%d fallback=%d fault=%d mismatch=%d',
               finished and 'FINAL' or 'SUMMARY',
               _s.raw_clear, _s.fallback, _s.fault, _s.mismatch)
         end
         if finished then
            done = true
            if interval then interval:destroy(); interval = nil end
         end
      end)
   end

   if radiant.util.get_config('v156_ray_cell', false) == true then
      local nonce = tostring(radiant.util.get_config('v156_nonce', 'none'))
      radiant.set_realtime_timer('v156ray cell start', 25000, function()
         local k = { pf_clear = -1, pf_blocked = -1, pf_nil = -1, pf_mismatch = -1,
                     pf_fault = -1, ctx_gate = -1, live_rays = -1, nest_restore = -1, err = 0 }
         local okc, errc = pcall(_run_cell, k)
         if not okc then
            k.err = k.err + 1
            log:always('V156RAYCELL korfel: %s', tostring(errc))
         end
         log:always('V156RAYCELL RESULT nonce=%s schema=1 pf_clear=%d pf_blocked=%d pf_nil=%d pf_mismatch=%d pf_fault=%d ctx_gate=%d live_rays=%d nest_restore=%d err=%d',
            nonce, k.pf_clear, k.pf_blocked, k.pf_nil, k.pf_mismatch,
            k.pf_fault, k.ctx_gate, k.live_rays, k.nest_restore, k.err)
      end)
   end
end

return V156Ray
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 8650da0c
