--[[
   Client fixes for signal traces, sky updates, and connection selection.

   Signal traces are replaced only after old handles are destroyed. Sky updates
   skip identical integer-second states outside transitions. Async selection
   results are guarded by service generation.
]]

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v110c'))

local V110Client = {}

local _installed = false
local ACE_VERSION_LOCK = '0.9.6.22/0.9.6.22b'   -- lib/ace_version.lua decides

local MAX_INTERPOLATE_SECONDS = 120   -- sky_renderer_service.lua:12

local _aoc_pin_name; local function _fix(name, fn)   -- _aoc_pin_name: the fix being installed, for its code pins (lib/ace_pins.lua)
   _aoc_pin_name = name; local ok, err = pcall(fn); _aoc_pin_name = nil; require('lib.ace_pins').finish(name)
   if ok then
      log:always('PATCH %s INSTALLED', name)
   elseif type(err) == 'string' and err:find('!= locked', 1, true) then
      log:always('PATCH %s SKIPPED (VERSION_LOCK) err=%s', name, tostring(err))
   else
      log:always('PATCH %s SKIPPED err=%s', name, tostring(err))
   end
end

local function _assert_ace_version()
   assert(rawget(_G, 'stonehearth_ace'), 'ACE not present (vanilla mode)')
   local info = radiant.resources.load_json('/stonehearth_ace/version.json')
   local version = info and tostring(info.version)
   assert(require('lib.ace_version').known(version, _aoc_pin_name),
      string.format('ACE %s != locked %s', tostring(version), ACE_VERSION_LOCK))
end

-- =========================================================================
-- Release the previous screen-position trace before stock replaces its handle.
-- =========================================================================
local function _e19_signal_screen_trace_leak()
   local SignalService = radiant.mods.require('stonehearth.services.client.signal.signal_service')
   assert(type(SignalService._add_signal_to_pending_rendering) == 'function', '_add_signal_to_pending_rendering missing')
   assert(type(SignalService._render_pending_effects) == 'function', '_render_pending_effects missing')
   assert(rawget(SignalService, '_sperf_old__add_signal_to_pending_rendering') == nil, 'already patched')

   SignalService._sperf_old__add_signal_to_pending_rendering = SignalService._add_signal_to_pending_rendering
   SignalService._add_signal_to_pending_rendering = function(self, signal)
      -- Stock immediately recreates an equivalent trace after this cleanup.
      if not self._frame_trace and self._screen_location_update_frame_trace then
         self._screen_location_update_frame_trace:destroy()
         self._screen_location_update_frame_trace = nil
      end
      return self:_sperf_old__add_signal_to_pending_rendering(signal)
   end
end

