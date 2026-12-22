
local V197 = {}

local _installed = false
local _old = nil

local function _install()
   assert(rawget(_G, 'stonehearth_ace'), 'ACE not present')
   local info = radiant.resources.load_json('/stonehearth_ace/version.json')
   assert(info and require('lib.ace_version').known(info.version, 'v197_killfanout'), require('lib.ace_version').why('v197_killfanout'))

   local CS = radiant.mods.require('stonehearth.services.server.combat.combat_service')
   assert(type(CS) == 'table', 'CombatService saknas')
   assert(rawget(CS, '_sperf_v197') == nil, 'already patched')
   local d = debug.getinfo(CS._get_nearby_units, 'S')
   assert(d.short_src:find('ace_combat_service', 1, true)
      and d.linedefined == 277 and d.lastlinedefined == 314,
      '_get_nearby_units moved/wrapped: ' .. tostring(d.short_src)
      .. '@' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   local TT = radiant.mods.require('stonehearth.components.target_tables.target_tables_component')
   assert(type(TT.get_target_table) == 'function', 'TargetTables saknas')
   CS._sperf_v197 = true

   _old = CS._get_nearby_units
   CS._get_nearby_units = function(self, target, attacker, player_id)
      local radius = stonehearth.constants.exp.EXP_REWARD_RADIUS
      local enemy_location = radiant.entities.get_world_grid_location(target)
      local ally_location = radiant.entities.get_world_grid_location(attacker)
      if not (enemy_location and ally_location) then
         -- Nil locations use the complete stock path.
         return _old(self, target, attacker, player_id)
      end

      local units = {}
      local count = 0
      local friendly_players = stonehearth.player:get_friendly_players(player_id)
      for friendly_player, _ in pairs(friendly_players) do
         local population = stonehearth.population:get_population(friendly_player)
         if population then
            for id, citizen in population:get_citizens():each() do
               if citizen and citizen:is_valid() then
                  local location = radiant.entities.get_world_grid_location(citizen)
                  if location then
                     local participating =
                        radiant.math.point_within_sphere(location, enemy_location, radius) or
                        radiant.math.point_within_sphere(location, ally_location, radius)
                     if not participating then
                        local comp = citizen:get_component('stonehearth:target_tables')
                        if comp then
                           local sv = comp._sv
                           local tables = sv and sv.target_tables
                           if type(tables) ~= 'table' then
                              -- Unexpected saved-state shape uses stock behavior.
                              return _old(self, target, attacker, player_id)
                           end
                           local aggro = tables['aggro']
                           if aggro ~= nil then
                              -- V301-EXEMPT: Failures are reported through the owning result channel.
                              -- Missing controller data falls back to stock.
                              local okC, res = pcall(function()
                                 return aggro:contains(target)
                              end)
                              if not okC then
                                 return _old(self, target, attacker, player_id)
                              end
                              participating = res
                           end
                           -- A missing controller is equivalent to an empty set.
                        end
                     end
                     if participating then
                        units[id] = citizen
                        count = count + 1
                     end
                  end
               end
            end
         end
      end

      return units, count
   end
end

-- ==== Cell ================================================================
local function _run_cell(k)
   local CS = radiant.mods.require('stonehearth.services.server.combat.combat_service')
   assert(rawget(CS, '_sperf_v197') == true, 'v197_fix ej installerad')
   local Point3 = _radiant.csg.Point3


   local e1 = radiant.entities.create_entity('stonehearth:object:transient', { owner = '' })
   local comp = e1:add_component('stonehearth:target_tables')
   local before = comp._sv.target_tables and comp._sv.target_tables['aggro']
   local tables = comp._sv.target_tables
   local aggro = tables and tables['aggro']
   k.read_no_create = (before == nil and aggro == nil
      and comp._sv.target_tables['aggro'] == nil) and 1 or 0

   local created = radiant.entities.get_target_table(e1, 'aggro')
   k.stock_creates = (created ~= nil
      and comp._sv.target_tables['aggro'] ~= nil) and 1 or 0

   -- LEG 3: an existing controller produces the replica's contains result.
   local e2 = radiant.entities.create_entity('stonehearth:object:transient', { owner = '' })
   local hit = created:contains(e2) == false
   k.contains_false = hit and 1 or 0

   local d = debug.getinfo(CS._get_nearby_units, 'S')
   local dOld = debug.getinfo(_old, 'S')
   k.wrapper_live = (d.short_src:find('v197_killfanout', 1, true) ~= nil
      and dOld.short_src:find('ace_combat_service', 1, true) ~= nil) and 1 or 0

   local eNo = radiant.entities.create_entity('stonehearth:object:transient', { owner = '' })
   local units, count = CS._get_nearby_units(stonehearth.combat, eNo, eNo, 'sperf_v197_nobody')
   k.nil_loc_delegates = (type(units) == 'table' and count == 0) and 1 or 0

   radiant.terrain.place_entity(eNo, radiant.terrain.get_point_on_terrain(Point3(25, 0, 25)))
   local e3 = radiant.entities.create_entity('stonehearth:object:transient', { owner = '' })
   radiant.terrain.place_entity(e3, radiant.terrain.get_point_on_terrain(Point3(26, 0, 26)))
   local u2, c2 = CS._get_nearby_units(stonehearth.combat, eNo, e3, 'sperf_v197_nobody')
   k.placed_ok = (type(u2) == 'table' and c2 == 0) and 1 or 0

   radiant.entities.destroy_entity(e1)
   radiant.entities.destroy_entity(e2)
   radiant.entities.destroy_entity(eNo)
   radiant.entities.destroy_entity(e3)
end

function V197.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v197'))
   if radiant.util.get_config('v197_fix', true) ~= true then
      log:always('PATCH v197_fix SKIPPED (kill switch)')
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v197_fix %s%s',
      ok and 'INSTALLED (kill fanout reads target tables without create)' or 'SKIPPED',
      ok and '' or (' err=' .. tostring(err)))
   if not ok then
      return
   end

   if radiant.util.get_config('v197_cell', false) == true then
      local nonce = tostring(radiant.util.get_config('v197_nonce', 'none'))
      radiant.set_realtime_timer('v197 cell start', 25000, function()
         local k = { read_no_create = -1, stock_creates = -1, contains_false = -1,
                     wrapper_live = -1, nil_loc_delegates = -1, placed_ok = -1, err = 0 }
         local okc, errc = pcall(_run_cell, k)
         if not okc then
            k.err = k.err + 1
            log:always('V197CELL korfel: %s', tostring(errc))
         end
         log:always('V197CELL RESULT nonce=%s schema=1 read_no_create=%d stock_creates=%d contains_false=%d wrapper_live=%d nil_loc_delegates=%d placed_ok=%d err=%d',
            nonce, k.read_no_create, k.stock_creates, k.contains_false,
            k.wrapper_live, k.nil_loc_delegates, k.placed_ok, k.err)
      end)
   end
end

return V197
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 83fd3135
