--[[
   V-600 (gate v600_fix, default ON since 2026-09-12 -- G-932 GO for the range-only scope after the
   batch186 fix/control matrix; kill switch mods.aoc.v600_fix=false; blue contract 2026-09-11, G-914): ACE's
   CombatService:location_in_range (monkey_patches/ace_combat_service.lua:642-655) documents the
   elevation formula R*sqrt(1+2*h/R) with h = attacker.y - target.y, but its guard (:646) rejects
   h >= R/2 -- the attacker standing HIGH above the target, exactly the shots the formula allows
   and extends -- while h < -R/2 (the attacker far BELOW) reaches a negative square root. Every
   ranged consumer runs through it: in_range (:619-640, before line of sight), the ranged attack
   abort, the training/turret targetable checks and MoveToTargetableLocation:_find_location
   (ai/actions/combat/move_to_targetable_location_action.lua:139-190, :180).

   Fix, range-only (G-914: NOT a universal melee/leash policy): the public location_in_range stays
   the captured shipped body, untouched, for every caller. A replica of in_range (:619-640) sends
   only the weapon_data.range branch, with a computed positive finite R, to a private predicate
   that rejects h < -R/2 and keeps R*sqrt(1+2*h/R) (at h = -R/2 only zero horizontal distance
   passes); reach, default and invalid shapes use the shipped public branch. _find_location's
   single direct location_in_range call (:180) goes to the same private predicate after the same
   R gate; no global method swap. Range modifiers, target/location validity, traversal, LOS,
   leash, RNG, readiness/abort and the search order are the shipped lines; MPGate.latched() is
   the first branch of both wrappers (shipped bodies in multiplayer).

   One bounded `V600 DELIVERED #1` receipt the first time a natural ranged check differs from the
   shipped verdict (a downward shot the shipped guard refused, or a below-range shot the shipped
   body only refused through a NaN); cell provenance goes to cell_changed.

   V-190 (gate v190_fix, default on after its native fix/control cells; kill switch mods.aoc.v190_fix=false;
   G-1165 contract; only inside this effective
   seek body): the candidates' direct-path end-point queries share ONE native direct path finder
   per _find_location call, created at the first query and passed as the helper's fifth argument
   (references/radiant/modules/terrain.lua:410-433 already takes it). Every query still runs all
   setters, its own get_path and Path, is_empty and a copied finish point; candidates, region and
   slices, the checked set, range/LOS, early return and error order are unchanged. No result cache,
   no finder kept between calls, no global swap; a nested call owns its own finder. Admission pins
   the helper (span + body) and the native constructor identity; each query re-checks both, the
   kill state and MP, and on any difference the rest of the call runs the current helper with its
   four arguments. With R600 off nothing here runs. Receipt: one bounded `V190 DELIVERED #1` the
   first time a natural call served a second query from its finder.
   Native certificate (G-1173): a C function alone is not the engine binding (coroutine.wrap returns one too). The
   constructor and class_info must have the luabind function form (a C closure with LUABIND_NUPS upvalues; Lua can
   build such a closure only through library factories that cannot wrap a call), and the first finder the admitted
   constructor returns must be a userdata of class DirectPathFinder whose five methods the helper calls have that form
   as well (once per admission: the constructor is checked by identity at every query). Anything else is no reuse:
   admission SKIPs, or the call runs the current helper with four arguments.
]]

local MPGate = require 'lib.mp_gate'

local V600 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v600'))
local _installed = false
local _c = {
   checks = 0, ranged = 0, reach_or_default = 0, invalid_range = 0, seek_checks = 0, seek_ranged = 0,
   changed_allow = 0, changed_reject = 0, cell_changed = 0, delivered = 0, delegated_mp = 0,
   v190_created = 0, v190_reused = 0, v190_cell_reused = 0, v190_drift = 0, v190_delivered = 0, v190_uncertified = 0,
   old_calls = 0, old_derived = 0,   -- V-927: shipped verdicts computed by the shipped body / derived without it
   v798_seeks = 0, v798_banded = 0, v798_band_levels = 0, v798_windows = 0, v798_no_origin = 0, v798_ties = 0, v798_delivered = 0,
}
V600.counters = _c
V600._cell_active = false

-- V-190 admission: { helper = <pinned terrain helper>, ctor = <native constructor>, ci = <class_info> } or nil
local _v190 = nil
local V190_HELPER_PIN = { 'terrain', 410, 433, 'ca9a390a:814' }
local LUABIND_NUPS = 2
local V190_CLASS = 'DirectPathFinder'
local V190_METHODS = { 'set_start_location', 'set_end_location', 'set_allow_incomplete_path', 'set_reversible_path', 'get_path' }

