--[[
   V-1114 An alga whose next size needs water that is not there keeps its size (kill switch mods.aoc.v1114_fix=false;
   server, ACE only, MPGate first). Player report 2026-11-13: algae in shallow water kept dropping algae.

   ACE's algae grow by evolve: cut -> sprout -> small -> medium -> large (stonehearth_ace/entities/algae, the same
   values in all three colours). Every size carries stonehearth_ace:aquatic_object with destroy_if_out_of_water and
   its own water_signal_region: the sprout its own block (y 0-1), small y 2-3, medium and large y 3-4. ACE's evolve
   (ace_evolve_component.lua:145-170) does not ask whether the next size has its water. A sprout in water one or two
   blocks deep becomes a small alga with nothing in its region; the new alga's first measurement
   (water_signal.lua:344-390 through _get_water :423-436 and set_water_exists :227-237, where nil -> false is a
   change) reaches AquaticObjectComponent:_on_water_exists_changed (aquatic_object_component.lua:78-99), which queues
   the removal (:96-98, :133-141), and the next water-signal tick kills it. The kill drops 1-2 algae
   (stonehearth:loot_drops) and leaves a cut (stump_component.lua:22-56) that grows up again: algae for nothing, every
   three days, from every such place. A small alga in water exactly three blocks deep does the same one size up.

   Fix: a wrapper outside whatever holds EvolveComponent.evolve (ACE's pinned body, or V-400's wrapper on it). Before
   that body runs, the next stage's own requirement is tested where the plant stands, with the test that would remove
   it: the aquatic_object data the next stage's component reads (entities.lua:609-638), its water_signal_region loaded
   and moved to the plant's grid location the way the signal does (aquatic_object_component.lua:46-50,
   water_signal.lua:105-110), and water = an entity with a stonehearth:water component among
   radiant.terrain.get_entities_in_region of that region (water_signal.lua:423-436, :228). No water: the plant keeps
   its size and its clock starts over through ACE's own _start_evolve_timer (pinned, :172-181), the call ACE makes
   when a transform is refused (:164-167). No depth is written here; the regions are ACE's data.
   Every other call runs the body that was installed before: a next stage without destroy_if_out_of_water or without
   its own water_signal_region, a list of next stages (ACE draws one), a plant that is not in the world, a test that
   raises. Nothing is saved and the component gets no new field.
]]

local MPGate = require 'lib.mp_gate'

local V1114 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1114'))
local _installed = false
local _c = { asked = 0, held = 0, mp = 0, faults = 0, delivered = 0 }
V1114.counters = _c
V1114._cell_active = false

local CLASS = 'stonehearth.components.evolve.evolve_component'
local AQUATIC = 'stonehearth_ace:aquatic_object'
V1114.PIN_EVOLVE = { 'stonehearth_ace/monkey_patches/ace_evolve_component.lua', 145, 170, '376c51f1:1411' }
V1114.PIN_START = { 'stonehearth_ace/monkey_patches/ace_evolve_component.lua', 172, 181, '1b53595b:517' }

V1114._deps = {
   body_hash = function(fn) return require('patches.thought_icon_guard').body_hash(fn) end,
   location = function(e) return radiant.entities.get_world_grid_location(e) end,
   aquatic = function(uri) return radiant.entities.get_component_data(uri, AQUATIC) end,
   region = function(json)
      local r = _radiant.csg.Region3()
      r:load(json)
      return r
   end,
   entities_in = function(region) return radiant.terrain.get_entities_in_region(region) end,
}

-- next-stage uri -> its water_signal_region, or false for a stage this fix leaves to ACE
local _needs = {}

function V1114._need(uri)
   local need = _needs[uri]
   if need == nil then
      local json = V1114._deps.aquatic(uri)
      need = false
      if type(json) == 'table' and json.destroy_if_out_of_water and json.water_signal_region ~= nil then
         need = V1114._deps.region(json.water_signal_region)
      end
      _needs[uri] = need
   end
   return need
end

