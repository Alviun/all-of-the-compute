--[[
   V-943a (gate v943_fix, default on; kill switch mods.aoc.v943_fix=false; server, first branch MPGate.latched()).
   The AI loop no longer streams its debug spin counter to every client on every spin.

   Cost. Stock AIComponent:start (ai_component.lua:512-642) runs one thread per AI entity; every turn of its loop does
   `self._sv.spin_count = self._sv.spin_count + 1` and `self.__saved_variables:mark_changed()` (:536-537), so the whole
   ai component (spin count, status text key and data) is serialized and sent to every client at every spin. The MP
   census on Ottoman (CR-225 V-943, c58: 46 citizens, two clients) counted 150 such marks a second, 12 % of every Lua
   call that dirties a datastore. spin_count's only reader is debugtools' job monitor (job_monitor.js:340); the status
   text the game UI shows has its own mark in set_status_text_key (ACE ace_ai_component.lua:6-26, V-193 on top).

   Fix. A replica of the stock body in which only the spin mark is gone: the counter still counts in _sv, so the next
   real mark (a status text change) carries its current value to the job monitor. Installed only when AIComponent.start
   is the stock function at its pinned span (no ACE or AOC wrapper); anything else keeps stock. In MP the replica runs
   too (mods.aoc.mp_all_fixes); a latched MPGate makes the loop mark as stock.
]]

local MPGate = require 'lib.mp_gate'

local V943 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v943'))
local _installed = false
local _c = { loops = 0, spins = 0, marks_skipped = 0, marks_mp = 0, delivered = 0 }
V943.counters = _c
V943._cell_active = false

local PIN = { file = 'components/ai/ai_component.lua', from = 512, to = 642 }
-- ai_component.lua:20-24, read by the pinned body through upvalues the replica cannot reach
local UNYIELDING_SPIN_WARNING_THRESHOLD = 10
local UNYIELDING_SPIN_REASONS_TABLE_SIZE = 10
local WAIT_AFTER_UNYIELDING_MS = { 0, 50, 200, 500, 1000, 2000, 2000, 3500, 5000 }

local function _spin_mark(self)
   _c.spins = _c.spins + 1
   if MPGate.latched() then
      _c.marks_mp = _c.marks_mp + 1
      self.__saved_variables:mark_changed()
      return
   end
   _c.marks_skipped = _c.marks_skipped + 1
   if _c.delivered == 0 and not V943._cell_active then
      _c.delivered = 1
      pcall(function() log:always('V943 DELIVERED #1 an AI spin did not stream the ai component to the clients') end)
   end
end
V943._spin_mark = _spin_mark

-- Spin context (V-943 addendum, 2026-12-19; control bit mods.aoc.v943_spin_context=false). The warning below names the
-- entity but not what it was doing: the release engine strips GetLastAbortReason (INCLUDE_AI_DEBUG_INFO), so every
-- report reads "<Define INCLUDE_AI_DEBUG_INFO ...>". At the first unyielding spin of a streak, before the loop sets its
-- own "confused" status, the entity's status text key and the uris in its status data are kept; the warning then adds
-- them with the entity's uri and job. Plain Lua reads, only on those two occasions; no names (a status string is kept
-- only when it has the form of a uri or alias), nothing else changes.
local _ctx_on = true
local function _status_uri(v)
   if type(v) == 'string' then
      -- the game turns a status target into its display name (an i18n key) and the player's own name for it
      -- (set_status_text_key, ai_component.lua:224-241): the key is kept, a name never
      local key = v:match('^i18n%(([%w_:%.%-/]+)%)$')
      if key then return key:sub(1, 96) end
      if v:find(':', 1, true) and v:match('^[%w_:%.%-/]+$') then return v:sub(1, 96) end
      return nil
   end
   if type(v) == 'number' or type(v) == 'boolean' then return tostring(v) end
   local ok, uri = pcall(function() return v:is_valid() and v:get_uri() or nil end)
   return ok and type(uri) == 'string' and uri:sub(1, 96) or nil