-- what='C' and the luabind closure's upvalue count; returns ok, description
function V600._luabind_native(f)
   if type(f) ~= 'function' then return false, type(f) end
   local d = debug.getinfo(f, 'Su')
   local what, nups = d and d.what, d and d.nups
   return what == 'C' and nups == LUABIND_NUPS, tostring(what) .. '/' .. tostring(nups)
end

-- the first finder of a call: a DirectPathFinder userdata whose helper-called methods are luabind functions
function V600._certify_finder(ci, finder)
   if type(finder) ~= 'userdata' then return false, 'finder is a ' .. type(finder) end
   local name = nil
   local ok, info = pcall(ci, finder)
   if ok and info ~= nil then
      local okn, n = pcall(function() return info.name end)
      if okn then name = n end
   end
   if name ~= V190_CLASS then return false, 'class ' .. tostring(name) end
   for _, m in ipairs(V190_METHODS) do
      local okm, f = pcall(function() return finder[m] end)
      local native, why = V600._luabind_native(okm and f or nil)
      if not native then return false, m .. ' is ' .. tostring(why) end
   end
   return true, V190_CLASS
end

function V600.body_hash(fn)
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
   for k = 1, #body do h = (h * 33 + body:byte(k)) % 4294967296 end
   return string.format('%08x:%d', h, #body)
end

local Point3 = _radiant.csg.Point3
local Cube3 = _radiant.csg.Cube3
local Region3 = _radiant.csg.Region3

local function _basename(short_src)
   local s = tostring(short_src):gsub('\\', '/')
   return s:match('([^/]+)%.lua$') or s
end

local function _pin(fn, name, src, lo, hi, lo2, hi2)  -- lo2/hi2: ACE 0.9.6.23b's span of the same text
   assert(type(fn) == 'function', name .. ' missing')
   local d = debug.getinfo(fn, 'S')
   assert(_basename(d.short_src) == src and ((d.linedefined == lo and d.lastlinedefined == hi) or (d.linedefined == lo2 and d.lastlinedefined == hi2)),
      name .. ' drifted: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   return fn
end

local function _positive_finite(r)
   return type(r) == 'number' and r > 0 and r < math.huge and r == r
end

-- The documented formula on its own domain: R*sqrt(1+2*h/R) needs h >= -R/2; at h = -R/2 the
-- adjusted range is zero, so only a target straight below at the same x/z passes.
function V600._ranged_in_range(attacker_location, target_location, range)
   local h = attacker_location.y - target_location.y
   if h < -0.5 * range then
      return false
   end
   local adjusted_range = range * math.sqrt(1 + 2 * h / range)
   local distance = Point3(attacker_location.x, 0, attacker_location.z):distance_to(Point3(target_location.x, 0, target_location.z))
   return distance <= adjusted_range
end

local _old_location_in_range = nil

-- V-927 (kill switch mods.aoc.v927_fix=false; Codex G-1253): the shipped verdict only feeds _record_change. Against
-- the pinned shipped body (ace_combat_service.lua:642-655, body hash below) it needs no second run where its arithmetic
-- is the corrected predicate's: h >= R/2 is its own early false, and on -R/2 <= h < R/2 both compute the same formula
-- and distance, so the corrected verdict is the shipped one. Anything else (lower domain, NaN h) still calls it.
V600.V927_LIR_HASH = '53cda1a0:654'; V600.V927_LIR_HASH_23B = 'bf55f33e:654'  -- ACE 0.9.6.23b, same text at 652-665
V600._v927_on = false
local function _shipped_verdict(svc, a, b, range, verdict)
   if V600._v927_on then
      local h = a.y - b.y
      if h >= 0.5 * range then
         _c.old_derived = _c.old_derived + 1
         return false
      end
      if h >= -0.5 * range and h < 0.5 * range then
         _c.old_derived = _c.old_derived + 1
         return verdict
      end
   end
   _c.old_calls = _c.old_calls + 1
   return _old_location_in_range(svc, a, b, range)
end

local function _record_change(shipped_verdict, verdict, kind)
   if shipped_verdict == verdict then
      return
   end
   if verdict then
      _c.changed_allow = _c.changed_allow + 1
   else
      _c.changed_reject = _c.changed_reject + 1
   end
   if V600._cell_active then
      _c.cell_changed = _c.cell_changed + 1
   elseif _c.delivered == 0 then
      _c.delivered = 1
      log:always('V600 DELIVERED #1 ranged %s verdict %s where the shipped elevation guard said %s (documented formula on its own domain)', tostring(kind), tostring(verdict), tostring(shipped_verdict))
   end
end

-- Replica of in_range (:619-640): the range branch goes to the private predicate.
function V600._in_range(self, attacker, target, weapon, attacker_location, target_location)
   _c.checks = _c.checks + 1
   if not (target and target:is_valid()) then
      return false
   end

   attacker_location = attacker_location or attacker:add_component('mob'):get_world_grid_location()
   target_location = target_location or target:add_component('mob'):get_world_grid_location()
   if not (attacker_location and target_location) then
      return false
   end

   local weapon_data = weapon and radiant.entities.get_entity_data(weapon, 'stonehearth:combat:weapon_data') or {}
   local range = weapon_data.range

   if range then
      range = self:get_weapon_range(attacker, weapon)
      if _positive_finite(range) then
         _c.ranged = _c.ranged + 1
         local verdict = V600._ranged_in_range(attacker_location, target_location, range)
         local shipped = _shipped_verdict(self, attacker_location, target_location, range, verdict)
         _record_change(shipped, verdict, 'in_range')
         return verdict
      end
      _c.invalid_range = _c.invalid_range + 1
   else
      range = weapon_data.reach or 1
      _c.reach_or_default = _c.reach_or_default + 1
   end

   return self:location_in_range(attacker_location, target_location, range)
end

-- V-798 (v798_fix, default on; kill switch mods.aoc.v798_fix=false; CR-882). The body builds the supported region of
-- the whole search cube (the sight radius around the archer, six levels) and reads, top level first, each level's
-- closest point to the target; the build is nearly all of a seek (2 175 of 2 229 us, cells_fix_20261120_070210). This
-- finds the same six points with less: the region's lowest level is the cube's own (ACE's _get_search_cube extrudes up
-- from the centre) whenever the archer's own column there is supported, so the slices start there; a level whose
-- closest point lies well inside a window around the target (4 or 8 blocks, cut to the level) has that point, since
-- every cell outside the window is farther; a window covering the cube with nothing in it proves the level empty; the
-- levels left are read from one band of the cube's whole area spanning only them. A closest point with another cell at
-- the same distance (in a window or the band) leaves the choice to the body: the whole region is built as before. No
-- cache, nothing kept between seeks. Game cell parity: 288 of 288 levels at four spots (cells_fix_20261213_130133).
V600.V798_WMAX = 8
V600.v798 = false
local function _supported(c)
   return _physics:get_supported_region(Region3(c:extruded('y', 1, 0)), 0):translated(Point3.unit_y)
end
local function _d2(p, q) local x, y, z = p.x - q.x, p.y - q.y, p.z - q.z; return x * x + y * y + z * z end
-- the closest point of a region that no other cell of it shares the distance of, or nil when two do
local function _unique_closest(region, target)
   local cp = region:get_closest_point(target)
   local rest = Region3(region)
   rest:subtract_point(cp)
   if not rest:empty() and math.abs(_d2(rest:get_closest_point(target), target) - _d2(cp, target)) < 1e-9 then return nil end
   return cp
end
-- levels[y] for y = max_height..0: the closest point of that level (false: empty), or nil: the body decides
function V600._v798_levels(cube, cell, target, max_height)
   local y0 = cube.min.y
   if _supported(Cube3(Point3(cell.x, y0, cell.z), Point3(cell.x + 1, y0 + 1, cell.z + 1))):empty() then
      _c.v798_no_origin = _c.v798_no_origin + 1
      return nil
   end
   local tx, tz = math.floor(target.x), math.floor(target.z)
   local levels, open = {}, {}
   for y = max_height, 0, -1 do
      local ly = y0 + y
      local decided = false
      local w = 4
      while w <= V600.V798_WMAX do
         local lo = Point3(math.max(cube.min.x, tx - w), ly, math.max(cube.min.z, tz - w))
         local hi = Point3(math.min(cube.max.x, tx + w + 1), ly + 1, math.min(cube.max.z, tz + w + 1))
         local covers = lo.x <= cube.min.x and lo.z <= cube.min.z and hi.x >= cube.max.x and hi.z >= cube.max.z
         if lo.x < hi.x and lo.z < hi.z then
            _c.v798_windows = _c.v798_windows + 1
            local win = Cube3(lo, hi)
            local wr = _supported(win):intersect_region(Region3(win))
            if not wr:empty() then
               local cp = wr:get_closest_point(target)
               local ex, ez = cp.x - target.x, cp.z - target.z
               if covers or math.sqrt(ex * ex + ez * ez) <= w - 1 then
                  cp = _unique_closest(wr, target)
                  if cp == nil then
                     _c.v798_ties = _c.v798_ties + 1
                     return nil
                  end
                  levels[y], decided = cp, true
                  break
               end
            elseif covers then
               levels[y], decided = false, true
               break
            end
         end
         w = w * 2
      end
      if not decided then open[#open + 1] = y end
   end
   if #open > 0 then
      _c.v798_banded = _c.v798_banded + 1
      local band = _supported(Cube3(Point3(cube.min.x, y0 + open[#open], cube.min.z), Point3(cube.max.x, y0 + open[1] + 1, cube.max.z)))
      for _, y in ipairs(open) do
         _c.v798_band_levels = _c.v798_band_levels + 1
         local ly = y0 + y
         local cr = band:intersect_region(Region3(Cube3(Point3(cube.min.x, ly, cube.min.z), Point3(cube.max.x, ly + 1, cube.max.z))))
         if cr:empty() then
            levels[y] = false
         else
            local cp = _unique_closest(cr, target)
            if cp == nil then
               _c.v798_ties = _c.v798_ties + 1
               return nil
            end
            levels[y] = cp
         end
      end
   end
   return levels
end

-- Replica of MoveToTargetableLocation:_find_location (:139-190): the one direct
-- location_in_range call (:180) uses the private predicate after the same R gate.
function V600._find_location(self, entity, target)
   _c.seek_checks = _c.seek_checks + 1
   local weapon = stonehearth.combat:get_main_weapon(entity)
   if not weapon or not weapon:is_valid() then
      return nil
   end

   local target_location = radiant.entities.get_world_location(target)
   if not target_location then
      return nil
   end

   local range = stonehearth.combat:get_weapon_range(entity, weapon)
   local entity_location = radiant.entities.get_world_location(entity)

   local weapon_data = radiant.entities.get_entity_data(weapon, 'stonehearth:combat:weapon_data') or {}
   local ranged = weapon_data.range ~= nil and _positive_finite(range)
   if ranged then
      _c.seek_ranged = _c.seek_ranged + 1
   end
   local in_range = function(candidate_location)
      if ranged then
         local verdict = V600._ranged_in_range(candidate_location, target_location, range)
         local shipped = _shipped_verdict(stonehearth.combat, candidate_location, target_location, range, verdict)
         _record_change(shipped, verdict, 'seek')
         return verdict
      end
      return stonehearth.combat:location_in_range(candidate_location, target_location, range)
   end

   local leash = stonehearth.combat:get_leash_data(entity) or {}

   local center, movement_range = leash.center, leash.range
   if not center then
      center = entity_location
      movement_range = stonehearth.terrain:get_sight_radius()
   end

   -- V-190: one finder for this call's queries, created at the first one
   local reuse, finder = _v190, nil
   local function end_point_of(end_point)
      if reuse ~= nil then
         if rawequal(_v190, reuse) and not MPGate.latched() and
               rawequal(radiant.terrain.get_direct_path_end_point, reuse.helper) and
               rawequal(_radiant.sim.create_direct_path_finder, reuse.ctor) then
            if finder == nil then
               finder = reuse.ctor(entity)
               _c.v190_created = _c.v190_created + 1
               -- the admitted constructor is checked by identity at every query, so its object needs one certificate
               if not reuse.certified then
                  if V600._certify_finder(reuse.ci, finder) then
                     reuse.certified = true
                  else
                     -- not the certified native object: this query and the rest of the call use the current helper
                     finder, reuse = nil, nil
                     _c.v190_uncertified = _c.v190_uncertified + 1
                     return radiant.terrain.get_direct_path_end_point(entity_location, end_point, entity, true)
                  end
               end
            elseif V600._cell_active then
               _c.v190_cell_reused = _c.v190_cell_reused + 1
            else
               _c.v190_reused = _c.v190_reused + 1
               if _c.v190_delivered == 0 then
                  _c.v190_delivered = 1
                  log:always('V190 DELIVERED #1 one direct path finder served a second end-point query in the same ranged seek (no result cache)')
               end
            end
            local p = reuse.helper(entity_location, end_point, entity, true, finder)
            if p ~= nil and not rawequal(p, entity_location) then p = Point3(p.x, p.y, p.z) end
            return p
         end
         -- kill, MP or a drifted helper/constructor: the current helper for the rest of this call
         reuse = nil
         _c.v190_drift = _c.v190_drift + 1
      end
      return radiant.terrain.get_direct_path_end_point(entity_location, end_point, entity, true)
   end

   local checked = {}
   local max_height = 5
   local search_cube = self:_get_search_cube(entity, center, movement_range, max_height)
   -- V-798: the six levels' closest points without the whole region where that is proven to give the same points
   local levels = nil
   if V600.v798 then
      _c.v798_seeks = _c.v798_seeks + 1
      local okl, l = pcall(V600._v798_levels, search_cube, Point3(math.floor(center.x), 0, math.floor(center.z)), target_location, max_height)
      levels = okl and l or nil
      if levels and _c.v798_delivered == 0 and not V600._cell_active then
         _c.v798_delivered = 1
         log:always('V798 DELIVERED #1 a ranged seek found its six levels without building the supported region of the whole search cube')
      end
   end
   local supported_region, bounds, slice
   if levels == nil then
      supported_region = _physics:get_supported_region(Region3(search_cube:extruded('y', 1, 0)), 0):translated(Point3.unit_y)
      bounds = supported_region:get_bounds()
      slice = Cube3(bounds.min, Point3(bounds.max.x, bounds.min.y + 1, bounds.max.z))
   end
   for y = max_height, 0, -1 do
      local end_point
      if levels ~= nil then
         end_point = levels[y] or nil
      else
         local check_region = supported_region:intersect_region(Region3(slice:translated(Point3(0, y, 0))))
         if not check_region:empty() then
            end_point = check_region:get_closest_point(target_location)
         end
      end
      if end_point ~= nil then
         local key = tostring(end_point:to_int())
         if not checked[key] then
            checked[key] = true
            local candidate_location = end_point_of(end_point)
            if in_range(candidate_location) and
                  stonehearth.combat:has_potential_line_of_sight(entity, target, candidate_location, target_location) then
               log:debug('found good attack point %s to attack enemy %s at %s', candidate_location, target, target_location)
               return candidate_location
            end
         end
      end
   end

   return nil
end

-- Wraps in_range on the live combat service class and _find_location on the live action class;
-- exposed for the offline test. Both owners are preflighted before the first mutation.
function V600._wrap(CS, M)
   assert(type(CS) == 'table', 'CombatService missing')
   assert(type(M) == 'table', 'MoveToTargetableLocation missing')
   assert(rawget(CS, '_aoc_v600') == nil and rawget(M, '_aoc_v600') == nil, 'already patched')
   local old_in_range = _pin(CS.in_range, 'in_range', 'ace_combat_service', 619, 640, 629, 650)
   local old_lir = _pin(CS.location_in_range, 'location_in_range', 'ace_combat_service', 642, 655, 652, 665)
   _pin(CS.has_potential_line_of_sight, 'has_potential_line_of_sight', 'ace_combat_service', 613, 616, 623, 626)
   _pin(CS.get_weapon_range, 'get_weapon_range', 'combat_service', 812, 818)
   local old_find = _pin(M._find_location, '_find_location', 'move_to_targetable_location_action', 139, 190)
   _pin(M._get_search_cube, '_get_search_cube', 'move_to_targetable_location_action', 192, 195)
   _old_location_in_range = old_lir
   CS._aoc_v600 = true
   M._aoc_v600 = true
   CS.in_range = function(self, attacker, target, weapon, attacker_location, target_location)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return old_in_range(self, attacker, target, weapon, attacker_location, target_location)
      end
      return V600._in_range(self, attacker, target, weapon, attacker_location, target_location)
   end
   M._find_location = function(self, entity, target)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return old_find(self, entity, target)
      end
      return V600._find_location(self, entity, target)
   end
end

-- V-190 admission (exposed for the offline test): the helper at its pinned span and body, and the constructor and
-- class_info in the luabind function form. A Lua function or any other C closure already installed there (a wrapper
-- of any kind) is not the constructor the native evidence (G-1148) covers: no reuse (G-1172, G-1173).
function V600._admit_v190(helper, ctor, ci)
   _pin(helper, 'get_direct_path_end_point', V190_HELPER_PIN[1], V190_HELPER_PIN[2], V190_HELPER_PIN[3])
   local h, why = V600.body_hash(helper)
   assert(h == V190_HELPER_PIN[4], 'get_direct_path_end_point body differs: read ' .. tostring(h or why) .. ' pinned ' .. V190_HELPER_PIN[4])
   local okc, formc = V600._luabind_native(ctor)
   assert(okc, 'create_direct_path_finder is not a luabind function (' .. formc .. ')')
   local oki, formi = V600._luabind_native(ci)
   assert(oki, 'class_info is not a luabind function (' .. formi .. ')')
   _v190 = { helper = helper, ctor = ctor, ci = ci }
end

-- the corrected range predicate decides ranged checks now (installed, not multiplayer-latched): V-869's inner margin
-- uses the same rule (G-1333)
local _wrapped = false
function V600.active()
   return _wrapped and not MPGate.latched()
end

function V600._v190_off() _v190 = nil end
function V600._v190_on() return _v190 ~= nil end

local function _install()
   local CS = radiant.mods.require('stonehearth.services.server.combat.combat_service')
   local factory = radiant.mods.require('stonehearth_ace.ai.actions.combat.move_to_targetable_location_action')
   local M = type(factory) == 'table' and factory._base_action or nil
   assert(type(M) == 'table' and M.does == 'stonehearth:combat:move_to_targetable_location', 'MoveToTargetableLocation class not reachable from the compound factory')
   V600._wrap(CS, M)
   _wrapped = true
end

function V600.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v600_fix', true) == false then
      log:always('PATCH v600_fix SKIPPED (kill switch mods.aoc.v600_fix=false)')
      log:always('PATCH v190_fix SKIPPED (R600 off: kill switch mods.aoc.v600_fix=false)')
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v600_fix %s', ok and 'INSTALLED (ranged range check follows the documented elevation formula on its own domain; reach and public callers keep stock; MP delegates to stock)' or ('SKIPPED err=' .. tostring(err)))
   if ok then
      pcall(function() require('lib.perf_counters').register('v600', _c) end)
      if radiant.util.get_config('v927_fix', true) == false then
         log:always('PATCH v927_fix SKIPPED (kill switch mods.aoc.v927_fix=false)')
      else
         local h = V600.body_hash(_old_location_in_range)
         V600._v927_on = (h == V600.V927_LIR_HASH or h == V600.V927_LIR_HASH_23B)
         log:always('PATCH v927_fix %s', V600._v927_on and 'INSTALLED (the shipped range verdict for the diagnostic counters is derived where its arithmetic is the corrected one; no second run)'
            or ('SKIPPED (location_in_range body differs: read ' .. tostring(h) .. ' pinned ' .. V600.V927_LIR_HASH .. '; every check still runs it)'))
      end
   else
      log:always('PATCH v927_fix SKIPPED (R600 not installed)')
   end
   if not ok then
      log:always('PATCH v190_fix SKIPPED (R600 not installed: the effective seek body is stock)')
   elseif radiant.util.get_config('v190_fix', true) == false then
      log:always('PATCH v190_fix SKIPPED (kill switch mods.aoc.v190_fix=false)')
   else
      local okV, errV = pcall(function()
         V600._admit_v190(radiant.terrain.get_direct_path_end_point, _radiant.sim.create_direct_path_finder, rawget(_G, 'class_info'))
      end)
      log:always('PATCH v190_fix %s', okV and 'INSTALLED (one certified native direct path finder per ranged seek call, created at its first query; no result cache; MP, kill, drift and an uncertified finder use the current helper)' or ('SKIPPED err=' .. tostring(errV)))
   end
   V600._v798_install(ok)
end

-- V-798's switch (exposed for the offline test): needs R600's seek body
function V600._v798_install(r600_ok)
   V600.v798 = false
   if not r600_ok then
      log:always('PATCH v798_fix SKIPPED (R600 not installed: the effective seek body is stock)')
   elseif radiant.util.get_config('v798_fix', true) == false then
      log:always('PATCH v798_fix SKIPPED (kill switch mods.aoc.v798_fix=false)')
   elseif rawget(_G, '_physics') == nil then
      log:always('PATCH v798_fix SKIPPED (no _physics)')
   else
      V600.v798 = true
      log:always('PATCH v798_fix INSTALLED (a ranged seek reads its six levels from windows around the target and one band, where that gives the body\'s points; MP delegates to stock)')
   end
end

return V600
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 1e0cdd45
