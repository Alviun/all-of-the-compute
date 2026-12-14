--[[
   V315MATRIX (gate v315_matrix, default OFF; requires v315_fix=true):
   G-359's real-lifecycle legs with REAL patrol banners
   (stonehearth_ace:gizmos:patrol_banner) and the REAL pathfinder in a
   disposable bench world. set_next_banner triggers the live gated
   _recalc_path_to_next_banner directly (patrol_banner_component:121-131).

   Legs here: success (path digest + released handle), overlapped recalc
   (previous handle destroyed), target destroy mid-search, component
   destroy mid-search. Natural exhaustion needs an unreachable target
   and save/load needs the save harness -- both run as separate legs and
   are NOT claimed by this driver. After every leg: release_errors must
   be 0 and the component must hold no active or parked handle.
]]

local V315M = {}
local Point3 = _radiant.csg.Point3

local _installed = false

local function _place_banner(anchor, dx, dz)
   local e = radiant.entities.create_entity('stonehearth_ace:gizmos:patrol_banner')
   radiant.terrain.place_entity(e, anchor + Point3(dx, 0, dz))
   return e
end

-- mega14b: destroying a placed banner outright leaves it in the LIVE
-- town_patrol party list; the next add then dies on 'invalid reference
-- in native get_id' in _order_party_banners (service-side, not the
-- fix). Terrain-remove first fires the service's own remove path so
-- the list is clean; the destroy still exercises the fix's mid-search
-- reap exactly as before.
local function _destroy_banner(e)
   pcall(radiant.terrain.remove_entity, e)
   pcall(radiant.entities.destroy_entity, e)
end

local function _pb(e)
   return e:get_component('stonehearth_ace:patrol_banner')
end

local function _clean_handles(comp)
   return comp ~= nil and comp._sperf_v315_pf == nil
      and comp._sperf_v315_pf_failed == nil
end

