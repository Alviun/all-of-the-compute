--[[
   V-221 PerceptionHub (gate mods.aoc.v221_hub, default ON since G-725 /
   R-221: R290 materiality, R291/R292 live semantic shadow 69/69 and the
   offline shadow cell 11/11; explicit false disables): one native
   sight-sensor trace per citizen instead of three or four.

   Four first-party subscribers open their own `sensor:trace_contents(...)`
   on the same 'sight' sensor: AggroObserver (aggro_observer.lua:52-65,
   initial push), ACE FindTargetObserver (find_target_observer.lua:37-70,
   NO initial push), PopulationFaction (population_faction.lua:717-754,
   initial push, non-NPC only) and FindHealableTargetObserver
   (find_healable_target_observer.lua:31-73, initial push). C-402 measured
   exactly Aggro+FindTarget+Population on all 23 village citizens.

   Form (research/V221_PERCEPTIONHUB_DESIGN.md): a transient, never-saved hub
   per citizen entity holding ONE native trace whose added/removed callbacks
   fan out to ordered subscriber proxies. Each proxy keeps its own on_added /
   on_removed, a DIRECTED push_object_state (replays the sensor's current
   contents to that proxy only, so FindTarget still gets no initial push and
   Aggro's amenity replay reaches Aggro alone) and its own destroy; the last
   proxy to leave destroys the native trace. The four call sites are exact
   replicas of the stock/ACE bodies with the trace creation swapped for a hub
   proxy; everything else in them is verbatim. Any drifted body, foreign
   wrapper or unknown sensor shape is a loud SKIP that leaves stock in place.

   Contract limits kept: no avoid/threat subscribers, `radiant.entities.can_see`
   untouched, FindTarget never pushed, the existing AOC wrappers on other
   observer methods untouched (only these four creation bodies are owned).
]]

local V221 = {}

local quiet_log = require('lib.quiet_log')   -- V-1391: also used per find_target observer below
local log = quiet_log.wrap(radiant.log.create_logger('v221'))
local _installed = false

V221.counters = {
   hubs = 0,            -- hubs created (one per citizen sensor)
   hubs_rm = 0,         -- hubs torn down (last proxy left)
   subs = 0,            -- proxies created
   unsubs = 0,          -- proxies destroyed
   native_fires = 0,    -- native added/removed callbacks
   fanout = 0,          -- subscriber callbacks delivered
   pushes = 0,          -- directed push_object_state replays
   pushed_items = 0,    -- items replayed by directed pushes
   skipped_dead = 0,    -- fan-out targets that left mid-dispatch
   sensor_replaced = 0, -- a citizen's sight sensor object changed identity
   err = 0, snaps = 0,  -- snaps: subscriber-list copies made for dispatch (V-947)
}

local SITES = {
   aggro = { path = 'stonehearth.ai.observers.aggro_observer', method = '_add_sensor_trace',
             suffix = 'ai/observers/aggro_observer.lua', span = { 52, 65 } },
   find_target = { path = 'stonehearth.ai.observers.find_target_observer', method = 'activate',
                   suffix = 'ai/observers/find_target_observer.lua', span = { 37, 70 }, ace = true },
   population = { path = 'stonehearth.services.server.population.population_faction', method = '_monitor_citizen',
                  suffix = 'services/server/population/population_faction.lua', span = { 717, 754 } },
   -- ACE wraps the healer's activate (ace_find_healable_target_observer.lua:10-15)
   -- and keeps the stock body reachable as `_ace_old_activate`; the hub owns
   -- the STOCK body in either shape (see V221._healer_slot).
   healer = { path = 'stonehearth.ai.observers.find_healable_target_observer', method = 'activate',
              suffix = 'ai/observers/find_healable_target_observer.lua', span = { 31, 73 },
              ace_wrapper = { suffix = 'monkey_patches/ace_find_healable_target_observer.lua', span = { 10, 15 }, inner = '_ace_old_activate' } },
}

-- Which slot holds the stock healer body: 'activate' (vanilla) or the ACE
-- wrapper's saved '_ace_old_activate'. Returns slot name or nil + reason.
local function _healer_slot(C, site)
   local fn = rawget(C, 'activate')
   if type(fn) ~= 'function' then return nil, 'activate is missing or inherited' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d and d.source):gsub('^@', ''):gsub('\\', '/'):lower()
   local w = site.ace_wrapper
   if src:sub(-#w.suffix) == w.suffix then
      if d.linedefined ~= w.span[1] or d.lastlinedefined ~= w.span[2] then
         return nil, string.format('ACE healer wrapper moved (lines %s-%s, expected %d-%d)', tostring(d.linedefined), tostring(d.lastlinedefined), w.span[1], w.span[2])
      end
      local inner = rawget(C, w.inner)
      if type(inner) ~= 'function' then return nil, w.inner .. ' is missing on the ACE-wrapped healer' end
      return w.inner
   end
   return 'activate'
end

-- _hubs[entity_id] = { sensor = s, trace = h|nil, subs = { proxy... } }
local _hubs = {}
V221._hubs = _hubs

local function _span_ok(fn, site)
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d and d.source):gsub('^@', ''):gsub('\\', '/'):lower()
   if src:sub(-#site.suffix) ~= site.suffix then
      return false, site.method .. ' is not the expected body (' .. tostring(d and d.source) .. ')'
   end
   if d.linedefined ~= site.span[1] or d.lastlinedefined ~= site.span[2] then
      return false, string.format('%s moved (lines %s-%s, expected %d-%d)', site.method,
         tostring(d.linedefined), tostring(d.lastlinedefined), site.span[1], site.span[2])
   end
   return true
end

local function _snapshot(hub)   -- V-947 (v947_fix): kept until the next add/remove, never mutated
   local s = {}; V221.counters.snaps = V221.counters.snaps + 1
   for i = 1, #hub.subs do s[i] = hub.subs[i] end
   if V221.v947 then hub.snap = s end; return s
end

local function _list_has(list, p)
   for i = 1, #list do if list[i] == p then return true end end
   return false
end

local function _list_remove(list, p)
   for i = #list, 1, -1 do if list[i] == p then table.remove(list, i) end end
end

-- V-1304 (gate v1304_fix, default on): one fixed thunk for every delivery. Its arguments are set just before its
-- radiant.xpcall and put back after it, so a fan-out started inside a callback keeps its own and the outer one goes on
-- with the values it read before; the xpcall count, order and error path are those of the closure per delivery.
local _fan_cb, _fan_id, _fan_entity = nil, nil, nil
local _fan_seen = false
local function _fan_thunk() _fan_cb(_fan_id, _fan_entity) end

local function _fan(hub, which, id, entity)
   local c = V221.counters
   c.native_fires = c.native_fires + 1
   for _, p in ipairs(hub.snap or _snapshot(hub)) do
      if _list_has(hub.subs, p) then
         local cb = p[which]
         if cb then
            c.fanout = c.fanout + 1
            -- radiant.xpcall, as stock event dispatch uses (events.lua:352):
            -- the failure reaches _host:report_error and the remaining
            -- subscribers are still delivered.
            local ok, err
            if V221.v1304 then
               local pcb, pid, pent = _fan_cb, _fan_id, _fan_entity
               _fan_cb, _fan_id, _fan_entity = cb, id, entity
               ok, err = radiant.xpcall(_fan_thunk)
               _fan_cb, _fan_id, _fan_entity = pcb, pid, pent
               if not _fan_seen then
                  _fan_seen = true
                  pcall(function() log:always('V1304 DELIVERED #1 a sight event reached its subscribers without a new closure per delivery') end)
               end
            else
               ok, err = radiant.xpcall(function() cb(id, entity) end)
            end
            if not ok then c.err = c.err + 1; log:always('V221HUB %s callback error: %s', which, tostring(err)) end
         end
      else
         c.skipped_dead = c.skipped_dead + 1
      end
   end
end

local function _ensure_trace(hub)
   if hub.trace then return end
   hub.trace = hub.sensor:trace_contents('aoc perception hub')
      :on_added(function(id, entity) _fan(hub, '_on_added', id, entity) end)
      :on_removed(function(id) _fan(hub, '_on_removed', id, nil) end)
   V221.counters.hubs = V221.counters.hubs + 1
end

local function _hub_for(entity, sensor)
   local id = entity:get_id()
   local hub = _hubs[id]
   if hub and hub.sensor ~= sensor then
      -- A different sensor object for the same citizen: the old hub keeps its
      -- own proxies and native trace until they leave; new subscribers go to
      -- a fresh hub bound to the current sensor.
      V221.counters.sensor_replaced = V221.counters.sensor_replaced + 1
      hub = nil
   end
   if not hub then
      hub = { id = id, sensor = sensor, trace = nil, subs = {} }
      _hubs[id] = hub
   end
   return hub
end

-- Semantic shadow (gate mods.aoc.v221_shadow, default OFF, disposable worlds;
-- G-722's STOP-condition oracle): every proxy ALSO opens its own private
-- native trace -- exactly the stock per-subscriber stream -- whose callbacks
-- only record. Per subscriber the hub-delivered stream and the shadow stream
-- are compared as id multisets (added / removed) and the directed replay
-- (each_contents) is compared with the shadow's own push_object_state set.
local _shadow_on = false
local _shadow = { subs = {}, n = 0, mismatches = 0, push_mismatch = 0, push_checked = 0 }
V221._shadow = _shadow

local function _set_key(t)
   -- Directed replay subtracts each replayed add back out (push_object_state
   -- below), which leaves zero-valued keys; they are not stream events and
   -- must not be serialized (R293: two false closed mismatches, G-724).
   local keys = {}
   for id, n in pairs(t) do if n ~= 0 then keys[#keys + 1] = tostring(id) .. 'x' .. n end end
   table.sort(keys)
   return table.concat(keys, ',')
end

local function _shadow_attach(p)
   if not _shadow_on then return end
   local s = { tag = p._tag, hub_add = {}, hub_rm = {}, sh_add = {}, sh_rm = {}, n_hub_add = 0, n_hub_rm = 0, n_sh_add = 0, n_sh_rm = 0,
               trace = nil, push_sh = nil }
   local ok, err = pcall(function()
      s.trace = p._hub.sensor:trace_contents('aoc v221 shadow')
         :on_added(function(id) if s.push_sh then s.push_sh[id] = (s.push_sh[id] or 0) + 1 else s.sh_add[id] = (s.sh_add[id] or 0) + 1; s.n_sh_add = s.n_sh_add + 1 end end)
         :on_removed(function(id) s.sh_rm[id] = (s.sh_rm[id] or 0) + 1; s.n_sh_rm = s.n_sh_rm + 1 end)
   end)
   if not ok then V221.counters.err = V221.counters.err + 1; log:always('V221SHADOW attach error: %s', tostring(err)); return end
   _shadow.n = _shadow.n + 1
   _shadow.subs[p] = s
   p._shadow = s
end

local function _shadow_record(p, which, id)
   local s = p._shadow
   if not s then return end
   if which == '_on_added' then s.hub_add[id] = (s.hub_add[id] or 0) + 1; s.n_hub_add = s.n_hub_add + 1
   else s.hub_rm[id] = (s.hub_rm[id] or 0) + 1; s.n_hub_rm = s.n_hub_rm + 1 end
end

local function _shadow_push_compare(p, hub_set)
   local s = p._shadow
   if not s or not s.trace then return end
   s.push_sh = {}
   local ok = pcall(function() s.trace:push_object_state() end)
   local sh = s.push_sh
   s.push_sh = nil
   if not ok then V221.counters.err = V221.counters.err + 1; return end
   _shadow.push_checked = _shadow.push_checked + 1
   if _set_key(hub_set) ~= _set_key(sh) then
      _shadow.push_mismatch = _shadow.push_mismatch + 1
      log:always('V221SHADOW push MISMATCH tag=%s hub=[%s] shadow=[%s]', tostring(s.tag), _set_key(hub_set), _set_key(sh))
   end
end

local function _shadow_detach(p)
   local s = p._shadow
   if not s then return end
   -- Final per-subscriber comparison of the two streams.
   local add_eq = _set_key(s.hub_add) == _set_key(s.sh_add)
   local rm_eq = _set_key(s.hub_rm) == _set_key(s.sh_rm)
   if not (add_eq and rm_eq) then
      _shadow.mismatches = _shadow.mismatches + 1
      log:always('V221SHADOW stream MISMATCH tag=%s hub_add=%d sh_add=%d hub_rm=%d sh_rm=%d add_eq=%s rm_eq=%s',
         tostring(s.tag), s.n_hub_add, s.n_sh_add, s.n_hub_rm, s.n_sh_rm, tostring(add_eq), tostring(rm_eq))
   end
   if s.trace then pcall(function() s.trace:destroy() end); s.trace = nil end
   _shadow.subs[p] = nil
   p._shadow = nil
end

-- A proxy mirrors the native trace's chainable surface used by the four sites.
local function _subscribe(entity, sensor, owner_tag)
   local hub = _hub_for(entity, sensor)
   local p = { _hub = hub, _tag = owner_tag, _on_added = nil, _on_removed = nil, _alive = true }
   function p:on_added(fn)
      self._on_added = fn
      if _shadow_on then
         local inner = fn
         self._on_added = function(id, ent) _shadow_record(self, '_on_added', id); return inner(id, ent) end
      end
      return self
   end
   function p:on_removed(fn)
      self._on_removed = fn
      if _shadow_on then
         local inner = fn
         self._on_removed = function(id) _shadow_record(self, '_on_removed', id); return inner(id) end
      end
      return self
   end
   function p:push_object_state()
      -- Directed replay: the sensor's current contents to THIS proxy only.
      if not self._alive or not self._on_added then return self end
      local c = V221.counters
      c.pushes = c.pushes + 1
      local hub_set = {}
      local ok, err = pcall(function()
         for id, ent in self._hub.sensor:each_contents() do
            c.pushed_items = c.pushed_items + 1
            hub_set[id] = (hub_set[id] or 0) + 1
            -- Replay items are not part of the live stream comparison: the
            -- wrapped _on_added below records +1, so take it back out here
            -- (per id and in the diagnostic count).
            if self._shadow then
               self._shadow.hub_add[id] = (self._shadow.hub_add[id] or 0) - 1
               self._shadow.n_hub_add = self._shadow.n_hub_add - 1
            end
            self._on_added(id, ent)
         end
      end)
      if not ok then c.err = c.err + 1; log:always('V221HUB push error: %s', tostring(err)) end
      if _shadow_on then _shadow_push_compare(self, hub_set) end
      return self
   end
   function p:destroy()
      if not self._alive then return end
      self._alive = false
      V221.counters.unsubs = V221.counters.unsubs + 1
      if _shadow_on then _shadow_detach(self) end
      local h = self._hub
      _list_remove(h.subs, self); h.snap = nil
      if #h.subs == 0 then
         if h.trace then
            h.trace:destroy()
            h.trace = nil
            V221.counters.hubs_rm = V221.counters.hubs_rm + 1
         end
         if _hubs[h.id] == h then _hubs[h.id] = nil end
      end
   end
   hub.subs[#hub.subs + 1] = p; hub.snap = nil
   V221.counters.subs = V221.counters.subs + 1
   _ensure_trace(hub)
   if _shadow_on then _shadow_attach(p) end
   return p
end
V221._subscribe = _subscribe

function V221.shadow_report(final)
   if not _shadow_on then return end
   local live, add_eq_n, tot = 0, 0, 0
   for p, s in pairs(_shadow.subs) do
      live = live + 1
      tot = tot + 1
      local hub_add_live = {}
      for id, n in pairs(s.hub_add) do if n > 0 then hub_add_live[id] = n end end
      if _set_key(hub_add_live) == _set_key(s.sh_add) and _set_key(s.hub_rm) == _set_key(s.sh_rm) then add_eq_n = add_eq_n + 1 end
   end
   local verdict = (_shadow.mismatches == 0 and _shadow.push_mismatch == 0 and add_eq_n == tot and V221.counters.err == 0 and _shadow.n > 0) and 'PASS' or 'FAIL'
   log:always('V221SHADOW %s %s subs_seen=%d live=%d live_streams_equal=%d/%d closed_mismatches=%d push_checked=%d push_mismatch=%d hub_fires=%d hub_fanout=%d err=%d',
      final and 'FINAL' or 'SAMPLE', verdict, _shadow.n, live, add_eq_n, tot, _shadow.mismatches, _shadow.push_checked, _shadow.push_mismatch,
      V221.counters.native_fires, V221.counters.fanout, V221.counters.err)
end

function V221.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   -- Default ON since G-725 (R-221/FIX): R290 materiality (185 subscribers on
   -- 78 native traces), R291/R292 semantic shadow 69/69 against the stock
   -- streams, offline shadow cell 11/11. Explicit false is the kill switch.
   if radiant.util.get_config('v221_hub', true) ~= true then
      return
   end
   _shadow_on = radiant.util.get_config('v221_shadow', false) == true; V221.v947 = radiant.util.get_config('v947_fix', true) ~= false
   V221.v1304 = radiant.util.get_config('v1304_fix', true) ~= false
   local ok, err = pcall(function()
      assert(radiant.util.get_config('v221_census', false) ~= true, 'v221_census is on -- the hub must own the seams alone')
      local classes = {}
      local healer_slot = nil
      for _, key in ipairs({ 'aggro', 'find_target', 'population', 'healer' }) do
         local site = SITES[key]
         local C = radiant.mods.require(site.path)
         assert(type(C) == 'table', site.path .. ' is missing')
         assert(rawget(C, '_aoc_v221') == nil, site.path .. ' already patched')
         local slot = site.method
         if site.ace_wrapper then
            local s, why = _healer_slot(C, site)
            if not s then error(why) end
            slot = s
            healer_slot = s
         end
         local fn = rawget(C, slot)
         assert(type(fn) == 'function', site.path .. '.' .. slot .. ' is missing or inherited')
         local good, why = _span_ok(fn, site)
         if not good then error(why) end
         classes[key] = C
      end
      -- Live sensor shape check is deferred to first use (no citizen exists at
      -- install time); each_contents is verified there.

      local Aggro, FindTarget, Population, Healer = classes.aggro, classes.find_target, classes.population, classes.healer

      -- Replica of aggro_observer.lua:52-65.
      Aggro._aoc_v221 = true
      Aggro._add_sensor_trace = function(self)
         local sensor_list = self._sv._entity:add_component('sensor_list')
         self._sensor = sensor_list:get_sensor('sight')
         assert(self._sensor)

         self._sensor_trace = _subscribe(self._sv._entity, self._sensor, 'aggro')
            :on_added(function(id, entity)
                  self:_on_added_to_sensor(id, entity)
               end)
            :on_removed(function(id)
                  self:_on_removed_from_sensor(id)
               end)
            :push_object_state()
      end

      -- Replica of ACE find_target_observer.lua:37-70 (no initial push).
      FindTarget._aoc_v221 = true
      FindTarget.activate = function(self)
         -- copy _entity out of _sv, since referencing _sv is expensive and _entity never changes
         self._entity = self._sv._entity
         assert(self._entity)

         self._sight_sensor = radiant.entities.get_sight_sensor(self._entity)

         self._sight_sensor_trace = _subscribe(self._entity, self._sight_sensor, 'find_target')
                                                         :on_added(function (id, target)
                                                               self:_on_sensor_contents_changed(id, target)
                                                            end)
                                                         :on_removed(function (id)
                                                               self:_on_sensor_contents_changed(id)
                                                               -- destroyed targets are handled in another code path
                                                            end)

         self._scored_targets = {}
         self._highest_scored_target = nil
         self._highest_score = -1
         self._current_target = nil
         self._last_attacker = nil
         self._last_attacked_time = 0
         self._retaliation_window = 5000
         self._task = nil
         self._is_npc = stonehearth.player:is_npc(self._entity)

         self._log = quiet_log.wrap(radiant.log.create_logger('combat'))
                                 :set_prefix('find_target_obs')
                                 :set_entity(self._entity)

         -- Subscribe to events in activate so that we catch events from other post_activates that occur before our post_activate
         -- Do not push_object_changes until post_activate though
         self:_subscribe_to_events()
      end

      -- Replica of population_faction.lua:717-754.
      Population._aoc_v221 = true
      Population._monitor_citizen = function(self, citizen)
         if not citizen:is_valid() then
            self._log:error('_monitor_citizen cannot monitor invalid citizen %s', citizen)
            return
         end

         local citizen_id = citizen:get_id()

         -- listen for entity destroy bulletins so we'll know when the pass away
         radiant.events.listen_once(citizen,
            'radiant:entity:pre_destroy', self,
            self._on_entity_destroyed)

         radiant.events.listen_once(citizen,
            'stonehearth:kill_event', self,
            self._on_entity_killed)

         -- Don't trace npc sight sensors. We only need that for combat music which only cares about non-npc players
         if stonehearth.player:is_player_npc(self._sv.player_id) then
            return
         end

         -- subscribe to their sensor so we can look for trouble.
         local sensor_list = citizen:get_component('sensor_list')
         if sensor_list then
            local sensor = sensor_list:get_sensor('sight')
            if sensor then
               self._sensor_traces[citizen_id] = _subscribe(citizen, sensor, 'population')
                                                            :on_added(function(visitor_id, visitor)
                                                                  self:_on_seen_by(citizen_id, visitor_id, visitor)
                                                               end)
                                                            :on_removed(function(visitor_id)
                                                                  self:_on_unseen_by(citizen_id, visitor_id)
                                                               end)
                                                            :push_object_state()
            end
         end
      end

      -- Replica of find_healable_target_observer.lua:31-73, installed in the
      -- slot that holds the stock body (ACE's thin wrapper keeps calling it).
      Healer._aoc_v221 = true
      Healer[healer_slot] = function(self)
         -- copy _entity out of _sv, since referencing _sv is expensive and _entity never changes
         self._log = require('lib.quiet_log').wrap(radiant.log.create_logger('combat'))
                                 :set_prefix('find_healable_target_obs')
                                 :set_entity(self._entity)

         self._entity = self._sv._entity
         assert(self._entity)

         self._sight_sensor = radiant.entities.get_sight_sensor(self._entity)

         self._sight_sensor_trace = _subscribe(self._entity, self._sight_sensor, 'healer')
                                                         :on_added(function (id, target)
                                                               self:_on_added_to_sensor(id, target)
                                                               if self._target_table:contains(target) then
                                                                  -- target is now visible and may have a positive score
                                                                  self:_update_target_score(id, target)
                                                                  self:_check_for_target()
                                                               end
                                                            end)
                                                         :on_removed(function (id)
                                                               self:_on_removed_from_sensor(id)
                                                               local target = radiant.entities.get_entity(id)
                                                               if self._target_table:contains(target) then
                                                                  -- target is out of visible range and may have a zero score
                                                                  self:_update_target_score(id, target)
                                                                  self:_check_for_target()
                                                               end
                                                               -- destroyed targets are handled in another code path
                                                            end)

         self._scored_targets = {}
         self._highest_scored_target = nil
         self._highest_score = 0
         self._current_target = nil
         self._task = nil

         -- Subscribe to events in activate so that we catch events from other post_activates that occur before our post_activate
         -- Do not push_object_changes until post_activate though
         self:_subscribe_to_events()

         self._sight_sensor_trace:push_object_state()
      end
   end)
   if ok then
      log:always('PATCH v221_hub INSTALLED (one native sight trace per citizen; Aggro/FindTarget/Population/Healer subscribe through directed proxies)')
      if V221.v947 then
         log:always('PATCH v947_fix INSTALLED (sight events reuse the subscriber snapshot until a subscriber joins or leaves)')
      else
         log:always('PATCH v947_fix SKIPPED (kill switch mods.aoc.v947_fix=false)')
      end
      if V221.v1304 then
         log:always('PATCH v1304_sight INSTALLED (the sight fan-out calls its subscribers through one fixed thunk, no closure per delivery)')
      else
         log:always('PATCH v1304_sight SKIPPED (kill switch mods.aoc.v1304_fix=false)')
      end
      if _shadow_on then log:always('V221SHADOW INSTALLED (per-subscriber native shadow streams + directed-replay oracle)') end
      if radiant.util.get_config('benchmark', false) == true then
         pcall(function()
            radiant.events.listen_once(radiant, 'aoc:benchmark:complete', function() V221.report(); V221.shadow_report(true) end)
            if _shadow_on then
               radiant.set_realtime_interval('aoc v221 shadow sample', 60000, function() V221.shadow_report(false) end)
            end
         end)
      end
   else
      log:always('PATCH v221_hub SKIPPED err=%s', tostring(err))
   end
end

function V221.live()
   local hubs, subs, traces = 0, 0, 0
   for _, h in pairs(_hubs) do
      hubs = hubs + 1
      subs = subs + #h.subs
      if h.trace then traces = traces + 1 end
   end
   return hubs, subs, traces
end

function V221.report()
   local c = V221.counters
   local hubs, subs, traces = V221.live()
   log:always('V221HUB SUMMARY hubs=%d subscribers=%d native_traces=%d | created hubs=%d/%d subs=%d/%d fires=%d fanout=%d pushes=%d pushed_items=%d skipped_dead=%d sensor_replaced=%d err=%d snaps=%d',
      hubs, subs, traces, c.hubs, c.hubs_rm, c.subs, c.unsubs, c.native_fires, c.fanout, c.pushes, c.pushed_items,
      c.skipped_dead, c.sensor_replaced, c.err, c.snaps)
end

return V221
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 166701df
