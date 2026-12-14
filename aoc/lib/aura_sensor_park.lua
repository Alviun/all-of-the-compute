--[[
   Shared by V-1589 (ACE's herbalist planters, sensor 'range') and V-1590 (unlit ACE heating lamps, sensor 'warmth'):
   a named sensor that only an aura buff reads is parked while nothing on its entity reads it.

   The engine queues a sensor when anything moves in the 16-block tiles its cube touches and then tests everything in
   those tiles. A planter's range sensor is read only by its tending aura (ACE tended_planter_buff.json, sensor_name
   'range', a 12 h buff a tending adds); a heating lamp's warmth sensor only by its warmth aura
   (warmth_source_buff.json, sensor_name 'warmth', which ACE's lamp adds when lit and removes when put out,
   ace_lamp_component.lua:234-270). Without that buff the engine still tests the sensor for nothing.

   How. A kind names its sensor and which entities it covers. Every covered entity whose sensor cube holds the entity's
   own position gets a one-block cube 64 blocks above it while nothing on it reads the sensor, as V-1574 does with
   pasture animals' sight. A reader is: a buff whose script_info names the sensor (stock aura_buff.lua:27-29 reads
   script_info.sensor_name), a component that traces sensor contents (READER_COMPONENTS), or anything of
   that which cannot be read; and an aura the entity's own data can add that pulses at once (pulse_immediately) on the
   sensor, since such a pulse would read the parked cube. A parked entity is woken by its own buff event: the
   'stonehearth:buff_added' trigger (async, the same server loop) puts the cube back when a reader appeared, long
   before the aura's first pulse (tending 30 game minutes, warmth 20, stock default 15). A walk every POLL_MS does the
   rest: new entities, buffs that ended, entities gone. Owner-exact: only a cube that holds the entity's own position is
   parked and only a cube that still is the parked one is put back. The cube is a saved field of the sensor, so every
   own cube is put back inside radiant:save before the serializer reads it, and whenever a kind is switched off or the
   session latches multiplayer: a save never carries a parked cube. A parked cube found without a record after a load
   is put back from the radius in the entity's data. Entities are found by radiant:entity:post_create (lib.post_create)
   and, as a loaded game brings its entities without post_create, one walk of the world at radiant:game_loaded shared
   by every kind.
]]

local MPGate = require 'lib.mp_gate'

local P = {}
P.POLL_MS = 5000
P.PARK_MN = { 0, 64, 0 }
P.PARK_MX = { 1, 65, 1 }
-- components that read a sensor's contents (every trace_contents in the game, ACE and radiant: observers, the sensor AI
-- injector, doors, defense zones, damage auras); an entity carrying one is never parked
P.READER_COMPONENTS = { 'stonehearth:observers', 'stonehearth:sensor_ai_injector', 'stonehearth:door', 'stonehearth:defense_zone',
                        'stonehearth:damage_aura' }

P._deps = {
   interval = function(reason, ms, fn) return radiant.set_realtime_interval(reason, ms, fn) end,
   all = function() return _radiant.sim.get_all_entities() end,
   load_json = function(uri) return radiant.resources.load_json(uri, true, false) end,
   listen = function(e, event, fn) return radiant.events.listen(e, event, fn) end,
   sensor_radius = function(entity, name)
      local data = radiant.entities.get_component_data(entity, 'sensor_list')
      local s = type(data) == 'table' and type(data.sensors) == 'table' and data.sensors[name] or nil
      return type(s) == 'table' and tonumber(s.radius) or nil
   end,
}

local _kinds = {}          -- in the order made
local _hooked = false

local function _cube(mn, mx)
   local C, Pt = _radiant.csg.Cube3i, _radiant.csg.Point3i
   return C(Pt(mn[1], mn[2], mn[3]), Pt(mx[1], mx[2], mx[3]))
end

local function _bounds(c)
   return { c.min.x, c.min.y, c.min.z }, { c.max.x, c.max.y, c.max.z }
end

local function _is(c, mn, mx)
   return c.min.x == mn[1] and c.min.y == mn[2] and c.min.z == mn[3]
      and c.max.x == mx[1] and c.max.y == mx[2] and c.max.z == mx[3]
end

local _buff_info = {}      -- buff uri -> script_info table or false
function P.buff_info(uri)
   local v = _buff_info[uri]
   if v == nil then
      local ok, json = pcall(P._deps.load_json, uri)
      v = (ok and type(json) == 'table' and type(json.script_info) == 'table') and json.script_info or false
      _buff_info[uri] = v
   end
   return v or nil