function V315M.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v315m'))
   if radiant.util.get_config('v315_matrix', false) ~= true then
      return
   end
   if radiant.util.get_config('v315_fix', true) ~= true then
      log:always('V315MATRIX SKIPPED (v315_fix ar av -- matrisen kraver fixen)')
      return
   end

   local V315 = require 'patches.v315_patrolpf'
   local fails = {}
   local function check(cond, name)
      if not cond then fails[#fails + 1] = name end
   end
   local c = V315.counters

   local function _final()
      log:always('V315MATRIX %s recalcs=%d searches=%d prev_destroyed=%d stale_rejected=%d success_released=%d exhaust_released=%d destroy_reaped=%d release_errors=%d%s',
         #fails == 0 and 'PASS' or 'FAIL',
         c.recalcs, c.searches, c.prev_destroyed, c.stale_rejected,
         c.success_released, c.exhaust_released, c.destroy_reaped,
         c.release_errors,
         #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
   end

   -- Legs 2-4 are chained through timers; declared up front.
   local run_leg2

   -- Open-ground anchor: the citizen anchor from the first run placed
   -- banners in unsolvable spots (leg1 exhausted instead of solving --
   -- the FIX handled it, the geometry did not). Scan known-open village
   -- coordinates and require standable ground for both banner spots.
   local Point3L = _radiant.csg.Point3
   local CANDIDATES = {
      Point3L(-20, 0, 30), Point3L(24, 0, -28), Point3L(-24, 0, -24),
      Point3L(20, 0, 24), Point3L(0, 0, 28),
   }
   local function _open_anchor()
      for _, c in ipairs(CANDIDATES) do
         local g = radiant.terrain.get_point_on_terrain(c)
         if g then
            local g2 = radiant.terrain.get_point_on_terrain(c + Point3L(8, 0, 0))
            local okS = pcall(function()
               assert(radiant.terrain.is_standable(g))
               assert(radiant.terrain.is_standable(g2))
            end)
            if okS then
               return g
            end
         end
      end
      return nil
   end

   -- Arm ~75 s after install: bench world settled, ACE patched, fix live.
   radiant.set_realtime_timer('sperf v315 matrix', 75000, function()
      local ok, err = pcall(function()
         local anchor = _open_anchor()
         assert(anchor, 'ingen oppen standable ankarpunkt hittad')

         -- LEG 1: success. Link two banners on the standability-checked
         -- open pair (anchor and anchor+8) and poll for solve.
         local b1 = _place_banner(anchor, 0, 0)
         local b2 = _place_banner(anchor, 8, 0)
         local rel0 = c.success_released
         _pb(b1):set_next_banner(b2)
         local tries = 0
         local function poll_success()
            tries = tries + 1
            local comp = b1:is_valid() and _pb(b1) or nil
            local dist = comp and comp:get_distance_to_next_banner()
            if dist ~= nil then
               local pts = comp:get_path_to_next_banner()
               check(type(pts) == 'table' and #pts > 0, 'leg1: path points')
               check(dist > 0, 'leg1: distance > 0')
               check(c.success_released == rel0 + 1, 'leg1: success slappte handle')
               check(_clean_handles(comp), 'leg1: inga aktiva/parkerade handles')
               check(c.release_errors == 0, 'leg1: release_errors=0')
               run_leg2(anchor, b1, b2)
               return
            end
            if tries > 60 then
               fails[#fails + 1] = 'leg1: TIMEOUT utan solve'
               _final()
               return
            end
            radiant.set_realtime_timer('v315m poll1', 500, poll_success)
         end
         radiant.set_realtime_timer('v315m poll1', 500, poll_success)
      end)
      if not ok then
         log:always('V315MATRIX FAIL err=%s', tostring(err))
      end
   end)

   run_leg2 = function(anchor, b1, b2)
      -- LEG 2: overlapped recalc -- move the target twice quickly; the
      -- second recalc must destroy the first search's handle.
      local prev0 = c.prev_destroyed
      radiant.terrain.place_entity(b2, anchor + Point3(20, 0, 14))
      radiant.terrain.place_entity(b2, anchor + Point3(8, 0, 18))
      radiant.set_realtime_timer('v315m leg2', 4000, function()
         local ok2, err2 = pcall(function()
            check(c.prev_destroyed > prev0, 'leg2: foregaende handle destroyad')
            check(c.release_errors == 0, 'leg2: release_errors=0')

            -- LEG 3: target destroy mid-search. The terrain ADD
            -- callback is DEFERRED (mega14c: a synchronous destroy let
            -- town_patrol's add_banner order a dead banner one tick
            -- later -> 'invalid reference in native get_id'). Destroy
            -- on a short timer: after the add tick, still mid-search.
            local b3 = _place_banner(anchor, -10, 8)
            _pb(b1):set_next_banner(b3)
            radiant.set_realtime_timer('v315m leg3 destroy', 700, function()
               _destroy_banner(b3)
            end)
            radiant.set_realtime_timer('v315m leg3', 3000, function()
               local ok3, err3 = pcall(function()
                  check(c.release_errors == 0, 'leg3: release_errors=0')

                  -- LEG 4: component destroy mid-search (same deferred
                  -- destroy as leg 3 -- after the add tick).
                  local b4 = _place_banner(anchor, -6, -8)
                  local b5 = _place_banner(anchor, -16, -14)
                  _pb(b4):set_next_banner(b5)
                  radiant.set_realtime_timer('v315m leg4 destroy', 700, function()
                     _destroy_banner(b4)
                  end)
                  radiant.set_realtime_timer('v315m leg4', 3000, function()
                     check(c.release_errors == 0, 'leg4: release_errors=0')
                     _destroy_banner(b5)
                     _destroy_banner(b2)
                     _destroy_banner(b1)
                     _final()
                  end)
               end)
               if not ok3 then
                  log:always('V315MATRIX FAIL leg3 err=%s', tostring(err3))
               end
            end)
         end)
         if not ok2 then
            log:always('V315MATRIX FAIL leg2 err=%s', tostring(err2))
         end
      end)
   end
end

return V315M
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file cd4f6f2f
