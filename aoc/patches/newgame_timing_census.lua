--[[
   New-game timing census (gate newgame_timing, default off; diagnostics for the new-game cells, never in normal play).

   When the roster is first made (after every mod has mixed into the world-generation classes, Extra Map Options
   included) the phases of map generation and of embark tile generation are wrapped with a clock on the live class
   slots; nothing else changes (each wrapper calls the slot it found with the same arguments and returns its results).
   Rows:
     NGTIME map n=<k> total=<ms> <phase>=<ms> ...      after every new_game_command (one map, as a reroll makes it)
     NGTIME tiles n=<tiles> total=<ms> <phase>=<ms> ... when world generation completes
     NGSTATE v1227=... v1228=... ...                   the new-game fixes' counters at that moment
     NGPARITY tiles= cells= diff= fixed_ms= stock_ms=  (newgame_parity=true) each embark tile made both ways
     NGWORLD loose_flora=<n> flora=<n> flora_sum=<n> heights=<n>  one tick later: unowned unparented resource nodes,
                                                       resource nodes in the world with a position checksum, and the
                                                       sum of terrain heights on a 48x48 grid around the embark point
]]

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('ngtime'))

local WG = 'stonehearth.services.server.world_generation.'
local MAP_PHASES = {
   { WG .. 'world_generation_service', 'set_blueprint' },
   { WG .. 'micro_map_generator', 'generate_micro_map' },
   { WG .. 'micro_map_generator', 'generate_underground_micro_map' },
   { WG .. 'landscaper', 'mark_water_bodies' },
   { WG .. 'landscaper', 'mark_trees' },
   { WG .. 'landscaper', 'mark_berry_bushes' },
   { WG .. 'landscaper', 'mark_plants' },
   { WG .. 'landscaper', 'mark_boulders' },
   { WG .. 'habitat_manager', 'derive_habitat_map' },
   { WG .. 'blueprint_generator', 'store_micro_map' },
   { WG .. 'blueprint_generator', 'shard_and_store_map' },
   { WG .. 'overview_map', 'derive_overview_map' },
   { 'stonehearth.services.server.game_creation.game_creation_service', '_get_overview_map' },
   { WG .. 'world_generation_service', 'create_new_game' },
}
local TILE_PHASES = {
   { WG .. 'world_generation_service', '_generate_tile_internal' },
   { WG .. 'terrain_generator', 'generate_tile' },
   { WG .. 'terrain_generator', 'generate_underground_tile' },
   { WG .. 'terrain_detailer', 'detail' },
   { WG .. 'height_map_renderer', 'render_height_map_to_region' },
   { WG .. 'height_map_renderer', 'add_region_to_terrain' },
   { WG .. 'landscaper', 'place_water_bodies' },
   { WG .. 'landscaper', 'place_flora' },
   { WG .. 'surface_scenario_selector', 'place_immediate_scenarios' },
   { WG .. 'surface_scenario_selector', 'place_revealed_scenarios' },
   { WG .. 'ore_scenario_selector', 'place_revealed_scenarios' },
   { WG .. 'world_generation_service', '_add_water_bodies' },
}

local _acc, _calls = {}, {}
local _wrapped, _armed = false, false
local _maps = 0

local function now() return require('lib.clock_us').now_us() end

local function label(p) return p[1]:match('([%w_]+)$') .. '.' .. p[2] end

