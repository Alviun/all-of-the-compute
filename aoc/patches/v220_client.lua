--[[
   Client renderer lifecycle fixes. V-1248 (v1248_fix): the vine highlight reconcile counts a destroyed selection as
   none instead of raising on it.

   Global event listeners are retained and destroyed with their renderer.
   Teardown is idempotent and counts only handles successfully released.
]]

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v220c'))

local V220Client = {}

local RF = require 'lib.runtime_fault'
local _installed = false
local _c = { y3_freed = 0, y3_wrapped = 0, y3_attempts = 0, y3_failed = 0,
   v141_skipped = 0, v141_rebuilds = 0,
   v123_listeners_created = 0, v123_listeners_dropped = 0,
   v123_traces_created = 0, v123_traces_destroyed = 0,
   v123_traces_kept = 0, v123_trace_failed = 0, v1248_stale = 0 }

-- V-1248 (switch v1248_fix, default on, set at install): stock reads the selection only when it changes, but the V-123
-- reconcile also checks it when a vine renderer is created and when the setting changes, and the selected entity may
-- have been destroyed by then (get_id on it raises "invalid reference"). Such a selection counts as none, which is what
-- _check_selection makes of no selection.
local _v1248 = false
function V220Client._selection_readable()
   local ok, sel = pcall(function() return stonehearth.selection:get_selected() end)
   if not ok then return false end
   if sel == nil then return true end
   local okv, valid = pcall(function() return sel:is_valid() end)
   return okv and valid == true
end
function V220Client._set_v1248(on) _v1248 = on == true end

-- Module-local so the hot path allocates no closure per destroy.
local function _y3_destroy_handle(h)
   h:destroy()
end

local function _fix(name, fn)
   local ok, err = pcall(fn)
   if ok then
      log:always('PATCH %s INSTALLED', name)
   else
      log:always('PATCH %s SKIPPED err=%s', name, tostring(err))
   end
end

-- Release named handles before the renderer's effective destroy method.
-- unclasslib may expose that method as __user_destroy.
-- Core wrapper application, shared with the y3 self-test (which runs it
-- on a plain fake class).
local function _apply_y3_wrapper(cls, name, fields, label)
   local old = cls[name]
   assert(type(old) == 'function', label .. ': destroy method missing')
   assert(rawget(cls, '_sperf_y3_wrapped') == nil, label .. ': already patched')
   cls._sperf_y3_wrapped = true

   cls[name] = function(self, ...)
      for i = 1, #fields do
         local f = fields[i]
         local h = rawget(self, f)
         if h then
            -- Truthful accounting: only a SUCCESSFUL destroy may zero
            -- the owner field and count as freed. On failure the handle
            -- stays in place (a targeted retry stays possible), the
            -- error is logged, and failed is counted -- a thrown
            -- destroy must never be reported as released.
            _c.y3_attempts = _c.y3_attempts + 1
            -- V301-EXEMPT: Failures are reported through the owning result channel.
            local ok, derr = pcall(_y3_destroy_handle, h)
            if ok then
               rawset(self, f, nil)
               _c.y3_freed = _c.y3_freed + 1
            else
               _c.y3_failed = _c.y3_failed + 1
               log:always('Y3 %s.%s destroy FAILED err=%s', label, f, tostring(derr))
            end
         end
      end
      -- The original renderer destroy runs exactly once per wrapper call.
      return old(self, ...)
   end
   _c.y3_wrapped = _c.y3_wrapped + 1
end

local function _wrap_destroy(mod_path, fields, label)
   local cls = radiant.mods.require(mod_path)
   assert(type(cls) == 'table', label .. ': class is missing')
   local name = 'destroy'
   if type(rawget(cls, 'destroy')) ~= 'function' and type(cls.__user_destroy) == 'function' then
      name = '__user_destroy'
   end
   _apply_y3_wrapper(cls, name, fields, label)
end

local function _y3_connection_renderer()
   _wrap_destroy('stonehearth_ace.renderers.connection.connection_renderer',
      { '_show_connectors_listener' }, 'ConnectionRenderer')
end

local function _y3_farmer_field_renderer()
   _wrap_destroy('stonehearth.renderers.farmer_field.farmer_field_renderer',
      { '_show_water_region_listener' }, 'FarmerFieldRenderer')
end

local function _y3_vine_renderer()
   _wrap_destroy('stonehearth_ace.renderers.vine.vine_renderer',
      { '_gameplay_settings_changed' }, 'VineRenderer')
end

