--[[
   V-911 Build2's plan job skips the piece-bounds work that only a disabled info log uses (gate v911_fix, default on
   after its fix/control cell; kill switch mods.aoc.v911_fix=false; on in multiplayer too, Alviun G-1256; v911_mp=false -> stock in MP).

   Defect (stonehearth components/building2/plan/jobs/blueprints_to_building_pieces_job.lua:574-629; CR-162, Codex
   G-1248). structures_to_building_pieces already builds bounds_w and its bounds for every building piece (:605-606).
   :613 translates the piece region and asks its bounds again only as an argument of log:info, and :627 counts every
   piece for another log:info. With info disabled for the chunk's logger, log:info is set_log_level's no-op
   (radiant/modules/log.lua:176) and that work is thrown away. Neither stock nor ACE replaces the method.

   Fix: a pinned replica of :574-629 on the live class. Info enabled for the logger's category -> the original runs
   (exact rows). Info disabled -> the stock statements in order without the three log:info lines (:575, :613, :627),
   whose arguments are native csg calls and radiant.size on a plain table, without side effects.
   allocate_adjacency_map (:520-526) is replicated over the class's ALL_OFFSETS, read at call time as stock does.

   Predicate (as V-283/V-605): the chunk's `log` fixed its methods once at load with
   set_log_level(get_log_level(category)), so info is the writer iff INFO <= get_log_level(category). get_log_level
   caches per category and never clears; it is pinned, as are create_logger (stock or V-127) and
   __get_current_module_name, from which category = <module of the pinned chunk>.build.plan_job.
   Boundary: allocate_adjacency_map is a chunk local the sandbox cannot reach; it is trusted from the pinned bodies
   around it in the same chunk (:528-572 and :574-629).
]]

local MPGate = require 'lib.mp_gate'

local V911 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v911'))
local _installed = false
local _active = false
local _c = { jobs = 0, pieces = 0, delegated_info = 0, mp = 0, delivered = 0 }
V911.counters = _c
V911._cell_active = false

local CLASS = 'stonehearth.components.building2.plan.jobs.blueprints_to_building_pieces_job'
local FILE = 'stonehearth/components/building2/plan/jobs/blueprints_to_building_pieces_job.lua'
local LOG_SRC = 'radiant/modules/log.lua'
local SUB_CATEGORY = 'build.plan_job'
local INFO = 5
-- { path suffix, linedefined, lastlinedefined, compiled-body hash } of the bytes the game loads (byte-identical to
-- references/, file SHA-256 69EDA2F3...).
local PINS = {
   structures = { FILE, 574, 629, '080b4d13:3982' },
   fixtures = { FILE, 528, 572, '0ab60930:3468' },
   get_log_level = { LOG_SRC, 40, 47, 'eaa9e42e:245' },
   create_logger = { LOG_SRC, 124, 185, '684d3ee1:2650' },
   v127_create_logger = { 'patches/v127_share.lua', 100, 114, 'c0214383:588' },
   module_name = { 'radiant/lib/env.lua', 23, 43, '737cafdd:693' },
}
V911.PINS = PINS

-- Bound at install (or by the offline test).
local _gll = nil
local _cat = nil

local function _ends_with_path(src, suffix)
   if src == suffix then return true end
   local n = #suffix
   return #src > n and src:sub(-n) == suffix and src:sub(-n - 1, -n - 1) == '/'
end

function V911.pin_ok(fn, p)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or d.short_src or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   if not (_ends_with_path(src, p[1]) and d.linedefined == p[2] and d.lastlinedefined == p[3]) then
      return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined)
   end
   local h, why = require('patches.v630_legacylist').body_hash(fn)
   if h ~= p[4] then return false, 'body ' .. tostring(h or why) .. ' pinned ' .. p[4] end
   return true
end

local function _pin(fn, name)
   local ok, why = V911.pin_ok(fn, PINS[name])
   assert(ok, name .. ' drifted: ' .. tostring(why))
end

-- radiant/lib/env.lua:31-42 applied to a chunk source; nil where __get_current_module_name returns nil.
function V911.module_name(source)
   if type(source) ~= 'string' or source:sub(1, 1) ~= '@' then
      return nil
   end
   local modname = source:match('@([^/\\]*)')
   if not modname then
      modname = source:match('@\\.[/\\]([^/\\]*)')
   end
   return modname
end

local function _info_on()
   local level = _gll(_cat)
   return type(level) ~= 'number' or INFO <= level
end

local function _receipt(n)
   if V911._cell_active or _c.delivered ~= 0 or n < 1 then return end
   _c.delivered = 1
   pcall(function() log:always('V911 DELIVERED #1 a building plan placed %d pieces without the bounds and count that only the disabled info log (%s) used', n, tostring(_cat)) end)
end

-- :520-526
local function _allocate_adjacency_map(C)
   local adjs = _radiant.sim.alloc_point3_map()
   for _, offset in ipairs(C.ALL_OFFSETS) do
      adjs:add(offset, {})
   end
   return adjs
end

