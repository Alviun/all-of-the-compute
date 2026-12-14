--[[
   V-352 per-target broker for AggroObserver's per-(observer,target) handles
   (gate mods.aoc.v352_broker, default ON since G-724 / R-352: R289/R290
   proved the handle/churn collapse and the battery fan-out, R294's live cell
   the owner-transfer A->B->A path, the offline cell the error semantics;
   explicit false disables).

   Stock keeps, for every killable entity inside every citizen's sight sensor,
   its own native `target:trace_player_id('aggro observer')`
   (aggro_observer.lua:126-136) and, for friendly targets, its own
   `radiant.events.listen(target, 'stonehearth:combat:battery', self,
   self._on_ally_battery)` (:197-203). Handles are O(observers x targets):
   Mega-P measured ~800 + ~800 live handles on 23 observers with 8 483 / 8 021
   creates/removes in four minutes (Verified V-352).

   Form: ONE native player-id trace and ONE battery listener per TARGET, shared
   by every observer that stock would have given its own. Each observer still
   receives a handle object in `self._entity_traces[id].player_id_trace` /
   `.battery_trace`: a proxy whose destroy() unregisters that observer, so
   every stock teardown path (`_remove_battery_trace`, `_remove_entity_traces`,
   `_remove_all_entities_traces`, destroy, amenity replay) keeps working
   verbatim; the last proxy to leave destroys the shared native handle. The
   shared callbacks fan out to a snapshot of the registered observers in
   registration order, calling exactly the per-observer bodies stock would
   have called (`_update_target(target)` and `_on_ally_battery(context)`),
   skipping observers that unregistered mid-dispatch.

   What changes: handle count and native churn. What does not: recipient SET
   per fire, per-observer logic (ACE's battery body, target table writes,
   siege reset), the initial `_update_target` at trace creation, and the
   duplicate guards. Battery listener order in stock is hash-undefined
   (radiant/modules/events.lua iterates listeners with pairs), player-id trace
   fire order across observers is unspecified native order; the broker makes
   both registration order (research/V352_BROKER_SHADOW_SOURCEFORM.md v2).

   Only the two creation seams are replaced, with line locks on the exact
   stock bodies; ACE touches neither. Any other body is a loud SKIP.
]]

local V352B = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v352'))
local _installed = false

local STOCK_SUFFIX = 'ai/observers/aggro_observer.lua'
local SEAMS = {
   _trace_entity_in_sensor = { 126, 136 },
   _add_battery_trace = { 197, 203 },
}

V352B.counters = {
   pid_reg = 0,        -- observer registrations on a target's shared player-id trace
   pid_unreg = 0,      -- proxy destroys
   pid_native = 0,     -- shared native traces created
   pid_native_rm = 0,  -- shared native traces destroyed (last proxy left)
   pid_fires = 0,      -- shared trace callbacks
   pid_fanout = 0,     -- observer callbacks delivered
   bat_reg = 0,
   bat_unreg = 0,
   bat_native = 0,
   bat_native_rm = 0,
   bat_fires = 0,
   bat_fanout = 0,
   skipped_dead = 0,   -- fan-out targets skipped because the observer left mid-dispatch
   err = 0,
   lean = 0,           -- V-1306: proxies made with the shared destroy method
}
-- _t[target_id] = { target = entity, pid = { obs = {...}, handle = h|nil },
--                   bat = { obs = {...}, handle = h|nil } }
local _t = {}
V352B._registry = _t