-- WaterSignal:_get_water (water_signal.lua:423-436) and set_water_exists (:228): any water entity in the region
function V1114._water_in(region)
   for _, e in pairs(V1114._deps.entities_in(region)) do
      if e:get_component('stonehearth:water') then return true end
   end
   return false
end

-- true and the next stage's uri when that stage would be removed for want of water where the plant stands
function V1114._dry(self)
   local data = self._evolve_data
   local next_uri = data and data.next_stage
   if type(next_uri) ~= 'string' or next_uri == '' then return false end
   local need = V1114._need(next_uri)
   if not need then return false end
   local loc = V1114._deps.location(self._entity)
   if not loc then return false end
   return not V1114._water_in(need:translated(loc)), next_uri
end

function V1114._wrap(prev)
   return function(self, ...)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return prev(self, ...)
      end
      _c.asked = _c.asked + 1
      local ok, dry, next_uri = pcall(V1114._dry, self)
      if not ok then _c.faults = _c.faults + 1 end
      if not ok or not dry then
         return prev(self, ...)
      end
      -- a restart that raises leaves the plant to the body installed before, never without a clock
      if not pcall(self._start_evolve_timer, self) then
         _c.faults = _c.faults + 1
         return prev(self, ...)
      end
      _c.held = _c.held + 1
      if not V1114._cell_active and _c.delivered == 0 then
         _c.delivered = 1
         pcall(function() log:always('V1114 DELIVERED #1 a water plant kept its size and its growth clock started over: the next size (%s) needs water that is not there', tostring(next_uri)) end)
      end
   end
end

local function _src(fn)
   local d = debug.getinfo(fn, 'S')
   return tostring(d.source or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower(), d
end

local function _pinned(fn, pin)
   if type(fn) ~= 'function' then return false, 'missing' end
   local src, d = _src(fn)
   local h = V1114._deps.body_hash(fn)
   if src:sub(-#pin[1]) == pin[1] and d.linedefined == pin[2] and d.lastlinedefined == pin[3] and h == pin[4] then return true end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(h)
end

local function _aoc_owned(fn)
   return type(fn) == 'function' and _src(fn):find('aoc/patches/', 1, true) ~= nil
end

function V1114._install(EC)
   assert(type(EC) == 'table', 'EvolveComponent missing')
   assert(rawget(EC, '_aoc_v1114') == nil, 'already patched')
   local prev = EC.evolve
   local ok, why = _pinned(prev, V1114.PIN_EVOLVE)
   local owner = ok and 'ACE' or (_aoc_owned(prev) and 'AOC') or nil
   assert(owner, 'evolve is neither the pinned ACE body nor an AOC wrapper: ' .. tostring(why))
   local start = EC._start_evolve_timer
   local oks, whys = _pinned(start, V1114.PIN_START)
   assert(oks or _aoc_owned(start), '_start_evolve_timer is neither the pinned ACE body nor an AOC wrapper: ' .. tostring(whys))
   rawset(EC, '_aoc_v1114', true)
   EC.evolve = V1114._wrap(prev)
   return owner
end

function V1114.state()
   return { asked = _c.asked, held = _c.held, mp = _c.mp, faults = _c.faults, delivered = _c.delivered }
end

function V1114.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1114_fix', true) == false then
      log:always('PATCH v1114_fix SKIPPED (kill switch mods.aoc.v1114_fix=false)')
      return
   end
   if rawget(_G, 'stonehearth_ace') == nil then
      log:always('PATCH v1114_fix SKIPPED (ACE not present)')
      return
   end
   local ok, owner = pcall(function() return V1114._install(radiant.mods.require(CLASS)) end)
   if ok then pcall(function() require('lib.perf_counters').register('v1114', _c) end) end
   log:always('PATCH v1114_fix %s', ok and ('INSTALLED (an alga whose next size needs water that is not there keeps its size and its growth clock starts over, instead of growing, dying and dropping algae; evolve by ' .. tostring(owner) .. '; MP keeps ACE)')
      or ('SKIPPED err=' .. tostring(owner)))
end

return V1114
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 66308a3c
