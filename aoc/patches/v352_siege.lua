--[[
   V-352 siege fixture (gate v352_siege, default OFF; micro-world only).
   Drives the aggro-observer census through a scripted
   peace -> siege -> peace cycle plus a second server player identity so
   the per-phase handle/churn numbers the V-352 contract asks for
   (create/destroy rate, recipients, wall in peace AND siege) come from
   one unattended boot. Consumes the existing v352_census ground-truth
   counters; this file only creates load, never measures.

   Phases (realtime from install):
   T+120s  PEACE marker (census baseline window closes)
   T+150s  add npc population 'aoc_siege_npc' + spawn ring of zombies
   T+330s  SIEGE marker, then destroy all spawned entities
   T+360s  PEACE2 marker (teardown/retirement window)
   All spawned entities are owned by this fixture and destroyed
   idempotently; micro-world saves are disposable by design.
]]

local V352SIEGE = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v352'))
local _installed = false
local _spawned = {}

local Point3 = _radiant.csg.Point3

local ZOMBIE = 'stonehearth:monsters:undead:zombie'
local KINGDOM = 'stonehearth:kingdoms:undead'
local NPC_ID = 'aoc_siege_npc'
local COUNT = 8
local RADIUS = 30

local function _town_center()
   local town = stonehearth.town:get_town('player_1')
   local banner = town and town:get_banner()
   return banner and radiant.entities.get_world_grid_location(banner)
end

local function _spawn()
   local pop = stonehearth.population:get_population(NPC_ID)
   if not pop then
      pop = stonehearth.population:add_population(NPC_ID, KINGDOM, true)
   end
   local center = _town_center()
   if not center then
      log:always('V352SIEGE SKIPPED (ingen banner)')
      return
   end
   local spawned = 0
   for i = 1, COUNT do
      local ok, err = pcall(function()
         local angle = (i / COUNT) * 2 * math.pi
         local x = center.x + math.floor(RADIUS * math.cos(angle) + 0.5)
         local z = center.z + math.floor(RADIUS * math.sin(angle) + 0.5)
         local ent = radiant.entities.create_entity(ZOMBIE,
            { owner = NPC_ID })
         local location = radiant.terrain.get_point_on_terrain(
            Point3(x, center.y, z))
         radiant.terrain.place_entity(ent, location)
         table.insert(_spawned, ent)
         spawned = spawned + 1
      end)
      if not ok then
         log:always('V352SIEGE spawnfel: %s', tostring(err))
      end
   end
   log:always('V352SIEGE SIEGE START spawned=%d/%d', spawned, COUNT)
end

local function _teardown()
   local torn = 0
   for _, ent in ipairs(_spawned) do
      local ok = pcall(function()
         if ent and ent:is_valid() then
            radiant.entities.destroy_entity(ent)
            torn = torn + 1
         end
      end)
      if not ok then
         log:always('V352SIEGE teardownfel pa en entity')
      end
   end
   _spawned = {}
   log:always('V352SIEGE SIEGE END torn=%d', torn)
end

function V352SIEGE.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v352_siege', false) ~= true then
      return
   end
   log:always('PATCH v352_siege INSTALLED (v2: two-wave peace/siege driver)')
   -- v2 (G-503 p5): TWO siege waves so return-to-baseline is proven
   -- twice against the same peace floor. Timeline (realtime):
   --   120s PEACE1 END | 150s wave1 spawn | 330s wave1 end+teardown
   --   360s PEACE2 MARK | 480s wave2 spawn | 660s wave2 end+teardown
   --   690s PEACE3 MARK (final baseline window)
   radiant.set_realtime_timer('sperf v352 peace', 120000, function()
      log:always('V352SIEGE PHASE PEACE1 END')
   end)
   radiant.set_realtime_timer('sperf v352 spawn', 150000, function()
      pcall(_spawn)
   end)
   radiant.set_realtime_timer('sperf v352 end', 330000, function()
      log:always('V352SIEGE PHASE SIEGE END')
      pcall(_teardown)
   end)
   radiant.set_realtime_timer('sperf v352 peace2', 360000, function()
      log:always('V352SIEGE PHASE PEACE2 MARK')
   end)
   radiant.set_realtime_timer('sperf v352 spawn2', 480000, function()
      pcall(_spawn)
   end)
   radiant.set_realtime_timer('sperf v352 end2', 660000, function()
      log:always('V352SIEGE PHASE SIEGE2 END')
      pcall(_teardown)
   end)
   radiant.set_realtime_timer('sperf v352 peace3', 690000, function()
      log:always('V352SIEGE PHASE PEACE3 MARK')
   end)
end

return V352SIEGE
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file adbd189f
