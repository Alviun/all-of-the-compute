--[[
   V327MATRIX (gate v327_matrix, default OFF; requires v327_fix=true; with v327_fix=false the same gate runs the
   V327CONTROL arm below instead):
   G-359's real legs with REAL hydrology water, REAL create_citizens and
   the REAL gated _spawn_monsters, deterministic origins.

   Arms:
     - driver creates two lakes (shallow depth 1, deep depth 4) with the
       same hydrology call village_setup uses;
     - end-to-end wiring: set_weather_override('stonehearth:weather:foggy')
       instantiates and starts the live Foggy controller (weather_service
       :127-136 switches immediately);
     - deterministic drive: the CLASS body (our gated replacement) is
       invoked directly with chosen origins via a minimal self --
       dry accepts, on-shallow and on-deep are denied BEFORE any entity
       creation;
     - world-add census: every spawned member must stand dry per
       hydrology (at and one below), zero water placements.
   Foggy Highlands runs the same stock script body (diff-verified 0
   lines), so the class-body drive covers both weathers.
]]

local V327M = {}
local Point3 = _radiant.csg.Point3
local Cube3 = _radiant.csg.Cube3
local Region3 = _radiant.csg.Region3

local _installed = false

local function _mklake(cx, cz, w, h, depth, water_height)
   local ground = radiant.terrain.get_point_on_terrain(Point3(cx, 0, cz))
   local min = Point3(cx, ground.y - depth, cz)
   local max = Point3(cx + w, ground.y, cz + h)
   radiant.terrain.subtract_cube(Cube3(min, max))
   stonehearth.hydrology:create_water_body_with_region(Region3(Cube3(min, max)), water_height)
   return ground
end

local function _wet(pt)
   if pt == nil then return true end
   return stonehearth.hydrology:get_water_body_at(pt) ~= nil
      or stonehearth.hydrology:get_water_body_at(pt - Point3(0, 1, 0)) ~= nil
end

-- V327CONTROL (gate v327_matrix with v327_fix=false; CR-5's missing control): the stock _spawn_monsters (no gate
-- installed) driven at the centre of a 24x24 deep lake, more than find_placement_point's range 10 from every shore,
-- until a group has members (bounded); the defect is observable when at least one member stands in water.
local function _run_control(log)
   local deep_g = _mklake(-52, -32, 24, 24, 4, 4)
   local on_deep = Point3(-40, deep_g.y, -20)
   local Foggy = radiant.mods.require('stonehearth.data.weather.foggy.foggy')
   assert(type(Foggy) == 'table' and type(Foggy._spawn_monsters) == 'function', 'FoggyWeather missing')
   assert(rawget(Foggy, '_sperf_v327') == nil, 'the gate is installed')
   local self_ = setmetatable({ _sv = { spawned_monsters = {} } }, { __index = Foggy })
   local members, drives, errs = 0, 0, 0
   while members == 0 and drives < 12 do
      drives = drives + 1
      if not pcall(function() self_:_spawn_monsters(on_deep) end) then errs = errs + 1 end
      members = 0
      for _, m in pairs(self_._sv.spawned_monsters) do
         if radiant.entities.exists(m) then members = members + 1 end
      end
   end
   local wet = 0
   for _, m in pairs(self_._sv.spawned_monsters) do
      if radiant.entities.exists(m) then
         if _wet(radiant.entities.get_world_location(m)) then wet = wet + 1 end
         pcall(radiant.entities.destroy_entity, m)
      end
   end
   log:always('V327CONTROL %s members=%d water_members=%d drives=%d errors=%d (stock places foggy groups in deep water)',
      wet > 0 and 'PASS' or 'FAIL', members, wet, drives, errs)
end