-- =========================================================================
-- Gate sky interpolation updates without changing the resulting sky state.
-- apply_sky resets the cache on every settings change;
-- Skip _update for the same second outside transitions, while preserving the
-- _interpolate_time only marks changed after an actual recomputation.
-- =========================================================================
local function _e8_sky_frame_gate()
   local SkyRenderer = radiant.mods.require('stonehearth.services.client.sky_renderer.sky_renderer_service')
   assert(type(SkyRenderer._interpolate_time) == 'function', '_interpolate_time missing')
   assert(type(SkyRenderer._update) == 'function', '_update missing')
   assert(type(SkyRenderer.apply_sky) == 'function', 'apply_sky missing')
   assert(rawget(SkyRenderer, '_sperf_old__update') == nil, 'already patched')

   -- Every settings transition runs through apply_sky, which rearms the gate.
   SkyRenderer._sperf_old_apply_sky = SkyRenderer.apply_sky
   SkyRenderer.apply_sky = function(self, sky)
      self._sperf_last_seconds = nil
      return self:_sperf_old_apply_sky(sky)
   end

   -- Retained renderer state is already correct for identical input.
   -- All five stock call sites ignore the boolean return value (:30, :223,
   -- Preserve transition checks at :239, :308, and :340.
   SkyRenderer._sperf_old__update = SkyRenderer._update
   SkyRenderer._update = function(self, seconds)
      if not self._transition and seconds == self._sperf_last_seconds then
         return false
      end
      self._sperf_last_seconds = seconds
      self:_sperf_old__update(seconds)
      return true
   end

   -- Preserve _interpolate_time (sky_renderer_service.lua:320-345).
   -- Preserve stock arithmetic and mark only after _update ran.
   SkyRenderer._sperf_old__interpolate_time = SkyRenderer._interpolate_time
   SkyRenderer._interpolate_time = function(self, now)
      local updated = false
      if self._sv.calendar_seconds_since_last_update then
         local interpolation_time = now - self._sv.render_time_at_last_update
         if interpolation_time > self._render_ms_between_updates then
            interpolation_time = self._render_ms_between_updates
         end
         if self._render_ms_between_updates ~= 0 then
            local interpolation_seconds = self._sv.calendar_seconds_since_last_update * (interpolation_time / self._render_ms_between_updates)
            interpolation_seconds = math.min(math.floor(interpolation_seconds), MAX_INTERPOLATE_SECONDS)
            updated = self:_update(self._sv.calendar_seconds + interpolation_seconds)
         end
      end
      self._sv.last_render_time_ms = now
      if updated then
         self.__saved_variables:mark_changed()   -- Dirty only after a real change.
      end
   end
end

-- =========================================================================
-- Skip the selection RPC when the server reports no connection graphs.
-- init captures the function value, so the listener must be re-registered.
-- =========================================================================
local function _t5_client_selection_gate()
   _assert_ace_version()
   local CCS = radiant.mods.require('stonehearth_ace.services.client.connection_client.connection_client_service')
   local svc = stonehearth_ace.connection_client
   assert(svc, 'connection_client instance missing')
   assert(svc._selection_changed_listener, '_selection_changed_listener missing (ACE init changed?)')
   assert(type(CCS._on_selection_changed) == 'function', '_on_selection_changed missing')
   assert(rawget(CCS, '_sperf_apply_selected') == nil, 'already patched')

   -- Stock connection diff and event propagation.
   CCS._sperf_apply_selected = function(self, selected_id, entities)
      local diff = {}
      for id, _ in pairs(entities) do
         if not self._last_selected[id] then
            diff[id] = true
         end
      end
      for id, _ in pairs(self._last_selected) do
         if not entities[id] then
            diff[id] = false
         end
      end
      if selected_id then
         diff[selected_id] = nil
      end
      self._last_selected = entities

      for id, in_selected_graphs in pairs(diff) do
         local entity = radiant.entities.get_entity(tonumber(id))
         radiant.events.trigger(entity, 'stonehearth_ace:entity_in_selected_graphs_changed', in_selected_graphs)
      end
   end

   CCS._on_selection_changed = function(self)
      local selected = stonehearth.selection:get_selected()
      local selected_id = selected and selected:get_id()

      -- A monotonic generation prevents stale selection RPCs from restoring
      -- an older connection graph after a newer selection.
      local gen = (self._sperf_sel_gen or 0) + 1
      self._sperf_sel_gen = gen

      -- An unknown flag fails open to the stock RPC.
      if not selected_id or self._sperf_any_graphs == false then
         self:_sperf_apply_selected(selected_id, {})
         return
      end
      _radiant.call_obj('stonehearth_ace.connection', 'get_entities_in_selected_graphs_command', selected_id)
         :done(function(response)
            if self._sperf_sel_gen ~= gen then
               return   -- A newer selection has already been applied.
            end
            self:_sperf_apply_selected(selected_id, response.entities)
         end)
   end

   -- Re-register because init captured the old function value.
   svc._selection_changed_listener:destroy()
   svc._selection_changed_listener = radiant.events.listen(radiant, 'stonehearth:selection_changed', svc, CCS._on_selection_changed)

   -- A service generation prevents a delayed flag RPC from recreating a trace
   -- after root teardown. Missing flag state retains stock behavior.
   svc._sperf_svc_gen = svc._sperf_svc_gen or 0
   local svc_gen = svc._sperf_svc_gen
   _radiant.call('aoc:sperf_get_connection_graph_flag')
      :done(function(r)
         if (svc._sperf_svc_gen or 0) ~= svc_gen then
            return   -- Teardown won the race; do not touch the dead instance.
         end
         if r and r.store then
            V110Client._attach_flag(svc, r.store)
         end
      end)

   -- Own and destroy the listener and flag trace added above before ACE teardown.
   -- V301-EXEMPT: Failures are reported through the owning result channel.
   local ok_teardown = pcall(function()
      assert(type(CCS.destroy_listeners) == 'function', 'destroy_listeners is missing')
      assert(rawget(CCS, '_sperf_z11') == nil, 'already patched')
      CCS._sperf_z11 = true
      local old_destroy_listeners = CCS.destroy_listeners
      CCS.destroy_listeners = function(self, ...)
         if rawget(self, '_sperf_flag_trace') then
            pcall(function() self._sperf_flag_trace:destroy() end)
            rawset(self, '_sperf_flag_trace', nil)
         end
         rawset(self, '_sperf_flag_store', nil)
         -- Invalidate callbacks before releasing listeners and traces.
         rawset(self, '_sperf_sel_gen', (rawget(self, '_sperf_sel_gen') or 0) + 1)
         -- Invalidate the flag request as part of the same teardown epoch.
         rawset(self, '_sperf_svc_gen', (rawget(self, '_sperf_svc_gen') or 0) + 1)
         if rawget(self, '_selection_changed_listener') then
            pcall(function() self._selection_changed_listener:destroy() end)
            rawset(self, '_selection_changed_listener', nil)
         end
         return old_destroy_listeners(self, ...)
      end
   end)
   log:always('PATCH z11_connection_client_teardown %s', ok_teardown and 'INSTALLED' or 'SKIPPED')
end

function V110Client.install(ctx)
   if _installed or ctx ~= 'client' then
      return
   end
   _installed = true

   log:always('v0.11.0 client bundle installing (%s)', tostring(ctx))
   _fix('e19_signal_screen_trace_leak', _e19_signal_screen_trace_leak)
   _fix('e8_sky_frame_gate', _e8_sky_frame_gate)
   if rawget(_G, 'stonehearth_ace') then
      _fix('t5_client_selection_gate', _t5_client_selection_gate)
      if radiant.util.get_config('v1129_fix', true) == false then
         log:always('PATCH v1129_fix SKIPPED (kill switch mods.aoc.v1129_fix=false)')
      else
         log:always('PATCH v1129_fix INSTALLED (a connection-graph flag that does not arrive as a store leaves selection on the stock call)')
      end
   end
end

-- The connection-graph flag store, as the server call returned it, into a trace on the service (t5 above).
-- V-1129 (kill switch mods.aoc.v1129_fix=false; client-local; from the voluntary diagnostics 2026-11-14,
-- "v110_client.lua:188: attempt to call method 'trace_data' (a nil value)", 7 times in one install): the value can be
-- something that is not a traceable store. Then nothing is kept: the flag stays unknown, and an unknown flag makes
-- the selection use the stock call (_on_selection_changed above).
V110Client.v1129 = { attached = 0, unusable = 0 }
function V110Client._attach_flag(svc, store)
   local function attach()
      svc._sperf_flag_store = store
      svc._sperf_flag_trace = store:trace_data('sperf t5 graph flag')
         :on_changed(function()
               -- Preserve nil as unknown so selection falls back to stock.
               local data = store:get_data()
               svc._sperf_any_graphs = data and data.any_graphs
            end)
         :push_object_state()
   end
   if radiant.util.get_config('v1129_fix', true) == false then
      attach()
      return true
   end
   local ok = pcall(attach)
   if ok then
      V110Client.v1129.attached = V110Client.v1129.attached + 1
      return true
   end
   svc._sperf_flag_store, svc._sperf_flag_trace = nil, nil
   V110Client.v1129.unusable = V110Client.v1129.unusable + 1
   if V110Client.v1129.unusable == 1 and not V110Client._cell_active then
      pcall(function() log:always('V1129 DELIVERED #1 the connection-graph flag did not arrive as a store (%s): selection keeps the stock call', type(store)) end)
   end
   return false
end

return V110Client
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file cd7de684