end

-- does a buff of this uri pulse at once on `sensor`
function P.pulses_at_once(uri, sensor)
   local info = type(uri) == 'string' and P.buff_info(uri) or nil
   return info ~= nil and info.pulse_immediately == true and info.sensor_name == sensor
end

-- one kind: cfg = { name, sensor, covers(entity) -> bool, immediate(entity, sensor) -> bool, receipt(n, readers) -> text }
function P.kind(cfg)
   local K = { cfg = cfg, _cell_active = false }
   local log = require('lib.quiet_log').wrap(radiant.log.create_logger(cfg.name))
   local _on = false
   local _reg = {}      -- id -> entity
   local _parked = {}   -- id -> { entity, mn, mx, listener }
   local _c = { covered = 0, parked = 0, applied = 0, restored = 0, woken = 0, readers = 0, saves = 0, healed = 0, gone = 0,
                faults = 0, delivered = 0 }
   K.counters = _c
   local SENSOR = cfg.sensor

   local function _sensor(e)
      local sl = e:get_component('sensor_list')
      return sl and sl:get_sensor(SENSOR)
   end

   -- what on the entity reads (or may read) the sensor, or nil; anything that cannot be read counts as a reader
   function K.reader(e)
      for _, name in ipairs(P.READER_COMPONENTS) do
         if e:get_component(name) then return 'component' end
      end
      local bc = e:get_component('stonehearth:buffs')
      if bc then
         local sv = bc._sv
         local buffs = type(sv) == 'table' and sv.buffs or nil
         if type(buffs) ~= 'table' then return 'buffs' end
         for _, buff in pairs(buffs) do
            local okj, json = pcall(function() return buff:get_json() end)
            if not okj or type(json) ~= 'table' then return 'buffs' end
            local info = json.script_info
            if type(info) == 'table' and info.sensor_name == SENSOR then return 'aura' end
         end
      end
      local oki, imm = pcall(cfg.immediate, e, SENSOR)
      if not oki or imm then return 'immediate' end
      return nil
   end

   local function _drop_listener(rec)
      local h = rec.listener
      rec.listener = nil
      if h then pcall(function() h:destroy() end) end
   end

   local function _restore(id, rec)
      _parked[id] = nil
      _c.parked = _c.parked - 1
      _drop_listener(rec)
      local e = rec.entity
      if not (e and e:is_valid()) then return end
      local s = _sensor(e)
      if not s then return end
      -- owner-exact: only the cube this module set
      if not _is(s:get_cube(), P.PARK_MN, P.PARK_MX) then return end
      s:set_cube(_cube(rec.mn, rec.mx))
      _c.restored = _c.restored + 1
   end

   local function _restore_all()
      for id, rec in pairs(_parked) do
         if not pcall(_restore, id, rec) then
            _parked[id] = nil
            _c.faults = _c.faults + 1
         end
      end
      _c.parked = 0
      for _ in pairs(_parked) do _c.parked = _c.parked + 1 end
   end

   -- the entity's own buff event: a reader puts the cube back at once
   local function _on_buff_added(id)
      local rec = _parked[id]
      if not rec then return end
      local e = rec.entity
      if not (e and e:is_valid()) then
         _restore(id, rec)
         return
      end
      if K.reader(e) ~= nil then
         _restore(id, rec)
         _c.woken = _c.woken + 1
      end
   end

   local function _apply(e)
      local id = e:get_id()
      local s = _sensor(e)
      local rec = _parked[id]
      if not s then
         if rec then _restore(id, rec) end
         return
      end
      if K.reader(e) ~= nil then
         _c.readers = _c.readers + 1
         if rec then _restore(id, rec) end
         return
      end
      local c = s:get_cube()
      if rec then
         if _is(c, P.PARK_MN, P.PARK_MX) then return end
         -- the sensor was replaced or its cube set by someone else: nothing here is this module's any more
         _parked[id] = nil
         _c.parked = _c.parked - 1
         _drop_listener(rec)
      end
      local mn, mx = _bounds(c)
      for i = 1, 3 do
         if not (mn[i] <= 0 and mx[i] >= 1) then return end
      end
      rec = { entity = e, mn = mn, mx = mx }
      -- listen before parking: a listener that cannot be made leaves the sensor as it is
      rec.listener = P._deps.listen(e, 'stonehearth:buff_added', function() _on_buff_added(id) end)
      s:set_cube(_cube(P.PARK_MN, P.PARK_MX))
      _parked[id] = rec
      _c.parked = _c.parked + 1
      _c.applied = _c.applied + 1
   end

   function K.consider(e)
      if not _on or not (e and e:is_valid()) then return end
      local id = e:get_id()
      if _reg[id] then return end
      if not e:get_component('sensor_list') then return end
      if cfg.covers(e) and _sensor(e) then
         _reg[id] = e
         _c.covered = _c.covered + 1
      end
   end

   function K.scan()
      if not _on then return end
      if MPGate.latched() then
         if next(_parked) ~= nil then _restore_all() end
         return
      end
      _c.readers = 0
      for id, e in pairs(_reg) do
         local ok = pcall(function()
            if e and e:is_valid() then
               _apply(e)
            else
               _reg[id] = nil
               _c.covered = _c.covered - 1
               _c.gone = _c.gone + 1
               local rec = _parked[id]
               if rec then _restore(id, rec) end
            end
         end)
         if not ok then _c.faults = _c.faults + 1 end
      end
      if _c.parked > 0 and _c.delivered == 0 and not K._cell_active then
         _c.delivered = 1
         pcall(function() log:always(cfg.receipt(_c.parked, _c.readers)) end)
      end
   end

   -- after a load: a parked cube without a record (a save should never carry one) is put back from the entity's data
   function K.heal()
      if not _on then return end
      for id, e in pairs(_reg) do
         pcall(function()
            if _parked[id] or not e:is_valid() then return end
            local s = _sensor(e)
            if not (s and _is(s:get_cube(), P.PARK_MN, P.PARK_MX)) then return end
            local r = P._deps.sensor_radius(e, SENSOR)
            if type(r) ~= 'number' or r < 1 then return end
            r = math.floor(r)
            s:set_cube(_cube({ -r, -r, -r }, { r + 1, r + 1, r + 1 }))
            _c.healed = _c.healed + 1
         end)
      end
   end

   function K.on_save()
      if next(_parked) == nil then return end
      _c.saves = _c.saves + 1
      _restore_all()
   end

   function K.set(on)
      _on = on == true
      if not _on then _restore_all() end
   end

   function K.is_on() return _on end
   function K.is_parked(e) return e ~= nil and _parked[e:get_id()] ~= nil end
   function K.each_covered(fn) for id, e in pairs(_reg) do fn(id, e) end end

   function K.state()
      local t = { on = _on and 1 or 0 }
      for k, v in pairs(_c) do t[k] = v end
      return t
   end

   function K._reset()
      _restore_all()
      _on = false
      _reg, _parked = {}, {}
      for k in pairs(_c) do _c[k] = 0 end
   end

   _kinds[#_kinds + 1] = K
   return K
end

-- shared listeners, once: post_create and the load walk feed every kind; save, multiplayer and the walk timer
function P.hook()
   if _hooked then return end
   _hooked = true
   require('lib.post_create').add('aura_sensor_park', function(ev)
      local e = ev and ev.entity
      if not e then return end
      for _, K in ipairs(_kinds) do pcall(K.consider, e) end
   end)
   radiant.events.listen(radiant, 'radiant:game_loaded', function()
      local any = false
      for _, K in ipairs(_kinds) do if K.is_on() then any = true end end
      if not any then return end
      for _, e in pairs(P._deps.all()) do
         if e and e:is_valid() and e:get_component('sensor_list') then
            for _, K in ipairs(_kinds) do pcall(K.consider, e) end
         end
      end
      for _, K in ipairs(_kinds) do pcall(K.heal); pcall(K.scan) end
   end)
   radiant.events.listen(radiant, 'radiant:save', function()
      for _, K in ipairs(_kinds) do pcall(K.on_save) end
   end)
   pcall(function()
      MPGate.subscribe('aura_sensor_park', function()
         for _, K in ipairs(_kinds) do pcall(K.scan) end
      end)
   end)
   P._deps.interval('aoc aura sensor park', P.POLL_MS, function()
      for _, K in ipairs(_kinds) do pcall(K.scan) end
   end)
end

function P._reset_all()
   for _, K in ipairs(_kinds) do pcall(K._reset) end
   _kinds = {}
   _hooked = false
   _buff_info = {}
end

return P
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file a7fc9573