local function _stock_span(fn, name)
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d and d.source):gsub('^@', ''):gsub('\\', '/'):lower()
   if src:sub(-#STOCK_SUFFIX) ~= STOCK_SUFFIX then
      return false, name .. ' is not the stock body (' .. tostring(d and d.source) .. ')'
   end
   local span = SEAMS[name]
   if d.linedefined ~= span[1] or d.lastlinedefined ~= span[2] then
      return false, string.format('%s moved (lines %s-%s, expected %d-%d)', name,
         tostring(d.linedefined), tostring(d.lastlinedefined), span[1], span[2])
   end
   return true
end

local function _entry(target)
   local id = target:get_id()
   local e = _t[id]
   if not e then
      e = { target = target, pid = { obs = {}, handle = nil }, bat = { obs = {}, handle = nil } }
      _t[id] = e
   end
   return e, id
end

local function _list_has(list, obs)
   for i = 1, #list do
      if list[i] == obs then return true end
   end
   return false
end

local function _list_remove(list, obs)
   for i = #list, 1, -1 do
      if list[i] == obs then table.remove(list, i) end
   end
end

local function _maybe_drop(id)
   local e = _t[id]
   if e and #e.pid.obs == 0 and #e.bat.obs == 0 and e.pid.handle == nil and e.bat.handle == nil then
      _t[id] = nil
   end
end

local function _snapshot(list)
   local s = {}
   for i = 1, #list do s[i] = list[i] end
   return s
end

-- V-1306 (gate v1306_fix, default on): each fan-out calls its observer through one fixed thunk (its arguments are
-- set just before radiant.xpcall and put back after it, so a fan-out inside a callback keeps its own), and a proxy's
-- destroy is one shared method instead of a closure per registration. The same calls, order, counters and errors.
V352B.lean = false
local _lean_seen = false
local function _lean_proxy(proxy, mt)
   local c = V352B.counters
   c.lean = c.lean + 1
   if not _lean_seen then
      _lean_seen = true
      pcall(log.always, log, 'V1306 DELIVERED #1 an aggro observer trace proxy was made with the shared destroy method')
   end
   return setmetatable(proxy, mt)
end
local _pid_obs, _pid_target = nil, nil
local function _pid_thunk() _pid_obs:_update_target(_pid_target) end
local _bat_obs, _bat_ctx = nil, nil
local function _bat_thunk() _bat_obs:_on_ally_battery(_bat_ctx) end
local function _pid_call(obs, target)
   local po, pt = _pid_obs, _pid_target
   _pid_obs, _pid_target = obs, target
   local ok, err = radiant.xpcall(_pid_thunk)
   _pid_obs, _pid_target = po, pt
   return ok, err
end
local function _bat_call(obs, context)
   local po, pc = _bat_obs, _bat_ctx
   _bat_obs, _bat_ctx = obs, context
   local ok, err = radiant.xpcall(_bat_thunk)
   _bat_obs, _bat_ctx = po, pc
   return ok, err
end

-- Shared player-id trace: fires each registered observer's _update_target,
-- exactly what stock's per-observer callback did.
local function _ensure_pid_handle(e, id)
   if e.pid.handle then return end
   local c = V352B.counters
   e.pid.handle = e.target:trace_player_id('aoc v352 broker')
      :on_changed(function()
         c.pid_fires = c.pid_fires + 1
         local ent = _t[id]
         if not ent then return end
         for _, obs in ipairs(_snapshot(ent.pid.obs)) do
            if _list_has(ent.pid.obs, obs) then
               c.pid_fanout = c.pid_fanout + 1
               -- radiant.xpcall, as stock event dispatch uses (events.lua:352):
               -- the failure reaches _host:report_error and the remaining
               -- observers are still delivered.
               local ok, err
               if V352B.lean then
                  ok, err = _pid_call(obs, ent.target)
               else
                  ok, err = radiant.xpcall(function() obs:_update_target(ent.target) end)
               end
               if not ok then c.err = c.err + 1; log:always('V352BROKER pid callback error: %s', tostring(err)) end
            else
               c.skipped_dead = c.skipped_dead + 1
            end
         end
      end)
   c.pid_native = c.pid_native + 1
end

-- Shared battery listener: stock listened with (self, self._on_ally_battery);
-- the fan-out calls the same method on each registered observer with the
-- same context table.
local function _ensure_bat_handle(e, id)
   if e.bat.handle then return end
   local c = V352B.counters
   e.bat.handle = radiant.events.listen(e.target, 'stonehearth:combat:battery', function(context)
      c.bat_fires = c.bat_fires + 1
      local ent = _t[id]
      if not ent then return end
      for _, obs in ipairs(_snapshot(ent.bat.obs)) do
         if _list_has(ent.bat.obs, obs) then
            c.bat_fanout = c.bat_fanout + 1
            local ok, err
            if V352B.lean then
               ok, err = _bat_call(obs, context)
            else
               ok, err = radiant.xpcall(function() obs:_on_ally_battery(context) end)
            end
            if not ok then c.err = c.err + 1; log:always('V352BROKER battery callback error: %s', tostring(err)) end
         else
            c.skipped_dead = c.skipped_dead + 1
         end
      end
   end)
   c.bat_native = c.bat_native + 1
end

local PID_PROXY = {}
PID_PROXY.__index = PID_PROXY
function PID_PROXY:destroy()
   if not self._alive then return end
   self._alive = false
   local c = V352B.counters
   c.pid_unreg = c.pid_unreg + 1
   local ent = _t[self._id]
   if not ent then return end
   _list_remove(ent.pid.obs, self._obs)
   if #ent.pid.obs == 0 and ent.pid.handle then
      ent.pid.handle:destroy()
      ent.pid.handle = nil
      c.pid_native_rm = c.pid_native_rm + 1
   end
   _maybe_drop(self._id)
end
local BAT_PROXY = {}
BAT_PROXY.__index = BAT_PROXY
function BAT_PROXY:destroy()
   if not self._alive then return end
   self._alive = false
   local c = V352B.counters
   c.bat_unreg = c.bat_unreg + 1
   local ent = _t[self._id]
   if not ent then return end
   _list_remove(ent.bat.obs, self._obs)
   if #ent.bat.obs == 0 and ent.bat.handle then
      ent.bat.handle:destroy()
      ent.bat.handle = nil
      c.bat_native_rm = c.bat_native_rm + 1
   end
   _maybe_drop(self._id)
end

local function _pid_proxy(obs, target)
   local e, id = _entry(target)
   local c = V352B.counters
   if not _list_has(e.pid.obs, obs) then
      e.pid.obs[#e.pid.obs + 1] = obs
   end
   c.pid_reg = c.pid_reg + 1
   _ensure_pid_handle(e, id)
   if V352B.lean then
      return _lean_proxy({ _aoc_v352 = 'pid', _id = id, _obs = obs, _alive = true }, PID_PROXY)
   end
   local proxy = { _aoc_v352 = 'pid', _id = id, _obs = obs, _alive = true }
   function proxy:destroy()
      if not self._alive then return end
      self._alive = false
      c.pid_unreg = c.pid_unreg + 1
      local ent = _t[self._id]
      if not ent then return end
      _list_remove(ent.pid.obs, self._obs)
      if #ent.pid.obs == 0 and ent.pid.handle then
         ent.pid.handle:destroy()
         ent.pid.handle = nil
         c.pid_native_rm = c.pid_native_rm + 1
      end
      _maybe_drop(self._id)
   end
   return proxy
end

local function _bat_proxy(obs, target)
   local e, id = _entry(target)
   local c = V352B.counters
   if not _list_has(e.bat.obs, obs) then
      e.bat.obs[#e.bat.obs + 1] = obs
   end
   c.bat_reg = c.bat_reg + 1
   _ensure_bat_handle(e, id)
   if V352B.lean then
      return _lean_proxy({ _aoc_v352 = 'bat', _id = id, _obs = obs, _alive = true }, BAT_PROXY)
   end
   local proxy = { _aoc_v352 = 'bat', _id = id, _obs = obs, _alive = true }
   function proxy:destroy()
      if not self._alive then return end
      self._alive = false
      c.bat_unreg = c.bat_unreg + 1
      local ent = _t[self._id]
      if not ent then return end
      _list_remove(ent.bat.obs, self._obs)
      if #ent.bat.obs == 0 and ent.bat.handle then
         ent.bat.handle:destroy()
         ent.bat.handle = nil
         c.bat_native_rm = c.bat_native_rm + 1
      end
      _maybe_drop(self._id)
   end
   return proxy
end

function V352B.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   -- Default ON since G-724 (R-352/FIX): R289/R290 handle materiality, R294
   -- 13/13 live owner-transfer cell and the offline error-semantics arm.
   if radiant.util.get_config('v352_broker', true) ~= true then
      return
   end
   local ok, err = pcall(function()
      local AO = radiant.mods.require('stonehearth.ai.observers.aggro_observer')
      assert(type(AO) == 'table', 'AggroObserver class is missing')
      assert(rawget(AO, '_aoc_v352_broker') == nil, 'already patched')
      assert(rawget(AO, '_sperf_v352b') == nil and rawget(AO, '_sperf_v352bs') == nil,
         'v352 census/shadow wrappers are on -- the broker must own the seams alone')
      for name in pairs(SEAMS) do
         local fn = rawget(AO, name)
         assert(type(fn) == 'function', name .. ' is missing or inherited')
         local good, why = _stock_span(fn, name)
         if not good then error(why) end
      end
      assert(type(AO._get_entity_traces) == 'function', '_get_entity_traces missing')
      assert(type(AO._update_target) == 'function', '_update_target missing')
      assert(type(AO._on_ally_battery) == 'function', '_on_ally_battery missing')

      AO._aoc_v352_broker = true
      -- Replica of aggro_observer.lua:126-136 with the broker proxy as handle.
      AO._trace_entity_in_sensor = function(self, target)
         local traces = self:_get_entity_traces(target:get_id())
         if not traces.player_id_trace then
            traces.player_id_trace = _pid_proxy(self, target)
            self:_update_target(target)
         end
      end
      -- Replica of aggro_observer.lua:197-203 with the broker proxy as handle.
      AO._add_battery_trace = function(self, target)
         local traces = self:_get_entity_traces(target:get_id())
         if not traces.battery_trace then
            traces.battery_trace = _bat_proxy(self, target)
         end
      end
   end)
   if ok then
      log:always('PATCH v352_broker INSTALLED (one shared player-id trace and one battery listener per target; per-observer proxies keep every stock teardown path)')
      V352B.lean = radiant.util.get_config('v1306_fix', true) ~= false
      log:always('PATCH v1306_broker %s', V352B.lean and 'INSTALLED (the proxies share one destroy method and the fan-outs call through fixed thunks, no closure each)'
         or 'SKIPPED (kill switch mods.aoc.v1306_fix=false)')
      if radiant.util.get_config('benchmark', false) == true then
         pcall(function()
            radiant.events.listen_once(radiant, 'aoc:benchmark:complete', function() V352B.report() end)
         end)
      end
   else
      log:always('PATCH v352_broker SKIPPED err=%s', tostring(err))
   end
end

function V352B.live()
   local targets, pid_obs, bat_obs, pid_h, bat_h = 0, 0, 0, 0, 0
   for _, e in pairs(_t) do
      targets = targets + 1
      pid_obs = pid_obs + #e.pid.obs
      bat_obs = bat_obs + #e.bat.obs
      if e.pid.handle then pid_h = pid_h + 1 end
      if e.bat.handle then bat_h = bat_h + 1 end
   end
   return targets, pid_obs, bat_obs, pid_h, bat_h
end

function V352B.report()
   local c = V352B.counters
   local targets, pid_obs, bat_obs, pid_h, bat_h = V352B.live()
   log:always('V352BROKER SUMMARY targets=%d pid_pairs=%d bat_pairs=%d native_pid=%d native_bat=%d | pid_reg=%d pid_unreg=%d pid_native=%d/%d fires=%d fanout=%d | bat_reg=%d bat_unreg=%d bat_native=%d/%d fires=%d fanout=%d | skipped_dead=%d err=%d',
      targets, pid_obs, bat_obs, pid_h, bat_h,
      c.pid_reg, c.pid_unreg, c.pid_native, c.pid_native_rm, c.pid_fires, c.pid_fanout,
      c.bat_reg, c.bat_unreg, c.bat_native, c.bat_native_rm, c.bat_fires, c.bat_fanout,
      c.skipped_dead, c.err)
end

return V352B
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file aa4921bb
