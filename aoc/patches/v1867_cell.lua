--[[
   V-867 trapper measurement on demand (route aoc:drive_v1867 via call_handlers/cell_dispatch_handler.lua, gated by
   mods.aoc.drive_rpc; harness only). Alviun 2026-10-29 (G-1217): are the trapper's rounds wasteful? One trapper works
   a REAL trapping grounds (stonehearth.trapping:create_trapping_grounds) in the benchmark village. The trap-order fix
   it measured was dropped (2026-10-29: no shorter walk between traps); the cell stays a stock measurement.
     setup     park every other player_1 citizen, promote one to trapper, the grounds (arg.size, default 30x30)
     check     start the checking round now (the grounds' own check task; stock waits check_traps_interval, 6h)
     state     traps set, traps checked, traps standing, the trapper's status
     result    per set and per check: game time and the trapper's position; blocks walked between consecutive sets and
               between consecutive checks, game seconds per set and per check
     teardown  restore the observers, destroy the grounds and its traps, release the parked citizens
   Observers, measurement only: pass-through wrappers on SetBaitTrapAdjacent.run and the live check_bait_trap_adjacent
   run (ACE's body), calling the original once with the same arguments.
]]

local CELL = {}
local Point3 = _radiant.csg.Point3
local TRAPPER = 'stonehearth:jobs:trapper'

local Hold = radiant.class()
Hold.name = 'aoc v1867 cell hold'
Hold.does = 'stonehearth:top'
Hold.args = {}
Hold.priority = 1
function Hold:start_thinking(ai, entity, args) ai:set_think_output() end
function Hold:run(ai, entity, args) ai:suspend('aoc v1867 cell hold') end

local fx = nil
local function _now() return stonehearth.calendar:get_elapsed_time() end
local function _loc(e) return e and e:is_valid() and radiant.entities.get_world_grid_location(e) or nil end

local function _sample()
   if not (fx and fx.trapper and fx.trapper:is_valid()) then return end
   local ai = fx.trapper:get_component('stonehearth:ai')
   local k = tostring(ai and ai:get_status_text_key() or ''):match('([^%.:]+)$') or 'none'
   fx.status[k] = (fx.status[k] or 0) + 1
end

-- max_traps is a number field on the instance (loaded tuning) that shadows the class method
local function _max(tg) return type(tg.max_traps) == 'number' and tg.max_traps or tg:max_traps() end

local function _record(list, entity)
   if entity ~= fx.trapper then return end
   local p = _loc(entity)
   list[#list + 1] = { t = _now(), x = p and p.x or 0, z = p and p.z or 0 }
end

function CELL.setup(arg)
   assert(not fx, 'already set up')
   fx = { parked = {}, sets = {}, checks = {}, status = {} }
   local out = { ok_n = 1 }
   local cits = {}
   for _, c in stonehearth.population:get_population('player_1'):get_citizens():each() do
      if c and c:is_valid() then cits[#cits + 1] = c end
   end
   fx.trapper = assert(cits[1], 'no citizen')
   local job = fx.trapper:get_component('stonehearth:job')
   if job:get_job_uri() ~= TRAPPER then job:promote_to(TRAPPER, { skip_visual_effects = true }) end
   for i = 2, #cits do
      local aic = cits[i]:get_component('stonehearth:ai')
      if aic then aic:add_custom_action(Hold); fx.parked[#fx.parked + 1] = cits[i] end
   end
   out.parked, out.job = #fx.parked, tostring(job:get_job_uri())
   local Set = radiant.mods.require('stonehearth.ai.actions.trapping.set_bait_trap_adjacent_action')
   local Check = radiant.mods.require('stonehearth.ai.actions.trapping.check_bait_trap_adjacent_action')
   fx.Set, fx.set0 = Set, rawget(Set, 'run')
   fx.Check, fx.check0 = Check, rawget(Check, 'run')
   assert(type(fx.set0) == 'function' and type(fx.check0) == 'function', 'trap bodies missing')
   rawset(Set, 'run', function(self, ai, entity, args, ...)
      local res = { fx.set0(self, ai, entity, args, ...) }
      pcall(_record, fx.sets, entity)
      return unpack(res)
   end)
   rawset(Check, 'run', function(self, ai, entity, args, ...)
      pcall(_record, fx.checks, entity)
      return fx.check0(self, ai, entity, args, ...)
   end)
   local o = stonehearth.town:get_town('player_1'):get_landing_location()
   local size = tonumber(arg and arg.size) or 30
   local at = radiant.terrain.get_point_on_terrain(Point3(o.x + (tonumber(arg and arg.dx) or 20), o.y, o.z + (tonumber(arg and arg.dz) or 20)))
   fx.grounds = stonehearth.trapping:create_trapping_grounds('player_1', at, { x = size, z = size }, 'grass')
   fx.tg = fx.grounds:get_component('stonehearth:trapping_grounds')
   out.max_traps = _max(fx.tg)
   out.grounds = tostring(at)
   fx.timer = radiant.set_realtime_interval('aoc v1867 status', 250, function() pcall(_sample) end)
   fx.t0 = _now()
   return out
end

function CELL.check()
   assert(fx, 'not set up')
   pcall(function() fx.tg:_stop_check_trap_timer() end)
   fx.tg:_create_check_trap_task()
   fx.tc0 = _now()
   return { ok_n = 1, traps = fx.tg:num_traps() }
end

function CELL.state()
   assert(fx, 'not set up')
   local ai = fx.trapper:get_component('stonehearth:ai')
   return { ok_n = 1, sets = #fx.sets, checks = #fx.checks, traps = fx.tg:num_traps(), max_traps = _max(fx.tg),
            status = tostring(ai and ai:get_status_text_key() or ''):match('([^%.:]+)$') or '', elapsed = _now() - fx.t0 }
end

local function _legs(list)
   local walk, per, n = 0, 0, #list
   for i = 2, n do walk = walk + math.abs(list[i].x - list[i - 1].x) + math.abs(list[i].z - list[i - 1].z) end
   if n > 1 then per = (list[n].t - list[1].t) / (n - 1) end
   local pts = {}
   for i = 1, math.min(n, 12) do pts[#pts + 1] = string.format('%.0f@%d,%d', list[i].t - fx.t0, list[i].x, list[i].z) end
   return n > 1 and walk / (n - 1) or 0, per, table.concat(pts, ' ')
end

function CELL.result()
   assert(fx, 'not set up')
   local out = { ok_n = 1, sets = #fx.sets, checks = #fx.checks }
   out.set_walk, out.set_s, out.set_pts = _legs(fx.sets)
   out.check_walk, out.check_s, out.check_pts = _legs(fx.checks)
   local st = {}
   for k, v in pairs(fx.status) do st[#st + 1] = k .. ':' .. v end
   table.sort(st)
   out.status = table.concat(st, ',')
   return out
end

function CELL.teardown()
   if not fx then return { ok_n = 1, torn = 0 } end
   local out = { ok_n = 1, torn = 1, released = 0 }
   pcall(function() if fx.timer then fx.timer:destroy() end end)
   pcall(function() rawset(fx.Set, 'run', fx.set0); rawset(fx.Check, 'run', fx.check0) end)
   pcall(function() radiant.entities.destroy_entity(fx.grounds) end)
   for _, c in ipairs(fx.parked) do
      pcall(function() c:get_component('stonehearth:ai'):remove_custom_action(Hold); out.released = out.released + 1 end)
   end
   fx = nil
   return out
end

function CELL.drive(cmd, arg)
   local f = ({ setup = CELL.setup, check = CELL.check, state = CELL.state, result = CELL.result, teardown = CELL.teardown })[tostring(cmd)]
   assert(f, 'v1867_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 639b5692