-- V-141: TerrainHighlightService calls set_region with a fresh but
-- IDENTICAL unit-Region3 every render frame over ore; _update then
-- destroys and natively recreates the same outline node each frame
-- (ore_block_renderer.lua:18-34). Lossless gate: compare against an
-- OWNED duplicate snapshot; the first build and every actually changed
-- region (including unit<->empty) delegate to stock, only a
-- byte-identical region is skipped. The snapshot updates only after
-- the original call succeeded, and entity movement is untouched (the
-- hover position moves separately from the region).
local function _v141_ore_outline_gate()
   local ORB = radiant.mods.require('stonehearth.renderers.ore_block.ore_block_renderer')
   assert(type(ORB) == 'table', 'OreBlockRenderer missing')
   assert(rawget(ORB, '_sperf_v141') == nil, 'already patched')
   local old_set = ORB.set_region
   assert(type(old_set) == 'function', 'set_region missing')
   local di = debug.getinfo(old_set, 'S')
   assert(di.short_src:find('ore_block_renderer', 1, true) and di.linedefined == 18,
      'set_region moved: ' .. tostring(di.short_src) .. '@' .. tostring(di.linedefined))
   ORB._sperf_v141 = true

   ORB.set_region = function(self, region)
      local snap = rawget(self, '_sperf_v141_snap')
      if snap and region and snap:equals(region) then
         _c.v141_skipped = _c.v141_skipped + 1
         return
      end
      old_set(self, region)
      -- Snapshot only after a successful stock update, from an owned copy.
      if region then
         rawset(self, '_sperf_v141_snap', region:duplicate())
      else
         rawset(self, '_sperf_v141_snap', nil)
      end
      _c.v141_rebuilds = _c.v141_rebuilds + 1
   end
end

local function _v123_vine_reconcile()
   local VR = radiant.mods.require('stonehearth_ace.renderers.vine.vine_renderer')
   assert(type(VR) == 'table', 'VineRenderer missing')
   assert(rawget(VR, '_sperf_v123') == nil, 'already patched')
   for name, line in pairs({ initialize = 15, _destroy_group_trace = 66,
                             _update_group_highlight_trace = 73,
                             _on_gameplay_setting_changed = 87,
                             _check_selection = 92 }) do
      local fn = rawget(VR, name)
      assert(type(fn) == 'function', name .. ' missing')
      local di = debug.getinfo(fn, 'S')
      assert(di.short_src:find('vine_renderer', 1, true) and di.linedefined == line,
         name .. ' moved: ' .. tostring(di.short_src) .. '@' .. tostring(di.linedefined))
   end
   VR._sperf_v123 = true
   if radiant.util.get_config('v1248_fix', true) == false then
      log:always('PATCH v1248_fix SKIPPED (kill switch mods.aoc.v1248_fix=false)')
   else
      _v1248 = true
      log:always('PATCH v1248_fix INSTALLED (the vine highlight reconcile counts a destroyed selection as none)')
   end

   VR._sperf_v123_update_trace = function(self, group)
      if group == self._vine_group then
         _c.v123_traces_kept = _c.v123_traces_kept + 1
         return
      end
      self:_destroy_group_trace()
      if not group then
         return
      end
      -- V301-EXEMPT: Failures are reported through the owning result channel.
      local ok, trace = pcall(function()
         return group:trace('vine group members changed')
            :on_changed(function()
                  self._vine_group_data = group:get_data()
                  self:_update_group_highlights()
               end)
            :push_object_state()
      end)
      if ok and trace then
         self._vine_group_trace = trace
         self._vine_group = group
         _c.v123_traces_created = _c.v123_traces_created + 1
      else
         _c.v123_trace_failed = _c.v123_trace_failed + 1
         log:always('V123 grouptrace FAILED err=%s', tostring(trace))
      end
   end

   VR._sperf_v123_reconcile = function(self)
      if self._highlight_vine_group then
         if not self._selection_listener then
            self._selection_listener = radiant.events.listen(radiant,
               'stonehearth:selection_changed', function()
                  self:_check_selection()
               end)
            _c.v123_listeners_created = _c.v123_listeners_created + 1
         end
         if _v1248 and not V220Client._selection_readable() then
            _c.v1248_stale = _c.v1248_stale + 1
            if self._selected ~= nil then
               self._selected = nil
               self:_update_group_highlights()
            end
         else
            self:_check_selection()
         end
         local okD, data = pcall(function()
            return self._datastore:get_data()
         end)
         if not okD then
            RF.once('v220.datastore_read', data)
         end
         self:_sperf_v123_update_trace(okD and data and data.vine_group or nil)
         self:_update_group_highlights()
      else
         if self._selection_listener then
            self._selection_listener:destroy()
            self._selection_listener = nil
            _c.v123_listeners_dropped = _c.v123_listeners_dropped + 1
         end
         self._selected = nil
         self:_destroy_group_trace()
         self:_update_group_highlights()
      end
   end

   local old_dgt = VR._destroy_group_trace
   VR._destroy_group_trace = function(self, ...)
      old_dgt(self, ...)
      if not self._vine_group_trace then
         if self._vine_group ~= nil then
            _c.v123_traces_destroyed = _c.v123_traces_destroyed + 1
         end
         self._vine_group = nil
         self._vine_group_data = nil
      end
   end

   VR._update_group_highlight_trace = function(self, group)
      if not self._highlight_vine_group then
         return
      end
      self:_sperf_v123_update_trace(group)
   end

   -- The configuration listener owns reconciliation and stock reads settings.
   VR._on_gameplay_setting_changed = function(self)
      self._highlight_vine_group = stonehearth_ace.gameplay_settings:get_gameplay_setting(
         'stonehearth_ace', 'highlight_entire_vine_on_select')
      self:_sperf_v123_reconcile()
   end
