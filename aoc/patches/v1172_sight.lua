--[[
   V-1172 (gate v1172_fix, default on; kill switch mods.aoc.v1172_fix=false; server; a game rule Alviun chose
   2026-11-16: "nummer 1"). Citizens without a combat or hunter role see RADIUS (32) blocks instead of their own 64.

   Cost. The engine tests every moving entity against every sensor near it. In a two-player town with 81 citizens the
   sensors took 4.4-5.5 % of the server thread and 93.6 % of what they held sat in the citizens' sight sensors, mostly
   each other (2026-11-16). With every citizen's sight cube at radius 32 the sensors took 2.14 % and held half as much
   (916 entities against 1 827); radius 16 took 1.97 %.

   What a citizen's sight sensor feeds: the aggro and target observers (who it may attack), the avoid-threat observer
   (base_human flees inside 16 blocks, stonehearth/mixins/base_human/base_human.json:413-416, so 32 changes nothing
   there), the town's threat sighting (population_faction.lua:742-818: bulletin and combat music) and aura buffs (none
   in stock or ACE reaches past 30). The fog of war uses the terrain service's own radius, not this sensor. So the rule
   change is: a foe is noticed by the town when it is within 32 blocks of a worker or within the own sight of a
   fighter, instead of within 64 blocks of anyone. Fighters (role 'combat', the test Town:enable_town_alert uses,
   town.lua:940) and hunters (role 'hunter') keep their sight; so does a citizen without a job.

   How. Sensor:set_cube takes a Cube3i (_radiant.csg.Cube3i(Point3i, Point3i); Lua's Cube3 is the float cube). The
   cube is a saved field of the sensor, so the citizen's own cube is put back inside radiant:save, before the
   serializer reads it, and whenever the module is switched off, the session latches multiplayer, or the citizen
   becomes a fighter: a save never carries the smaller cube. A walk of the human players' citizens every POLL_MS
   brings new citizens, job changes and the time after a save in line. Only a cube that is larger than the small one
   on every side is replaced, and only a cube that still is the small one is put back (owner-exact).
   One bounded `V1172 DELIVERED #1` outside a cell.

   V-1255 (gate v1255_fix, default on; kill switch mods.aoc.v1255_fix=false; a game rule Alviun chose 2026-11-20:
   soldiers the player lets haul, which is very common, need no full sight in peacetime). A fighter (role 'combat')
   with the haul work order on sees RADIUS blocks too, as long as its town is at peace: the population's threat
   level is zero and it is not in combat (population_faction.lua threat_data, fed by every citizen's sight), the
   town alert is off, nobody of the town was engaged in combat during the last ALARM_S seconds, the fighter has no
   combat command (combat_server_commands individual_commands / party_commands) and is not in combat itself. Its own
   sight is back event-driven: at the population's new_threat and engaged_in_combat events, when the town alert is
   switched on, and when a command is issued to it; the walk every POLL_MS covers the rest. A fighter with hauling off
   keeps its sight always, and so does every fighter when any of the readings cannot be made. What changes for the
   player: a foe is first noticed 32 blocks from someone instead of 64 blocks from a hauling soldier.
   One bounded `V1255 DELIVERED #1` outside a cell.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1172'))
local _installed = false
local _on = false
local _c = { small = 0, applied = 0, restored = 0, kept = 0, saves = 0, faults = 0, delivered = 0,
             fighters_small = 0, v1255_events = 0, v1255_orders = 0, v1255_delivered = 0 }
V.counters = _c
V._cell_active = false

V.RADIUS = 32
V.POLL_MS = 5000
V.KEEP_ROLES = { 'combat', 'hunter' }
V.FIGHTER_ROLE = 'combat'
V.HAUL = 'haul'
V.ALARM_S = 60

local _v1255 = false
local _alarm = {}      -- player id -> real time until which the town counts as engaged
local _subs = {}       -- player id -> { pop, town, handles }

-- entity id -> { entity, mn, mx (the citizen's own cube as numbers), smn, smx (the cube it was given) }
local _small = {}

V._deps = {
   interval = function(reason, ms, fn) return radiant.set_realtime_interval(reason, ms, fn) end,
   players = function() return stonehearth.player:get_non_npc_players() end,
   population = function(player_id) return stonehearth.population:get_population(player_id) end,
   town = function(player_id) return stonehearth.town:get_town(player_id) end,
   commands = function() return stonehearth.combat_server_commands end,
   in_combat = function(entity) return radiant.entities.is_in_combat(entity) end,
   now = function() return radiant.get_realtime() end,
   listen = function(obj, event, fn) return radiant.events.listen(obj, event, fn) end,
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

-- V-1255: is the town at peace? Any reading that cannot be made answers no (every fighter keeps its sight).
local function _peace(player_id, pop)
   local alarm = _alarm[player_id]
   if alarm then
      if V._deps.now() < alarm then return false end
      _alarm[player_id] = nil
   end
   local sv = pop._sv
   local td = type(sv) == 'table' and sv.threat_data or nil
   local d = td and td:get_data()
   if type(d) ~= 'table' or type(d.threat_level) ~= 'number' then return false end
   if d.threat_level > 0 or d.in_combat == true then return false end
   local town = V._deps.town(player_id)
   if not town or type(town.town_alert_enabled) ~= 'function' then return false end
   return town:town_alert_enabled() ~= true
end

-- V-1255: a fighter the player lets haul, with no combat command and not in combat itself
local function _hauling_fighter(entity)
   local wo = entity:get_component('stonehearth:work_order')
   if not wo or wo:is_work_order_enabled(V.HAUL) ~= true then return false end
   local svc = V._deps.commands()
   local sv = svc and svc._sv
   if type(sv) ~= 'table' or type(sv.individual_commands) ~= 'table' or type(sv.party_commands) ~= 'table' then return false end
   local id = entity:get_id()
   if sv.individual_commands[id] ~= nil or sv.party_commands[id] ~= nil then return false end
   return V._deps.in_combat(entity) ~= true
end

-- a fighter, a hunter and a citizen without a job keep their own sight; with V-1255 a hauling fighter of a town at
-- peace does not. Returns keeps, is_fighter.
local function _keeps(entity, peace)
   local jc = entity:get_component('stonehearth:job')
   if not jc then return true, false end
   local fighter, other = false, false
   for _, role in ipairs(V.KEEP_ROLES) do
      if jc:has_role(role) then
         if role == V.FIGHTER_ROLE then fighter = true else other = true end
      end
   end
   if other then return true, fighter end
   if not fighter then return false, false end
   if _v1255 and peace == true and _hauling_fighter(entity) then return false, true end
   return true, true
end

local function _restore(id, rec)
   _small[id] = nil
   _c.small = _c.small - 1
   local e = rec.entity
   if not (e and e:is_valid()) then return end
   local s = _sensor(e)
   if not s then return end
   -- owner-exact: only the cube this module set
   if not _is(s:get_cube(), rec.smn, rec.smx) then return end
   s:set_cube(_cube(rec.mn, rec.mx))
   _c.restored = _c.restored + 1
end

local function _apply(entity, fighter)
   local id = entity:get_id()
   local s = _sensor(entity)
   if not s then return end
   local c = s:get_cube()
   local rec = _small[id]
   if rec then
      if _is(c, rec.smn, rec.smx) then
         rec.fighter = fighter == true
         return
      end
      -- the sensor was replaced or its cube changed by someone else: nothing here is this module's any more
      _small[id] = nil
      _c.small = _c.small - 1
   end
   local R = V.RADIUS
   local smn, smx = { -R, -R, -R }, { R + 1, R + 1, R + 1 }
   local mn, mx = _bounds(c)
   for i = 1, 3 do
      if not (mn[i] < smn[i] and mx[i] > smx[i]) then return end
   end
   s:set_cube(_cube(smn, smx))
   _small[id] = { entity = entity, mn = mn, mx = mx, smn = smn, smx = smx, fighter = fighter == true }
   _c.small = _c.small + 1
   _c.applied = _c.applied + 1
end

local function _restore_all()
   for id, rec in pairs(_small) do
      local ok = pcall(_restore, id, rec)
      if not ok then
         _small[id] = nil
         _c.faults = _c.faults + 1
      end
   end
   _c.small = 0
   for _ in pairs(_small) do _c.small = _c.small + 1 end
end

-- every citizen of every human player: the rule's cube, or its own
function V.scan()
   if not _on then return end
   if MPGate.latched() then
      _restore_all()
      return
   end
   local seen, kept = {}, 0
   for player_id in pairs(V._deps.players()) do
      local pop = V._deps.population(player_id)
      if pop then
         local peace = false
         if _v1255 then
            local okp, p = pcall(_peace, player_id, pop)
            peace = okp and p == true
            pcall(V._subscribe, player_id, pop)
         end
         for _, e in pop:get_citizens():each() do
            local ok = pcall(function()
               local id = e:get_id()
               seen[id] = true
               local keeps, fighter = _keeps(e, peace)
               if keeps then
                  kept = kept + 1
                  local rec = _small[id]
                  if rec then _restore(id, rec) end
               else
                  _apply(e, fighter)
               end
            end)
            if not ok then _c.faults = _c.faults + 1 end
         end
      end
   end
   _c.kept = kept
   local fighters = 0
   for _, rec in pairs(_small) do
      if rec.fighter then fighters = fighters + 1 end
   end
   _c.fighters_small = fighters
   if fighters > 0 and _c.v1255_delivered == 0 and not V._cell_active then
      _c.v1255_delivered = 1
      log:always('V1255 DELIVERED #1 %d fighters with hauling on see %d blocks while their town sees no threat', fighters, V.RADIUS)
   end
   -- a citizen that left the human players' towns gets its own cube back
   for id, rec in pairs(_small) do
      if not seen[id] then
         local ok = pcall(_restore, id, rec)
         if not ok then _small[id] = nil; _c.faults = _c.faults + 1 end
      end
   end
   if _c.small > 0 and _c.delivered == 0 and not V._cell_active then
      _c.delivered = 1
      log:always('V1172 DELIVERED #1 %d citizens without a combat or hunter role see %d blocks; %d fighters, hunters and citizens without a job keep their own sight', _c.small, V.RADIUS, kept)
   end
end

-- V-1255: the events that give fighters their own sight back at once. One set of listeners per player's population
-- and town object (a new object after a reload of the service gets its own).
function V._subscribe(player_id, pop)
   local sub = _subs[player_id]
   local town = V._deps.town(player_id)
   if sub and sub.pop == pop and sub.town == town then return end
   if sub then
      for _, h in ipairs(sub.handles) do pcall(function() h:destroy() end) end
   end
   sub = { pop = pop, town = town, handles = {} }
   _subs[player_id] = sub
   local function add(obj, event, fn)
      local okl, h = pcall(V._deps.listen, obj, event, fn)
      if okl and h then sub.handles[#sub.handles + 1] = h end
   end
   add(pop, 'stonehearth:population:new_threat', function() V.on_event(player_id, false) end)
   add(pop, 'stonehearth:population:engaged_in_combat', function() V.on_event(player_id, true) end)
   if town then
      add(town, 'stonehearth:town_alert:alert_enabled', function() V.on_event(player_id, false) end)
   end
end

-- a threat was seen, the town was engaged or alerted: the walk puts every fighter's own sight back now
function V.on_event(player_id, engaged)
   if not (_on and _v1255) then return end
   _c.v1255_events = _c.v1255_events + 1
   if engaged then
      local okn, now = pcall(V._deps.now)
      if okn and type(now) == 'number' then _alarm[player_id] = now + V.ALARM_S end
   end
   pcall(V.scan)
end

-- a combat command was issued to this entity
function V.on_order(entity)
   if not (_on and _v1255) then return end
   local id = entity:get_id()
   local rec = _small[id]
   if rec and rec.fighter then
      _c.v1255_orders = _c.v1255_orders + 1
      _restore(id, rec)
   end
end

function V.set_v1255(on) _v1255 = on == true end
function V.v1255_on() return _v1255 end

-- inside radiant:save: every citizen's own cube for the serializer; the next walk sets the rule's cube again
function V.on_save()
   if _c.small == 0 then return end
   _c.saves = _c.saves + 1
   _restore_all()
end

function V.set(on)
   _on = on == true
   if not _on then _restore_all() end
end

function V.is_on() return _on end

function V.state()
   return { on = _on and 1 or 0, small = _c.small, applied = _c.applied, restored = _c.restored, kept = _c.kept,
            saves = _c.saves, faults = _c.faults, delivered = _c.delivered, radius = V.RADIUS,
            v1255 = _v1255 and 1 or 0, fighters_small = _c.fighters_small, v1255_events = _c.v1255_events,
            v1255_orders = _c.v1255_orders, v1255_delivered = _c.v1255_delivered }
end

function V._reset()
   _installed, _on, _v1255 = false, false, false
   _small, _alarm, _subs = {}, {}, {}
   for k in pairs(_c) do _c[k] = 0 end
   V.RADIUS = 32
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v1172_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v1172_fix', true) == false then
      log:always('PATCH v1172_fix SKIPPED (kill switch mods.aoc.v1172_fix=false)')
      log:always('PATCH v1255_fix SKIPPED (v1172_fix is off)')
      return
   end
   local ok, err = pcall(function()
      assert(type(_radiant.csg.Cube3i) ~= 'nil' and type(_radiant.csg.Point3i) ~= 'nil', 'Cube3i or Point3i missing')
      assert(type(stonehearth.player) == 'table' and type(stonehearth.player.get_non_npc_players) == 'function', 'player service missing')
      local r = tonumber(radiant.util.get_config('v1172_radius', V.RADIUS)) or V.RADIUS
      r = math.floor(r)
      assert(r >= 16 and r <= 63, 'radius ' .. tostring(r) .. ' is outside 16..63')
      V.RADIUS = r
   end)
   if not ok then
      log:always('PATCH v1172_fix SKIPPED err=%s', tostring(err))
      log:always('PATCH v1255_fix SKIPPED (v1172_fix is off)')
      return
   end
   _on = true
   pcall(function() MPGate.subscribe('v1172', function() pcall(_restore_all) end) end)
   radiant.events.listen(radiant, 'radiant:save', function() pcall(V.on_save) end)
   radiant.events.listen(radiant, 'radiant:game_loaded', function() pcall(V.scan) end)
   V._deps.interval('aoc v1172 sight', V.POLL_MS, function() pcall(V.scan) end)
   pcall(function() require('lib.perf_counters').register('v1172', _c) end)
   log:always('PATCH v1172_fix INSTALLED (citizens without a combat or hunter role see %d blocks instead of their own; their own sight is put back inside every save; MP runs stock)', V.RADIUS)
   V._v1255_install()
end

function V._v1255_install()
   if radiant.util.get_config('v1255_fix', true) == false then
      log:always('PATCH v1255_fix SKIPPED (kill switch mods.aoc.v1255_fix=false)')
      return
   end
   local orders = 'within the walk every 5 s'
   local ok, err = pcall(function()
      assert(type(stonehearth.town) == 'table' and type(stonehearth.town.get_town) == 'function', 'town service missing')
      assert(type(radiant.entities.is_in_combat) == 'function', 'is_in_combat missing')
      -- a command issued to a unit gives it its own sight before the command's task starts (narrow pass-through)
      local C = radiant.mods.require('stonehearth.services.server.combat_server_commands.combat_server_commands_service')
      if type(C) == 'table' and type(C._issue_command_to_unit) == 'function' and rawget(C, '_aoc_v1255') == nil then
         local stock = C._issue_command_to_unit
         C._aoc_v1255 = stock
         C._issue_command_to_unit = function(self, data, ...)
            if type(data) == 'table' and data.entity then pcall(V.on_order, data.entity) end
            return stock(self, data, ...)
         end
         orders = 'at once'
      end
   end)
   if not ok then
      log:always('PATCH v1255_fix SKIPPED err=%s', tostring(err))
      return
   end
   _v1255 = true
   log:always('PATCH v1255_fix INSTALLED (inside v1172: a fighter with hauling on sees %d blocks while its town is at peace; its own sight is back at the first threat, fight or alert, and at a command %s; MP runs stock)', V.RADIUS, orders)
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 6a08e1c8
