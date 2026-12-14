--[[
   V-1574 (gate v1574_fix, default on; kill switch mods.aoc.v1574_fix=false; server; lib.mp_gate first: a session
   latched as multiplayer runs stock). A pasture animal whose sight sensor nothing reads no longer has it tested.

   Cost. The engine queues a sensor when anything moves in the 16-block tiles its cube touches and then tests
   everything in those tiles. Animals in a pasture have a sight sensor of 16 or 24 blocks and stand close together, so
   every step one takes queues its neighbours' sensors. In a town with 110 pasture animals the sensors were 8.4 % of
   the server thread and the pasture animals' sight 38 % of that (2026-12-12, cells_fix_20261212_105904: the engine's
   update_sensors 23.71 ms per loop, 14.70 with their sensors parked).

   Nothing reads it. A sight sensor is read by observers (aggro, find_target, find_healable_target, siege_find_target,
   avoid_threatening_entities, ogos_mountain: every get_sensor('sight') and get_sight_sensor in the game, ACE and
   radiant), by the town's threat sighting for citizens (population_faction.lua:734-753), by an aura buff
   (data/buffs/scripts/aura_buff.lua:27-29, 'sight' unless the buff names another sensor) and by a sensor AI injector.
   Sheep, poyos, ducks, pigs, cows and their young have the packs critter, death, idle, idle effects and wander, which
   carry no observer, and ACE's pasture collar gives them one: stonehearth:observers:sleepiness (ACE
   entities/critters/collars/adult_animal_collar.json, young_animal_collar.json), which reads no sensor
   (ai/observers/sleepiness_observer.lua and ACE's patch of it). Their data carries the settings of the flee watch
   (stonehearth:observers:avoid_threatening_entities), but only the wimpy pack attaches that observer and they do not
   have it: they never flee, with or without their sensor (seen in the game 2026-12-12: 110 pasture animals had an
   observer and none the flee watch). ACE's pasture rabbit has the wimpy pack and does flee; ACE's ostrich has no sight
   sensor.

   How. The sight sensor of every animal the towns' pastures track (Town:get_pasture_animals, town.lua:808-818) gets a
   one-block cube 64 blocks above the animal while nothing on the animal reads it: a tile nothing moves in, so the
   engine neither queues nor tests it. An animal with an observer other than the ones in SAFE_OBSERVERS, a sensor AI
   injector, an aura buff, or a part of that which cannot be read keeps its sight; the reading is made again at every walk, so an animal that gets a reader
   gets its sight back. Sensor:set_cube takes a Cube3i. The cube is a saved field of the sensor, so the animal's own
   cube is put back inside radiant:save, before the serializer reads it, and whenever the module is switched off, the
   session latches multiplayer, or the animal leaves its pasture: a save never carries the parked cube. A walk every
   POLL_MS brings new animals, animals that left and the time after a save in line. Only a cube that holds the
   animal's own position is parked (a sight cube), and only a cube that still is the parked one is put back
   (owner-exact). A parked cube found without a record after a load is put back from the radius in the animal's data.
   One bounded `V1574 DELIVERED #1` outside a cell.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1574'))
local _installed = false
local _on = false
local _c = { parked = 0, applied = 0, restored = 0, animals = 0, no_sensor = 0, readers = 0, saves = 0, healed = 0, faults = 0, delivered = 0 }
V.counters = _c
V._cell_active = false

V.POLL_MS = 5000
-- the parked cube: one block, 64 above the animal
V.PARK_MN = { 0, 64, 0 }
V.PARK_MX = { 1, 65, 1 }

-- observers read not to touch any sensor; every other observer counts as a reader of the sight
V.SAFE_OBSERVERS = { ['stonehearth:observers:sleepiness'] = true }

-- entity id -> { entity, mn, mx (the animal's own cube as numbers) }
local _parked = {}

V._deps = {
   interval = function(reason, ms, fn) return radiant.set_realtime_interval(reason, ms, fn) end,
   players = function() return stonehearth.player:get_non_npc_players() end,
   town = function(player_id) return stonehearth.town:get_town(player_id) end,
   sight_radius = function(entity)
      local data = radiant.entities.get_component_data(entity, 'sensor_list')
      local s = type(data) == 'table' and type(data.sensors) == 'table' and data.sensors.sight or nil
      return type(s) == 'table' and tonumber(s.radius) or nil
   end,
}

local function _cube(mn, mx)
   local C, P = _radiant.csg.Cube3i, _radiant.csg.Point3i
   return C(P(mn[1], mn[2], mn[3]), P(mx[1], mx[2], mx[3]))
end

local function _bounds(c)
   return { c.min.x, c.min.y, c.min.z }, { c.max.x, c.max.y, c.max.z }
end

local function _is(c, mn, mx)
   return c.min.x == mn[1] and c.min.y == mn[2] and c.min.z == mn[3]
      and c.max.x == mx[1] and c.max.y == mx[2] and c.max.z == mx[3]
end

local function _sensor(entity)
   local sl = entity:get_component('sensor_list')
   return sl and sl:get_sensor('sight')
end

-- what on the animal reads (or may read) its sight sensor, or nil. Anything that cannot be read counts as a reader.
function V._reader(entity)
   local oc = entity:get_component('stonehearth:observers')
   if oc then
      local sv = oc._sv
      local obs = type(sv) == 'table' and sv._observers or nil
      if type(obs) ~= 'table' then return 'observer' end
      for uri in pairs(obs) do
         if V.SAFE_OBSERVERS[uri] ~= true then return 'observer' end
      end
   end
   if entity:get_component('stonehearth:sensor_ai_injector') then return 'injector' end
   local bc = entity:get_component('stonehearth:buffs')
   if bc then
      local sv = bc._sv
      local buffs = type(sv) == 'table' and sv.buffs or nil
      if type(buffs) ~= 'table' then return 'buffs' end
      for _, buff in pairs(buffs) do
         local okj, json = pcall(function() return buff:get_json() end)
         if not okj or type(json) ~= 'table' then return 'buffs' end
         local info = json.script_info
         if type(info) == 'table' and info.aura_buff ~= nil then return 'aura' end
      end
   end
   return nil
end

local function _restore(id, rec)
   _parked[id] = nil
   _c.parked = _c.parked - 1
   local e = rec.entity
   if not (e and e:is_valid()) then return end
   local s = _sensor(e)
   if not s then return end
   -- owner-exact: only the cube this module set
   if not _is(s:get_cube(), V.PARK_MN, V.PARK_MX) then return end
   s:set_cube(_cube(rec.mn, rec.mx))
   _c.restored = _c.restored + 1
end

local function _apply(entity)
   local id = entity:get_id()
   local s = _sensor(entity)
   if not s then
      _c.no_sensor = _c.no_sensor + 1
      return
   end
   local rec = _parked[id]
   if V._reader(entity) ~= nil then
      _c.readers = _c.readers + 1
      if rec then _restore(id, rec) end
      return
   end
   local c = s:get_cube()
   if rec then
      if _is(c, V.PARK_MN, V.PARK_MX) then return end
      -- the sensor was replaced or its cube changed by someone else: nothing here is this module's any more
      _parked[id] = nil
      _c.parked = _c.parked - 1
   end
   local mn, mx = _bounds(c)
   -- a sight cube holds the animal's own position; any other cube is not parked
   for i = 1, 3 do
      if not (mn[i] <= 0 and mx[i] >= 1) then return end
   end
   s:set_cube(_cube(V.PARK_MN, V.PARK_MX))
   _parked[id] = { entity = entity, mn = mn, mx = mx }
   _c.parked = _c.parked + 1
   _c.applied = _c.applied + 1
end

local function _restore_all()
   for id, rec in pairs(_parked) do
      local ok = pcall(_restore, id, rec)
      if not ok then
         _parked[id] = nil
         _c.faults = _c.faults + 1
      end
   end
   _c.parked = 0
   for _ in pairs(_parked) do _c.parked = _c.parked + 1 end
end

-- fn(entity) for every valid animal the human players' pastures track
local function _each_animal(fn)
   for player_id in pairs(V._deps.players()) do
      local town = V._deps.town(player_id)
      if town and type(town.get_pasture_animals) == 'function' then
         local oka, animals = pcall(town.get_pasture_animals, town)
         if oka and type(animals) == 'table' then
            for _, e in pairs(animals) do
               local ok = pcall(function()
                  if e and e:is_valid() then fn(e) end
               end)
               if not ok then _c.faults = _c.faults + 1 end
            end
         end
      end
   end
end

-- every pasture animal: the parked cube while nothing reads its sight, its own otherwise
function V.scan()
   if not _on then return end
   if MPGate.latched() then
      if next(_parked) ~= nil then _restore_all() end
      return
   end
   local seen, n = {}, 0
   _c.no_sensor, _c.readers = 0, 0
   _each_animal(function(e)
      seen[e:get_id()] = true
      n = n + 1
      _apply(e)
   end)
   _c.animals = n
   -- an animal that left the pastures gets its own cube back
   for id, rec in pairs(_parked) do
      if not seen[id] then
         local ok = pcall(_restore, id, rec)
         if not ok then _parked[id] = nil; _c.faults = _c.faults + 1 end
      end
   end
   if _c.parked > 0 and _c.delivered == 0 and not V._cell_active then
      _c.delivered = 1
      log:always('V1574 DELIVERED #1 %d pasture animals whose sight nothing reads no longer have it tested; %d with a reader keep theirs', _c.parked, _c.readers)
   end
end

-- after a load: a parked cube without a record (a save should never carry one) is put back from the animal's own data
function V.heal()
   if not _on then return end
   _each_animal(function(e)
      if _parked[e:get_id()] then return end
      local s = _sensor(e)
      if not (s and _is(s:get_cube(), V.PARK_MN, V.PARK_MX)) then return end
      local r = V._deps.sight_radius(e)
      if type(r) ~= 'number' or r < 1 then return end
      r = math.floor(r)
      s:set_cube(_cube({ -r, -r, -r }, { r + 1, r + 1, r + 1 }))
      _c.healed = _c.healed + 1
   end)
end

-- inside radiant:save: every animal's own cube for the serializer; the next walk parks them again
function V.on_save()
   if next(_parked) == nil then return end
   _c.saves = _c.saves + 1
   _restore_all()
end

function V.set(on)
   _on = on == true
   if not _on then _restore_all() end
end

function V.is_on() return _on end

function V.state()
   return { on = _on and 1 or 0, parked = _c.parked, applied = _c.applied, restored = _c.restored, animals = _c.animals,
            no_sensor = _c.no_sensor, readers = _c.readers, saves = _c.saves, healed = _c.healed, faults = _c.faults,
            delivered = _c.delivered }
end

function V._reset()
   _installed, _on = false, false
   _parked = {}
   for k in pairs(_c) do _c[k] = 0 end
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v1574_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v1574_fix', true) == false then
      log:always('PATCH v1574_fix SKIPPED (kill switch mods.aoc.v1574_fix=false)')
      return
   end
   local ok, err = pcall(function()
      assert(type(_radiant.csg.Cube3i) ~= 'nil' and type(_radiant.csg.Point3i) ~= 'nil', 'Cube3i or Point3i missing')
      assert(type(stonehearth.player) == 'table' and type(stonehearth.player.get_non_npc_players) == 'function', 'player service missing')
      assert(type(stonehearth.town) == 'table' and type(stonehearth.town.get_town) == 'function', 'town service missing')
   end)
   if not ok then
      log:always('PATCH v1574_fix SKIPPED err=%s', tostring(err))
      return
   end
   _on = true
   pcall(function() MPGate.subscribe('v1574', function() pcall(_restore_all) end) end)
   radiant.events.listen(radiant, 'radiant:save', function() pcall(V.on_save) end)
   radiant.events.listen(radiant, 'radiant:game_loaded', function() pcall(V.heal); pcall(V.scan) end)
   V._deps.interval('aoc v1574 pasture sight', V.POLL_MS, function() pcall(V.scan) end)
   pcall(function() require('lib.perf_counters').register('v1574', _c) end)
   log:always('PATCH v1574_fix INSTALLED (a pasture animal whose sight sensor nothing reads no longer has it tested; an animal with another observer than sleepiness, an aura buff or a sensor injector keeps its sight; every own sight is put back inside a save; a session latched as multiplayer runs stock)')
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 9709c381
