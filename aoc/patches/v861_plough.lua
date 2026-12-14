--[[
   V-861 (gate v861_fix; kill switch mods.aoc.v861_fix=false; SP only via lib.mp_gate; Alviun 2026-10-29: "det är ju
   liksom vilken ordning dem gör det för att bli snabbast klara": the order of the plots, tilling and planting kept as
   two steps). After each plot the stock till and plant loops (till_field_adjacent_action.lua:78-113,
   plant_field_adjacent_action.lua:87-127) run a synchronous A* within 8 blocks to the nearest free plot of the field
   layer, so equal distances fall either way and the farmer steps back and forth along a row. The planting cell
   (V-861, 2026-10-29) measured 0.7-1.4 blocks walked per plot, about 45 game seconds per block on top of the swing.

   Fix: the next plot is chosen from where the farmer stands, plough-wise. A field layer's destination accepts a worker
   standing on the plot or on any of its four edges (adjacency 'center' + 'all_edges'), so one spot reaches five plots.
     1. a free plot within reach of the farmer's spot is taken without moving (ahead in the current direction first);
     2. otherwise he walks a direct path to the nearest spot (Manhattan) that reaches a free plot: of equal distance
        the spot reaching the most free plots, then the one straight ahead, then field order (x, then z).
   Free = in the layer's destination region and not reserved, so a second farmer's plot is never chosen. Each action's
   own checks, its reservation of the plot and the plant loop's blocked-plot rule are kept. No free plot, no direct
   path, a farmer off the field's level or any fault before the reservation runs the stock body for that step.
   Step 2 follows a plough plan (lanes as few as cover every line of free plots, boustrophedon from the nearest end)
   while its next spot is at most SLACK blocks farther than the nearest useful spot; on a sparse field (a few ripe or
   replanted plots) the nearest spot wins and the plan is rebuilt from there. Offline simulation on random partial
   11x11 fields: 37 % fewer blocks walked than a nearest-spot choice when every plot is free, 25 % at 60 %, 11 % at
   30 %, 2-4 % at 5-10 %. The harvest loop (harvest_crop_adjacent.lua:201-235, the same sync search; ACE keeps it)
   takes the same choice over the harvestable layer; a foreign harvest body leaves harvesting stock.
]]

local MPGate = require 'lib.mp_gate'

local V861 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v861'))
local _installed = false
local _c = { picks = 0, stayed = 0, moved = 0, stock = 0, no_path = 0, blocked = 0, off_plan = 0, faults = 0, mp = 0, delivered = 0 }
V861.counters = _c
V861.MAX_SPOTS = 24       -- candidate spots tried for standability and a direct path before the stock search
V861.SLACK = 1            -- blocks the plan's next spot may lie beyond the nearest useful one (sparse fields go nearest)

-- the four edges first, the plot under his feet last (he faces the plot he works)
local REACH = { { 1, 0 }, { -1, 0 }, { 0, 1 }, { 0, -1 }, { 0, 0 } }

V861._deps = {
   location = function(e) return radiant.entities.get_world_grid_location(e) end,
   standable = function(e, p) return radiant.terrain.is_standable(e, p) end,
   direct_path = function(e, from, to)
      return _radiant.sim.create_direct_path_finder(e)
                :set_start_location(from)
                :set_end_location(to)
                :set_allow_incomplete_path(false)
                :set_reversible_path(false)
                :get_path()
   end,
   blocked = function(p) return _physics:is_blocked(p, 0) end,
   point = function(x, y, z) return _radiant.csg.Point3(x, y, z) end,
}

local function _key(x, z) return (x + 4096) * 8192 + (z + 4096) end

-- the layer's free plots (field-local, unreserved) keyed by _key
local function _free(dest)
   local region = dest:get_region():get()
   local reserved = dest:get_reserved():get()
   local free, n = {}, 0
   for pt in region:each_point() do
      if not reserved:contains(pt) then
         free[_key(pt.x, pt.z)] = pt
         n = n + 1
      end
   end
   return free, n
end
V861._free = _free

