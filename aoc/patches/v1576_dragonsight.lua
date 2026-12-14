--[[
   V-1576 the option shorter_dragon_sight (default on; off gives ACE's dragons as ACE made them; kill switch
   mods.aoc.v1576_fix=false; server; lib.mp_gate first: a session latched as multiplayer runs stock). Alviun
   2026-12-12: mature 72 and adult 88, "inte över 100"; on by default, a setting beside Quiet flies.

   Cost. ACE's dragon pets fight from the mature stage on (mixin stonehearth_ace:mixins:pet:fighter: the combat pack,
   stance aggressive, no leash) and see 96 blocks when mature and 128 when adult (ACE
   entities/pets/dragon_whelp_*/dragon_mature_*.json and dragon_*.json, sensor_list.sensors.sight.radius). The engine
   queues a sensor when anything moves in the 16-block tiles its cube touches and then tests everything in those
   tiles; a cube of 257 blocks touches 4 913 tiles, so an adult dragon is tested against nearly everything that moves
   in a town. In a town with eight adult dragons their sight was a third of the engine's sensor work (2026-12-12,
   cells_fix_20261212_112504: update_sensors 19.63 ms per loop, 13.12 with the dragons' sensors parked, 16.95 at 64).

   The sight is read: the combat pack's aggro observer puts every hostile entity in it on the dragon's target table
   and the dragon attacks on its own. A shorter sight is therefore a gameplay rule and the player's choice: with the
   option on a dragon notices foes at 72 (mature) or 88 (adult) blocks, still further than a fighter's 64 and more than
   twice its own longest attack (28 to 42 blocks).

   How. Every pet the human players' towns list (ACE's Town:get_pets) of the species dragon whose sight cube is the one
   its own data gives (radius r: -r .. r+1 on every axis) and whose radius has a row in SIGHT gets the cube of the
   shorter radius while the option is on. Sensor:set_cube takes a Cube3i. The cube is a saved field of the sensor, so
   the dragon's own cube is put back inside radiant:save, before the serializer reads it, and whenever the option or
   the module is switched off, the session latches multiplayer, or the dragon leaves the town's pets: a save never
   carries the shorter cube and loads the same without AOC. A walk every POLL_MS brings new and evolved dragons, the
   option and the time after a save in line. Owner-exact: only a cube that is the dragon's own is shortened and only a
   cube that still is the shortened one is put back; a cube anyone else set is left alone. A shortened cube found
   without a record after a load is put back from the radius in the dragon's data. One bounded `V1576 DELIVERED #1`
   outside a cell.

   After a save. Between the save and the next walk the dragon has its own, longer sight, and the aggro observer keeps
   a foe on the target table after it leaves the sight (aggro_observer.lua _on_removed_from_sensor drops its traces,
   not the entry): without more, every save would put the foes between the short and the long distance on the
   dragon's table and it would go for them. So the save notes what each shortened dragon's aggro table holds, a
   one-shot timer shortens the sight again AFTER_SAVE_MS later instead of at the next walk, and for KEEP_S after the
   save every walk removes the entries that were not there before the save and whose target stands outside the
   shortened sight (TargetTable:remove_entry, the game's own event). An entry that was there before, a target inside
   the shortened sight and a dragon whose sight is not shortened again are left alone.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1576'))
local _installed = false
local _on = false
local _c = { short = 0, applied = 0, restored = 0, dragons = 0, fighting = 0, foreign = 0, saves = 0, dropped = 0, healed = 0, faults = 0, delivered = 0 }
V.counters = _c
V._cell_active = false

V.POLL_MS = 5000
V.AFTER_SAVE_MS = 100
V.KEEP_S = 6
V.SPECIES = 'dragon'
-- the sight radius in the dragon's own data -> the radius while the option is on (mature, adult)
V.SIGHT = { [96] = 72, [128] = 88 }

-- entity id -> { entity, own (radius of its data), short (radius set) }
local _short = {}
-- after a save, until KEEP_S later: entity id -> { entity, held = { [target id] = true } } and the time it ends
local _after, _after_until = nil, 0

V._deps = {
   -- on unless the player turned the option off (off: ACE's dragons)
   option = function() return radiant.util.get_global_config('mods.aoc.shorter_dragon_sight', true) ~= false end,
   interval = function(reason, ms, fn) return radiant.set_realtime_interval(reason, ms, fn) end,
   timer = function(reason, ms, fn) return radiant.set_realtime_timer(reason, ms, fn) end,
   now = function() return radiant.get_realtime() end,
   location = function(entity) return radiant.entities.get_world_grid_location(entity) end,
   -- the entity's aggro target table, never created here
   aggro = function(entity)
      local tt = entity:get_component('stonehearth:target_tables')
      local sv = tt and tt._sv
      local tables = type(sv) == 'table' and sv.target_tables or nil
      return type(tables) == 'table' and tables.aggro or nil
   end,
   players = function() return stonehearth.player:get_non_npc_players() end,
   town = function(player_id) return stonehearth.town:get_town(player_id) end,
   species = function(entity)
      local data = radiant.entities.get_entity_data(entity, 'stonehearth:species')
      return type(data) == 'table' and data.id or nil
   end,
   sight_radius = function(entity)
      local data = radiant.entities.get_component_data(entity, 'sensor_list')
      local s = type(data) == 'table' and type(data.sensors) == 'table' and data.sensors.sight or nil
      return type(s) == 'table' and tonumber(s.radius) or nil
   end,
}

local function _cube(r)
   local C, P = _radiant.csg.Cube3i, _radiant.csg.Point3i
   return C(P(-r, -r, -r), P(r + 1, r + 1, r + 1))
end

-- the cube a sight radius gives: -r .. r+1 on every axis
local function _is(c, r)
   return c.min.x == -r and c.min.y == -r and c.min.z == -r
      and c.max.x == r + 1 and c.max.y == r + 1 and c.max.z == r + 1
end

local function _sensor(entity)
   local sl = entity:get_component('sensor_list')
   return sl and sl:get_sensor('sight')
end

local function _forget(id)
   if _short[id] then
      _short[id] = nil
      _c.short = _c.short - 1
   end
end

local function _restore(id, rec)
   _forget(id)
   local e = rec.entity
   if not (e and e:is_valid()) then return end
   local s = _sensor(e)
   if not s then return end
   -- owner-exact: only the cube this module set
   if not _is(s:get_cube(), rec.short) then return end
   s:set_cube(_cube(rec.own))
   _c.restored = _c.restored + 1
end

local function _apply(entity)
   if V._deps.species(entity) ~= V.SPECIES then return end
   _c.dragons = _c.dragons + 1
   local own = V._deps.sight_radius(entity)
   local short = type(own) == 'number' and V.SIGHT[own] or nil
   if not short then return end
   local s = _sensor(entity)
   if not s then return end
   _c.fighting = _c.fighting + 1
   local id = entity:get_id()
   local c = s:get_cube()
   local rec = _short[id]
   if rec then
      if _is(c, rec.short) then return end
      -- the sensor was replaced or its cube changed by someone else: nothing here is this module's any more
      _forget(id)
   end
   if not _is(c, own) then
      _c.foreign = _c.foreign + 1
      return
   end
   s:set_cube(_cube(short))
   _short[id] = { entity = entity, own = own, short = short }
   _c.short = _c.short + 1
   _c.applied = _c.applied + 1
end

local function _restore_all()
   for id, rec in pairs(_short) do
      local ok = pcall(_restore, id, rec)
      if not ok then
         _short[id] = nil
         _c.faults = _c.faults + 1
      end
   end
   _c.short = 0
   for _ in pairs(_short) do _c.short = _c.short + 1 end
end

-- after a save: an entry that came while the dragon had its own sight and whose target stands outside the shortened
-- one leaves the dragon's aggro table
local function _drop_seen_in_the_save()
   for id, a in pairs(_after) do
      local ok = pcall(function()
         local rec = _short[id]
         if not (rec and a.entity:is_valid()) then return end
         local t = V._deps.aggro(a.entity)
         local at = V._deps.location(a.entity)
         if not (t and at) then return end
         local r, gone = rec.short, {}
         for tid, entry in pairs(t:get_entries()) do
            if not a.held[tid] then
               local target = type(entry) == 'table' and entry.entity or nil
               local tl = target and target:is_valid() and V._deps.location(target) or nil
               if tl and (math.abs(tl.x - at.x) > r or math.abs(tl.y - at.y) > r or math.abs(tl.z - at.z) > r) then
                  gone[#gone + 1] = tid
               end
            end
         end
         for _, tid in ipairs(gone) do
            t:remove_entry(tid)
            _c.dropped = _c.dropped + 1
         end
      end)
      if not ok then _c.faults = _c.faults + 1 end
   end
   if V._deps.now() >= _after_until then _after = nil end
end

-- fn(entity) for every valid pet of the human players' towns
local function _each_pet(fn)
   for player_id in pairs(V._deps.players()) do
      local town = V._deps.town(player_id)
      if town and type(town.get_pets) == 'function' then
         local okp, pets = pcall(town.get_pets, town)
         if okp and type(pets) == 'table' then
            for _, e in pairs(pets) do
               local ok = pcall(function()
                  if e and e:is_valid() then fn(e) end
               end)
               if not ok then _c.faults = _c.faults + 1 end
            end
         end
      end
   end
end

-- every fighting dragon pet: the shorter cube while the option is on, its own otherwise
function V.scan()
   if not _on then return end
   if MPGate.latched() or V._deps.option() ~= true then
      if next(_short) ~= nil then _restore_all() end
      _after = nil
      return
   end
   local seen = {}
   _c.dragons, _c.fighting, _c.foreign = 0, 0, 0
   _each_pet(function(e)
      seen[e:get_id()] = true
      _apply(e)
   end)
   -- a dragon that left the town's pets gets its own cube back
   for id, rec in pairs(_short) do
      if not seen[id] then
         local ok = pcall(_restore, id, rec)
         if not ok then _short[id] = nil; _c.faults = _c.faults + 1 end
      end
   end
   if _after then _drop_seen_in_the_save() end
   if _c.short > 0 and _c.delivered == 0 and not V._cell_active then
      _c.delivered = 1
      log:always('V1576 DELIVERED #1 %d fighting dragon pets see a shorter distance (shorter_dragon_sight on: 72 blocks instead of 96 when mature, 88 instead of 128 when adult); their own sight is back inside every save', _c.short)
   end
end

-- after a load: a shortened cube without a record (a save should never carry one) is put back from the dragon's data
function V.heal()
   if not _on then return end
   _each_pet(function(e)
      if _short[e:get_id()] or V._deps.species(e) ~= V.SPECIES then return end
      local own = V._deps.sight_radius(e)
      local short = type(own) == 'number' and V.SIGHT[own] or nil
      if not short then return end
      local s = _sensor(e)
      if not (s and _is(s:get_cube(), short)) then return end
      s:set_cube(_cube(own))
      _c.healed = _c.healed + 1
   end)
end

-- inside radiant:save: every dragon's own cube for the serializer; what its aggro table holds is noted and a timer
-- shortens the sight again right after the save
function V.on_save()
   if next(_short) == nil then return end
   _c.saves = _c.saves + 1
   _after = {}
   for id, rec in pairs(_short) do
      local held = {}
      local ok = pcall(function()
         local t = V._deps.aggro(rec.entity)
         if t then
            for tid in pairs(t:get_entries()) do held[tid] = true end
         end
      end)
      -- a table that could not be read: no record, so nothing is removed for this dragon
      if ok then _after[id] = { entity = rec.entity, held = held } else _c.faults = _c.faults + 1 end
   end
   local okn, now = pcall(V._deps.now)
   _after_until = (okn and type(now) == 'number' and now or 0) + V.KEEP_S
   _restore_all()
   pcall(function() V._deps.timer('aoc v1576 after save', V.AFTER_SAVE_MS, function() pcall(V.scan) end) end)
end

function V.set(on)
   _on = on == true
   if not _on then _restore_all() end
end

function V.is_on() return _on end

function V.state()
   local oko, option = pcall(V._deps.option)
   return { on = _on and 1 or 0, option = (oko and option == true) and 1 or 0, short = _c.short, applied = _c.applied,
            restored = _c.restored, dragons = _c.dragons, fighting = _c.fighting, foreign = _c.foreign, saves = _c.saves,
            dropped = _c.dropped, healed = _c.healed, faults = _c.faults, delivered = _c.delivered }
end

function V._reset()
   _installed, _on = false, false
   _short = {}
   _after, _after_until = nil, 0
   for k in pairs(_c) do _c[k] = 0 end
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v1576_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v1576_fix', true) == false then
      log:always('PATCH v1576_fix SKIPPED (kill switch mods.aoc.v1576_fix=false)')
      return
   end
   local ok, err = pcall(function()
      assert(type(_radiant.csg.Cube3i) ~= 'nil' and type(_radiant.csg.Point3i) ~= 'nil', 'Cube3i or Point3i missing')
      assert(type(stonehearth.player) == 'table' and type(stonehearth.player.get_non_npc_players) == 'function', 'player service missing')
      assert(type(stonehearth.town) == 'table' and type(stonehearth.town.get_town) == 'function', 'town service missing')
      assert(type(radiant.set_realtime_timer) == 'function' and type(radiant.get_realtime) == 'function', 'realtime timer missing')
   end)
   if not ok then
      log:always('PATCH v1576_fix SKIPPED err=%s', tostring(err))
      return
   end
   _on = true
   pcall(function() MPGate.subscribe('v1576', function() pcall(_restore_all) end) end)
   radiant.events.listen(radiant, 'radiant:save', function() pcall(V.on_save) end)
   radiant.events.listen(radiant, 'radiant:game_loaded', function() pcall(V.heal); pcall(V.scan) end)
   V._deps.interval('aoc v1576 dragon sight', V.POLL_MS, function() pcall(V.scan) end)
   pcall(function() require('lib.perf_counters').register('v1576', _c) end)
   local oko, option = pcall(V._deps.option)
   option = oko and option == true
   log:always('PATCH v1576_fix INSTALLED (shorter_dragon_sight=%s: fighting dragon pets %s; their own sight is put back inside every save; a session latched as multiplayer runs stock)',
      tostring(option), option and 'see 72 blocks when mature and 88 when adult' or 'keep the sight ACE gave them')
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 1d5ba1a0
