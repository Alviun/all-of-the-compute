--[[
   V-693 real carrier (route aoc:drive_v693 via call_handlers/cell_dispatch_handler.lua, gated by mods.aoc.drive_rpc;
   harness only). A disposable citizen whose AI is parked in a cell-owned top-priority hold; its LIVE AIComponent
   instance and the LIVE class method (V-693's wrapper in the fix leg, AOC z20 in the control leg). The cell puts a
   counting proxy mob into z20's _sperf_mob_cache slot of that one instance (the only reader of the slot is z20 and
   V-693); the proxy's get_world_location returns cell points whose distance_to counts calls, so the distance test the
   original runs is observable. The real mob is put back at the end of every command.
     real_setup   citizen + hold, z20 form and the saved cache value
     arms         A stale near x3, B stale far x3, C stale nil location x2, D live travel (flip at 80), E throwing
                  getter, F foreign instance setter x2; per arm: getter/distance counts, flag, origin id, error text
     nat_arm      the natural route: stale true, proxy in the slot, the REAL entity moved (its own transform trace)
     nat_read     proxy counts after the trace delivered; real mob restored
     real_cleanup hold removed, real mob restored, citizen destroyed
   After every command the real mob is back in the slot and a real origin is re-captured (set(false)).
   Provenance: arms and the natural window run under V693._cell_active (cell_skipped, never a receipt).
]]

local CELL = {}
local Point3 = _radiant.csg.Point3

local PLAYER = 'player_1'
local fx = {}
local P = nil     -- the proxy state

local Hold = radiant.class()
Hold.name = 'aoc v693 cell hold'
Hold.does = 'stonehearth:top'
Hold.args = {}
Hold.priority = 1
function Hold:start_thinking(ai, entity, args)
   ai:set_think_output()
end
function Hold:run(ai, entity, args)
   ai:suspend('aoc v693 cell hold')
end

local function _module()
   local V = require 'patches.v693_stalemove'
   return V
end

local function _class()
   return radiant.mods.require('stonehearth.components.ai.ai_component')
end

local function _proxy()
   local s = { getter = 0, dist = 0, loc = nil, throw = nil, pts = {} }
   for i = 0, 9 do
      local id = i
      s.pts[i] = { id = id, x = i * 20, y = 0, z = 0, distance_to = function(self, o)
         s.dist = s.dist + 1
         return math.sqrt((self.x - o.x) ^ 2 + (self.y - o.y) ^ 2 + (self.z - o.z) ^ 2)
      end }
   end
   s.mob = { get_world_location = function(self)
      s.getter = s.getter + 1
      if s.throw then error(s.throw, 0) end
      return s.loc
   end }
   return s
end

-- The real mob back in the slot, then a real origin re-captured through the live setter: a proxy point left as the
-- origin would reach the native Point3:distance_to on the citizen's next real position callback.
local function _restore_mob()
   if fx.aic then
      rawset(fx.aic, '_sperf_mob_cache', fx.real_mob)
      local ok = pcall(fx.aic.set_entity_state_is_stale, fx.aic, false)
      local cap = rawget(fx.aic, '_last_captured_location')
      fx.restore_ok = ok and not (type(cap) == 'table' and cap.distance_to ~= nil and cap.id ~= nil)
   end
end

local function _digest(tag)
   local cap = rawget(fx.aic, '_last_captured_location')
   return { getter = P.getter, dist = P.dist, stale = tostring(rawget(fx.aic, '_entity_state_is_stale')),
            cap = (type(cap) == 'table' and cap.id ~= nil) and tostring(cap.id) or (cap and 'real' or 'nil') }
end

