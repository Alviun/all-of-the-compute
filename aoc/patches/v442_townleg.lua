--[[
   V442TOWNLEG (gate v442_town_leg, default OFF -- G-678 p3, DISPOSABLE
   world only). Smallest real Town-destroy/recreate leg through the
   supported service surface (town_service.lua: remove_town/add_town).
   Proves after recreation: no stale sentinel/requestmap state, no
   inventory-material alarms, no stuck-material buildings, the v442
   class wrap intact, sentinel skipped with zero material checks and a
   real material delegating unchanged on the NEW town.
]]

local V442TownLeg = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v442town'))
local _installed = false

function V442TownLeg.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v442_town_leg', false) ~= true then
      return
   end
   radiant.events.listen_once(radiant, 'aoc:benchmark:world_ready', function()
    radiant.on_game_loop_once('v442 town leg deferred', function()
      local pass, fail = 0, 0
      local function ok(name, cond, detail)
         if cond then pass = pass + 1; log:always('V442TOWN %s PASS', name)
         else fail = fail + 1; log:always('V442TOWN %s FAIL %s', name, tostring(detail or '')) end
      end
      local okRun, errRun = pcall(function()
         -- Disposable-world guard (v421_world_arm form).
         assert(radiant.util.get_config('benchmark', false) == true, 'endast benchmarkvarld')
         local V442 = require 'patches.v442_nomaterial'
         local Town = radiant.mods.require('stonehearth.services.server.town.town')
         assert(rawget(Town, '_sperf_v442') ~= nil, 'v442_fix ej installerad')
         local c = V442.counters
         local SENT = stonehearth.constants.construction.NO_MATERIAL

         local old_town = stonehearth.town:get_town('player_1')
         assert(old_town, 'player_1-town saknas')

         -- Supported recreation surface.
         stonehearth.town:remove_town('player_1')
         stonehearth.town:add_town('player_1')
         local t2 = stonehearth.town:get_town('player_1')
         ok('leg1_ny_town', t2 ~= nil and not rawequal(t2, old_town), 'samma instans')

         -- Leg 2: zero residue in the fresh town's request/alarm/stuck
         -- state -- especially no sentinel anywhere.
         local function count3d(map)
            local n, sent = 0, 0
            for mode, mats in pairs(map or {}) do
               for mat, ents in pairs(mats) do
                  for _ in pairs(ents) do n = n + 1 end
                  if mat == SENT then sent = sent + 1 end
               end
            end
            return n, sent
         end
         local reqN, reqSent = count3d(t2._build_task_requests)
         local alarms = 0
         for _ in pairs(t2._inventory_material_alarms or {}) do alarms = alarms + 1 end
         local stuck = 0
         for _ in pairs(t2._buildings_with_stuck_materials or {}) do stuck = stuck + 1 end
         ok('leg2_noll_residue', reqN == 0 and reqSent == 0 and alarms == 0 and stuck == 0,
            'req=' .. reqN .. ' sent=' .. reqSent .. ' alarm=' .. alarms .. ' stuck=' .. stuck)

         -- Leg 3: the class wrap survives recreation; sentinel skips
         -- with zero material checks on the NEW town instance.
         local b3 = { calls = c.calls, skips = c.sentinel_skips }
         local r_sent = t2:_check_inventory_has_building_material(SENT)
         ok('leg3_sentinel_skip_ny_town',
            (c.sentinel_skips - b3.skips) == 1 and not r_sent,
            'skips=+' .. (c.sentinel_skips - b3.skips) .. ' r=' .. tostring(r_sent))

         -- Leg 4: a real material delegates unchanged -- the wrapped
         -- call is COUNTED but not skipped (stock's return value is
         -- whatever stock returns; its type is not part of the
         -- contract and nil is a valid stock answer).
         local b4 = { calls = c.calls, skips = c.sentinel_skips }
         t2:_check_inventory_has_building_material('wood resource')
         ok('leg4_verklig_delegering',
            (c.calls - b4.calls) == 1 and (c.sentinel_skips - b4.skips) == 0,
            'calls=+' .. (c.calls - b4.calls) .. ' skips=+' .. (c.sentinel_skips - b4.skips))
      end)
      if not okRun then
         fail = fail + 1
         log:always('V442TOWN korfel=%s', tostring(errRun))
      end
      log:always('V442TOWN FINAL pass=%d fail=%d', pass, fail)
    end)
   end)
end

return V442TownLeg
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file f38f6211
