
local V117 = {}

local _installed = false
local _c = {
   traces_created = 0,
   traces_destroyed = 0,
   deferred = 0,
   entries = 0,
   exits = 0,
   entry_sync = 0,
   merged = 0,
}
V117.counters = _c
-- V-716 (addendum CR-889 under v117_fix; diagnosis bit mods.aoc.v716_merge=false draws twice as before): on a HUD
-- entry _on_ui_mode_changed draws right after the trace is created, so a state push the engine delivers during
-- push_object_state is not drawn as well. A later delivery, and the trace made at initialize, draw as before.
V117.merge = true

local _log = require('lib.quiet_log').wrap(radiant.log.create_logger('fish_trap_renderer'))

local function _get_class()
   local FTR = radiant.mods.require('stonehearth_ace.renderers.fish_trap.fish_trap_renderer')
   assert(type(FTR) == 'table', 'FishTrapRenderer saknas')
   return FTR
end

local function _destroy_key(FTR)
   if type(rawget(FTR, 'destroy')) == 'function' then
      return 'destroy'
   end
   assert(type(rawget(FTR, '__user_destroy')) == 'function', 'destroy/__user_destroy saknas')
   return '__user_destroy'
end

local function _install()
   local FTR = _get_class()
   assert(rawget(FTR, '_sperf_v117') == nil, 'already patched')
   assert(rawget(FTR, '_sperf_r117') == nil, 'render_census r117 active -- do not run both')

   local dkey = _destroy_key(FTR)
   -- Bodies verified against ACE 0.9.6.22 fish_trap_renderer.lua.
   local guards = {
      { FTR.initialize, 8, 24, 'initialize' },
      { FTR[dkey], 26, 38, 'destroy' },
      { FTR._destroy_water_region_node, 40, 45, '_destroy_water_region_node' },
      { FTR._on_ui_mode_changed, 47, 55, '_on_ui_mode_changed' },
      { FTR._in_hud_mode, 57, 59, '_in_hud_mode' },
      { FTR._update, 61, 77, '_update' },
   }
   for _, g in ipairs(guards) do
      local d = debug.getinfo(g[1], 'S')
      assert(d.short_src:find('fish_trap_renderer', 1, true)
         and d.linedefined == g[2] and d.lastlinedefined == g[3],
         g[4] .. ' moved/wrapped: ' .. tostring(d.short_src)
         .. '@' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   end
   FTR._sperf_v117 = true

   FTR._sperf_v117_create_trace = function(self, entering)
      if self._datastore_trace then
         return
      end
      local entry = entering == true
      local skip = entry and V117.merge
      -- Preserve stock lines 17-23; the initial push supplies state.
      self._datastore_trace = self._datastore.__saved_variables:trace('rendering fish trap')
         :on_changed(function()
               _log:debug('fish trap %s datastore changed', self._entity)
               if entry then
                  entry = false
                  _c.entry_sync = _c.entry_sync + 1
                  if skip then
                     skip = false
                     _c.merged = _c.merged + 1
                     return   -- the caller's _update follows at once
                  end
               end
               self:_update()
            end
         )
         :push_object_state()
      entry, skip = false, false
      _c.traces_created = _c.traces_created + 1
   end

   FTR.initialize = function(self, render_entity, datastore)
      self._render_entity = render_entity
      self._datastore = datastore
      self._entity = self._render_entity:get_entity()
      self._parent_node = self._render_entity:get_node()

      self._ui_view_mode = stonehearth.renderer:get_ui_mode()
      self._ui_mode_listener = radiant.events.listen(radiant, 'stonehearth:ui_mode_changed', self, self._on_ui_mode_changed)

      if self:_in_hud_mode() then
         self:_sperf_v117_create_trace()
      else
         _c.deferred = _c.deferred + 1
      end
   end

   FTR._on_ui_mode_changed = function(self)
      local mode = stonehearth.renderer:get_ui_mode()

      if self._ui_view_mode ~= mode then
         self._ui_view_mode = mode

         if self:_in_hud_mode() then
            _c.entries = _c.entries + 1
            if not self._datastore_trace then
               self:_sperf_v117_create_trace(true)
            end
         else
            _c.exits = _c.exits + 1
            if self._datastore_trace then
               self._datastore_trace:destroy()
               self._datastore_trace = nil
               _c.traces_destroyed = _c.traces_destroyed + 1
            end
         end
         self:_update()
      end
   end
end

-- ==== Telemetry ==========================================================
local function _start_telemetry(log)
   local done = false
   local interval = nil
   interval = radiant.set_realtime_interval('v117 telemetry', 60000, function()
      if done then
         return
      end
      local sp = rawget(_G, 'aoc')
      local finished = sp and sp.benchmark_done == true
      log:always('V117COUNTERS %s created=%d destroyed=%d deferred=%d entries=%d exits=%d',
         finished and 'FINAL' or 'SUMMARY',
         _c.traces_created, _c.traces_destroyed, _c.deferred, _c.entries, _c.exits)
      if finished then
         done = true
         if interval then
            interval:destroy()
            interval = nil
         end
      end
   end)
end

-- ==== Cell ================================================================
local function _mk_fake(FTR, hud)
   local fake = setmetatable({}, { __index = FTR })
   fake._in_hud_mode = function() return hud.v end
   return fake
end

local function _mk_datastore(rec)
   return {
      _sv = { water_region = nil },
      __saved_variables = {
         trace = function()
            local t = {}
            t.on_changed = function(_, cb) rec.cb = cb return t end
            t.push_object_state = function()
               rec.pushes = rec.pushes + 1
               if rec.cb then rec.cb() end
               return t
            end
            t.destroy = function() rec.destroyed = rec.destroyed + 1 end
            rec.created = rec.created + 1
            return t
         end,
      },
   }
end

local function _run_cell(k)
   local FTR = _get_class()
   assert(rawget(FTR, '_sperf_v117') == true, 'v117_fix ej installerad')
   local dkey = _destroy_key(FTR)
   local render_entity = {
      get_entity = function() return 'v117-fake-entity' end,
      get_node = function() return nil end,
   }

   local hud1 = { v = false }
   local rec1 = { created = 0, pushes = 0, destroyed = 0 }
   local f1 = _mk_fake(FTR, hud1)
   FTR.initialize(f1, render_entity, _mk_datastore(rec1))
   k.defer_no_trace = (f1._datastore_trace == nil and rec1.created == 0) and 1 or 0

   local updates = 0
   local real_update = f1._update
   f1._update = function(self) updates = updates + 1 return real_update(self) end
   hud1.v = true
   f1._ui_view_mode = 'sperf-prev'   -- Force a transition to the real mode.
   f1:_on_ui_mode_changed()
   k.entry_creates = (f1._datastore_trace ~= nil and rec1.created == 1
      and rec1.pushes == 1 and updates >= 1) and 1 or 0

   -- LEG 3: leaving the HUD destroys the trace and node synchronously.
   updates = 0
   hud1.v = false
   f1._ui_view_mode = 'sperf-prev2'
   f1:_on_ui_mode_changed()
   k.exit_destroys = (f1._datastore_trace == nil and rec1.destroyed == 1
      and updates >= 1) and 1 or 0

   -- LEG 4: re-entry creates a new trace and publishes the current region.
   hud1.v = true
   f1._ui_view_mode = 'sperf-prev3'
   f1:_on_ui_mode_changed()
   k.reentry_pushes = (f1._datastore_trace ~= nil and rec1.created == 2
      and rec1.pushes == 2) and 1 or 0

   -- LEG 5: an unchanged mode does not invoke the transition handler.
   local before = rec1.created
   f1._ui_view_mode = stonehearth.renderer:get_ui_mode()
   f1:_on_ui_mode_changed()
   k.same_mode_noop = (rec1.created == before) and 1 or 0

   local ok6 = pcall(function() f1[dkey](f1) end)
   k.destroy_clean = (ok6 and f1._datastore_trace == nil
      and f1._ui_mode_listener == nil and rec1.destroyed == 2) and 1 or 0

   local hud7 = { v = true }
   local rec7 = { created = 0, pushes = 0, destroyed = 0 }
   local f7 = _mk_fake(FTR, hud7)
   FTR.initialize(f7, render_entity, _mk_datastore(rec7))
   k.hud_init_traces = (f7._datastore_trace ~= nil and rec7.created == 1
      and rec7.pushes == 1) and 1 or 0
   pcall(function() f7[dkey](f7) end)
end

function V117.install(ctx)
   if _installed or ctx ~= 'client' then
      return
   end
   _installed = true
   local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v117'))
   if radiant.util.get_config('v117_fix', true) ~= true then
      log:always('PATCH v117_fix SKIPPED (kill switch)')
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v117_fix %s%s',
      ok and 'INSTALLED (HUD-gated fish trap trace lifecycle)' or 'SKIPPED',
      ok and '' or (' err=' .. tostring(err)))
   if not ok then
      return
   end

   V117.merge = radiant.util.get_config('v716_merge', true) ~= false
   log:always('PATCH v716_merge %s', V117.merge and 'INSTALLED (a HUD entry draws the fish trap outline once)'
      or 'SKIPPED (diagnosis bit mods.aoc.v716_merge=false: the entry draws twice)')

   if radiant.util.get_config('v117_telemetry', false) == true then
      _start_telemetry(log)
   end

   if radiant.util.get_config('v117_cell', false) == true then
      local nonce = tostring(radiant.util.get_config('v117_nonce', 'none'))
      radiant.set_realtime_timer('v117 cell start', 25000, function()
         local k = { defer_no_trace = -1, entry_creates = -1, exit_destroys = -1,
                     reentry_pushes = -1, same_mode_noop = -1, destroy_clean = -1,
                     hud_init_traces = -1, err = 0 }
         local okc, errc = pcall(_run_cell, k)
         if not okc then
            k.err = k.err + 1
            log:always('V117CELL korfel: %s', tostring(errc))
         end
         log:always('V117CELL RESULT nonce=%s schema=1 defer_no_trace=%d entry_creates=%d exit_destroys=%d reentry_pushes=%d same_mode_noop=%d destroy_clean=%d hud_init_traces=%d err=%d',
            nonce, k.defer_no_trace, k.entry_creates, k.exit_destroys,
            k.reentry_pushes, k.same_mode_noop, k.destroy_clean,
            k.hud_init_traces, k.err)
      end)
   end
end

return V117
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 0a8669f6