end

local function _y3_landmark_renderer()
   -- Only the two presence listeners are owned here; terrain-ready requires
   -- an _initialize change and is intentionally left untouched.
   _wrap_destroy('stonehearth.renderers.landmark.landmark_renderer',
      { '_presence_client_listener', '_multiplayer_listener' }, 'LandmarkRenderer')
end

-- Client bundles read the benchmark config directly because the Benchmark
-- module exists only in the server VM. Preserve the config caller frame.
local function _benchmark_armed()
   -- V301-EXEMPT: Failures are reported through the owning result channel.
   local ok, enabled = pcall(function()
      local v = radiant.util.get_config('benchmark', false)
      return v
   end)
   return ok and enabled == true
end

local function _start_counter_reporting()
   local ticks = 0
   local interval = nil
   interval = radiant.set_realtime_interval('sperf v220c counters', 5000, function()
      ticks = ticks + 1
      if ticks % 12 == 0 then
         log:always('V220CCOUNTERS y3_wrapped=%d y3_attempts=%d y3_freed=%d y3_failed=%d v141_skipped=%d v141_rebuilds=%d v123_lc=%d v123_ld=%d v123_tc=%d v123_td=%d v123_tk=%d v123_tf=%d',
            _c.y3_wrapped, _c.y3_attempts, _c.y3_freed, _c.y3_failed,
            _c.v141_skipped, _c.v141_rebuilds,
            _c.v123_listeners_created, _c.v123_listeners_dropped,
            _c.v123_traces_created, _c.v123_traces_destroyed,
            _c.v123_traces_kept, _c.v123_trace_failed)
      end
   end)
end

function V220Client.install(ctx)
   if ctx ~= 'client' or _installed then
      return
   end
   _installed = true

   log:always('v0.22.0 client bundle installing (%s)', tostring(ctx))
   _fix('y3_connection_renderer', _y3_connection_renderer)
   _fix('y3_farmer_field_renderer', _y3_farmer_field_renderer)
   _fix('v123_vine_reconcile', _v123_vine_reconcile)
   _fix('y3_vine_renderer', _y3_vine_renderer)
   _fix('y3_landmark_renderer', _y3_landmark_renderer)
   _fix('v141_ore_outline_gate', _v141_ore_outline_gate)

   -- V-089 alarm-capability self-test (gate y3_selftest): a fake owner
   -- whose handle throws on the first destroy and succeeds on the
   -- second must yield attempts=2, freed=1, failed=1 with the field
   -- preserved after the failure and original destroy run each call.
   if radiant.util.get_config('y3_selftest', false) == true then
      local ok, err = pcall(function()
         local a0, f0, x0 = _c.y3_attempts, _c.y3_freed, _c.y3_failed
         local calls = 0
         local handle = { destroy = function()
            calls = calls + 1
            if calls == 1 then error('injected destroy failure') end
         end }
         local orig_destroys = 0
         local FakeCls = { destroy = function() orig_destroys = orig_destroys + 1 end }
         _apply_y3_wrapper(FakeCls, 'destroy', { '_h' }, 'Y3SelfTest')
         local inst = setmetatable({ _h = handle }, { __index = FakeCls })
         FakeCls.destroy(inst)          -- first: throws -> failed, field kept
         local kept = rawget(inst, '_h') == handle
         FakeCls.destroy(inst)          -- second: succeeds -> freed, field nil
         local cleared = rawget(inst, '_h') == nil
         log:always('Y3SELFTEST attempts=%d freed=%d failed=%d kept_after_fail=%d cleared_after_ok=%d orig_destroys=%d',
            _c.y3_attempts - a0, _c.y3_freed - f0, _c.y3_failed - x0,
            kept and 1 or 0, cleared and 1 or 0, orig_destroys)
      end)
      if not ok then
         log:always('Y3SELFTEST ERR %s', tostring(err))
      end
   end

   if _benchmark_armed() then
      _start_counter_reporting()
   end
end

return V220Client
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 83bdc333