-- Save-arm/verify (G-412 READY-grind, Ottoman-batchen). ARM: persist a
-- live Foggy override into the save. VERIFY (after external save+load):
-- the override survived, the LOADED controller's spawned members stand
-- dry, and the gate still works on the loaded VM (wet deny / dry
-- accept through the live class body).
local function _install_savelegs(log)
   local mode = radiant.util.get_config('v327_saveleg', '')
   if mode == 'arm' then
      radiant.set_realtime_timer('sperf v327 savearm', 70000, function()
         local okA, errA = pcall(function()
            stonehearth.weather:set_weather_override('stonehearth:weather:foggy')
            local cur = stonehearth.weather._sv.current_weather_state
            log:always('V327SAVEARM %s uri=%s (Foggy-override persisterad infor save)',
               cur and 'OK' or 'FAIL', cur and cur:get_uri() or 'nil')
         end)
         if not okA then
            log:always('V327SAVEARM FAIL err=%s', tostring(errA))
         end
      end)
   elseif mode == 'verify' then
      radiant.set_realtime_timer('sperf v327 saveverify', 40000, function()
         local okV, errV = pcall(function()
            local fails = {}
            local cur = stonehearth.weather._sv.current_weather_state
            local uri = cur and cur:get_uri() or 'nil'
            if uri ~= 'stonehearth:weather:foggy' then
               fails[#fails + 1] = 'override overlevde inte laddningen (uri=' .. uri .. ')'
            end
            -- G-413: members live on the SAVED WEATHER STATE'S SCRIPT
            -- CONTROLLER (weather_state.lua:31,59 _sv.script_controller
            -- = the Foggy instance), not on WeatherState._sv. Water is
            -- probed with the real get_water_body_at on the point AND
            -- the block under it (the fogspawn seam's own API).
            local members, wet = 0, 0
            local sc = cur and cur._sv and cur._sv.script_controller
            local scv = sc and sc._sv
            local Point3v = _radiant.csg.Point3
            for _, m in pairs((scv and scv.spawned_monsters) or {}) do
               if radiant.entities.exists(m) then
                  members = members + 1
                  local loc = radiant.entities.get_world_grid_location(m)
                  local okW, w = pcall(function()
                     if not loc then return false end
                     return stonehearth.hydrology:get_water_body_at(loc) ~= nil
                        or stonehearth.hydrology:get_water_body_at(loc - Point3v.unit_y) ~= nil
                  end)
                  if not okW then
                     fails[#fails + 1] = 'vattenproben kastade (' .. tostring(w) .. ')'
                  elseif w then
                     wet = wet + 1
                  end
               end
            end
            if wet > 0 then
               fails[#fails + 1] = 'laddade medlemmar i vatten (' .. wet .. ')'
            end
            -- G-413 positiv restorecarrier: the arm world ran a full
            -- Foggy with real spawns -- a loaded controller with ZERO
            -- members is a failed restore, never a pass.
            if members == 0 then
               fails[#fails + 1] = 'positiv restorecarrier saknas (members=0)'
            end
            -- The gate must still bite on the LOADED VM.
            local V327 = require 'patches.v327_fogspawn'
            local c = V327.counters
            local Foggy = radiant.mods.require('stonehearth.data.weather.foggy.foggy')
            local self_ = setmetatable({ _sv = { spawned_monsters = {} } }, { __index = Foggy })
            local rej0, acc0 = c.final_water_rejected, c.final_accepted
            -- Deterministic origins from the arm world's known water:
            -- reuse the matrix probes if configured, else derive one
            -- wet point via hydrology census (fail-open when absent).
            local wetP, dryP = nil, nil
            pcall(function()
               for _, body in pairs(stonehearth.hydrology:get_water_bodies() or {}) do
                  local wloc = radiant.entities.get_world_grid_location(body)
                  if wloc then wetP = wloc break end
               end
            end)
            pcall(function()
               local Point3 = _radiant.csg.Point3
               dryP = radiant.terrain.get_point_on_terrain(Point3(20, 0, 20))
            end)
            if wetP then
               self_:_spawn_monsters({ x = wetP.x, z = wetP.z })
            end
            if dryP then
               self_:_spawn_monsters({ x = dryP.x, z = dryP.z })
            end
            local gate_ok = (not wetP or c.final_water_rejected > rej0)
               and (not dryP or c.final_accepted > acc0)
            if not gate_ok then
               fails[#fails + 1] = 'gaten bet inte pa laddade VM:en (rej+'
                  .. (c.final_water_rejected - rej0) .. ' acc+'
                  .. (c.final_accepted - acc0) .. ')'
            end
            for _, m in pairs(self_._sv.spawned_monsters) do
               pcall(radiant.entities.destroy_entity, m)
            end
            pcall(function() stonehearth.weather:set_weather_override(nil) end)
            log:always('V327SAVEVERIFY %s uri=%s members=%d wet=%d%s',
               #fails == 0 and 'PASS' or 'FAIL', uri, members, wet,
               #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
         end)
         if not okV then
            log:always('V327SAVEVERIFY FAIL err=%s', tostring(errV))
         end
      end)
   end
end

function V327M.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v327m'))
   -- Save legs run under their own gate (Ottoman arm/verify pair) and
   -- require only the fix.
   if radiant.util.get_config('v327_saveleg', '') ~= ''
      and radiant.util.get_config('v327_fix', true) == true then
      _install_savelegs(log)
   end
   if radiant.util.get_config('v327_matrix', false) ~= true then
      return
   end
   if radiant.util.get_config('v327_fix', true) ~= true then
      log:always('V327MATRIX SKIPPED (v327_fix ar av)')
      radiant.set_realtime_timer('sperf v327 control', 90000, function()
         local okC, errC = pcall(_run_control, log)
         if not okC then log:always('V327CONTROL FAIL err=%s', tostring(errC)) end
      end)
      return
   end
   local V327 = require 'patches.v327_fogspawn'

   radiant.set_realtime_timer('sperf v327 matrix', 90000, function()
      local fails = {}
      local function check(cond, name)
         if not cond then fails[#fails + 1] = name end
      end
      local ok, err = pcall(function()
         local c = V327.counters

         -- Geometry lesson from run 1: find_placement_point spirals up
         -- to range 10, so a lake smaller than ~21x21 lets a wet origin
         -- find a DRY final on the shore (which the gate then correctly
         -- accepts). Lakes are now 24x24 with the wet origins at lake
         -- CENTER (>10 from every shore), so the final candidate is
         -- provably wet.
         local dry_g = radiant.terrain.get_point_on_terrain(Point3(-20, 0, 30))
         local shallow_g = _mklake(18, 26, 24, 24, 1, 1)
         local deep_g = _mklake(-52, -32, 24, 24, 4, 4)
         local dry = Point3(-20, dry_g.y, 30)
         local on_shallow = Point3(30, shallow_g.y, 38)
         local on_deep = Point3(-40, deep_g.y, -20)

         -- End-to-end wiring arm: the REAL weather switch runs the live
         -- controller through the gated body (counters move; group
         -- outcomes there are world-dependent and not asserted).
         local gated0 = c.groups_gated
         pcall(function()
            stonehearth.weather:set_weather_override('stonehearth:weather:foggy')
         end)

         -- Deterministic arm: drive the gated class body directly.
         local Foggy = radiant.mods.require('stonehearth.data.weather.foggy.foggy')
         assert(type(Foggy) == 'table' and type(Foggy._spawn_monsters) == 'function',
            'FoggyWeather saknas')
         local self_ = setmetatable({ _sv = { spawned_monsters = {} } }, { __index = Foggy })

         local rej0 = c.final_water_rejected
         local acc0 = c.final_accepted
         self_:_spawn_monsters(on_shallow)   -- shallow center: deny
         self_:_spawn_monsters(on_deep)      -- deep center: deny
         check(c.final_water_rejected == rej0 + 2, 'tva vata nekade')

         -- Dry accepts: loop until the min=0/max=1 member rolls have
         -- produced a NON-TRIVIAL census (>=2 live members), cap 12.
         local members = 0
         local dry_calls = 0
         while members < 2 and dry_calls < 12 do
            self_:_spawn_monsters(dry)
            dry_calls = dry_calls + 1
            members = 0
            for _, m in pairs(self_._sv.spawned_monsters) do
               if radiant.entities.exists(m) then members = members + 1 end
            end
         end
         check(c.final_accepted == acc0 + dry_calls, 'alla torra accepterade')
         check(members >= 2, 'census icke-trivial (>=2 medlemmar)')

         -- World-add census: every spawned member stands dry.
         local water_at_spawn = 0
         for _, m in pairs(self_._sv.spawned_monsters) do
            if radiant.entities.exists(m) then
               local loc = radiant.entities.get_world_location(m)
               if _wet(loc) then water_at_spawn = water_at_spawn + 1 end
            end
         end
         check(water_at_spawn == 0, 'noll vattenpunkter i world-add')

         -- URI digest (corrected in G-413, non-vacuous): Foggy's members come
         -- from the undead population's zombie/skeleton roles
         -- (foggy.lua:10-23 from_population) -- the allowed set is the
         -- union of those roles' entity uris from the SAME json the
         -- population service reads, and an empty set FAILS the arm.
         local allowed = {}
         pcall(function()
            local pop = radiant.resources.load_json('stonehearth:kingdoms:undead')
            for _, role in pairs({ 'zombie', 'skeleton' }) do
               local r = pop and pop.roles and pop.roles[role]
               for _, gender in pairs({ 'male', 'female' }) do
                  local g = r and r[gender]
                  for _, u in ipairs((g and g.uri) or {}) do
                     allowed[u] = true
                  end
               end
            end
         end)
         if next(allowed) == nil then
            check(false, 'uridigest: tillatna mangden ar TOM (kalla driftad) -- armen far inte vara vakuos')
         else
            local foreign_uris = 0
            for _, m in pairs(self_._sv.spawned_monsters) do
               if radiant.entities.exists(m) then
                  if not allowed[m:get_uri()] then
                     foreign_uris = foreign_uris + 1
                  end
               end
            end
            check(foreign_uris == 0, 'uridigest: frammande medlems-uri (' .. foreign_uris .. ')')
         end

         -- All-dry stock/fix-paritet (G-413): the SAVED stock body on a
         -- dry origin spawns exactly like the gated body accepts, and
         -- the gate's counters never move during the stock drive.
         local stock_spawn = rawget(Foggy, '_sperf_v327_old_spawn')
         if type(stock_spawn) == 'function' then
            local g0s, a0s, r0s = c.groups_gated, c.final_accepted, c.final_water_rejected
            -- G-801: stock's member specs roll min=0/max=1 per group, so a
            -- single drive spawns nothing half the time and proves no
            -- parity. Drive the SAVED stock body until it actually spawns
            -- (bounded), then compare the placed points against the gate's
            -- own dry verdict: every stock-placed member must stand on a
            -- point the gate classifies dry -- identical acceptance.
            local self_s = setmetatable({ _sv = { spawned_monsters = {} } }, { __index = Foggy })
            local stock_members, stock_drives, stock_err = 0, 0, 0
            local gate_dry, gate_other = 0, 0
            while stock_members == 0 and stock_drives < 8 do
               stock_drives = stock_drives + 1
               local okD = pcall(function() stock_spawn(self_s, dry) end)
               if not okD then stock_err = stock_err + 1 end
               for _, m in pairs(self_s._sv.spawned_monsters) do
                  if radiant.entities.exists(m) then
                     stock_members = stock_members + 1
                     local okP, loc = pcall(radiant.entities.get_world_grid_location, m)
                     local okS, _, state = pcall(V327._final_gate, okP and loc or dry, 0)
                     if okS and state == 'dry' then gate_dry = gate_dry + 1 else gate_other = gate_other + 1 end
                  end
               end
            end
            check(c.groups_gated == g0s and c.final_accepted == a0s
               and c.final_water_rejected == r0s,
               'alldry-paritet: gaten helt orord under stockdrive')
            check(stock_members > 0,
               'alldry-paritet: stock spawnade minst en medlem inom ' .. stock_drives .. ' drives')
            check(stock_members > 0 and gate_other == 0,
               'alldry-paritet: varje stockplacerad medlem star pa en punkt gaten klassar torr (' .. gate_dry .. '/' .. stock_members .. ')')
            for _, m in pairs(self_s._sv.spawned_monsters) do
               pcall(radiant.entities.destroy_entity, m)
            end
            log:always('V327ALLDRY %s stock_members=%d stock_drives=%d stock_err=%d gate_dry=%d gate_other=%d (stock och gated accepterar torrt lika; gaten orord)',
               (stock_members > 0 and gate_other == 0) and 'PASS' or 'FAIL',
               stock_members, stock_drives, stock_err, gate_dry, gate_other)
         end

         -- Clean up driver spawns and restore natural weather.
         for _, m in pairs(self_._sv.spawned_monsters) do
            pcall(radiant.entities.destroy_entity, m)
         end
         pcall(function() stonehearth.weather:set_weather_override(nil) end)

         -- Leave/weather-teardown (G-412): after the override is
         -- cleared the gate must go quiet -- counters frozen over a
         -- 15 s hold proves no lingering gating state.
         local g_hold = c.groups_gated
         radiant.set_realtime_timer('sperf v327 teardown-hold', 15000, function()
            local quiet = (c.groups_gated == g_hold)
            log:always('V327TEARDOWN %s groups_gated_hold=%s (leave -> gaten tyst)',
               quiet and 'PASS' or 'FAIL', tostring(quiet))
         end)

         log:always('V327MATRIX %s accepted=%d rejected=%d members=%d water_at_spawn=%d groups_gated_delta=%d%s',
            #fails == 0 and 'PASS' or 'FAIL',
            c.final_accepted - acc0, c.final_water_rejected - rej0,
            members, water_at_spawn, c.groups_gated - gated0,
            #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
      end)
      if not ok then
         log:always('V327MATRIX FAIL err=%s', tostring(err))
      end
   end)
end

return V327M
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file e82e066d
