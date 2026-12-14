--[[
   V-443 cell (route aoc:drive_v443 via call_handlers/cell_dispatch_handler.lua, gated by mods.aoc.drive_rpc; harness
   only, server, disposable worlds). Four disposable oak logs (player_1) host four PRIVATE FoodAvailableObserver
   controllers created through the live class (the fix leg's V-443 wrapper over V-424, or the control leg's V-424
   wrapper / ACE body). The logs' ids are registered in V443._cell_ids and V424._cell_ids before the observers exist, so
   every wakeup books cell_* counters of both modules and never a receipt. Each log has its own berry basket next to it.
   Village AI must not move the fixture: every log is AI-leased to itself (haulers and builders leave it in place) and
   every basket is AI-leased to its own log (hearthlings cannot take or eat it; only that log's food search can accept
   it, ItemSearch's lease check). Leases are never released: cleanup destroys the leased entities, so no lease-released
   event replays a natural search.
   Instance-level stand-ins on the private observers and the hosts' item-finder components only: _set_failure records
   the failure kind (a log must not raise the notification), _reset_timer counts and forwards to the class body,
   _on_started_looking counts timer arms, _wakeup counts and forwards to the live class slot (a wakeup whose host is no
   longer valid is counted as dead and not forwarded), find_reachable_entity_type counts the searches a wakeup starts
   (and calls without a location, which return the stock dummy handle).
   The setting stonehearth_ace.show_food_unfindable_notification of player_1 is flipped through ACE's single-setting
   service writer during the synchronous run and restored owner-exactly (the same entry table and value, or absent) in
   the same RPC; cleanup restores again if a snapshot is still held. A bulk upload that replaced the mod table meanwhile
   is left in place and reported.
     probe    composition (V-443 live / chain shape / getter owner / V-424 live / pinned chain) + counters + setting
     setup    { dx, dz } verify every site first, then the four hosts, their leases, baskets and observers
     run      synchronous: OFF: A wakeup, C wakeup 1; ON: B wakeup, C re-look + wakeup 2, D wakeup 1; OFF: D re-look +
              wakeup 2; restore. Per wakeup: searches started, location, fields, live searches, timer before/after
     state    per observer: resets, timer arms, wakeups, searches started (totals and since the run), dead wakeups,
              recorded failures, armed timer, live searches; host and basket validity
     cleanup  destroys the observers first (their timers stop), unregisters the cell ids, destroys any food search
              still registered on the hosts, then the baskets and the hosts; restores the setting if still held
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v443_cell'))
local Point3 = _radiant.csg.Point3
local OBS_URI = 'stonehearth:observers:food_available_observer'
local HOST_URI = 'stonehearth:resources:wood:oak_log'
local FOOD_URI = 'stonehearth:food:berries:berry_basket'
local OWNER = 'player_1'
local MODN, FIELD = 'stonehearth_ace', 'show_food_unfindable_notification'
local DESC = { 'food available ground', 'food available storage' }
local NAMES = { 'a', 'b', 'c', 'd' }
local COUNTS = { 'resets', 'arms', 'wakeups', 'finds', 'noloc', 'dead_wakeups', 'failures' }

local fx = { hosts = {}, obs = {}, ids = {}, state = {}, baskets = {} }

local function V()
   local m = require 'patches.v443_notifygate'   -- not a tail call: env.lua resolves the requiring module from this frame
   return m
end

local function V424()
   local ok, m = pcall(function()
      local x = require 'patches.v424_finderowner'
      return x
   end)
   if ok and type(m) == 'table' then return m end
   return nil
end

local function FAO()
   local m = radiant.mods.require('stonehearth.ai.observers.food_available_observer')
   return m
end

local function _counters(out)
   for k, v in pairs(V().counters) do out['v443_' .. k] = v end
end

local function _snap()
   local t = {}
   for k, v in pairs(V().counters) do t[k] = v end
   local m = V424()
   if m then for k, v in pairs(m.counters) do t['v424_' .. k] = v end end
   return t
end

local function _deltas(out, c0)
   for k, v in pairs(V().counters) do out['d_' .. k] = (tonumber(v) or 0) - (tonumber(c0[k]) or 0) end
   local m = V424()
   if m then
      for k, v in pairs(m.counters) do out['d_v424_' .. k] = (tonumber(v) or 0) - (tonumber(c0['v424_' .. k]) or 0) end
   end
end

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

local function _fields(o)
   return (o._ground_if ~= nil and 'G' or '-') .. (o._storage_if ~= nil and 'S' or '-')
end

local function _valid(e)
   return e ~= nil and e:is_valid()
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

-- the setting read exactly as the notification and the gate read it
local function _read()
   return stonehearth.client_state:get_client_gameplay_setting(OWNER, MODN, FIELD, true)
end

local function _mod_table()
   local st = stonehearth.client_state:get_client_states()[OWNER]
   assert(st, 'no client state for ' .. OWNER)
   local all = st._sv._gameplay_settings
   assert(type(all) == 'table' and type(all[MODN]) == 'table', 'no uploaded ' .. MODN .. ' settings for ' .. OWNER)
   return all[MODN]
end

local function _snapshot_setting()
   if fx.saved then return end
   local mod = _mod_table()
   local e = mod[FIELD]
   fx.saved = { mod = mod, entry = e, had = e ~= nil, value = e and e.value, read = _read() }
end

-- ACE's single-setting writer (service -> state:set_gameplay_setting -> _set_gameplay_setting)
local function _set(v)
   stonehearth.client_state:set_client_gameplay_setting(OWNER, MODN, FIELD, v)
end

-- 'restored' | 'replaced' (a bulk upload replaced the mod table: the newer table stays) | 'none'
local function _restore_setting()
   local sv = fx.saved
   if not sv then return 'none' end
   fx.saved = nil
   local ok, mod = pcall(_mod_table)
   if not ok or not rawequal(mod, sv.mod) then return 'replaced' end
   if sv.had then
      sv.entry.value = sv.value
      mod[FIELD] = sv.entry
   else
      mod[FIELD] = nil
   end
   return 'restored'
end

local function _count_finds(i, host)
   local comp = host:add_component('stonehearth:item_finder')
   local base = comp.find_reachable_entity_type
   local st = fx.state[i]
   comp.find_reachable_entity_type = function(self, location, ...)
      st.finds = st.finds + 1
      if location == nil then st.noloc = st.noloc + 1 end
      return base(self, location, ...)
   end
end

local function _observer(i, host)
   local obs = radiant.create_controller(OBS_URI, host)
   assert(obs, 'create_controller returned nil')
   local st = fx.state[i]
   obs._set_failure = function(self, kind)
      self._failures[kind] = true
      st.failures = st.failures + 1
      st.kinds = st.kinds .. tostring(kind)
   end
   obs._reset_timer = function(self, ...)
      st.resets = st.resets + 1
      return FAO()._reset_timer(self, ...)
   end
   obs._on_started_looking = function(self, ...)
      local before = self._looking_timeout
      local r = FAO()._on_started_looking(self, ...)
      if before == nil and self._looking_timeout ~= nil then st.arms = st.arms + 1 end
      return r
   end
   obs._wakeup = function(self, ...)
      if not _valid(host) then
         -- fixture lost: never run a wakeup on a dead host
         st.dead_wakeups = st.dead_wakeups + 1
         if self._looking_timeout then
            self._looking_timeout:destroy()
            self._looking_timeout = nil
         end
         return
      end
      st.wakeups = st.wakeups + 1
      return FAO()._wakeup(self, ...)
   end
   return obs
end

function CELL.probe(arg)
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      local Vm, C, m = V(), FAO(), V424()
      local slot = type(C) == 'table' and rawget(C, '_wakeup') or nil
      out.fix_live_n = (type(C) == 'table' and rawget(C, '_aoc_v443') == true and rawequal(slot, Vm.wakeup)) and 1 or 0
      out.v424_live_n = (type(C) == 'table' and rawget(C, '_aoc_v424') == true) and 1 or 0
      out.chain_pinned_n = (Vm._matches(slot, Vm.PINS.wakeup_ace) or Vm._matches(slot, Vm.PINS.wakeup_v424)) and 1 or 0
      out.shape = tostring(Vm.shape)
      out.getter_owner = tostring(Vm.getter_owner)
      out.v145_n = (type(C) == 'table' and rawget(C, '_sperf_v145') == true) and 1 or 0
      out.mp_latched_n = require('lib.mp_gate').latched() and 1 or 0
      out.v424_n = m and 1 or 0
      out.v424_pending = m and #m._pending or -1
      out.setting = tostring(_read())
      local okS = pcall(_mod_table)
      out.store_n = okS and 1 or 0
      out.held_n = fx.saved and 1 or 0
      out.nonce = tostring(radiant.util.get_config('v443_nonce', 'none'))
      _counters(out)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.setup(arg)
   local out = { ok_n = 0, err = '', host_leases = 0, basket_leases = 0 }
   local ok, err = pcall(function()
      assert(fx.hosts[1] == nil, 'fixture already armed; cleanup first')
      local Vm, m = V(), V424()
      local dx = tonumber(arg and arg.dx) or 14
      local dz = tonumber(arg and arg.dz) or 14
      -- 1. verify every site and the store before the first mutation
      local o = _origin()
      local offs = { { 0, 0 }, { 0, 6 }, { 6, 0 }, { 6, 6 } }
      local sites, food = {}, {}
      for i, d in ipairs(offs) do
         sites[i] = _ground(o, dx + d[1], dz + d[2])
         food[i] = _ground(o, dx + d[1] + 2, dz + d[2] + 1)
      end
      assert(stonehearth.catalog:get_catalog_data(FOOD_URI) and stonehearth.catalog:get_catalog_data(FOOD_URI).food_satisfaction,
         FOOD_URI .. ' has no catalog food_satisfaction')
      _mod_table()
      -- 2. hosts (ids registered before the observers exist), self-leased; baskets leased to their host
      fx.state = {}
      for i, p in ipairs(sites) do
         local st = { kinds = '' }
         for _, k in ipairs(COUNTS) do st[k] = 0 end
         fx.state[i] = st
         local h = radiant.entities.create_entity(HOST_URI, { owner = OWNER })
         Vm._cell_ids[h:get_id()] = true
         if m then m._cell_ids[h:get_id()] = true end
         fx.ids[#fx.ids + 1] = h:get_id()
         fx.hosts[i] = h
         radiant.terrain.place_entity_at_exact_location(h, p)
         if stonehearth.ai:acquire_ai_lease(h, h) then out.host_leases = out.host_leases + 1 end
         local b = radiant.entities.create_entity(FOOD_URI, { owner = OWNER })
         fx.baskets[i] = b
         radiant.terrain.place_entity_at_exact_location(b, food[i])
         if stonehearth.ai:acquire_ai_lease(b, h) then out.basket_leases = out.basket_leases + 1 end
         _count_finds(i, h)
      end
      for i, h in ipairs(fx.hosts) do fx.obs[i] = _observer(i, h) end
      out.hosts = #fx.hosts
      out.observers = #fx.obs
      local nb = 0
      for _, b in ipairs(fx.baskets) do if _valid(b) then nb = nb + 1 end end
      out.baskets = nb
      out.cell_ids = #fx.ids
      out.v424_ids_n = m and 1 or 0
      out.sites = string.format('a=%s b=%s c=%s d=%s', tostring(sites[1]), tostring(sites[2]), tostring(sites[3]), tostring(sites[4]))
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   log:always('V443CELL setup ok=%d hosts=%s baskets=%s leases=%s/%s sites=%s err=%s', out.ok_n, tostring(out.hosts), tostring(out.baskets),
      tostring(out.host_leases), tostring(out.basket_leases), tostring(out.sites), out.err)
   return out
end

-- one wakeup as the triggered timer would run it: arm through the stock looking event, then the observer's slot
local function _wake(i, out, tag)
   local o, h, st = fx.obs[i], fx.hosts[i], fx.state[i]
   o:_on_started_looking()
   out[tag .. '_armed_before'] = o._looking_timeout ~= nil and 1 or 0
   out[tag .. '_loc_n'] = (_valid(h) and radiant.entities.get_world_grid_location(h) ~= nil) and 1 or 0
   local f0, n0 = st.finds, st.noloc
   o:_wakeup()
   out[tag .. '_finds'] = st.finds - f0
   out[tag .. '_noloc'] = st.noloc - n0
   out[tag .. '_armed_after'] = o._looking_timeout ~= nil and 1 or 0
   out[tag .. '_fields'] = _fields(o)
   out[tag .. '_live'] = _live(_searches(h))
end

function CELL.run(arg)
   local out = { ok_n = 0, err = '' }
   local c0 = _snap()
   local ok, err = pcall(function()
      assert(fx.obs[4], 'no fixture; setup first')
      _snapshot_setting()
      out.read_before = tostring(fx.saved.read)
      _set(false)
      out.read_off = tostring(_read())
      _wake(1, out, 'a')
      _wake(3, out, 'c1')
      _set(true)
      out.read_on = tostring(_read())
      _wake(2, out, 'b')
      _wake(3, out, 'c2')
      _wake(4, out, 'd1')
      fx.d1 = _searches(fx.hosts[4])
      _set(false)
      _wake(4, out, 'd2')
      local n = 0
      for _, s in ipairs(fx.d1) do if s._item_finder == nil then n = n + 1 end end
      out.d1_destroyed = n
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   -- per-observer totals at the end of the run: the found phase is judged from here
   fx.run_end = {}
   for i, st in pairs(fx.state) do
      local t = {}
      for _, k in ipairs(COUNTS) do t[k] = st[k] end
      fx.run_end[i] = t
   end
   out.restore = _restore_setting()
   local okR, after = pcall(_read)
   if okR then out.read_after = tostring(after) else out.read_after = 'error: ' .. tostring(after) end
   _deltas(out, c0)
   log:always('V443CELL run ok=%d off=%s on=%s finds a=%s c1=%s b=%s c2=%s d1=%s d2=%s d1_destroyed=%s restore=%s read %s->%s | cell_skipped+%s cell_ran+%s skipped+%s err=%s',
      out.ok_n, tostring(out.read_off), tostring(out.read_on), tostring(out.a_finds), tostring(out.c1_finds), tostring(out.b_finds), tostring(out.c2_finds),
      tostring(out.d1_finds), tostring(out.d2_finds), tostring(out.d1_destroyed), tostring(out.restore), tostring(out.read_before), tostring(out.read_after),
      tostring(out.d_cell_skipped), tostring(out.d_cell_ran), tostring(out.d_skipped), out.err)
   return out
end

function CELL.state(arg)
   local out = { ok_n = 0, err = '', hosts_valid = 0, baskets_valid = 0, dead_wakeups = 0 }
   local ok, err = pcall(function()
      assert(fx.obs[4], 'no fixture')
      for i = 1, 4 do
         local st, nm, re = fx.state[i], NAMES[i], fx.run_end and fx.run_end[i]
         for _, k in ipairs(COUNTS) do
            out[k .. '_' .. nm] = st[k]
            out[k .. '_after_run_' .. nm] = re and (st[k] - re[k]) or -1
         end
         out['kinds_' .. nm] = st.kinds
         out['armed_' .. nm] = fx.obs[i]._looking_timeout ~= nil and 1 or 0
         out['live_' .. nm] = _live(_searches(fx.hosts[i]))
         if _valid(fx.hosts[i]) then out.hosts_valid = out.hosts_valid + 1 end
         if _valid(fx.baskets[i]) then out.baskets_valid = out.baskets_valid + 1 end
         out.dead_wakeups = out.dead_wakeups + st.dead_wakeups
      end
      out.run_n = fx.run_end and 1 or 0
      out.setting = tostring(_read())
      _counters(out)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.cleanup(arg)
   local out = { ok_n = 0, err = '', observers_destroyed = 0, timers_left = 0, leaked_destroyed = 0, left = 0, destroyed = 0, baskets_gone = 0 }
   local Vm, m = V(), V424()
   local ok, err = pcall(function()
      -- 1. observers first: their timers stop before any fixture entity goes away
      for _, obs in pairs(fx.obs) do
         obs:destroy()
         out.observers_destroyed = out.observers_destroyed + 1
         if obs._looking_timeout ~= nil then out.timers_left = out.timers_left + 1 end
      end
   end)
   -- 2. cell ids leave both modules' sets before the entities do
   for _, id in ipairs(fx.ids or {}) do
      Vm._cell_ids[id] = nil
      if m then m._cell_ids[id] = nil end
   end
   Vm._in_cell = false
   local ok2, err2 = pcall(function()
      -- 3. food searches still registered on the hosts, then the leased baskets and hosts (leases are not released:
      -- a release would replay natural searches waiting on the lease)
      for _, h in pairs(fx.hosts) do
         for _, s in ipairs(_searches(h)) do
            if s._item_finder ~= nil then
               s:destroy()
               out.leaked_destroyed = out.leaked_destroyed + 1
            end
         end
         out.left = out.left + _live(_searches(h))
      end
      for _, b in pairs(fx.baskets) do
         if _valid(b) then radiant.entities.destroy_entity(b) end
         if not _valid(b) then out.baskets_gone = out.baskets_gone + 1 end
      end
      for _, e in pairs(fx.hosts) do
         if _valid(e) then radiant.entities.destroy_entity(e) end
         if not _valid(e) then out.destroyed = out.destroyed + 1 end
      end
   end)
   if not ok then out.err = tostring(err) elseif not ok2 then out.err = tostring(err2) end
   out.restore = _restore_setting()
   out.cell_ids_left = 0
   for _ in pairs(Vm._cell_ids) do out.cell_ids_left = out.cell_ids_left + 1 end
   if m then for _ in pairs(m._cell_ids) do out.cell_ids_left = out.cell_ids_left + 1 end end
   out.v424_pending = m and #m._pending or 0
   fx = { hosts = {}, obs = {}, ids = {}, state = {}, baskets = {} }
   out.ok_n = (ok and ok2) and 1 or 0
   log:always('V443CELL cleanup ok=%d observers=%d timers_left=%d leaked_destroyed=%d left=%d destroyed=%d baskets_gone=%d restore=%s err=%s', out.ok_n,
      out.observers_destroyed, out.timers_left, out.leaked_destroyed, out.left, out.destroyed, out.baskets_gone, tostring(out.restore), out.err)
   return out
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v443_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file dc8633e2
