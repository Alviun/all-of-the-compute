--[[
   V-861 planting measurement on demand (route aoc:drive_v861 via call_handlers/cell_dispatch_handler.lua, gated by
   mods.aoc.drive_rpc; harness only). Alviun 2026-10-28: one lone hearthling plants every kind of field in the benchmark
   village, so the order he plants in and what it costs the server can be seen per field type ("ta så lite resurser
   som möjligt samtidigt som den plantar effektiv path, ibland kör den lite random").
   Every other player_1 citizen is parked in a hold action, one is promoted to farmer, and the fields of FIELDS (or
   arg.fields) are made through stonehearth.farming:create_new_field with their crop set; his own AI tills and plants.
     setup     park, promote, fields, crops; installs the observers below
     state     tilled/planted per field and in total, the farmer's job and status key
     result    per field: plots tilled and planted, game seconds from the first to the last plant, game seconds and
               blocks walked per plot, jumps in the plot order (the next plot is not a neighbour) and the order itself;
               for the farmer: sync next-plot searches (count, CPU ms when os.clock exists), item/entity searches
               (find_path_to_entity_type) and his sampled status keys
     grow      the harvest round: every planted crop grown to its last stage by its own growing component (_grow);
               status samples from here on are counted apart
     teardown  restore the observers, destroy the fields and their crops, release the parked citizens
   Observers, measurement only: each field instance's notify_till_location_finished / notify_plant_location_finished
   (and ACE's try_harvest_crop, on a successful harvest) record game time, plot offset and the farmer's position, then
   call the original; two PathFinderComponent class methods count the farmer's calls and pass every argument and
   result through.
]]

local CELL = {}
local Point3 = _radiant.csg.Point3
local FARMER = 'stonehearth:jobs:farmer'
local SESSION = { player_id = 'player_1' }

-- field type, size and crop; each field is placed on the nearest free, flat ground (see _place), largest first
local FIELDS = {
   { kind = 'farm', x = 11, y = 11, crop = 'stonehearth:crops:turnip_crop' },
   { kind = 'orchard', x = 7, y = 7, crop = 'stonehearth_ace:crops:chestnut_tree_crop' },
   { kind = 'treefarm', x = 7, y = 7, crop = 'stonehearth:crops:oak_tree_crop' },
   { kind = 'bush_farm', x = 7, y = 5, crop = 'stonehearth_ace:crops:berry_bush_crop' },
   { kind = 'farm', x = 5, y = 5, crop = 'stonehearth:crops:turnip_crop' },
   { kind = 'decorative_flowers', x = 5, y = 5, crop = 'stonehearth:crops:frostsnap_crop' },
   { kind = 'underfarm', x = 4, y = 4, crop = 'stonehearth:crops:turnip_crop' },
   { kind = 'farm', x = 3, y = 7, crop = 'stonehearth:crops:turnip_crop' },
}
CELL.FIELDS = FIELDS
CELL.MARGIN = 2        -- free blocks kept around every field
CELL.MAX_RING = 90     -- how far from the landing location the search goes

local Hold = radiant.class()
Hold.name = 'aoc v861 cell hold'
Hold.does = 'stonehearth:top'
Hold.args = {}
Hold.priority = 1
function Hold:start_thinking(ai, entity, args)
   ai:set_think_output()
end
function Hold:run(ai, entity, args)
   ai:suspend('aoc v861 cell hold')
end

local fx = nil

local function _now() return stonehearth.calendar:get_elapsed_time() end
-- seconds on the host's microsecond clock (lib.host_clock; the game has no `os`), nil while it is unavailable: the
-- searches are then only counted
local _hc = nil
local function _clock()
   if _hc == nil then
      local ok, m = pcall(function() local c = require 'lib.host_clock'; return c end)
      _hc = (ok and type(m) == 'table' and m.certify()) and m or false
   end
   local us = _hc and _hc.now_us()
   return us and us / 1e6 or nil
end

local function _origin()
   local o
   pcall(function()
      local t = stonehearth.town:get_town('player_1')
      o = t and t:get_landing_location()
   end)
   assert(o, 'no landing location')
   return o
end

local function _ground(o, dx, dz)
   local p = Point3(o.x + dx, o.y, o.z + dz)
   local on
   pcall(function() on = radiant.terrain.get_point_on_terrain(p) end)
   return on or p
end

-- Alviun 2026-10-29: fixed offsets put fields on trees and stockpiles. Occupied ground: every entity standing in the
-- world that does not walk around (trees, plants, items, buildings, zones), as its 'destination' or
-- 'region_collision_shape' bounds when it has one (stockpiles, fields), else its own block. Rectangles are x0,z0,x1,z1.
local function _occupied()
   local rects = {}
   local root = radiant._root_entity_id
   for id, e in pairs(_radiant.sim.get_all_entities()) do
      if id ~= root and e:is_valid() and not e:get_component('stonehearth:ai') then
         pcall(function()
            local loc = radiant.entities.get_world_grid_location(e)
            if not loc then return end
            local comp = e:get_component('destination') or e:get_component('region_collision_shape')
            local b = comp and comp:get_region() and comp:get_region():get():get_bounds()
            if b and b.max.x > b.min.x then
               rects[#rects + 1] = { loc.x + b.min.x, loc.z + b.min.z, loc.x + b.max.x - 1, loc.z + b.max.z - 1 }
            else
               rects[#rects + 1] = { loc.x, loc.z, loc.x, loc.z }
            end
         end)
      end
   end
   return rects
end

CELL._occupied = _occupied   -- shared with the harvest fixture of patches/v1960_cell

local function _overlaps(r, list)
   for _, q in ipairs(list) do
      if r[1] <= q[3] and q[1] <= r[3] and r[2] <= q[4] and q[2] <= r[4] then return true end
   end
   return false
end

-- true when every column of the rectangle has its terrain top at height y
local function _flat(x0, z0, x1, z1, y)
   for x = x0, x1 do
      for z = z0, z1 do
         local p = radiant.terrain.get_point_on_terrain(Point3(x, y, z))
         if not p or p.y ~= y then return false end
      end
   end
   return true
end

-- the nearest free, flat spot for a sx x sy field: rings around the landing location, every 2 blocks along each ring
function CELL._place(o, sx, sy, taken)
   local m = CELL.MARGIN
   for r = 6, CELL.MAX_RING, 2 do
      for d = -r, r, 2 do
         for _, off in ipairs({ { d, -r }, { d, r }, { -r, d }, { r, d } }) do
            local p = _ground(o, off[1], off[2])
            local x0, z0 = p.x, p.z
            local x1, z1 = x0 + sx - 1, z0 + sy - 1
            local box = { x0 - m, z0 - m, x1 + m, z1 + m }
            if not _overlaps(box, taken) and _flat(box[1], box[2], box[3], box[4], p.y) then
               taken[#taken + 1] = box
               return p
            end
         end
      end
   end
   return nil
end

-- the plot's worker: the farmer standing nearest to it when the field reports it done (he works it from next to it)
local function _record(rec, list, loc)
   local base = rec.field._location
   local who, best, bp = 1, nil, nil
   for i, f in ipairs(fx.farmers) do
      local p = f:is_valid() and radiant.entities.get_world_grid_location(f)
      if p then
         local d = math.abs(p.x - loc.x) + math.abs(p.z - loc.z)
         if not best or d < best then best, who, bp = d, i, p end
      end
   end
   list[#list + 1] = { t = _now(), dx = loc.x - base.x, dz = loc.z - base.z, fx = bp and bp.x or 0, fz = bp and bp.z or 0, who = who }
   fx.current[who] = rec
end

local function _sample()
   if not fx then return end
   for _, f in ipairs(fx.farmers) do
      if f:is_valid() then
         local ai = f:get_component('stonehearth:ai')
         local k = ai and ai:get_status_text_key() or ''
         k = (tostring(k):match('([^%.:]+)$') or 'none')
         local st = fx.harvesting and fx.status_h or fx.status
         st[k] = (st[k] or 0) + 1
      end
   end
end

local function _farmer_index(e)
   for i, f in ipairs(fx.farmers) do if f == e then return i end end
end

-- a harvested plot: the harvester is known (ACE try_harvest_crop gets him), offsets are 1-based there
local function _record_harvest(rec, harvester, x, z)
   local who = _farmer_index(harvester) or 1
   local p = harvester and harvester:is_valid() and radiant.entities.get_world_grid_location(harvester)
   rec.harvest[#rec.harvest + 1] = { t = _now(), dx = x - 1, dz = z - 1, fx = p and p.x or 0, fz = p and p.z or 0, who = who }
   fx.current[who] = rec
end

local function _make_field(spec, o, taken)
   local rec = { spec = spec, till = {}, plant = {}, harvest = {}, sync_n = 0, sync_clock = 0 }
   local ok, err = pcall(function()
      local origin = (spec.dx and _ground(o, spec.dx, spec.dz)) or CELL._place(o, spec.x, spec.y, taken)
      assert(origin, 'no free flat ground for ' .. spec.kind .. ' ' .. spec.x .. 'x' .. spec.y)
      rec.origin = string.format('%d,%d,%d', origin.x, origin.y, origin.z)
      rec.entity = stonehearth.farming:create_new_field(SESSION, origin, { x = spec.x, y = spec.y }, spec.kind, 0)
      rec.field = rec.entity:get_component('stonehearth:farmer_field')
      rec.field:set_crop(nil, nil, spec.crop)
      local field = rec.field
      local till0, plant0 = field.notify_till_location_finished, field.notify_plant_location_finished
      field.notify_till_location_finished = function(self, location)
         pcall(_record, rec, rec.till, location)
         return till0(self, location)
      end
      field.notify_plant_location_finished = function(self, location)
         pcall(_record, rec, rec.plant, location)
         return plant0(self, location)
      end
      local harv0 = field.try_harvest_crop
      if type(harv0) == 'function' then
         field.try_harvest_crop = function(self, harvester, x, z, ...)
            local res = { harv0(self, harvester, x, z, ...) }
            if res[1] then pcall(_record_harvest, rec, harvester, x, z) end
            return unpack(res)
         end
      end
   end)
   rec.err = ok and '' or tostring(err)
   return rec
end

function CELL.setup(arg)
   assert(not fx, 'already set up')
   local nf = math.max(1, math.floor(tonumber(arg and arg.farmers) or 1))
   fx = { parked = {}, fields = {}, status = {}, farmers = {}, current = {}, sync_n = {}, sync_clock = {}, ipf_n = {} }
   local out = {}
   local cits = {}
   for _, c in stonehearth.population:get_population('player_1'):get_citizens():each() do
      if c and c:is_valid() then cits[#cits + 1] = c end
   end
   assert(#cits >= nf, 'fewer citizens than farmers')
   for i = 1, #cits do
      if i <= nf then
         fx.farmers[i] = cits[i]
         fx.sync_n[i], fx.sync_clock[i], fx.ipf_n[i] = 0, 0, 0
         -- the second round finds the first farmer still promoted
         local job = cits[i]:get_component('stonehearth:job')
         if job:get_job_uri() ~= FARMER then job:promote_to(FARMER, { skip_visual_effects = true }) end
      else
         local aic = cits[i]:get_component('stonehearth:ai')
         if aic then aic:add_custom_action(Hold); fx.parked[#fx.parked + 1] = cits[i] end
      end
   end
   out.citizens = #cits
   out.parked = #fx.parked
   out.farmers = #fx.farmers
   local jobs = {}
   for _, f in ipairs(fx.farmers) do jobs[#jobs + 1] = tostring(f:get_component('stonehearth:job'):get_job_uri()) end
   out.job = table.concat(jobs, ',')

   local o = _origin()
   local made, failed = 0, {}
   local taken = _occupied()
   out.occupied = #taken
   for _, spec in ipairs((arg and arg.fields) or FIELDS) do
      local rec = _make_field(spec, o, taken)
      fx.fields[#fx.fields + 1] = rec
      if rec.err == '' then made = made + 1 else failed[#failed + 1] = spec.kind .. ':' .. rec.err:sub(1, 80) end
   end
   out.fields = made
   out.failed = table.concat(failed, ' | ')

   -- the farmer's searches: the sync next-plot search of the till and plant loops, and item/entity searches
   local PFC = radiant.mods.require('stonehearth.components.pathfinder.pathfinder_component')
   local sync0, ipf0 = PFC.find_path_to_entity_sync, PFC.find_path_to_entity_type
   fx.PFC, fx.sync0, fx.ipf0 = PFC, sync0, ipf0
   -- the observers never raise into the farmer's AI: every counting step is protected and the original runs once
   PFC.find_path_to_entity_sync = function(self, ...)
      local okc, i = pcall(function() return fx and _farmer_index(self._entity) end)
      if not (okc and i) then return sync0(self, ...) end
      local c0 = _clock()
      local r = sync0(self, ...)
      local c1 = _clock()
      pcall(function()
         local d = (c0 and c1) and (c1 - c0) or 0
         fx.sync_n[i] = fx.sync_n[i] + 1
         fx.sync_clock[i] = fx.sync_clock[i] + d
         local cur = fx.current[i]
         if cur then cur.sync_n = cur.sync_n + 1; cur.sync_clock = cur.sync_clock + d end
      end)
      return r
   end
   PFC.find_path_to_entity_type = function(self, ...)
      pcall(function()
         local i = fx and _farmer_index(self._entity)
         if i then fx.ipf_n[i] = fx.ipf_n[i] + 1 end
      end)
      return ipf0(self, ...)
   end
   fx.timer = radiant.set_realtime_interval('aoc v861 status', 250, function() pcall(_sample) end)
   fx.t0 = _now()
   out.t0 = fx.t0
   return out
end

-- plots still to till plus plots marked for planting: the destination regions of the field's two layers
-- (farmer_field_component.lua:52-53; a finished plot leaves its layer's region); nil when unreadable
local function _open(field)
   local n = 0
   for _, key in ipairs({ '_soil_layer', '_plantable_layer' }) do
      local layer = field._sv[key]
      local dest = layer and layer:is_valid() and layer:get_component('destination')
      if not dest then return nil end
      n = n + dest:get_region():get():get_area()
   end
   return n
end
CELL._open = _open

-- ripe crops waiting: the harvestable layer's destination area
local function _ripe(field)
   local layer = field._sv._harvestable_layer
   local dest = layer and layer:is_valid() and layer:get_component('destination')
   return dest and dest:get_region():get():get_area() or nil
end

-- the harvest round: every planted crop grown to its last stage through its own growing component (each stage one
-- _grow, as its timer would); status samples from here on are counted apart
function CELL.grow()
   assert(fx, 'not set up')
   local out = { ok_n = 1, crops = 0, finished = 0, err = 0 }
   for _, rec in ipairs(fx.fields) do
      local field = rec.field
      local size = field and field._sv.size
      for x = 1, size and size.x or 0 do
         for z = 1, size.y do
            local d = field._sv.contents[x] and field._sv.contents[x][z]
            local c = d and d.contents
            if c and c:is_valid() then
               out.crops = out.crops + 1
               local ok = pcall(function()
                  local g = c:get_component('stonehearth:growing')
                  for _ = 1, 40 do
                     if g:is_finished() then break end
                     g:_grow()
                  end
                  if g:is_finished() then out.finished = out.finished + 1 end
               end)
               if not ok then out.err = out.err + 1 end
            end
         end
      end
   end
   fx.harvesting, fx.status_h, fx.th0 = true, {}, _now()
   return out
end

function CELL.state()
   assert(fx, 'not set up')
   local tilled, planted, open, harvested, ripe, per = 0, 0, 0, 0, 0, {}
   for _, rec in ipairs(fx.fields) do
      tilled = tilled + #rec.till
      planted = planted + #rec.plant
      harvested = harvested + #rec.harvest
      local ok, n = pcall(_open, rec.field)
      if ok and n and open then open = open + n else open = nil end
      local okr, r = pcall(_ripe, rec.field)
      if okr and r and ripe then ripe = ripe + r else ripe = nil end
      per[#per + 1] = rec.spec.kind .. rec.spec.x .. 'x' .. rec.spec.y .. '=' .. #rec.till .. '/' .. #rec.plant .. '/' .. #rec.harvest
   end
   local st = {}
   for _, f in ipairs(fx.farmers) do
      local ai = f:is_valid() and f:get_component('stonehearth:ai')
      st[#st + 1] = ai and tostring(ai:get_status_text_key()):match('([^%.:]+)$') or ''
   end
   return { tilled = tilled, planted = planted, open = open or -1, harvested = harvested, ripe = ripe or -1,
            per_field = table.concat(per, ' '), elapsed = _now() - fx.t0,
            status = table.concat(st, ','), job = tostring(fx.farmers[1]:get_component('stonehearth:job'):get_job_uri()) }
end

-- walk and jumps are taken along each farmer's own sequence of plots; the order string tags each plot with its farmer
local function _phase(list)
   local r = { plots = #list, span = 0, per_plot = 0, walk = 0, jumps = 0, order = '', by = '' }
   if #list == 0 then return r end
   r.first = list[1].t - fx.t0
   r.span = list[#list].t - list[1].t
   r.per_plot = #list > 1 and r.span / (#list - 1) or 0
   local walk, jumps, steps, last, count = 0, 0, 0, {}, {}
   for _, b in ipairs(list) do
      local a = last[b.who]
      count[b.who] = (count[b.who] or 0) + 1
      if a then
         steps = steps + 1
         walk = walk + math.abs(b.fx - a.fx) + math.abs(b.fz - a.fz)
         -- the farmer's next plot is not a neighbour of his last one: a jump in his order
         if math.abs(b.dx - a.dx) + math.abs(b.dz - a.dz) > 1 then jumps = jumps + 1 end
      end
      last[b.who] = b
   end
   r.walk = steps > 0 and walk / steps or 0
   r.jumps = jumps
   local by = {}
   for i = 1, #fx.farmers do by[#by + 1] = 'f' .. i .. ':' .. (count[i] or 0) end
   r.by = table.concat(by, ',')
   local order = {}
   for i = 1, math.min(#list, 40) do
      order[#order + 1] = (#fx.farmers > 1 and ('f' .. list[i].who .. '@') or '') .. list[i].dx .. ':' .. list[i].dz
   end
   r.order = table.concat(order, ' ')
   return r
end

function CELL.result()
   assert(fx, 'not set up')
   local st = {}
   for k, v in pairs(fx.status) do st[#st + 1] = k .. ':' .. v end
   table.sort(st)
   local sth = {}
   for k, v in pairs(fx.status_h or {}) do sth[#sth + 1] = k .. ':' .. v end
   table.sort(sth)
   local rows = {}
   for _, rec in ipairs(fx.fields) do
      local till, plant, harv = _phase(rec.till), _phase(rec.plant), _phase(rec.harvest)
      rows[#rows + 1] = { kind = rec.spec.kind, size = rec.spec.x .. 'x' .. rec.spec.y, origin = rec.origin or '', err = rec.err,
                          tilled = till.plots, planted = plant.plots, plant_first = plant.first or -1, plant_span = plant.span,
                          plant_per_plot = plant.per_plot, plant_walk = plant.walk, plant_jumps = plant.jumps, plant_by = plant.by,
                          till_per_plot = till.per_plot, till_walk = till.walk, till_jumps = till.jumps, till_by = till.by,
                          harvested = harv.plots, harvest_per_plot = harv.per_plot, harvest_walk = harv.walk, harvest_jumps = harv.jumps,
                          harvest_by = harv.by, harvest_order = harv.order,
                          sync_searches = rec.sync_n, sync_ms = math.floor(rec.sync_clock * 1000 + 0.5),
                          plant_order = plant.order, till_order = till.order }
   end
   local per = {}
   for i = 1, #fx.farmers do
      per[#per + 1] = string.format('f%d sync=%d sync_ms=%d item_searches=%d', i, fx.sync_n[i],
                                    math.floor(fx.sync_clock[i] * 1000 + 0.5), fx.ipf_n[i])
   end
   return { elapsed = _now() - fx.t0, rows = rows, farmers = #fx.farmers, per_farmer = table.concat(per, ' | '),
            status = table.concat(st, ','), status_harvest = table.concat(sth, ','),
            harvest_elapsed = fx.th0 and (_now() - fx.th0) or -1 }
end

function CELL.teardown()
   if not fx then return { torn = 0 } end
   local out = { torn = 1, fields_destroyed = 0, released = 0 }
   pcall(function() if fx.timer then fx.timer:destroy() end end)
   pcall(function() fx.PFC.find_path_to_entity_sync = fx.sync0; fx.PFC.find_path_to_entity_type = fx.ipf0 end)
   for _, rec in ipairs(fx.fields) do
      pcall(function()
         rec.field.notify_till_location_finished = nil
         rec.field.notify_plant_location_finished = nil
         rec.field.try_harvest_crop = nil
      end)
      pcall(function()
         radiant.entities.destroy_entity(rec.entity)
         if not rec.entity:is_valid() then out.fields_destroyed = out.fields_destroyed + 1 end
      end)
   end
   for _, c in ipairs(fx.parked) do
      pcall(function()
         c:get_component('stonehearth:ai'):remove_custom_action(Hold)
         out.released = out.released + 1
      end)
   end
   fx = nil
   return out
end

function CELL.drive(cmd, arg)
   if cmd == 'setup' then return CELL.setup(arg) end
   if cmd == 'state' then return CELL.state() end
   if cmd == 'result' then return CELL.result() end
   if cmd == 'grow' then return CELL.grow() end
   if cmd == 'teardown' then return CELL.teardown() end
   error('unknown cmd ' .. tostring(cmd))
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file e6509722