function CELL.real_setup(arg)
   local out = { cell_ok = 0 }
   local ok, err = pcall(function()
      assert(fx.citizen == nil, 'carrier already armed; real_cleanup first')
      local C = _class()
      assert(type(C) == 'table', 'AIComponent missing')
      assert(rawget(C, '_sperf_z20') == true, 'z20 not installed: the proxy slot does not exist')
      out.fix_live_n = rawget(C, '_aoc_v693') == 'fix' and 1 or 0
      out.owner = tostring(rawget(C, '_aoc_v693') or 'z20')
      local town = stonehearth.town:get_town(PLAYER)
      local o = town and town:get_landing_location()
      assert(o, 'no landing location')
      local at = radiant.terrain.get_point_on_terrain(Point3(o.x + 18, 0, o.z - 14))
      local c = stonehearth.population:get_population(PLAYER):create_new_citizen()
      fx.citizen = c
      radiant.terrain.place_entity(c, at)
      fx.at = at
      local aic = c:get_component('stonehearth:ai')
      assert(aic, 'citizen without an AI component')
      aic:add_custom_action(Hold)
      fx.hold = true
      fx.aic = aic
      -- the instance resolves the live class methods (no instance overrides)
      out.identity_n = (rawequal(aic._on_position_changed, rawget(C, '_on_position_changed')) and rawget(aic, '_on_position_changed') == nil
         and rawget(aic, 'set_entity_state_is_stale') == nil) and 1 or 0
      -- z20 fills the slot at the first lookup (activate's set(false)); an empty slot gets the real mob
      fx.real_mob = rawget(aic, '_sperf_mob_cache') or c:get_component('mob')
      out.cache_filled_n = rawget(aic, '_sperf_mob_cache') ~= nil and 1 or 0
      out.cell_ok = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

-- one arm: origin pts[0] captured through the live setter, then the scripted flag and callbacks
local function _arm(name, stale, locs, opts)
   opts = opts or {}
   local aic = fx.aic
   P = _proxy()
   rawset(aic, '_sperf_mob_cache', P.mob)
   P.loc = P.pts[0]
   aic:set_entity_state_is_stale(false)
   if stale then aic:set_entity_state_is_stale(true) end
   local foreign = 0
   if opts.foreign then
      local C = _class()
      local real = rawget(C, 'set_entity_state_is_stale')
      rawset(aic, 'set_entity_state_is_stale', function(self, v) foreign = foreign + 1; return real(self, v) end)
   end
   P.getter, P.dist = 0, 0
   local errs = {}
   for _, i in ipairs(locs) do
      if i == 'nil' then P.loc = nil else P.loc = P.pts[i] end
      P.throw = opts.throw
      local okc, e = pcall(aic._on_position_changed, aic)
      if not okc then errs[#errs + 1] = tostring(e) end
   end
   P.throw = nil
   if opts.foreign then rawset(aic, 'set_entity_state_is_stale', nil) end
   local d = _digest(name)
   d.errs = table.concat(errs, ';')
   d.foreign = foreign
   _restore_mob()
   return d
end

function CELL.arms(arg)
   local out = { cell_ok = 0 }
   local V = _module()
   local c0 = {}
   for k, v in pairs(V.counters) do c0[k] = v end
   V._cell_active = true
   local ok, err = pcall(function()
      assert(fx.aic, 'no carrier')
      local function put(tag, d)
         for k, v in pairs(d) do out[tag .. '_' .. k] = v end
      end
      put('a', _arm('a', true, { 1, 2, 1 }))
      put('b', _arm('b', true, { 5, 7, 9 }))
      put('c', _arm('c', true, { 'nil', 'nil' }))
      put('d', _arm('d', false, { 1, 2, 4 }))
      put('e', _arm('e', true, { 3 }, { throw = 'AOC_V693_CELL_GETTER_FAULT' }))
      put('f', _arm('f', true, { 5, 7 }, { foreign = true }))
      out.cell_ok = 1
   end)
   V._cell_active = false
   _restore_mob()
   if not ok then out.err = tostring(err) end
   for k, v in pairs(V.counters) do out['d_' .. k] = v - (c0[k] or 0) end
   return out
end

function CELL.nat_arm(arg)
   local out = { cell_ok = 0 }
   local ok, err = pcall(function()
      assert(fx.aic, 'no carrier')
      local V = _module()
      fx.nat_c0 = {}
      for k, v in pairs(V.counters) do fx.nat_c0[k] = v end
      V._cell_active = true
      P = _proxy()
      rawset(fx.aic, '_sperf_mob_cache', P.mob)
      P.loc = P.pts[0]
      fx.aic:set_entity_state_is_stale(false)
      fx.aic:set_entity_state_is_stale(true)
      P.loc = P.pts[2]
      P.getter, P.dist = 0, 0
      -- the REAL entity moves: its own transform trace calls the live class method
      local dest = radiant.terrain.get_point_on_terrain(Point3(fx.at.x + 3, 0, fx.at.z + 2))
      radiant.entities.move_to(fx.citizen, dest)
      out.sync_getter = P.getter
      out.cell_ok = 1
   end)
   if not ok then
      out.err = tostring(err)
      _module()._cell_active = false
      _restore_mob()
   end
   return out
end

function CELL.nat_read(arg)
   local out = { cell_ok = 0 }
   local V = _module()
   local ok, err = pcall(function()
      assert(P and fx.nat_c0, 'nat_arm first')
      local d = _digest('nat')
      for k, v in pairs(d) do out['n_' .. k] = v end
      out.cell_ok = 1
   end)
   V._cell_active = false
   _restore_mob()
   if not ok then out.err = tostring(err) end
   for k, v in pairs(V.counters) do out['d_' .. k] = v - ((fx.nat_c0 and fx.nat_c0[k]) or 0) end
   out.delivered = V.counters.delivered or 0
   out.natural_skipped = V.counters.skipped or 0
   fx.nat_c0 = nil
   return out
end

function CELL.real_cleanup()
   local out = { cell_ok = 0, destroyed = 0 }
   local errs = {}
   local function try(label, fn)
      local okd, ed = pcall(fn)
      if not okd then errs[#errs + 1] = label .. ': ' .. tostring(ed) end
   end
   _module()._cell_active = false
   try('mob', function()
      _restore_mob()
      out.mob_restored_n = (fx.aic == nil or (rawget(fx.aic, '_sperf_mob_cache') == fx.real_mob and fx.restore_ok)) and 1 or 0
   end)
   try('citizen', function()
      if fx.citizen and fx.citizen:is_valid() then
         if fx.hold then fx.citizen:get_component('stonehearth:ai'):remove_custom_action(Hold) end
         radiant.entities.destroy_entity(fx.citizen)
         out.destroyed = out.destroyed + 1
         out.citizen_gone_n = fx.citizen:is_valid() and 0 or 1
      end
   end)
   out.cleanup_err = table.concat(errs, ' | ')
   fx = {}
   P = nil
   out.cell_ok = 1
   return out
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v693_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 426ada39
