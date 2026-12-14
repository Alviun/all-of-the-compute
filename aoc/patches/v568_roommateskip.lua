--[[
   V-568 (P8; gate v568_fix, default ON since its fix/control cells (G1012 3/0, C-720); kill switch
   mods.aoc.v568_fix=false; SP-only via lib.mp_gate):
   stock SleepinessObserver:_check_for_shared_room (ai/observers/sleepiness_observer.lua:75-116) raycasts to the user
   of every occupied bed nearby, although the only result of a clear ray is _mark_has_roommate (:128-133) setting two
   _has_roommate flags to true. In a dense sheltered dormitory each sleeper keeps raycasting pairs whose flags are both
   already true (start_sleeping :179-201 resets only the sleeper's own flag per episode).

   Fix: a pinned replica of :75-116. The source origin, the whole bed scan, the mount add_component/get_user and the
   wall predicate are the original's. Only when the sleeper's flag is exactly true AND the existing observer of the
   other user (radiant.entities.get_observer, the getter _mark_has_roommate uses) has its flag exactly true -- and
   the live getter / _mark_has_roommate are the pinned ones -- is that pair's target origin, ray and mark skipped:
   marking it again would set two flags that are already true. No early loop exit (a later pair may still need its
   mark), no cache, no persistence; a missing/foreign observer or a failing lookup takes the original pair path.

   Receipt: one bounded `V568 DELIVERED #1` the first time a real (non-cell) check skipped a pair's ray.
]]

local MPGate = require 'lib.mp_gate'

local V568 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v568'))
local _installed = false
local _c = { checks = 0, rays = 0, skipped = 0, cell_skipped = 0, delegated_mp = 0, delivered = 0 }
V568.counters = _c
V568._cell_active = false
V568.orig = nil

local OBS = 'ai/observers/sleepiness_observer.lua'
local PINS = {
   check = { OBS, 75, 116, '72656d4e:1801' },
   beds_nearby = { OBS, 118, 126, 'ac88056a:686' },
   mark = { OBS, 128, 133, '76a0b69c:313' },
   stock_start_sleeping = { OBS, 179, 201, '08863ef8:861' },   -- ACE's _ace_old_start_sleeping: the per-episode reset (:186)
   ace_start_sleeping = { 'monkey_patches/ace_sleepiness_observer.lua', 43, 46, 'adcba92e:197' },   -- the live start_sleeping delegates to it
   ray_origin = { 'ai/lib/raycast_lib.lua', 20, 25, '13f56013:349' },
   ray_filtered = { 'ai/lib/raycast_lib.lua', 27, 42, '17253c5e:485' },
   get_observer = { 'modules/entities.lua', 670, 674, '7a758a2c:296' },
}
V568.PINS = PINS
local OBSERVER_URI = 'stonehearth:observers:sleepiness'

function V568.body_hash(fn)
   if type(fn) ~= 'function' or type(string.dump) ~= 'function' then return nil, 'no dump' end
   local ok, d = pcall(require('lib.body_dump').dump, fn)
   if not ok or type(d) ~= 'string' or #d < 21 then return nil, 'dump failed' end
   local sizet = d:byte(9)
   if sizet ~= 4 and sizet ~= 8 then return nil, 'unexpected size_t ' .. tostring(sizet) end
   local len = 0
   for k = sizet, 1, -1 do len = len * 256 + d:byte(12 + k) end
   local body = d:sub(12 + sizet + len + 1)
   if #body == 0 then return nil, 'empty body' end
   local h = 5381
   for k = 1, #body do
      h = (h * 33 + body:byte(k)) % 4294967296
   end
   return string.format('%08x:%d', h, #body)
end

local function _pin(fn, name)
   local p = PINS[name]
   assert(type(fn) == 'function', name .. ' missing')
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source):gsub('^@', ''):gsub('\\', '/'):lower()
   assert(src:sub(-#p[1]) == p[1] and d.linedefined == p[2] and d.lastlinedefined == p[3],
      name .. ' drifted: ' .. src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   local h, why = V568.body_hash(fn)
   assert(h == p[4], name .. ' body differs: read ' .. tostring(h or why) .. ' pinned ' .. p[4])
end

local RaycastLib, MARK, GET_OBSERVER = nil, nil, nil

local function _skip(self, user)
   if self._has_roommate ~= true or self._mark_has_roommate ~= MARK or radiant.entities.get_observer ~= GET_OBSERVER then
      return false
   end
   local ok, other = pcall(GET_OBSERVER, user, OBSERVER_URI)
   return ok and type(other) == 'table' and other._has_roommate == true
end

local function _skipped()
   if V568._cell_active then
      _c.cell_skipped = _c.cell_skipped + 1
      return
   end
   _c.skipped = _c.skipped + 1
   if _c.delivered == 0 then
      _c.delivered = 1
      log:always('V568 DELIVERED #1 a shared-room check skipped the ray to a roommate whose flag and its own were already true')
   end
end

-- stock sleepiness_observer.lua:75-116; a pair whose two flags are already exactly true skips its ray and mark
function V568._fixed(self, bed)
   local raycast_origin = RaycastLib.get_raycast_origin(self._entity)
   local bed_id = bed:get_id()
   local other_beds = self:_get_beds_nearby()
   other_beds[bed_id] = nil -- don't include the bed we're sleeping in

   local is_wall = function(location)
         if not _physics:is_blocked(location, 0) then
            return false
         end

         local entities = radiant.terrain.get_entities_at_point(location)

         for id, entity in pairs(entities) do
            -- check for terrain
            if id == radiant._root_entity_id then
               return true
            end
            -- check for buildings (e.g. walls)
            if (entity:get_component('stonehearth:construction_data') or
                entity:get_component('stonehearth:build2:structure')) then
               return true
            end
         end

         return false
      end

   for other_bed_id, other_bed in pairs(other_beds) do
      local mount_component = other_bed:add_component('stonehearth:mount')
      local user = mount_component:get_user()

      if user then
         if _skip(self, user) then
            _skipped()
         else
            _c.rays = _c.rays + 1
            local raycast_target = RaycastLib.get_raycast_origin(user)
            local end_point = RaycastLib.shoot_ray_filtered(raycast_origin, raycast_target, is_wall)

            if end_point == raycast_target then
               self:_mark_has_roommate(user)
            end
         end
      end
   end
end

function V568._wrap(C)
   local old = rawget(C, '_check_for_shared_room')
   V568.orig = old
   C._aoc_v568 = true
   C._check_for_shared_room = function(self, bed)
      if MPGate.latched_for('v568_fix') then
         _c.delegated_mp = _c.delegated_mp + 1
         return old(self, bed)
      end
      _c.checks = _c.checks + 1
      return V568._fixed(self, bed)
   end
end

local function _install()
   local C = radiant.mods.require('stonehearth.ai.observers.sleepiness_observer')
   RaycastLib = radiant.mods.require('stonehearth.ai.lib.raycast_lib')
   assert(type(C) == 'table' and type(RaycastLib) == 'table', 'sleepiness observer / raycast lib missing')
   assert(rawget(C, '_aoc_v568') == nil, 'already patched')
   _pin(rawget(C, '_check_for_shared_room'), 'check')
   _pin(rawget(C, '_get_beds_nearby'), 'beds_nearby')
   _pin(rawget(C, '_mark_has_roommate'), 'mark')
   _pin(rawget(C, 'start_sleeping'), 'ace_start_sleeping')
   _pin(rawget(C, '_ace_old_start_sleeping'), 'stock_start_sleeping')
   _pin(RaycastLib.get_raycast_origin, 'ray_origin')
   _pin(RaycastLib.shoot_ray_filtered, 'ray_filtered')
   _pin(radiant.entities.get_observer, 'get_observer')
   MARK = rawget(C, '_mark_has_roommate')
   GET_OBSERVER = radiant.entities.get_observer
   V568._wrap(C)
end

function V568.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v568_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v568_fix', true) == false then
      log:always('PATCH v568_fix SKIPPED (kill switch mods.aoc.v568_fix=false)')
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v568_fix %s', ok and 'INSTALLED (a shared-room pair whose two roommate flags are already true skips its ray; flags, scan and marks otherwise stock; MP delegates to stock)' or ('SKIPPED err=' .. tostring(err)))
   if ok then
      pcall(function() require('lib.perf_counters').register('v568', _c) end)
   end
end

return V568
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file e991cfc0