-- the reach offsets with the one straight ahead (the last move's direction) first
local function _reach_order(dir)
   if not dir then return REACH end
   local out = { { dir[1], dir[2] } }
   for _, r in ipairs(REACH) do
      if r[1] ~= dir[1] or r[2] ~= dir[2] then out[#out + 1] = r end
   end
   return out
end

-- Pure choice (no mutation): returns plot (local), spot (local) and whether he stays, or nil when nothing is free.
function V861._choose(free, n, fx, fz, dir)
   if n == 0 then return nil end
   for _, r in ipairs(_reach_order(dir)) do
      local p = free[_key(fx + r[1], fz + r[2])]
      if p then return p, nil, true end
   end
   -- every spot that reaches a free plot, with how many it reaches
   local spots = {}
   for _, p in pairs(free) do
      for _, r in ipairs(REACH) do
         local sx, sz = p.x - r[1], p.z - r[2]
         local k = _key(sx, sz)
         local s = spots[k]
         if not s then
            s = { x = sx, z = sz, count = 0, d = math.abs(sx - fx) + math.abs(sz - fz) }
            s.ahead = dir and ((dir[1] ~= 0 and sz == fz and (sx - fx) * dir[1] > 0) or (dir[2] ~= 0 and sx == fx and (sz - fz) * dir[2] > 0)) or false
            spots[k] = s
         end
         s.count = s.count + 1
      end
   end
   local list = {}
   for _, s in pairs(spots) do list[#list + 1] = s end
   table.sort(list, function(a, b)
      if a.d ~= b.d then return a.d < b.d end
      if a.count ~= b.count then return a.count > b.count end
      if a.ahead ~= b.ahead then return a.ahead end
      if a.x ~= b.x then return a.x < b.x end
      return a.z < b.z
   end)
   return nil, list, false
end

-- The plough plan over the free plots: lanes along one axis, as few as cover every line of plots (a spot on lane L
-- reaches lines L-1, L and L+1), walked boustrophedon from the end nearest the farmer. The axis with the shorter
-- estimated walk (lanes x line length) wins. Spots are field-local; a lane may lie just outside the field.
local function _cover(vals)
   local lanes, i = {}, 1
   while i <= #vals do
      local lane = vals[i] + 1
      lanes[#lanes + 1] = lane
      while i <= #vals and vals[i] <= lane + 1 do i = i + 1 end
   end
   return lanes
end

function V861._plan(free, fx, fz)
   local xs, zs, seen_x, seen_z = {}, {}, {}, {}
   local x0, x1, z0, z1
   for _, p in pairs(free) do
      if not seen_x[p.x] then seen_x[p.x] = true; xs[#xs + 1] = p.x end
      if not seen_z[p.z] then seen_z[p.z] = true; zs[#zs + 1] = p.z end
      x0, x1 = math.min(x0 or p.x, p.x), math.max(x1 or p.x, p.x)
      z0, z1 = math.min(z0 or p.z, p.z), math.max(z1 or p.z, p.z)
   end
   if not x0 then return nil end
   table.sort(xs); table.sort(zs)
   local lx, lz = _cover(xs), _cover(zs)
   -- lanes along z (lane = an x) or along x (lane = a z)
   local along_z = #lx * (z1 - z0 + 1) <= #lz * (x1 - x0 + 1)
   local lanes, a0, a1, f_l, f_a = lx, z0, z1, fx, fz
   if not along_z then lanes, a0, a1, f_l, f_a = lz, x0, x1, fz, fx end
   if math.abs(f_l - lanes[#lanes]) < math.abs(f_l - lanes[1]) then
      local r = {}
      for i = #lanes, 1, -1 do r[#r + 1] = lanes[i] end
      lanes = r
   end
   local forward = math.abs(f_a - a0) <= math.abs(f_a - a1)
   local spots = {}
   for _, l in ipairs(lanes) do
      local from, to, step = a0, a1, 1
      if not forward then from, to, step = a1, a0, -1 end
      for a = from, to, step do
         spots[#spots + 1] = along_z and { x = l, z = a, dir = { 0, step } } or { x = a, z = l, dir = { step, 0 } }
      end
      forward = not forward
   end
   return { spots = spots, i = 1 }
end

local function _reaches(free, s)
   for _, r in ipairs(REACH) do
      if free[_key(s.x + r[1], s.z + r[2])] then return true end
   end
   return false
end

-- the next spot of the plan from its cursor that reaches a free plot, or nil
local function _next_on_plan(plan, free)
   for j = plan.i, #plan.spots do
      local s = plan.spots[j]
      if _reaches(free, s) then plan.i = j; return s end
   end
   plan.i = #plan.spots + 1
   return nil
end

-- the free plot a spot reaches, straight ahead first
local function _plot_from(free, s, dir)
   for _, r in ipairs(_reach_order(dir)) do
      local p = free[_key(s.x + r[1], s.z + r[2])]
      if p then return p end
   end
end

-- One step of the wrapped loop: everything up to (not including) the reservation, under pcall by the caller.
-- Returns { plot = world point, path = path or nil, dir = new direction } or nil for the stock body.
function V861._pick(self, entity, kind, args)
   local deps = V861._deps
   local origin, dest = self._origin, self._destination
   if not (origin and dest and dest:is_valid()) then return nil end
   local f = deps.location(entity)
   if not f or f.y ~= origin.y then return nil end
   local fx, fz = f.x - origin.x, f.z - origin.z
   local dir = self._aoc_v861_dir
   local tried = 0
   -- a spot the farmer can stand on and walk to in a straight line, or nil (bounded by MAX_SPOTS per step)
   local function reach_spot(cand)
      tried = tried + 1
      if tried > V861.MAX_SPOTS then return nil end
      local w = deps.point(origin.x + cand.x, origin.y, origin.z + cand.z)
      if not deps.standable(entity, w) then return nil end
      return deps.direct_path(entity, f, w)
   end
   for _ = 1, 8 do
      local free, n = _free(dest)
      local p, spots, stay = V861._choose(free, n, fx, fz, dir)
      if not p and not spots then return nil end
      local path, s = nil, nil
      if not stay then
         -- the plan first (rebuilt once from here when it has nothing left) while its next spot is at most SLACK
         -- blocks farther than the nearest useful spot; otherwise the nearest spot, and the plan is rebuilt from there
         local plan = self._aoc_v861_plan
         if plan and not (plan.ox == origin.x and plan.oy == origin.y and plan.oz == origin.z) then plan = nil end
         local nd = spots[1] and spots[1].d
         for _ = 1, 2 do
            if not plan then
               plan = V861._plan(free, fx, fz)
               if plan then plan.ox, plan.oy, plan.oz = origin.x, origin.y, origin.z end
               self._aoc_v861_plan = plan
            end
            if not plan then break end
            local cand = _next_on_plan(plan, free)
            if cand and nd and math.abs(cand.x - fx) + math.abs(cand.z - fz) > nd + V861.SLACK then
               self._aoc_v861_plan = nil
               _c.off_plan = _c.off_plan + 1
               break
            end
            while cand and tried < V861.MAX_SPOTS do
               path = reach_spot(cand)
               if path then s = cand; break end
               plan.i = plan.i + 1
               cand = _next_on_plan(plan, free)
            end
            if s then break end
            plan = nil
         end
         if not s then
            for _, cand in ipairs(spots) do
               if tried >= V861.MAX_SPOTS then break end
               path = reach_spot(cand)
               if path then s = cand; break end
            end
         end
         if not s then _c.no_path = _c.no_path + 1; return nil end
         p = _plot_from(free, s, s.dir or dir)
      end
      local world = deps.point(origin.x + p.x, origin.y + p.y, origin.z + p.z)
      local crop
      if kind == 'till' then
         if self._farmer_field:dirt_data_at(world) then return nil end
      elseif kind == 'harvest' then
         -- the stock check (harvest_crop_adjacent.lua:214-220): a valid crop at the plot
         crop = args.field_layer:get_component('stonehearth:farmer_field_layer'):get_farmer_field():crop_at(world)
         if not (crop and crop:is_valid()) then return nil end
      else
         if not self:_is_plantable_location(world) then return nil end
         if deps.blocked(world) then
            -- the stock rule (plant_field_adjacent_action.lua:103-110): reserve it so nobody stalls on it, then pick again
            dest:get_reserved():modify(function(cursor) cursor:add_point(world - origin) end)
            _c.blocked = _c.blocked + 1
            p = nil
         end
      end
      if p then
         local ndir = dir
         if s and s.dir then
            ndir = s.dir
         elseif s then
            local dx, dz = s.x - fx, s.z - fz
            if math.abs(dx) >= math.abs(dz) and dx ~= 0 then ndir = { dx > 0 and 1 or -1, 0 }
            elseif dz ~= 0 then ndir = { 0, dz > 0 and 1 or -1 } end
         end
         return { plot = world, path = path, dir = ndir, stay = stay, crop = crop }
      end
   end
   return nil
end

-- flag: the till/plant loop's own "keep looping" field (_current_location_tillable / _current_location_plantable);
-- the harvest loop keeps looping while self._crop is a valid crop (harvest_crop_adjacent.lua:135)
function V861._wrap(orig, kind, flag)
   return function(self, ai, entity, args, ...)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return orig(self, ai, entity, args, ...)
      end
      local ok, pick = pcall(V861._pick, self, entity, kind, args)
      if not ok then _c.faults = _c.faults + 1 end
      if not (ok and pick) then
         _c.stock = _c.stock + 1
         return orig(self, ai, entity, args, ...)
      end
      -- the stock tail from here (reset, reserve, remember, follow), with the chosen plot
      if flag then self[flag] = false else self._crop = nil end
      self._location = nil
      local block = pick.plot - self._origin
      self._destination:get_reserved():modify(function(cursor) cursor:add_point(block) end)
      self._location = pick.plot
      if flag then self[flag] = true else self._crop = pick.crop end
      self._aoc_v861_dir = pick.dir
      _c.picks = _c.picks + 1
      if pick.stay then _c.stayed = _c.stayed + 1 else _c.moved = _c.moved + 1 end
      if _c.delivered == 0 then
         _c.delivered = 1
         pcall(function() log:always('V861 DELIVERED #1 a farmer took his next %s plot plough-wise', kind) end)
      end
      if pick.path then
         ai:execute('stonehearth:follow_path', { path = pick.path })
      end
   end
end

local function _pin(cls, name, file, first, last)
   local f = rawget(cls, name)
   assert(type(f) == 'function', file .. ': ' .. name .. ' missing')
   local d = debug.getinfo(f, 'S')
   assert(tostring(d.source):gsub('\\', '/'):find(file, 1, true) and d.linedefined == first and d.lastlinedefined == last,
      file .. ': ' .. name .. ' is not the stock body: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined))
   return f
end

local NEXT_PLOT = '_move_to_next_available_till_location'

-- till and plant together, harvest on its own: a foreign harvest body keeps stock harvesting only; returns that reason
local function _install()
   local Till = radiant.mods.require('stonehearth.ai.actions.till_field_adjacent_action')
   local Plant = radiant.mods.require('stonehearth.ai.actions.plant_field_adjacent_action')
   assert(type(Till) == 'table' and type(Plant) == 'table', 'farming actions missing')
   assert(rawget(Till, '_aoc_v861') == nil and rawget(Plant, '_aoc_v861') == nil, 'already patched')
   local t = _pin(Till, NEXT_PLOT, 'ai/actions/till_field_adjacent_action', 78, 113)
   local p = _pin(Plant, NEXT_PLOT, 'ai/actions/plant_field_adjacent_action', 87, 127)
   assert(type(rawget(Plant, '_is_plantable_location')) == 'function', 'plant: _is_plantable_location missing')
   rawset(Till, '_aoc_v861', true)
   rawset(Plant, '_aoc_v861', true)
   rawset(Till, NEXT_PLOT, V861._wrap(t, 'till', '_current_location_tillable'))
   rawset(Plant, NEXT_PLOT, V861._wrap(p, 'plant', '_current_location_plantable'))
   local ok, err = pcall(function()
      local Harvest = radiant.mods.require('stonehearth.ai.actions.harvest_crop_adjacent')
      assert(type(Harvest) == 'table', 'harvest action missing')
      assert(rawget(Harvest, '_aoc_v861') == nil, 'harvest already patched')
      local h = _pin(Harvest, '_move_to_next_available_crop', 'ai/actions/harvest_crop_adjacent', 201, 235)
      rawset(Harvest, '_aoc_v861', true)
      rawset(Harvest, '_move_to_next_available_crop', V861._wrap(h, 'harvest', nil))
   end)
   return ok and 'plough-wise' or ('stock (' .. tostring(err) .. ')')
end

function V861.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v861_fix', true) == false then
      log:always('PATCH v861_fix SKIPPED (kill switch mods.aoc.v861_fix=false)')
      return
   end
   local ok, harvest = pcall(_install)
   if not ok then
      log:always('PATCH v861_fix SKIPPED (fault: %s)', tostring(harvest))
      return
   end
   pcall(function() require('lib.perf_counters').register('v861', _c) end)
   log:always('PATCH v861_fix INSTALLED (farmers till and plant plough-wise: the next plot from where they stand, five in reach per spot; harvest %s; MP keeps stock)', harvest)
end

return V861
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 3b943439
