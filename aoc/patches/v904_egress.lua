--[[
   V-904 Build2 completion keeps the way down until the builders are down (gate v904_fix, default on after its fix/control
   cells; kill switch mods.aoc.v904_fix=false; SP only via lib.mp_gate; no data override).

   Defect (building_completion_job.lua:31-57, 90-127, 129-171; Codex G-1246, research/build2_access_and_scheduling_20261030
   .json). At completion the job sends only the citizens that stand in the inflated building bounds AND are connected at
   that moment to the root point; after at most 30 s real time _start_unveil removes every ladder and every scaffolding
   piece, ten of each per 100 ms, without asking who still stands on them. A builder still on a roof, a wall top, an
   upper floor or scaffolding loses its way down (2026-10-30 build world, batch ace_asc_t1_a: Devona Nonac shut in two
   blocks up in the tiny cottage from the hour it completed to the end of the leg).

   Fix. R-755 (patches/v755_unveil.lua) owns the job's single 100 ms support interval; before each removal pass it asks
   V904.hold(job). While a citizen of the job's player stands inside the building bounds inflated by 2 and two or more
   blocks above the terrain under it, the pass waits and that citizen gets the stock congregate task to the job's root
   point (the same task group, task and AI pack as _start_run_to_root_activity, injected through the job's own
   _injected_ai table so the stock finish releases it). The supports go as soon as nobody is up, or after HOLD_S real
   seconds whatever happens (then exactly as stock), so a completion can never hang. Nothing is teleported; no path,
   item or timer is added outside the job's own interval.
]]

local MPGate = require 'lib.mp_gate'
local Point3 = _radiant.csg.Point3

local V904 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v904'))
local _active = false
local _installed = false
local _c = { checks = 0, holds = 0, tasked = 0, released_clear = 0, released_cap = 0, err = 0, delivered = 0, mp = 0 }
V904.counters = _c
V904._cell_active = false
V904.HOLD_S = 60
V904.UP = 2
local BUILDING = 'stonehearth:build2:building'
local _state = setmetatable({}, { __mode = 'k' })   -- job -> { t0, released, tasked = { [citizen id] = true } } (scalars only)

-- the citizens of the job's player that stand inside the inflated bounds, UP or more blocks above the terrain below them
function V904.citizens_up(job)
   local building = job._building_entity
   if not (building and building:is_valid()) then return {} end
   local bounds = building:get(BUILDING):get_bounds():inflated(Point3(2, 2, 2))
   local town = stonehearth.town:get_town(radiant.entities.get_player_id(building))
   local up = {}
   if not town then return up end
   for _, c in town:get_citizens():each() do
      local pos = c and c:is_valid() and radiant.entities.get_world_grid_location(c)
      if pos and bounds:contains(pos) then
         local ground = radiant.terrain.get_point_on_terrain(Point3(pos.x, 0, pos.z))
         if ground and pos.y - ground.y >= V904.UP then up[#up + 1] = c end
      end
   end
   return up
end

local function _receipt(n)
   if V904._cell_active or _c.delivered ~= 0 then return end
   _c.delivered = 1
   pcall(function()
      log:always('V904 DELIVERED #1 a completed building kept its ladders and scaffolding until %d builder(s) still up on it had come down', n)
   end)
end

local function _send_down(job, citizen)
   local id = citizen:get_id()
   if not job._injected_ai[id] then
      job._injected_ai[id] = stonehearth.ai:inject_ai(citizen, { ai_packs = { 'stonehearth:ai_pack:celebration' } })
   end
   local tg = citizen:get('stonehearth:ai'):get_task_group('stonehearth:task_groups:solo:building_celebration')
   tg:create_task('stonehearth:celebrate:congregate', { location = job._root_point }):once():start()
end

-- true while the job's support removal must wait (called by R-755's 100 ms interval before each pass)
function V904.hold(job)
   if not _active then return false end
   if MPGate.latched() then _c.mp = _c.mp + 1; return false end
   local st = _state[job]
   if st and st.released then return false end
   local ok, res = pcall(function()
      if not st then
         st = { t0 = radiant.get_realtime(), tasked = {}, sent = 0 }
         _state[job] = st
      end
      _c.checks = _c.checks + 1
      if radiant.get_realtime() - st.t0 >= V904.HOLD_S then
         st.released = true
         _c.released_cap = _c.released_cap + 1
         return false
      end
      local up = V904.citizens_up(job)
      if #up == 0 then
         st.released = true
         _c.released_clear = _c.released_clear + 1
         if st.sent > 0 then _receipt(st.sent) end
         return false
      end
      for _, c in ipairs(up) do
         local id = c:get_id()
         if not st.tasked[id] then
            st.tasked[id] = true
            st.sent = st.sent + 1
            _c.tasked = _c.tasked + 1
            _send_down(job, c)
         end
      end
      _c.holds = _c.holds + 1
      return true
   end)
   if not ok then
      -- a fault never holds the supports: stock removal goes on
      _c.err = _c.err + 1
      if st then st.released = true end
      return false
   end
   return res
end

function V904.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v904_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v904_fix', true) == false then
      log:always('PATCH v904_fix SKIPPED (kill switch mods.aoc.v904_fix=false)')
      return
   end
   _active = true
   pcall(function() require('lib.perf_counters').register('v904', _c) end)
   log:always('PATCH v904_fix INSTALLED (a completed building keeps its ladders and scaffolding until nobody stands %d+ blocks up on it, at most %d s; via R-755; MP keeps stock)',
      V904.UP, V904.HOLD_S)
end

V904._set_active = function(on) _active = on == true end
V904.is_active = function() return _active end   -- V-934 starts the unveil at once only while this hold protects it

return V904
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file bfdda168