end
local function _spin_note(self)
   if not _ctx_on or self._num_unyielded_spins ~= 1 then return end
   local ok, txt = pcall(function()
      local key = self._sv.status_text_key
      local parts = { 'status ' .. ((type(key) == 'string' and key ~= '') and key or '-') }
      local data = self._sv.status_text_data
      if type(data) == 'table' then
         local keys = {}
         for k in pairs(data) do keys[#keys + 1] = tostring(k) end
         table.sort(keys)
         local n = 0
         for i = 1, #keys do
            if n >= 4 then break end
            local u = not keys[i]:find('custom', 1, true) and _status_uri(data[keys[i]]) or nil
            if u then parts[#parts + 1] = keys[i] .. '=' .. u; n = n + 1 end
         end
      end
      return table.concat(parts, ' ')
   end)
   rawset(self, '_aoc_spin_note', ok and txt or nil)
   _c.spin_notes = (_c.spin_notes or 0) + 1
end
local function _spin_text(self)
   if not _ctx_on then return '' end
   local ok, txt = pcall(function()
      local e = self._entity
      local parts = {}
      local note = rawget(self, '_aoc_spin_note')
      if note then parts[#parts + 1] = 'first spin ' .. note end
      parts[#parts + 1] = 'entity ' .. tostring(e:get_uri())
      local job = e:get_component('stonehearth:job')
      local juri = job and job.get_job_uri and job:get_job_uri()
      if juri then parts[#parts + 1] = 'job ' .. tostring(juri) end
      return ' [AOC spin context: ' .. table.concat(parts, '; ') .. ']'
   end)
   rawset(self, '_aoc_spin_note', nil)
   _c.spin_texts = (_c.spin_texts or 0) + 1
   return ok and txt or ''
end
V943._spin_note, V943._spin_text = _spin_note, _spin_text
function V943._set_context(on) _ctx_on = on and true or false end

-- REPLICA BEGIN (stock ai_component.lua:512-642; only the spin mark and the spin context differ, tools/tests/v943_aispin.test.py)
local function start(self)
   assert(not self._dead)

   self._carry_listener = radiant.events.listen(self._entity, 'stonehearth:carry_block:carrying_changed', self, self._on_carrying_changed)
   self._position_trace = radiant.entities.trace_location(self._entity, 'top frame position trace')
                                             :on_changed(function()
                                                self:_on_position_changed()
                                             end)

   local sc = self._entity:get_component('stonehearth:storage')
   if sc then
      self._backpack_full = sc:is_full()
      self._backpack_add_listener = radiant.events.listen(self._entity, 'stonehearth:storage:item_added', self, self._on_backpack_changed)
      self._backpack_rem_listener = radiant.events.listen(self._entity, 'stonehearth:storage:item_removed', self, self._on_backpack_changed)
   end

   self._thread:set_name(tostring(self._entity))
   self._thread:set_thread_main(function()
      self:_create_top_execution_frame()

      while not self._dead do
         local success, err = radiant.xpcall(function()
            while not self._dead do
               -- increment the spin count, indicating we've spun through the loop 1 more time!
               self._sv.spin_count = self._sv.spin_count + 1
               _spin_mark(self)

               while not radiant.entities.exists_in_world(self._entity) do
                  -- If we're not in the world yet, don't bother running!
                  self._log:debug('AI component is not yet a part of the world.')
                  self._thread:sleep_realtime(250)
               end

               local start_tick = radiant.gamestate.now()
               self._log:debug('starting new execution frame run in ai loop')

               self:set_entity_state_is_stale(false)
               self._execution_frame:run({})

               if self:get_entity_state_is_stale() then
                  self._log:debug('%s entity state stale. Stopping execution frame', self._entity)
                  self._execution_frame:stop()
               end

               self._log:debug('reached bottom of execution frame run in ai loop')
               radiant.events.trigger_async(self._entity, 'stonehearth:ai:ended_main_ai_loop_iteration')

               -- Don't go back to running if we thought without ever yielding (i.e. without doing
               -- any real work).  This also prevents tight ai loops that never yield (possibly
               -- because some unit keeps aborting).
               local unyielding = false
               while radiant.gamestate.now() - start_tick == 0 do
                  unyielding = true
                  self._num_unyielded_spins = self._num_unyielded_spins + 1
                  _spin_note(self)
                  local num_abort_reasons = #self._last_abort_reasons
                  if num_abort_reasons > UNYIELDING_SPIN_REASONS_TABLE_SIZE then
                     table.remove(self._last_abort_reasons, 1) -- remove first element from table because that is the oldest reason
                     num_abort_reasons = num_abort_reasons - 1
                  end
                  local last_abort_reason = self._last_abort_reasons[num_abort_reasons]

                  local reason = self._execution_frame:get_last_abort_reason()
                  if last_abort_reason and last_abort_reason.reason == reason then
                     last_abort_reason.count = last_abort_reason.count + 1
                  else
                     local new_abort_reason = {
                        reason = reason,
                        count = 1
                     }
                     table.insert(self._last_abort_reasons, new_abort_reason)
                  end
                     self._log:info('yielding thread because we thought or aborted without yielding.')
                  self._thread:sleep_realtime(0)
               end

               if unyielding then
                  if self._num_unyielded_spins >= UNYIELDING_SPIN_WARNING_THRESHOLD then
                     radiant.verify(false, "%s has not yielded after %d ai spins. Are they in a bad state? Last abort reasons: %s",
                                       self._entity,
                                       self._num_unyielded_spins,
                                       self:_get_last_abort_reasons_string() .. _spin_text(self))
                     self._last_abort_reasons = {}
                     self._num_unyielded_spins = 0
                  else
                     local backoff_time = WAIT_AFTER_UNYIELDING_MS[self._num_unyielded_spins] or 0
                     self:set_status_text_key('stonehearth:ai.actions.status_text.confused')
                     self._log:warning('yielding thread for the game time equivalent of', backoff_time, 'millisedonds because we thought or aborted without yielding.')
                     self._abort_backoff_timer = radiant.gamestate.set_timer('ai abort backoff', backoff_time, function()
                           if self._thread and not self._thread:is_finished() then
                              self._thread:resume()
                           end
                           self._abort_backoff_timer = nil
                        end)
                     self._thread:suspend()
                  end
               else
                  self._last_abort_reasons = {}
                  self._num_unyielded_spins = 0
               end

               if self._execution_frame:get_state() == 'dead' then
                  self:_create_top_execution_frame()
               else
                  -- BUG: This stop may cause task:notify_completed to be fired. If that synchronous callback
                  -- destroys the entity, execution_frame:destroy will run before the stop logic is complete,
                  -- causing ai havoc. Critters despawning synchronously on notify_completed in the
                  -- trapping_grounds_component used to do this.
                  self._execution_frame:stop()
               end
            end
         end, function(error_message)
            if not error_message:find(':kill_thread:radiant_policy_rethrow') then
               -- unless this is a message that the ai thread should die, we should error so people know.
               _host:report_error(error_message)
            end
            return error_message
         end)

         if not success then
            -- We throw an error containinng radiant_policy_rethrow in order to unwind the stack on thread exit.
            -- Rethrow the error here so the thread can exit.
            if err:find(':kill_thread:radiant_policy_rethrow') then
               radiant.set_decoda_break_on_error(false)
               error(err)
            end
         end
      end
   end)

   self._thread:start()
end
-- REPLICA END

local function _install()
   local AI = radiant.mods.require('stonehearth.components.ai.ai_component')
   assert(type(AI) == 'table', 'AIComponent missing')
   assert(rawget(AI, '_aoc_v943') == nil, 'already patched')
   local orig = rawget(AI, 'start')
   assert(type(orig) == 'function', 'start missing')
   local d = debug.getinfo(orig, 'S')
   local src = tostring(d.source):gsub('^@', ''):gsub('\\', '/'):lower()
   local cut = #src - #PIN.file
   assert(src:sub(-#PIN.file) == PIN.file and (cut <= 0 or src:sub(cut, cut) == '/')
      and d.linedefined == PIN.from and d.lastlinedefined == PIN.to,
      'start is not the stock body: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   rawset(AI, '_aoc_v943', orig)
   rawset(AI, 'start', start)
end

function V943.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v943_fix', true) == false then
      log:always('PATCH v943_fix SKIPPED (kill switch mods.aoc.v943_fix=false)')
      return
   end
   local ok, err = pcall(_install)
   if not ok then
      log:always('PATCH v943_fix SKIPPED (fault: %s)', tostring(err))
      return
   end
   _ctx_on = radiant.util.get_config('v943_spin_context', true) ~= false
   pcall(function() require('lib.perf_counters').register('v943', _c) end)
   log:always('PATCH v943_fix INSTALLED (the AI loop counts its spins without streaming the ai component to every client each spin; spin context %s)', _ctx_on and 'on' or 'off')
end

return V943
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 9138fa4b
