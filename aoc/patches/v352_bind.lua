--[[
   V-352 binding census (gate v352_bind, default OFF). G-496's judgeable
   form: counts ACTUAL handle creates/destroys behind the stock
   duplicate guards, split by BOTH teardown paths, bound to target ids.

     pid_create      player_id_trace actually created (was nil before)
     bat_create      battery listener actually created (was nil before)
     bat_rm_flip     battery destroyed via _remove_battery_trace
                     (friendliness flip while still in sensor)
     pid_rm_exit     player_id_trace destroyed via _remove_entity_traces
     bat_rm_exit     battery destroyed via _remove_entity_traces
                     (sensor exit / observer destroy -- the path the old
                     census could not see)

   Wraps the live class AFTER ACE (ACE only replaces _is_killable and
   _on_ally_battery, none of these seams). Sampled V352BIND rows carry
   the target id and which guard branch fired. Read-only; every wrap
   calls stock exactly once.
]]

local V352BIND = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v352'))
local _installed = false
local _c = { pid_create = 0, pid_dup = 0, bat_create = 0, bat_dup = 0,
             bat_rm_flip = 0, bat_rm_flip_noop = 0, bat_rm_flip_stale = 0,
             pid_rm_exit = 0, bat_rm_exit = 0, rm_exit_calls = 0,
             pid_rm_bulk = 0, bat_rm_bulk = 0, rm_bulk_calls = 0,
             pid_rm_destroy = 0, bat_rm_destroy = 0, rm_destroy_calls = 0,
             pid_rm_other = 0, bat_rm_other = 0, rm_other_calls = 0,
             identity_mismatch = 0, meta_fail = 0, err = 0 }
V352BIND.counters = _c
local _sampled = 0

local function _sample(fmt, ...)
   if _sampled < 40 or (_sampled % 200 == 0) then
      log:always(fmt, ...)
   end
   _sampled = _sampled + 1
end