local function wrap_phase(p)
   local ok, C = pcall(radiant.mods.require, p[1])
   if not ok or type(C) ~= 'table' or type(C[p[2]]) ~= 'function' then return false end
   local orig = C[p[2]]
   local name = label(p)
   _acc[name], _calls[name] = 0, 0
   -- a plain call, never pcall: _generate_tile_internal yields between its phases inside the generation coroutine, and
   -- Lua 5.1 cannot yield across pcall (a yielding phase's time includes the frames it waited for)
   C[p[2]] = function(...)
      local t = now()
      local r = { orig(...) }
      _acc[name] = _acc[name] + (now() - t) / 1000
      _calls[name] = _calls[name] + 1
      return unpack(r, 1, table.maxn(r))
   end
   return true
end

local function row(prefix, phases, extra)
   local parts, total = {}, 0
   for _, p in ipairs(phases) do
      local name = label(p)
      if _acc[name] then
         parts[#parts + 1] = string.format('%s=%.0f/%d', name, _acc[name], _calls[name])
      end
   end
   log:always('%s %s %s', prefix, extra or '', table.concat(parts, ' '))
end

local function reset(phases)
   for _, p in ipairs(phases) do local n = label(p); if _acc[n] then _acc[n], _calls[n] = 0, 0 end end
end

local function wrap_all()
   if _wrapped then return end
   _wrapped = true
   local n = 0
   for _, p in ipairs(MAP_PHASES) do if wrap_phase(p) then n = n + 1 end end
   for _, p in ipairs(TILE_PHASES) do if wrap_phase(p) then n = n + 1 end end
   log:always('NGTIME wrapped %d phases', n)
end

local function state_row()
   local parts = {}
   for _, m in ipairs({ 'v1227_floraorphan', 'v1228_terrainrepeat', 'v1229_worldgenrelease', 'v1230_primetraits', 'v1231_rostercopies', 'v1234_genyield', 'v1235_overviewsums' }) do
      local ok, M = pcall(function() local mod = require('patches.' .. m); return mod end)
      if ok and type(M) == 'table' and type(M.state) == 'function' then
         local okS, s = pcall(M.state)
         if okS and type(s) == 'table' then
            local kv = {}
            for k, v in pairs(s) do kv[#kv + 1] = k .. ':' .. tostring(v) end
            table.sort(kv)
            parts[#parts + 1] = m:match('^(v%d+)') .. '={' .. table.concat(kv, ',') .. '}'
         end
      end
   end
   log:always('NGSTATE %s', table.concat(parts, ' '))
end

local function world_row()
   local loose, flora, sum = 0, 0, 0
   for _, e in pairs(_radiant.sim.get_all_entities()) do
      if e:is_valid() and (e:get_component('stonehearth:resource_node') or e:get_component('stonehearth:renewable_resource_node')) then
         local mob = e:get_component('mob')
         if mob and mob:get_parent() then
            flora = flora + 1
            local p = radiant.entities.get_world_grid_location(e)
            if p then sum = (sum + p.x * 31 + p.y * 7 + p.z * 17) % 1000000007 end
         elseif radiant.entities.get_player_id(e) == '' and not e:get_component('stonehearth:entity_forms') and not e:get_component('stonehearth:ai') then
            loose = loose + 1
         end
      end
   end
   local heights, at = 0, stonehearth.world_generation.generation_location
   if at then
      local Point3 = _radiant.csg.Point3
      for dz = -24, 23 do
         for dx = -24, 23 do
            local ok, p = pcall(radiant.terrain.get_point_on_terrain, Point3(at.x + dx * 4, 0, at.z + dz * 4))
            if ok and p then heights = heights + p.y end
         end
      end
   end
   log:always('NGWORLD loose_flora=%d flora=%d flora_sum=%d heights=%d', loose, flora, sum, heights)
end

-- parity (newgame_parity=true, cells only): every embark tile is also made with V-1228's stock slots on the same input;
-- the two tiles are compared cell by cell and both runs are timed. The stock run only touches scratch buffers that the
-- next tile overwrites, and neither path draws from an rng, so the world is generated as without the check.
local _par = { tiles = 0, cells = 0, diff = 0, first = '', fixed_ms = 0, stock_ms = 0 }
function V._arm_parity()
   local okM, M = pcall(function() local m = require('patches.v1228_terrainrepeat'); return m end)
   if not okM or type(M) ~= 'table' or type(M._orig) ~= 'table' or type(M._orig.generate_tile) ~= 'function' then
      log:always('NGPARITY unavailable (V-1228 quantize part not installed)')
      return
   end
   local TG = radiant.mods.require(WG .. 'terrain_generator')
   local TD = radiant.mods.require(WG .. 'terrain_detailer')
   local live = TG.generate_tile
   TG.generate_tile = function(self, i, j, micro_map)
      local t0 = now()
      local fixed = live(self, i, j, micro_map)
      local t1 = now()
      local cur_n, cur_d = TD._get_edge_normals, TD.detail
      TD._get_edge_normals = M._orig._get_edge_normals or cur_n
      TD.detail = M._orig.detail or cur_d
      local ok, stock = pcall(M._orig.generate_tile, self, i, j, micro_map)
      local t2 = now()
      TD._get_edge_normals, TD.detail = cur_n, cur_d
      _par.tiles = _par.tiles + 1
      _par.fixed_ms = _par.fixed_ms + (t1 - t0) / 1000
      _par.stock_ms = _par.stock_ms + (t2 - t1) / 1000
      if not ok then
         _par.diff = _par.diff + 1
         if _par.first == '' then _par.first = 'stock error ' .. tostring(stock) end
      else
         local n = fixed.width * fixed.height
         _par.cells = _par.cells + n
         for k = 1, n do
            if fixed[k] ~= stock[k] then
               _par.diff = _par.diff + 1
               if _par.first == '' then _par.first = string.format('tile %d,%d cell %d: %s vs %s', i, j, k, tostring(fixed[k]), tostring(stock[k])) end
            end
         end
      end
      return fixed
   end
   log:always('NGPARITY armed (every embark tile is compared with V-1228\'s stock slots)')
end

-- Extra Map Options replaces new_game_command and several world-generation slots on required_loaded, after AOC's
-- install, so the wrappers go on when the roster is first made (see install)
function V._arm(parity)
   wrap_all()
   local GC = radiant.mods.require('stonehearth.services.server.game_creation.game_creation_service')
   local orig = GC.new_game_command
   GC.new_game_command = function(self, ...)
      reset(MAP_PHASES)
      local t = now()
      local r = { orig(self, ...) }
      _maps = _maps + 1
      pcall(row, 'NGTIME map', MAP_PHASES, string.format('n=%d total=%.0f', _maps, (now() - t) / 1000))
      return unpack(r, 1, table.maxn(r))
   end
   radiant.events.listen(stonehearth.game_creation, 'stonehearth:world_generation_complete', function()
      pcall(row, 'NGTIME tiles', TILE_PHASES, string.format('n=%d', _calls['world_generation_service._generate_tile_internal'] or -1))
      if parity then
         log:always('NGPARITY tiles=%d cells=%d diff=%d fixed_ms=%.0f stock_ms=%.0f first=[%s]', _par.tiles, _par.cells, _par.diff,
            _par.fixed_ms, _par.stock_ms, _par.first)
      end
      pcall(state_row)
      radiant.events.listen_once(radiant, 'radiant:gameloop:end', function() pcall(world_row) end)
   end)
   if parity then V._arm_parity() end
end

function V.install(ctx)
   if _armed or ctx ~= 'server' then return end
   _armed = true
   if radiant.util.get_config('newgame_timing', false) ~= true then
      log:always('PATCH newgame_timing SKIPPED (default off; diagnostics)')
      return
   end
   local parity = radiant.util.get_config('newgame_parity', false) == true
   -- armed by the roster's first generate_citizens_command: the new-game flow makes the roster before the map, every
   -- mod has mixed into the classes by then, and the game loop does not run before the world is done (so a tick hook
   -- would arm too late); Extra Map Options does not replace this slot
   local ok, err = pcall(function()
      local GC = radiant.mods.require('stonehearth.services.server.game_creation.game_creation_service')
      local gen = GC.generate_citizens_command
      assert(type(gen) == 'function', 'generate_citizens_command missing')
      local done = false
      GC.generate_citizens_command = function(self, ...)
         if not done then
            done = true
            local okA, errA = pcall(V._arm, parity)
            if not okA then pcall(function() log:always('NGTIME arm fault %s', tostring(errA)) end) end
         end
         return gen(self, ...)
      end
   end)
   if not ok then
      log:always('PATCH newgame_timing SKIPPED err=%s', tostring(err))
      return
   end
   log:always('PATCH newgame_timing INSTALLED (diagnostics: new-game phase times, fix counters and a world fingerprint%s)', parity and '; parity on' or '')
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 7b990817
