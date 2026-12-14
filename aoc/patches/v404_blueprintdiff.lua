--[[
   V-404 blueprint diff double region build (gate v404_fix, default
   OFF until the Build2 matrix is judged). Blueprint:diff calls
   get_world_real_region() TWICE for every carrier: once for
   :get_area() and once to hand a region to BlueprintStructure, and
   the first expensive Region3 is thrown away
   (blueprint.lua:116-150,164-215). The getters in lib/building/*_data
   are read-only Region3/brush generators with no identity or
   side-effect consumer, and BlueprintStructure only stores the region
   (blueprint_structure.lua:3-24), so materialising it once and
   passing the same object is behaviourally identical.

   Three carriers in the body: the Room/Roof body region, each
   perimeter wall in the wall map, and the generic else-branch
   structure. FixtureData takes no region and is untouched.

   Contract form (VERIFIED V-404, blue): exact-body guard, fetch the
   data once, materialise each real_region_w once, read the area from
   it and pass the same object on. Nothing else changes -- no save,
   RNG, id, ordering or remote state. An unknown or wrapped getter
   runs stock.

   G-528 repairs (v2):
   1. The FixtureData placement_info field `rotation` (blueprint.lua
      :155) was missing from the replica -- a real output diff, not a
      region optimisation. Restored verbatim.
   2. The promised first-party/getter bodyguard is now real: every
      known data class's `get_world_real_region` is captured at
      install, and the fast path runs only when the live object's
      getter is IDENTICAL to one of those locked bodies. A wrapped or
      foreign getter takes stock. Wall objects from the wall map are
      checked the same way, individually.
   3. The stock fallback is chosen BEFORE any mutation. The old form
      wrapped the whole replica in pcall and could fall back after
      partial writes, running getters and constructors a second time.
      Preflight is read-only; once it passes, the replica runs
      unprotected so faults propagate exactly as stock's would.

   V-772 (v404_fix, 2026-11-03): an identical outer getter does not
   make the reuse invisible. BuildingData:get_world_real_region calls
   the class's get_real_region and get_world_origin, which follows the
   owner chain through stonehearth.building:get_data, and the region
   bodies call voxel_brush_util, region_utils, csg_lib, wall_utils and
   build_util. A foreign function anywhere there (present before this
   install, added later, or set on one object) would run once instead
   of twice. The fast path is now taken only when every function the
   blueprint, its data, each owner, the wall map and each wall can reach
   through their class tables and those helper modules is first-party
   (stonehearth, stonehearth_ace, radiant or aoc source), every object
   resolves methods through its own plain class table (no __user_get or
   foreign __index), and the getters are still the bodies locked at
   install. The check reads raw fields only; before it decides, the
   only calls are first-party lookups (Blueprint:get_data, get_uri,
   BuildingService:get_data, the wall map). Anything else runs stock.
   Values held in data fields (regions, points, maps) are data.
]]

local V404 = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v404'))
local _installed = false
local _c = { diffs = 0, saved_calls = 0, structures = 0, cell_structures = 0, body = 0, walls = 0, generic = 0,
             fixture = 0, stock_unknown_uri = 0, stock_foreign_getter = 0,
             stock_preflight_err = 0, err = 0 }
V404.counters = _c
V404.last_refusal = nil   -- why the last diff ran stock (tests and cells)
local WHY = false   -- v404_why (default off): one V404 REFUSED row per distinct reason, at most 30
local _why_seen, _why_rows = {}, 0

-- V-772: first-party = loaded from a stonehearth, stonehearth_ace, radiant or aoc file (the game names chunks by
-- their mod-relative path), or a C function: mods ship only Lua and JSON, so C comes from the engine or the Lua
-- library (c94: every live Blueprint component carries the engine's C `destroy` on the instance). Any other Lua
-- source is not.
local FIRST_PARTY = { 'stonehearth/', 'stonehearth_ace/', 'radiant/', 'aoc/' }
local _fp = setmetatable({}, { __mode = 'k' })
local function first_party(fn)
   local v = _fp[fn]
   if v == nil then
      v = false
      local d = debug.getinfo(fn, 'S')
      if d and d.what == 'C' then v = true end
      local src = d and d.what ~= 'C' and tostring(d.source or ''):gsub('\\', '/')
      if src and src:sub(1, 1) == '@' then
         for _, p in ipairs(FIRST_PARTY) do
            if src:sub(2, #p + 1) == p then v = true; break end
         end
      end
      _fp[fn] = v
   end
   return v
end
V404.first_party = first_party

-- c92 delivery: every real diff was refused while the cell's arms passed; the failing check's detail (which key, whose
-- source, which lookup) is kept for the gated V404 REFUSED rows (v404_why, default off).
local _why = nil
local function _src(fn)
   local d = debug.getinfo(fn, 'S')
   return d and (d.what == 'C' and 'C' or tostring(d.source)) or '?'
end

-- Every function a table holds directly is first-party, or a wrapper lib/reseat.lua lists by file, span and body hash
-- (Lostems' diff wrapper on the Blueprint class: it calls its backup, then adds the fixture's mod options; the replica
-- never calls it). Raw iteration (Lua 5.1 has no __pairs).
local RS = require 'lib.reseat'
local function functions_ok(t)
   for k, v in next, t do
      if type(v) == 'function' and not first_party(v) and not RS.known(v) then _why = tostring(k) .. '@' .. _src(v); return false end
   end
   return true
end

-- A class table as radiant.class and unclasslib build it: its own functions first-party, and its metatable
-- (RADIANT_CLASS_MT or unclasslib's class_mt) first-party with no lookup level beyond itself. `seen` caches per diff.
local function class_ok(c, seen)
   local s = seen[c]
   if s ~= nil then
      if not s then _why = seen[tostring(c)] end
      return s
   end
   s = functions_ok(c)
   if not s then _why = 'class ' .. tostring(_why) end
   if s then
      local cm = getmetatable(c)
      if cm ~= nil then
         local ci = type(cm) == 'table' and rawget(cm, '__index')
         s = type(cm) == 'table' and functions_ok(cm) and (ci == nil or ci == cm)
         if not s then _why = 'class metatable ' .. type(cm) .. ' __index ' .. type(ci) .. ' ' .. tostring(_why) end
      end
   end
   seen[c] = s
   if not s then seen[tostring(c)] = _why end
   return s
end

-- An object whose method lookups are plain: its metatable is its class with __index the class itself (a __user_get
-- replaces it with a function), the class certified, and no foreign function stored on the object.
local function object_ok(o, seen)
   if type(o) ~= 'table' then _why = 'a ' .. type(o); return false end
   local mt = getmetatable(o)
   if type(mt) ~= 'table' then _why = 'metatable ' .. type(mt); return false end
   local ix = rawget(mt, '__index')
   if ix ~= mt then _why = '__index ' .. type(ix) .. (type(ix) == 'function' and ('@' .. _src(ix)) or ''); return false end
   if not class_ok(mt, seen) then return false end
   if not functions_ok(o) then _why = 'instance ' .. tostring(_why); return false end
   return true
end

local function _install()
   local BP = radiant.mods.require('stonehearth.components.building2.blueprints.blueprint')
   assert(type(BP) == 'table', 'Blueprint missing')
   assert(rawget(BP, '_sperf_v404') == nil, 'already patched')
   assert(type(BP.diff) == 'function', 'diff missing')
   local function is_base(fn)
      local d = debug.getinfo(fn, 'S')
      return d.short_src:find('blueprint', 1, true) ~= nil and d.linedefined == 116 and d.lastlinedefined == 217
   end
   -- the stock body, in diff or under a listed wrapper (Lostems) in that wrapper's backup field
   local slot, old, via = RS.resolve(BP, 'diff', is_base)
   if not slot then
      local d = debug.getinfo(BP.diff, 'S')
      error('diff drifted: ' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' (' .. tostring(old) .. ')', 0)
   end
   V404.where = RS.where(slot, via)

   local RoomData = radiant.mods.require('stonehearth.lib.building.room_data')
   local RoofData = radiant.mods.require('stonehearth.lib.building.roof_data')
   local WallData = radiant.mods.require('stonehearth.lib.building.wall_data')
   local BlocksData = radiant.mods.require('stonehearth.lib.building.blocks_data')
   local RoadData = radiant.mods.require('stonehearth.lib.building.road_data')
   local FixtureData = radiant.mods.require('stonehearth.lib.building.fixture_data')
   -- G-530: StairsData and PerimeterWallData are first-party Build2
   -- data classes the diff also sees; without them every stairs or
   -- perimeter-wall blueprint fell to the unknown-URI path.
   local StairsData = radiant.mods.require('stonehearth.lib.building.stairs_data')
   local PerimeterWallData = radiant.mods.require('stonehearth.lib.building.perimeter_wall_data')
   local BuildingData = radiant.mods.require('stonehearth.lib.building.building_data')
   local BlueprintStructure = radiant.mods.require('stonehearth.components.building2.blueprints.blueprint_structure')
   local BlueprintFixture = radiant.mods.require('stonehearth.components.building2.blueprints.blueprint_fixture')
   local Region3 = _radiant.csg.Region3
   local Point3 = _radiant.csg.Point3
   for _, m in pairs({ RoomData, RoofData, WallData, BlocksData, RoadData,
                       FixtureData, StairsData, PerimeterWallData, BuildingData,
                       BlueprintStructure, BlueprintFixture }) do
      assert(m ~= nil, 'building data/structure class missing')
   end
   -- The getter is defined once on BuildingData and inherited by every
   -- data class, so lock that body by line span too: an override or a
   -- wrapper anywhere in the chain then refuses the fast path.
   local base_getter = BuildingData.get_world_real_region
   assert(type(base_getter) == 'function', 'BuildingData.get_world_real_region missing')
   local dg = debug.getinfo(base_getter, 'S')
   assert(dg.short_src:find('building_data', 1, true) and dg.linedefined == 105,
      'BuildingData.get_world_real_region drifted: ' .. tostring(dg.linedefined))

   -- G-528 p2: lock the first-party getters the fast path reuses.
   -- Only an object whose live getter IS one of these bodies may take
   -- the fast path; anything wrapped or foreign runs stock.
   -- V-772: only a getter that is first-party at install is locked; a class whose getter is foreign here never
   -- takes the fast path (its class certificate below fails too).
   local known_uri = {}
   local locked_getter = {}
   if first_party(base_getter) then locked_getter[base_getter] = true end
   local family = {}   -- class table -> true: the data classes an object, an owner or a wall may be
   for _, cls in pairs({ RoomData, RoofData, WallData, BlocksData, RoadData,
                         FixtureData, StairsData, PerimeterWallData, BuildingData }) do
      family[cls] = true
      if cls ~= BuildingData then
         assert(type(cls.URI) == 'string', 'building data class without URI')
         known_uri[cls.URI] = true
         local g = rawget(cls, 'get_world_real_region') or cls.get_world_real_region
         if type(g) == 'function' and first_party(g) then locked_getter[g] = true end
      end
   end
   assert(known_uri['stonehearth:build2:entities:stairs_blueprint'] ~= nil,
      'StairsData URI drifted')
   assert(known_uri['stonehearth:build2:perimeter_wall'] ~= nil,
      'PerimeterWallData URI drifted')
   -- Wall objects inside a wall map are their own first-party class;
   -- accept exactly the bodies registered above.
   assert(next(locked_getter) ~= nil, 'no first-party get_world_real_region found')
   -- The helper modules the region and origin bodies call through their module tables (the data files' requires:
   -- room/wall/blocks/road/stairs/perimeter_wall -> voxel_brush_util, region_utils, csg_lib, wall_utils; building_data
   -- -> build_util -> fixture_utils) and the wall map class.
   local WallMap = radiant.mods.require('stonehearth.lib.building.wall_map')
   local helpers = {}
   for _, path in ipairs({ 'stonehearth.services.server.build.voxel_brush_util', 'stonehearth.lib.building.region_utils',
                           'stonehearth.lib.csg.csg_lib', 'stonehearth.lib.building.wall_utils',
                           'stonehearth.lib.build_util', 'stonehearth.lib.building.fixture_utils' }) do
      local m = radiant.mods.require(path)
      assert(type(m) == 'table', path .. ' missing')
      helpers[#helpers + 1] = m
   end
   assert(type(WallMap) == 'table', 'WallMap missing')
   -- The two origin bodies (the only cross-object step of a region): BuildingData's follows owner_bid unless nil or
   -- -1 (building_data.lua:72-77), PerimeterWallData's always follows room_id (perimeter_wall_data.lua:91-93).
   local origin_owner = BuildingData.get_world_origin
   local origin_room = rawget(PerimeterWallData, 'get_world_origin')
   local function body_at(fn, file, first, last)
      local d = type(fn) == 'function' and first_party(fn) and debug.getinfo(fn, 'S')
      return d and d.short_src:find(file, 1, true) and d.linedefined == first and d.lastlinedefined == last
   end
   assert(body_at(origin_owner, 'building_data', 72, 77), 'BuildingData.get_world_origin drifted')
   assert(body_at(origin_room, 'perimeter_wall_data', 91, 93), 'PerimeterWallData.get_world_origin drifted')
   local MAX_OWNERS = 16
   WHY = radiant.util.get_config('v404_why', false) == true

   BP._sperf_v404 = true

   -- Line-locked replica of :116-217. Every branch, option table and
   -- insertion is verbatim stock; the ONLY change is that each
   -- world real region is fetched into a local once and reused for
   -- both the area test and the BlueprintStructure argument.
   local MPG = require 'lib.mp_gate'   -- SP-only: latched MP runs stock
   BP[slot] = function(self, added_structures, removed_structures, mutated_structures, removed_voxels_ws, added_fixtures)
      if MPG.latched_for('v404_fix') then return old(self, added_structures, removed_structures, mutated_structures, removed_voxels_ws, added_fixtures) end
      -- ---- PREFLIGHT (read-only, no mutation) -------------------
      -- G-528 p3: the stock fallback is decided here, before anything
      -- is written, so a fallback can never re-run a getter or a
      -- constructor that the replica already ran.
      -- V-772: the certificate comes first; until it holds, no data method is called.
      local seen = {}
      _why = nil
      local refusal
      local detail
      local function refuse(why, d)
         if not refusal then refusal, detail = why, d or _why end
         return false
      end
      local function data_ok(o)
         if not object_ok(o, seen) then return refuse('object') end
         if not family[getmetatable(o)] then
            local mt = getmetatable(o)
            return refuse('class', tostring(rawget(mt, '__classname')) .. ' uri=' .. tostring(rawget(mt, 'URI')))
         end
         if not locked_getter[o.get_world_real_region] then return refuse('getter', _src(o.get_world_real_region)) end
         return true
      end
      -- the origin chain get_world_origin follows; each link is looked up as stock does (first-party service)
      local function owners_ok(o, svc)
         for _ = 1, MAX_OWNERS do
            local g, link = o.get_world_origin, nil
            if g == origin_owner then
               link = o.owner_bid
               if not link or link == -1 then return true end
            elseif g == origin_room then
               link = o.room_id
               if link == nil then return refuse('origin link') end
            else
               return refuse('origin')
            end
            o = svc:get_data(link)
            if not data_ok(o) then return false end
         end
         return refuse('owner depth')
      end
      local data, uri
      local okPre, certified = pcall(function()
         if not object_ok(self, seen) then return refuse('blueprint') end
         local svc = stonehearth.building
         if not object_ok(svc, seen) then return refuse('service') end
         for _, m in ipairs(helpers) do
            if not functions_ok(m) then return refuse('helper') end
         end
         data = self:get_data()
         if not data_ok(data) or not owners_ok(data, svc) then return false end
         uri = data:get_uri()
         if uri == RoomData.URI or uri == RoofData.URI then
            -- wall objects are walked below; certify each (and its owners) up front
            local wall_map = data:get_wall_map()
            if not object_ok(wall_map, seen) then return refuse('wall map') end
            if getmetatable(wall_map) ~= WallMap then return refuse('wall map', 'class ' .. tostring(rawget(getmetatable(wall_map), '__classname'))) end
            for _, walls in wall_map:each() do
               for _, wall in ipairs(walls) do
                  if not data_ok(wall) or not owners_ok(wall, svc) then return false end
               end
            end
         end
         return true
      end)
      if not okPre then
         _c.stock_preflight_err = _c.stock_preflight_err + 1
         V404.last_refusal = 'preflight error'
         if WHY and _why_rows < 30 then _why_rows = _why_rows + 1; log:always('V404 REFUSED preflight error %s', tostring(certified)) end
         return old(self, added_structures, removed_structures, mutated_structures, removed_voxels_ws, added_fixtures)
      end
      if certified and not known_uri[uri] then
         _c.stock_unknown_uri = _c.stock_unknown_uri + 1
         V404.last_refusal = 'uri'
         return old(self, added_structures, removed_structures, mutated_structures, removed_voxels_ws, added_fixtures)
      end
      if not certified then
         _c.stock_foreign_getter = _c.stock_foreign_getter + 1
         V404.last_refusal = refusal or 'uncertified'
         V404.last_detail = detail
         if WHY then
            local m = type(data) == 'table' and getmetatable(data)
            local key = tostring(refusal) .. ' [' .. tostring(detail) .. '] uri=' .. tostring(uri or (type(m) == 'table' and rawget(m, 'URI')))
            if not _why_seen[key] and _why_rows < 30 then
               _why_seen[key], _why_rows = true, _why_rows + 1
               log:always('V404 REFUSED %s', key)
            end
         end
         return old(self, added_structures, removed_structures, mutated_structures, removed_voxels_ws, added_fixtures)
      end

      -- ---- REPLICA (validated shape; faults propagate like stock) --
      do
         _c.diffs = _c.diffs + 1
         -- G-812: the receipt and the saved-call count bind to what stock
         -- actually did twice -- a non-empty region that became a structure.
         -- An empty region or a fixture costs stock one getter call, so it
         -- saves nothing and is not a delivery. Cell-driven diffs (the class
         -- flag set by v404_cell) are counted apart and never receipted.
         local function materialised()
            if self._aoc_v404_in_cell == true then
               _c.cell_structures = _c.cell_structures + 1
               return
            end
            _c.saved_calls = _c.saved_calls + 1
            _c.structures = _c.structures + 1
            if _c.structures == 1 then log:always('V404 DELIVERED #1 blueprint diff materialised a real region once (stock built it twice)') end
         end

         if uri == RoomData.URI or uri == RoofData.URI then
            local vis_options = nil
            local was_old_roof = false
            if uri == RoofData.URI then
               vis_options = { vanish_on_level = true }
               was_old_roof = true
            end

            local region = data:get_world_real_region()
            if region:get_area() > 0 then
               _c.body = _c.body + 1
               local bps = BlueprintStructure(self:get_bid(), Region3(), region, vis_options, {
                     was_old_roof = was_old_roof
                  })
               added_structures[self:get_bid()] = bps
               materialised()
            end

            local wall_map = data:get_wall_map()
            for _, walls in wall_map:each() do
               for _, wall in ipairs(walls) do
                  local wregion = wall:get_world_real_region()
                  if wregion:get_area() > 0 then
                     _c.walls = _c.walls + 1
                     local wvis = {
                        normal = wall:get_normal(),
                        origin = wall:get_world_origin(),
                        start = wall:get_start(),
                        fin = wall:get_end(),
                        hide_in_rpg = was_old_roof,
                     }
                     local bps = BlueprintStructure(wall:get_wall_id(), Region3(), wregion, wvis, {
                           ends_are_columns = true,
                        })
                     added_structures[wall:get_wall_id()] = bps
                     materialised()
                  end
               end
            end
         elseif uri == FixtureData.URI then
            _c.fixture = _c.fixture + 1
            local placement_info = {
               -- G-528 p1: stock's rotation field (blueprint.lua:155).
               rotation = data:get_rotation(),
               location = data:get_world_origin(),
               owner_bid = data:get_owner_bid(),
               sub_data_bid = data:get_owner_sub_bid(),
               bounds = data:get_bounds(),
               normal = data:get_direction(),
            }
            local bps = BlueprintFixture(self:get_bid(), data:get_fixture_uri(), data:get_quality(), placement_info)
            added_fixtures[self:get_bid()] = bps
         else
            local vis_options = nil
            local region = data:get_world_real_region()
            if region:get_area() > 0 then
               _c.generic = _c.generic + 1
               if uri == WallData.URI then
                  local wall = data
                  vis_options = {
                     normal = wall:get_normal(),
                     origin = wall:get_world_origin(),
                     start = wall:get_start(),
                     fin = wall:get_end(),
                  }
               elseif uri == BlocksData.URI then
                  local kind = data:get_kind()
                  if kind == stonehearth.constants.building.block_kinds.ROOF then
                     vis_options = { vanish_on_level = true }
                  elseif kind >= stonehearth.constants.building.block_kinds.WALL_N then
                     local normal = Point3(0, 0, 1)
                     if kind == stonehearth.constants.building.block_kinds.WALL_E then
                        normal = Point3(1, 0, 0)
                     elseif kind == stonehearth.constants.building.block_kinds.WALL_S then
                        normal = Point3(0, 0, -1)
                     elseif kind == stonehearth.constants.building.block_kinds.WALL_W then
                        normal = Point3(-1, 0, 0)
                     end
                     vis_options = {
                        normal = normal,
                        origin = data:get_world_origin(),
                        start = data:get_world_shape():get_bounds().min,
                        fin = Point3.zero,
                     }
                  end
               end

               local structure_options = nil
               if uri == RoadData.URI then
                  structure_options = { is_road = true }
               elseif uri == BlocksData.URI then
                  if data:get_kind() == stonehearth.constants.building.block_kinds.TERRAIN then
                     structure_options = { is_terrain = true }
                  end
               end

               local bps = BlueprintStructure(self:get_bid(), Region3(), region, vis_options, structure_options)
               added_structures[self:get_bid()] = bps
               materialised()
            end
         end
      end
   end

   RS.note('v404_fix', BP, 'diff', rawget(BP, slot))
   log:always('PATCH v404_fix INSTALLED (blueprint diff materialises each world real region once%s)', V404.where)
end

function V404.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v404_fix', true) ~= true then
      log:always('PATCH v404_fix SKIPPED (kill switch mods.aoc.v404_fix=false)')
      return
   end
   local ok, err = pcall(_install)
   if not ok then
      log:always('PATCH v404_fix SKIPPED err=' .. tostring(err))
      return
   end
   pcall(function()
      local PC = require 'lib.perf_counters'
      PC.register('v404', _c)
   end)
end

return V404
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file c4b0c234