local function _install()
   local AO = radiant.mods.require('stonehearth.ai.observers.aggro_observer')
   assert(type(AO) == 'table', 'AggroObserver saknas')
   assert(rawget(AO, '_sperf_v352b') == nil, 'already bound')
   for name, span in pairs({
      _trace_entity_in_sensor = { 126, 136 },
      _remove_entity_traces = { 147, 157 },
      _add_battery_trace = { 197, 203 },
      _remove_battery_trace = { 205, 211 },
   }) do
      local fn = AO[name]
      assert(type(fn) == 'function', name .. ' saknas')
      local d = debug.getinfo(fn, 'S')
      assert(d.short_src:find('aggro_observer', 1, true)
         and d.linedefined == span[1] and d.lastlinedefined == span[2],
         name .. ' driftad: ' .. tostring(d.linedefined) .. '-'
            .. tostring(d.lastlinedefined))
   end
   AO._sperf_v352b = true

   local old_trace = AO._trace_entity_in_sensor
   AO._trace_entity_in_sensor = function(self, target)
      local id, had = nil, false
      pcall(function()
         id = target:get_id()
         local t = self._entity_traces[id]
         had = t ~= nil and t.player_id_trace ~= nil
      end)
      local r = old_trace(self, target)
      local okA = pcall(function()
         local t = id and self._entity_traces[id]
         local has = t ~= nil and t.player_id_trace ~= nil
         if not had and has then
            _c.pid_create = _c.pid_create + 1
            _sample('V352BIND pid_create target=%s', tostring(id))
         elseif had then
            _c.pid_dup = _c.pid_dup + 1
         end
      end)
      if not okA then _c.err = _c.err + 1 end
      return r
   end

   local old_addbat = AO._add_battery_trace
   AO._add_battery_trace = function(self, target)
      local id, had = nil, false
      pcall(function()
         id = target:get_id()
         local t = self._entity_traces[id]
         had = t ~= nil and t.battery_trace ~= nil
      end)
      local r = old_addbat(self, target)
      local okA = pcall(function()
         local t = id and self._entity_traces[id]
         local has = t ~= nil and t.battery_trace ~= nil
         if not had and has then
            _c.bat_create = _c.bat_create + 1
            _sample('V352BIND bat_create target=%s (friendly)', tostring(id))
         elseif had then
            _c.bat_dup = _c.bat_dup + 1
         end
      end)
      if not okA then _c.err = _c.err + 1 end
      return r
   end

   -- G-500 cause stack: three discriminated removal causes, each
   -- scoped with a THROW-SAFE span (pcall + re-raise after the pop, so
   -- a stock error can never leave a stale cause). Priority when
   -- nested: observer-destroy > bulk-reset > sensor-exit; anything
   -- outside all spans is 'other'.
   local _cause = nil
   local function _wrap_cause(name, tag)
      local fn = AO[name]
      if type(fn) ~= 'function' then return end
      AO[name] = function(self, ...)
         local prev = _cause
         -- destroy outranks bulk which outranks exit.
         if _cause ~= 'destroy' and (tag == 'destroy' or _cause ~= 'bulk') then
            _cause = tag
         end
         local okW, r = pcall(fn, self, ...)
         _cause = prev
         if not okW then error(r) end
         return r
      end
   end
   local dname = type(rawget(AO, '__user_destroy')) == 'function'
      and '__user_destroy' or 'destroy'
   _wrap_cause(dname, 'destroy')
   _wrap_cause('_remove_all_entities_traces', 'bulk')
   _wrap_cause('_on_removed_from_sensor', 'exit')

   local old_rmbat = AO._remove_battery_trace
   AO._remove_battery_trace = function(self, target)
      -- G-498: exact handle identity -- keep the pre object and verify
      -- THAT object is gone after stock ran; meta faults fail closed.
      local okPre, pre_obj = pcall(function()
         local t = self._entity_traces[target:get_id()]
         return t and t.battery_trace or nil
      end)
      local r = old_rmbat(self, target)
      local okPost = pcall(function()
         if not okPre then
            _c.meta_fail = _c.meta_fail + 1
            return
         end
         if pre_obj == nil then
            _c.bat_rm_flip_noop = _c.bat_rm_flip_noop + 1
            return
         end
         local t = self._entity_traces[target:get_id()]
         local post_obj = t and t.battery_trace or nil
         if post_obj == nil then
            _c.bat_rm_flip = _c.bat_rm_flip + 1
            _sample('V352BIND bat_rm_flip target=%s (unfriendly flip, handle confirmed gone)',
               tostring(target:get_id()))
         elseif post_obj == pre_obj then
            _c.bat_rm_flip_stale = _c.bat_rm_flip_stale + 1
         else
            _c.identity_mismatch = _c.identity_mismatch + 1
         end
      end)
      if not okPost then _c.err = _c.err + 1 end
      return r
   end

   local old_rmall = AO._remove_entity_traces
   AO._remove_entity_traces = function(self, id)
      local okPre, pre = pcall(function()
         local t = self._entity_traces[id]
         return { pid = t and t.player_id_trace or nil,
                  bat = t and t.battery_trace or nil }
      end)
      local r = old_rmall(self, id)
      local okPost = pcall(function()
         if not okPre then
            _c.meta_fail = _c.meta_fail + 1
            return
         end
         local cause = _cause or 'other'
         _c['rm_' .. cause .. '_calls'] = _c['rm_' .. cause .. '_calls'] + 1
         -- Post-verify: the ENTRY must be gone (stock nils the slot);
         -- a surviving identical object is a failed destroy.
         local t = self._entity_traces[id]
         local pid_gone = pre.pid ~= nil and (t == nil or t.player_id_trace ~= pre.pid)
         local bat_gone = pre.bat ~= nil and (t == nil or t.battery_trace ~= pre.bat)
         if pre.pid ~= nil and not pid_gone then _c.identity_mismatch = _c.identity_mismatch + 1 end
         if pre.bat ~= nil and not bat_gone then _c.identity_mismatch = _c.identity_mismatch + 1 end
         if pid_gone then
            _c['pid_rm_' .. cause] = _c['pid_rm_' .. cause] + 1
         end
         if bat_gone then
            _c['bat_rm_' .. cause] = _c['bat_rm_' .. cause] + 1
            _sample('V352BIND bat_rm target=%s via=%s (handle confirmed gone)',
               tostring(id), cause)
         end
      end)
      if not okPost then _c.err = _c.err + 1 end
      return r
   end

   radiant.set_realtime_interval('sperf v352 bind', 60000, function()
      log:always('V352BIND SUMMARY pid_create=%d pid_dup=%d bat_create=%d bat_dup=%d bat_rm_flip=%d flip_noop=%d flip_stale=%d exit[%d/%d/%d] bulk[%d/%d/%d] destroy[%d/%d/%d] other[%d/%d/%d] identity_mismatch=%d meta_fail=%d err=%d (per orsak: calls/pid/bat)',
         _c.pid_create, _c.pid_dup, _c.bat_create, _c.bat_dup,
         _c.bat_rm_flip, _c.bat_rm_flip_noop, _c.bat_rm_flip_stale,
         _c.rm_exit_calls, _c.pid_rm_exit, _c.bat_rm_exit,
         _c.rm_bulk_calls, _c.pid_rm_bulk, _c.bat_rm_bulk,
         _c.rm_destroy_calls, _c.pid_rm_destroy, _c.bat_rm_destroy,
         _c.rm_other_calls, _c.pid_rm_other, _c.bat_rm_other,
         _c.identity_mismatch, _c.meta_fail, _c.err)
   end)
   pcall(function()
      require('lib.perf_counters').register('v352bind', _c)
   end)
   log:always('PATCH v352_bind INSTALLED (both-teardown-path handle binding)')
end

function V352BIND.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v352_bind', false) ~= true then
      log:always('PATCH v352_bind SKIPPED (gate off; census-first)')
      return
   end
   local ok, err = pcall(_install)
   if not ok then
      log:always('PATCH v352_bind SKIPPED err=' .. tostring(err))
   end
end

return V352BIND
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file c67e6284
