--[[
   V-1512 (kill switch mods.aoc.v1512_fix, default on; server; with and without ACE: the body is the game's).

   When a building cannot be planned, Building:_on_plan_job_failed (building2/building.lua:832-858) shows each failed
   region for 30 s with stonehearth.debug_shapes:show_box(piece, Color4(255, 0, 0, 255), 30000,
   { material = 'materials/always_on_top.material.json' }). That pass's state is BlendMode = Replace
   (always_on_top_color.state), so the red covers everything and what stands in the way cannot be seen through it
   (Alviun 2026-12-01: a player's walls through trees solid red).

   The body is a replica of the pinned game body with one changed call: the same red at ALPHA on AOC's always-on-top
   material that blends (data/hshadow/aoc_plan_error.*: the same pass, BlendMode = Blend, no depth test). Which regions
   are drawn is unchanged (V-938 still narrows them), and so is everything after the drawing. (A first form that swapped
   the service's show_box for the duration of the call never took effect in the game, boot 213453: no receipt.) MP: the
   stock body.
]]

local MPGate = require 'lib.mp_gate'
local TIG = require 'patches.thought_icon_guard'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1512'))
local CLASS = 'stonehearth.components.building2.building'
V.PIN = { 'stonehearth/components/building2/building.lua', 832, 858, 'fcec352f:1642' }
V.MATERIAL = 'materials/aoc_plan_error.material.json'
V.ALPHA = 115
local _c = { failures = 0, boxes = 0, mp = 0, delivered = 0 }
V.counters = _c
V._cell_active = false
local _installed, _wrapped = false, false

local function _receipt(n)
   if V._cell_active or _c.delivered ~= 0 then return end
   _c.delivered = 1
   pcall(function() log:always('V1512 DELIVERED #1 a building plan failure drew its %d red box(es) see-through', n) end)
end

-- replica of building.lua:832-858 with the one marked change
function V._replica(self, payload, color4)
   color4 = color4 or _radiant.csg.Color4
   self:_destory_plan_job_listeners()

   for _, piece in ipairs(payload) do
      -- V-1512: the game's red, see-through, on AOC's blending always-on-top material
      stonehearth.debug_shapes:show_box(piece, color4(255, 0, 0, V.ALPHA), 30000, {
            material = V.MATERIAL
         })
      _c.boxes = _c.boxes + 1
   end
   self._sv._building_job:destroy()
   self._sv._building_job = nil
   self._sv.building_status = stonehearth.constants.building.building_status.NONE
   self._sv.plan_job_status = stonehearth.constants.building.plan_job_status.PLANNING_ERROR_GENERIC

   --TODO: for now, just clean out our structures, since a new plan will regenerate them.
   --Eventually, we can just use a diffing mechanism to avoid this.
   for _, s in pairs(self._sv._structures) do
      radiant.entities.destroy_entity(s)
   end
   self._sv._structures = {}

   for _, f in pairs(self._sv._fixtures) do
      radiant.entities.destroy_entity(f)
   end
   self._sv._fixtures = {}

   self.__saved_variables:mark_changed()
end

function V._wrap(orig, color4)
   return function(self, payload, ...)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return orig(self, payload, ...)
      end
      _c.failures = _c.failures + 1
      V._replica(self, payload, color4)
      _receipt(#payload)
   end
end

function V._install(Building)
   assert(type(Building) == 'table', 'Building class missing')
   assert(rawget(Building, '_aoc_v1512') == nil, 'already patched')
   local fn = Building._on_plan_job_failed
   local ok, why = TIG._matches(fn, V.PIN)
   assert(ok, '_on_plan_job_failed is not the pinned game body: ' .. tostring(why))
   Building._aoc_v1512 = true
   Building._on_plan_job_failed = V._wrap(fn)
end

function V.state()
   local out = { installed = _wrapped and 1 or 0 }
   for k, v in pairs(_c) do out[k] = v end
   return out
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v1512_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v1512_fix', true) == false then
      log:always('PATCH v1512_fix SKIPPED (kill switch mods.aoc.v1512_fix=false)')
      return
   end
   local ok, err = pcall(function() V._install(radiant.mods.require(CLASS)) end)
   _wrapped = ok
   if not ok then
      log:always('PATCH v1512_fix SKIPPED err=%s', tostring(err))
      return
   end
   pcall(function() require('lib.perf_counters').register('v1512', _c) end)
   log:always('PATCH v1512_fix INSTALLED (a failed building plan draws its red see-through; MP runs the stock body)')
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 09d23605
