--[[
   V-910 a builder fetching building material prefers the nearer building (gate v910_fix, DEFAULT OFF: parked; only
   mods.aoc.v910_fix=true installs it; SP only via lib.mp_gate).

   Parked 2026-10-31 (build world ace_asc_t1_a, fix cells_fix_20261031_081119 / control cells_control_20261031_082005):
   house changes per citizen and day 11.9 vs 13.2 and every citizen still worked on all six houses, while the last
   houses finished later (all done 57.0 vs 51.5 h): builders gather on the nearest buildings and the far ones lag,
   against Alviun's limit that building everything must not take longer.

   Defect (ACE ai/actions/fabrication/collect_building_material.lua:22-54; CR-160). Every building under construction
   offers a "collect <material>" task per material; its utility is 1 - banked/range (ACE's MIN 50, MAX 250), the same
   wherever the builder stands. A builder therefore carries material to whichever building has least banked, then builds
   at the chunk nearest to that building, and the next fetch sends it elsewhere again: every builder ends up working on
   every building (Alviun 2026-10-30, six houses 30-80 blocks apart).

   Fix (Alviun's three limits: no lock, no loss to other hauling, no slower finish). The live start_thinking (ACE's, or
   AOC's V-203 replica at v203_material.lua:64-113, which owns the slot by default) runs unchanged with a proxy `ai` whose
   set_utility scales the value by (1 - W) + W * (nearest + K) / (here + K), where here is the builder's distance to this
   building and nearest its distance to the nearest building that also has this material left to bank. Every other
   member of `ai` is the real one, methods bound to it. The nearest such building keeps the utility exactly; a farther
   one with the same need ranks lower, and one that is much emptier still wins (a nearly empty bank outweighs W). The
   utility is never raised, so collecting never gains on hauling, restocking or any other task, and a building with
   nothing to bank offers nothing to keep a builder. Unknown positions keep the utility.
]]

local MPGate = require 'lib.mp_gate'

local V910 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v910'))
local _installed = false
local _active = false
local _c = { thinks = 0, scaled = 0, nearest = 0, unknown = 0, mp = 0, err = 0, delivered = 0 }
V910.counters = _c
V910._cell_active = false
V910.W = 0.5
V910.K = 10

local ALIAS = 'stonehearth_ace:actions:fabrication:collect_building_material'
local FILE = 'stonehearth_ace/ai/actions/fabrication/collect_building_material.lua'
local PIN = { 22, 54, 'e796fb3f:2173' }
V910.PIN = PIN
-- AOC's own V-203 replica of the same body, shipped in this build (marker _sperf_v203)
local V203_FILE = 'patches/v203_material.lua'
local V203_SPAN = { 64, 113 }

-- grid distance in x/z from p to the building's bounds (0 inside)
local function _dist(p, building)
   local bc = building:get_component('stonehearth:build2:building')
   local b = bc and bc:get_bounds()
   if not b then return nil end
   local dx = math.max(b.min.x - p.x, 0, p.x - (b.max.x - 1))
   local dz = math.max(b.min.z - p.z, 0, p.z - (b.max.z - 1))
   return math.sqrt(dx * dx + dz * dz)
end

-- the factor for the utility of fetching `material` to `building`, for a builder at p
function V910.factor(p, entity, building, material)
   if not p then
      _c.unknown = _c.unknown + 1
      return 1
   end
   local here = _dist(p, building)
   if not here then
      _c.unknown = _c.unknown + 1
      return 1
   end
   local nearest = here
   local player_id = radiant.entities.get_player_id(building)
   for _, other in stonehearth.building._sv.buildings:each() do
      if other ~= building and other:is_valid() and radiant.entities.get_player_id(other) == player_id then
         local oc = other:get_component('stonehearth:build2:building')
         local rem = oc and oc:currently_building() and oc:get_remaining_resource_cost(entity)
         if rem and rem[material] ~= nil then
            local d = _dist(p, other)
            if d and d < nearest then nearest = d end
         end
      end
   end
   if here <= nearest then
      _c.nearest = _c.nearest + 1
      return 1
   end
   _c.scaled = _c.scaled + 1
   -- K blocks of slack: standing inside the nearest building (distance 0) must not cut every other one to 1 - W
   return (1 - V910.W) + V910.W * ((nearest + V910.K) / (here + V910.K))
end

local function _receipt()
   if V910._cell_active or _c.delivered ~= 0 then return end
   _c.delivered = 1
   pcall(function() log:always('V910 DELIVERED #1 a builder fetching material ranked a farther building with the same need below the nearer one') end)
end

-- the real ai with set_utility scaled; the action's listeners keep this proxy, so later readiness changes scale too
function V910._scaled_ai(ai, entity, args)
   local proxy = {}
   function proxy.set_utility(_, u)
      local f = 1
      local okf, res = pcall(V910.factor, ai.CURRENT and ai.CURRENT.location, entity, args.building, args.material)
      if okf and type(res) == 'number' and res <= 1 then f = res else _c.err = _c.err + 1 end
      if f < 1 then _receipt() end
      return ai:set_utility(u * f)
   end
   return setmetatable(proxy, { __index = function(_, k)
      local v = ai[k]
      if type(v) == 'function' then
         return function(_, ...) return v(ai, ...) end
      end
      return v
   end })
end

function V910._make(inner)
   return function(self, ai, entity, args)
      if not _active or MPGate.latched() then
         if MPGate.latched() then _c.mp = _c.mp + 1 end
         return inner(self, ai, entity, args)
      end
      _c.thinks = _c.thinks + 1
      return inner(self, V910._scaled_ai(ai, entity, args), entity, args)
   end
end

local function _src(fn)
   local d = debug.getinfo(fn, 'S')
   return tostring(d.source):gsub('^@', ''):gsub('\\', '/'):lower(), d.linedefined, d.lastlinedefined
end

local function _install()
   assert(rawget(_G, 'stonehearth_ace'), 'ACE not present (vanilla mode)')
   local f = radiant.mods.load_script(ALIAS)
   local base = type(f) == 'table' and rawget(f, '_base_action')
   assert(type(base) == 'table' and base.does == 'stonehearth_ace:collect_building_material', ALIAS .. ' is not the ACE action')
   assert(rawget(base, '_aoc_v910') == nil, 'already patched')
   local fn = rawget(base, 'start_thinking')
   assert(type(fn) == 'function', 'start_thinking missing')
   local src, a, b = _src(fn)
   local owner
   if src:sub(-#FILE) == FILE and a == PIN[1] and b == PIN[2] then
      local h, why = require('patches.v630_legacylist').body_hash(fn)
      assert(h == PIN[3], 'start_thinking body differs: read ' .. tostring(h or why) .. ' pinned ' .. PIN[3])
      owner = 'ACE'
   elseif rawget(base, '_sperf_v203') == true and src:sub(-#V203_FILE) == V203_FILE and a == V203_SPAN[1] and b == V203_SPAN[2] then
      owner = 'V-203'
   else
      error('start_thinking is neither ACE nor V-203: ' .. src .. ':' .. tostring(a) .. '-' .. tostring(b))
   end
   rawset(base, 'start_thinking', V910._make(fn))
   rawset(base, '_aoc_v910', true)
   return owner
end

function V910.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v910_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   local gate = radiant.util.get_config('v910_fix')
   if gate == nil then
      log:always('PATCH v910_fix SKIPPED (default off; parked: slower total build time in its fix/control pair)')
      return
   end
   if gate ~= true then
      log:always('PATCH v910_fix SKIPPED (kill switch mods.aoc.v910_fix=%s)', tostring(gate))
      return
   end
   local ok, owner = pcall(_install)
   if not ok then
      log:always('PATCH v910_fix SKIPPED (fault: %s)', tostring(owner))
      return
   end
   _active = true
   pcall(function() require('lib.perf_counters').register('v910', _c) end)
   log:always('PATCH v910_fix INSTALLED (fetching building material ranks a farther building with the same need lower, by %.1f at most, over %s\'s start_thinking; never raised; MP keeps stock)',
      V910.W, tostring(owner))
end

V910._set_active = function(on) _active = on == true end

return V910
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file e3da133e
