--[[
   V-424 cell (route aoc:drive_v424 via call_handlers/cell_dispatch_handler.lua, gated by mods.aoc.drive_rpc; harness
   only, server, disposable worlds). Two disposable oak logs (player_1) host two PRIVATE FoodAvailableObserver
   controllers created through the live class (the fix leg's wrapper or the pinned ACE body); the logs' ids are in
   V424._cell_ids before the observers exist, so every wakeup books cell_* counters and never the receipt. One real
   berry basket lies between the logs' positions. Instance-level stand-ins on the private observers only: _set_failure
   records the failure kind (a log must not raise the "where is the food" notification) and _reset_timer counts calls
   and forwards to the class body. The natural observers of the village are not touched.
     probe    composition (fix wrapper live / pinned ACE body, item-finder owner) + counters
     setup    { dx, dz } verify every site first, then the two hosts, their observers and the basket
     run      synchronous: moved (wakeup at A, re-look without a stop, move to B, wakeup) on host 1 and same-location
              (wakeup, re-look, wakeup) on host 2; reads the hosts' item-finder registries (live food searches, the
              first pair's searches destroyed or live, found callbacks per search, reuse) and the counter deltas
     state    found-driven resets and recorded failures per observer, live food searches per host
     cleanup  destroys the observers, any food search still registered on the fixture hosts (control-leg leaks),
              the hosts and the basket; unregisters the cell ids
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v424_cell'))
local Point3 = _radiant.csg.Point3
local OBS_URI = 'stonehearth:observers:food_available_observer'
local HOST_URI = 'stonehearth:resources:wood:oak_log'
local FOOD_URI = 'stonehearth:food:berries:berry_basket'
local OWNER = 'player_1'
local DESC = { 'food available ground', 'food available storage' }

local fx = { hosts = {}, obs = {}, ids = {} }

local function V()
   local m = require 'patches.v424_finderowner'   -- not a tail call: env.lua resolves the requiring module from this frame
   return m
end

local function FAO()
   local m = radiant.mods.require('stonehearth.ai.observers.food_available_observer')
   return m
end

local function _counters(out, prefix)
   for k, v in pairs(V().counters) do out[(prefix or 'v424_') .. k] = v end
end

local function _snap()
   local t = {}
   for k, v in pairs(V().counters) do t[k] = v end
   return t
end

local function _deltas(out, c0)
   for k, v in pairs(V().counters) do out['d_' .. k] = (tonumber(v) or 0) - (tonumber(c0[k]) or 0) end
end

-- every food search registered on the host's item finder (stock _item_searches or V-130 k6a _sperf_searches)
local function _searches(host)
   local list = {}
   local comp = host and host:is_valid() and host:get_component('stonehearth:item_finder')
   if not comp then return list end
   local function add(s)
      if type(s) == 'table' and (s._description == DESC[1] or s._description == DESC[2]) then list[#list + 1] = s end
   end
   for _, s in pairs(rawget(comp, '_item_searches') or {}) do add(s) end
   for _, byloc in pairs(rawget(comp, '_sperf_searches') or {}) do
      for _, byflags in pairs(byloc) do for _, s in pairs(byflags) do add(s) end end
   end
   return list
end

local function _live(list)
   local n = 0
   for _, s in ipairs(list) do if s._item_finder ~= nil then n = n + 1 end end
   return n
end

local function _cbs(list, desc)
   local n = 0
   for _, s in ipairs(list) do
      if s._description == desc then for _ in pairs(s._found_cbs or {}) do n = n + 1 end end
   end
   return n
end

local function _origin()
   local town = stonehearth.town:get_town(OWNER)
   local o = town and town:get_landing_location()
   assert(o, 'no landing location')
   return o
end

local function _ground(o, dx, dz)
   local p = radiant.terrain.get_point_on_terrain(Point3(o.x + dx, o.y, o.z + dz))
   assert(p, 'no terrain point at ' .. tostring(dx) .. ',' .. tostring(dz))
   return p
end

-- the private observer: the live class through the controller system, with the two cell-only stand-ins
local function _observer(i, host)
   local obs = radiant.create_controller(OBS_URI, host)
   assert(obs, 'create_controller returned nil')
   local st = { resets = 0, failures = 0, kinds = '' }
   fx.state[i] = st
   obs._set_failure = function(self, kind)
      self._failures[kind] = true
      st.failures = st.failures + 1
      st.kinds = st.kinds .. tostring(kind)
   end
   obs._reset_timer = function(self, ...)
      st.resets = st.resets + 1
      return FAO()._reset_timer(self, ...)
   end
   return obs
end

function CELL.probe(arg)
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      local Vm, C = V(), FAO()
      out.fix_live_n = (type(C) == 'table' and rawget(C, '_aoc_v424') == true and rawget(C, '_wakeup') == Vm.wakeup) and 1 or 0
      out.stock_pinned_n = (type(C) == 'table' and Vm._matches(rawget(C, '_wakeup'), Vm.PINS.wakeup)) and 1 or 0
      -- V-145 (v570_wins.lua, installed unconditionally) releases the current pair on observer destroy
      out.v145_n = (type(C) == 'table' and rawget(C, '_sperf_v145') == true) and 1 or 0
      if out.fix_live_n == 1 then
         out.find_owner = tostring(Vm.find_owner)
      else
         local okP, f, o2 = pcall(Vm._resolve)
         out.find_owner = okP and tostring(o2) or ('unresolved: ' .. tostring(f))
      end
      out.mp_latched_n = require('lib.mp_gate').latched() and 1 or 0
      out.pending = #Vm._pending
      out.nonce = tostring(radiant.util.get_config('v424_nonce', 'none'))
      _counters(out)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.setup(arg)
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      assert(fx.hosts[1] == nil, 'fixture already armed; cleanup first')
      local Vm = V()
      local dx = tonumber(arg and arg.dx) or 14
      local dz = tonumber(arg and arg.dz) or 14
      -- 1. verify every site before the first mutation
      local o = _origin()
      local a1 = _ground(o, dx, dz)
      local b1 = _ground(o, dx + 4, dz)
      local f = _ground(o, dx + 2, dz + 2)
      local a2 = _ground(o, dx, dz + 8)
      assert(stonehearth.catalog:get_catalog_data(FOOD_URI) and stonehearth.catalog:get_catalog_data(FOOD_URI).food_satisfaction,
         FOOD_URI .. ' has no catalog food_satisfaction')
      -- 2. hosts (ids registered before the observers exist), observers, basket
      fx.state = {}
      fx.sites = { a1 = a1, b1 = b1, a2 = a2, f = f }
      for i, p in ipairs({ a1, a2 }) do
         local h = radiant.entities.create_entity(HOST_URI, { owner = OWNER })
         Vm._cell_ids[h:get_id()] = true
         fx.ids[#fx.ids + 1] = h:get_id()
         fx.hosts[i] = h
         radiant.terrain.place_entity_at_exact_location(h, p)
      end
      for i, h in ipairs(fx.hosts) do fx.obs[i] = _observer(i, h) end
      fx.basket = radiant.entities.create_entity(FOOD_URI, { owner = OWNER })
      radiant.terrain.place_entity_at_exact_location(fx.basket, f)
      out.hosts = #fx.hosts
      out.observers = #fx.obs
      out.basket_n = fx.basket:is_valid() and 1 or 0
      out.sites = string.format('a1=%s b1=%s a2=%s f=%s', tostring(a1), tostring(b1), tostring(a2), tostring(f))
      out.cell_ids = #fx.ids
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   log:always('V424CELL setup ok=%d hosts=%s sites=%s err=%s', out.ok_n, tostring(out.hosts), tostring(out.sites), out.err)
   return out
end

function CELL.run(arg)
   local out = { ok_n = 0, err = '' }
   local c0 = _snap()
   local ok, err = pcall(function()
      assert(fx.obs[1] and fx.obs[2], 'no fixture; setup first')
      local o1, h1 = fx.obs[1], fx.hosts[1]
      local o2, h2 = fx.obs[2], fx.hosts[2]
      -- moved: wakeup at A, a looking event without a stop, move to B, wakeup
      o1:_on_started_looking()
      out.m_armed_before_w1 = o1._looking_timeout ~= nil and 1 or 0
      o1:_wakeup()
      out.m_armed_after_w1 = o1._looking_timeout ~= nil and 1 or 0
      local p1 = _searches(h1)
      fx.p1 = p1
      out.m_p1 = #p1
      out.m_p1_live = _live(p1)
      local g1, s1 = o1._ground_if, o1._storage_if
      o1:_on_started_looking()
      out.m_rearmed = o1._looking_timeout ~= nil and 1 or 0
      radiant.terrain.place_entity_at_exact_location(h1, fx.sites.b1)
      out.m_moved_n = (radiant.entities.get_world_grid_location(h1) == fx.sites.b1) and 1 or 0
      o1:_wakeup()
      out.m_armed_after_w2 = o1._looking_timeout ~= nil and 1 or 0
      out.m_fields_new_n = (o1._ground_if ~= nil and o1._storage_if ~= nil and not rawequal(o1._ground_if, g1) and not rawequal(o1._storage_if, s1)) and 1 or 0
      local all1 = _searches(h1)
      out.m_live_after = _live(all1)
      local d = 0
      for _, s in ipairs(p1) do if s._item_finder == nil then d = d + 1 end end
      out.m_p1_destroyed = d
      out.m_ground_cbs, out.m_storage_cbs = _cbs(all1, DESC[1]), _cbs(all1, DESC[2])
      -- same location: wakeup, a looking event without a stop, wakeup
      o2:_on_started_looking()
      o2:_wakeup()
      local q1 = _searches(h2)
      out.s_q1 = #q1
      o2:_on_started_looking()
      o2:_wakeup()
      out.s_armed_after_w2 = o2._looking_timeout ~= nil and 1 or 0
      local q2 = _searches(h2)
      local same = #q1 == #q2
      if same then
         local set = {}
         for _, s in ipairs(q1) do set[s] = true end
         for _, s in ipairs(q2) do if not set[s] then same = false end end
      end
      out.s_reused_n = same and 1 or 0
      out.s_live = _live(q2)
      out.s_ground_cbs, out.s_storage_cbs = _cbs(q2, DESC[1]), _cbs(q2, DESC[2])
      out.s_failures = fx.state[2].failures
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   _deltas(out, c0)
   log:always('V424CELL run ok=%d moved live=%s p1_destroyed=%s cbs=%s/%s | same reused=%s live=%s cbs=%s/%s | cell_released+%s released+%s err=%s',
      out.ok_n, tostring(out.m_live_after), tostring(out.m_p1_destroyed), tostring(out.m_ground_cbs), tostring(out.m_storage_cbs),
      tostring(out.s_reused_n), tostring(out.s_live), tostring(out.s_ground_cbs), tostring(out.s_storage_cbs), tostring(out.d_cell_released),
      tostring(out.d_released), out.err)
   return out
end

function CELL.state(arg)
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      assert(fx.obs[1] and fx.obs[2], 'no fixture')
      for i = 1, 2 do
         local st = fx.state[i]
         out['resets' .. i] = st.resets
         out['failures' .. i] = st.failures
         out['kinds' .. i] = st.kinds
         out['armed' .. i] = fx.obs[i]._looking_timeout ~= nil and 1 or 0
         out['live' .. i] = _live(_searches(fx.hosts[i]))
      end
      local d = 0
      for _, s in ipairs(fx.p1 or {}) do if s._item_finder == nil then d = d + 1 end end
      out.p1_destroyed = d
      out.basket_valid_n = (fx.basket and fx.basket:is_valid()) and 1 or 0
      _counters(out)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.cleanup(arg)
   local out = { ok_n = 0, err = '', observers_destroyed = 0, leaked_destroyed = 0, left = 0, destroyed = 0 }
   local ok, err = pcall(function()
      for i, obs in pairs(fx.obs) do
         obs:destroy()
         out.observers_destroyed = out.observers_destroyed + 1
      end
      -- food searches still registered on the fixture hosts: the stock leg's superseded subscriptions
      for _, h in pairs(fx.hosts) do
         for _, s in ipairs(_searches(h)) do
            if s._item_finder ~= nil then
               s:destroy()
               out.leaked_destroyed = out.leaked_destroyed + 1
            end
         end
         out.left = out.left + _live(_searches(h))
      end
      for _, e in pairs(fx.hosts) do
         if e:is_valid() then radiant.entities.destroy_entity(e) end
         if not e:is_valid() then out.destroyed = out.destroyed + 1 end
      end
      if fx.basket then
         if fx.basket:is_valid() then radiant.entities.destroy_entity(fx.basket) end
         out.basket_gone_n = fx.basket:is_valid() and 0 or 1
      else
         out.basket_gone_n = 1
      end
   end)
   if not ok then out.err = tostring(err) end
   local Vm = V()
   for _, id in ipairs(fx.ids or {}) do Vm._cell_ids[id] = nil end
   Vm._in_cell = false
   out.cell_ids_left = 0
   for _ in pairs(Vm._cell_ids) do out.cell_ids_left = out.cell_ids_left + 1 end
   out.pending = #Vm._pending
   fx = { hosts = {}, obs = {}, ids = {} }
   out.ok_n = ok and 1 or 0
   log:always('V424CELL cleanup ok=%d observers=%d leaked_destroyed=%d left=%d destroyed=%d pending=%d err=%s', out.ok_n,
      out.observers_destroyed, out.leaked_destroyed, out.left, out.destroyed, out.pending, out.err)
   return out
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v424_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 4aae3417
