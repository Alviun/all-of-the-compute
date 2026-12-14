--[[
   V-561 harness fixture (route aoc:drive_v561 via call_handlers/cell_dispatch_handler.lua, gated by mods.aoc.drive_rpc;
   harness only). The live SurfaceScenarioSelector class (V-561 wrapper in the fix leg, the stock body in the control
   leg, R194's _is_occupied_size_above in both) and the live Array2D place the shipped ACE 64x_ruin_tower definition
   (habitat plains/forest, overwrite_occupied_size 5, 64x64 = 4x4 feature cells) through the real _place_scenarios with
   a seeded RandomNumberGenerator. Two 12x12 habitat maps leave exactly one candidate site, (1,1):
     patch    a 6-long occupied row starting at the footprint's first cell: the true flood (from (1,1)) is above 5,
              the stock query starts at (2,2) and finds nothing
     outside  one occupied cell (4,4) in the footprint; a 6-long row outside it starts at (5,5), where the stock
              query lands
   stonehearth.static_scenario:add_scenario is captured on the service instance for the duration of the call and
   restored (nothing reaches the world). The instance records every occupied query coordinate.
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v561_cell'))
local DEF = '/stonehearth_ace/scenarios/static/landmarks/64x_ruin_tower.json'

local function _def()
   local json = radiant.resources.load_json(DEF)
   assert(type(json) == 'table' and type(json.habitat_types) == 'table' and json.size, 'scenario definition missing')
   -- the scenario index parses the habitat array into a set (scenario_index.lua:152-174)
   local set = {}
   for _, v in pairs(json.habitat_types) do set[v] = v end
   return {
      name = json.name, category = json.category, unique = json.unique,
      size = { width = json.size.width, length = json.size.length },
      habitat_types = set, overwrite_occupied_size = json.overwrite_occupied_size, allow_nonflat = json.allow_nonflat,
   }, json
end

local function _map(Array2D, w, h, fill)
   local m = Array2D(w, h)
   for j = 1, h do for i = 1, w do m:set(i, j, fill) end end
   return m
end

local function _layout(Array2D, kind)
   local m = _map(Array2D, 12, 12, 'water')
   for j = 1, 4 do for i = 1, 4 do m:set(i, j, 'plains') end end
   if kind == 'patch' then
      for i = 1, 6 do m:set(i, 1, 'occupied') end
   else
      m:set(4, 4, 'occupied')
      for i = 5, 10 do m:set(i, 5, 'occupied') end
   end
   return m
end

local function _place(SSS, Array2D, props, kind, seed)
   local fs = stonehearth.constants.terrain.FEATURE_BLOCK_SIZE
   local sel = SSS({
      get_category = function() return {} end,
      contains = function() return true end,
      remove_scenario = function() end,
   }, {
      get_feature_block_size = function() return fs end,
      get_feature_dimensions = function(_, w, l) return math.ceil(w / fs), math.ceil(l / fs) end,
      get_biome_alias = function() return 'stonehearth:biome:temperate' end,
   }, _radiant.math.RandomNumberGenerator(seed))
   local queries = {}
   sel._is_occupied_size_above = function(self_, h, x, y, n)
      queries[#queries + 1] = tostring(x) .. ',' .. tostring(y)
      return SSS._is_occupied_size_above(self_, h, x, y, n)
   end
   local calls = {}
   local svc = stonehearth.static_scenario
   local had_own = rawget(svc, 'add_scenario')
   svc.add_scenario = function(_, p, ctx, x, y, w, l, now)
      calls[#calls + 1] = { name = p and p.name, x = x, y = y, w = w, l = l, now = now }
   end
   local ok, err = pcall(sel._place_scenarios, sel, { props }, _layout(Array2D, kind), _map(Array2D, 12, 12, 7), 100, 200, false)
   rawset(svc, 'add_scenario', had_own)
   if not ok then error(err, 0) end
   return calls, queries
end

function CELL.run(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      local SSS = radiant.mods.require('stonehearth.services.server.world_generation.surface_scenario_selector')
      local Array2D = radiant.mods.require('stonehearth.services.server.world_generation.array_2D')
      local V561 = require('patches.v561_scenariooffset')
      out.wrapped_n = rawget(SSS, '_aoc_v561') == true and 1 or 0
      out.r194_n = rawget(SSS, '_sperf_v194') == true and 1 or 0
      local props, json = _def()
      out.def = string.format('%s %dx%d overwrite=%s habitat=%s', tostring(props.name), props.size.width, props.size.length,
         tostring(props.overwrite_occupied_size), table.concat(json.habitat_types, '/'))
      local seed = tonumber(arg and arg.seed) or 561
      V561._cell_active = true
      local okP, e = pcall(function()
         local pc, pq = _place(SSS, Array2D, props, 'patch', seed)
         local oc, oq = _place(SSS, Array2D, props, 'outside', seed)
         out.patch_placed = #pc
         out.patch_xy = pc[1] and (pc[1].x .. ',' .. pc[1].y .. ' ' .. pc[1].w .. 'x' .. pc[1].l) or ''
         out.patch_queries = table.concat(pq, ';')
         out.outside_placed = #oc
         out.outside_xy = oc[1] and (oc[1].x .. ',' .. oc[1].y .. ' ' .. oc[1].w .. 'x' .. oc[1].l) or ''
         out.outside_queries = table.concat(oq, ';')
      end)
      V561._cell_active = false
      if not okP then error(e, 0) end
      out.restored_n = rawget(stonehearth.static_scenario, 'add_scenario') == nil and 1 or 0
      out.v561_cell_calls = V561.counters.cell_calls
      out.v561_compared = V561.counters.compared
      out.v561_delivered = V561.counters.delivered
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   log:always('V561CELL run ok=%d wrapped=%s patch placed=%s queries=%s outside placed=%s queries=%s err=%s', out.ok_n,
      tostring(out.wrapped_n), tostring(out.patch_placed), tostring(out.patch_queries), tostring(out.outside_placed),
      tostring(out.outside_queries), tostring(out.err))
   return out
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v561_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 5967a290