function V911._make(C, orig)
   -- replica of :574-629; the changes are the three dropped log:info lines (V911 comments)
   return function(self)
      if not _active or MPGate.latched_for('v911_fix') or _info_on() then
         if MPGate.latched_for('v911_fix') then _c.mp = _c.mp + 1 elseif _active then _c.delegated_info = _c.delegated_info + 1 end
         return orig(self)
      end
      _c.jobs = _c.jobs + 1
      local placed = 0
      -- V911 :575 log:info dropped

      local new_root = _radiant.sim.get_entity(_radiant.sim.get_nav_grid_root(self._sv._nav_grid_id))
      self:yield_over_table(self._sv._structures, '_next_structure', function(s_id, s)
            local building_pieces = s:get('stonehearth:build2:structure'):to_buildable_pieces()
            local structure_origin = s:get('stonehearth:build2:structure'):get_origin()
            local roof_like = s:get('stonehearth:build2:structure'):is_old_roof()

            for _, building_piece_region in ipairs(building_pieces) do
               -- Create the temp building piece entity with this world-space region
               local piece = radiant.entities.create_entity('stonehearth:build2:entities:building_piece')
               piece:get('stonehearth:build2:building_piece'):set_data(self._sv._building, false)

               piece:get('destination'):set_region(radiant.alloc_region3())
                                                 :set_adjacent(radiant.alloc_region3())
                                                 :set_auto_update_adjacent(true)
               piece:get('region_collision_shape'):set_region(radiant.alloc_region3())

               local building_piece_min = building_piece_region:get_bounds().min
               local building_piece_origin = building_piece_min + structure_origin

               local building_piece_region_ls = building_piece_region:translated(-building_piece_min)
               piece:get('destination'):get_region():modify(function(cursor)
                     cursor:copy_region(building_piece_region_ls)
                  end)
               piece:get('region_collision_shape'):get_region():modify(function(cursor)
                     cursor:copy_region(building_piece_region_ls)
                  end)

               local bounds_w = building_piece_region_ls:translated(building_piece_origin)
               local bounds_size = bounds_w:get_bounds():get_size()
               if bounds_size.y == 1 or (bounds_size.x > 1 and bounds_size.z > 1) then
                  self._sv._envelope_w:add_region(bounds_w:extruded('y', 0, 2))
               else
                  self._sv._envelope_w:add_region(bounds_w)
               end

               -- V911 :613 log:info dropped: its translated():get_bounds() argument is not computed
               radiant.terrain.place_entity_at_exact_location(piece, building_piece_origin, { root_entity = new_root })

               local building_piece_id = piece:get_id()
               self._sv._building_pieces[building_piece_id] = piece
               self._sv._piece_adjacencies[building_piece_id] = _allocate_adjacency_map(C)
               self._sv._piece_2_structures[building_piece_id] = s

               if roof_like then
                  self._sv._roof_like_pieces[building_piece_id] = s_id
               end
               placed = placed + 1
            end
         end)

      -- V911 :627 log:info dropped: its radiant.size count is not computed
      _c.pieces = _c.pieces + placed
      _receipt(placed)
      self:incstage()
   end
end

-- offline test hook: bind the predicate's level reader and category
function V911._bind(gll, cat, active)
   _gll, _cat = gll, cat
   _active = active == true
end

local function _install()
   local C = radiant.mods.require(CLASS)
   assert(type(C) == 'table', 'BlueprintsToBuildingPiecesJob class missing')
   assert(rawget(C, '_aoc_v911') == nil, 'already patched')
   local stock = rawget(C, 'structures_to_building_pieces')
   _pin(stock, 'structures')
   _pin(rawget(C, 'fixtures_to_building_pieces'), 'fixtures')
   assert(type(rawget(C, 'ALL_OFFSETS')) == 'table', 'ALL_OFFSETS missing')
   local L = radiant.log
   assert(type(L) == 'table', 'radiant.log missing')
   local gll = rawget(L, 'get_log_level')
   _pin(gll, 'get_log_level')
   local create = rawget(L, 'create_logger')
   local ok1, w1 = V911.pin_ok(create, PINS.create_logger)
   local ok2, w2 = V911.pin_ok(create, PINS.v127_create_logger)
   assert(ok1 or ok2, 'create_logger is neither stock nor V-127: ' .. tostring(w1) .. ' | ' .. tostring(w2))
   _pin(rawget(_G, '__get_current_module_name'), 'module_name')
   assert(L.INFO == INFO, 'Log.INFO changed: ' .. tostring(L.INFO))
   local cat = (V911.module_name(debug.getinfo(stock, 'S').source) or 'c') .. '.' .. SUB_CATEGORY
   local level = gll(cat)
   assert(type(level) == 'number', 'log level for ' .. cat .. ' is ' .. type(level))

   -- Nothing published until every guard held; the marker last.
   _gll, _cat = gll, cat
   rawset(C, 'structures_to_building_pieces', V911._make(C, stock))
   rawset(C, '_aoc_v911', true)
   return cat, level
end

function V911.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v911_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v911_fix', true) == false then
      log:always('PATCH v911_fix SKIPPED (kill switch mods.aoc.v911_fix=false)')
      return
   end
   local ok, cat, level = pcall(_install)
   if not ok then
      log:always('PATCH v911_fix SKIPPED (fault: %s)', tostring(cat))
      return
   end
   _active = true
   pcall(function() require('lib.perf_counters').register('v911', _c) end)
   log:always('PATCH v911_fix INSTALLED (Build2 plan job skips the piece bounds and count only its disabled info log uses; logger %s level %s; info on keeps stock; on in MP too)',
      tostring(cat), tostring(level))
end

return V911
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file b2ed9e18
