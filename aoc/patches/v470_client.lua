--[[
   Weather-renderer lifecycle (R-091; V-769 and V-730 since 0.90.0).

   Every patched renderer starts its clock trace in the done callback of the 'stonehearth:get_clock_object' call
   its activate makes. An answer that arrives after destroy installs a trace on the dead renderer, which keeps it
   alive and keeps spawning effects (the meteor shower also creates anchors no one destroys).

   V-769 (mods.aoc.v769_fix, default on): the activate wrapper hands the stock body a guarded promise for exactly
   that call, recognised by its caller being the wrapped activate itself, so an answer after destroy is dropped
   before it creates anything. A renderer whose activate made no recognised call keeps R-091's bounded sweeper.
   v769_fix=false restores R-091 alone: every destroyed renderer is swept for up to ten minutes, and the meteor
   shower stays stock.

   Effect anchors (the six R-091 renderers) still get their 30 s particle grace before they are destroyed.
]]

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v470c'))

local V470Client = {}

local _installed = false
local _c = {
   z33_anchors_scheduled = 0,
   z33_anchors_destroyed = 0,
   z33_late_traces_killed = 0,   -- delayed clock traces caught after destroy
   z33_err = 0,
   v769_guarded = 0,             -- activations whose clock call got the guarded promise
   v769_unguarded = 0,           -- activations without a recognised clock call (swept as before)
   v769_admitted = 0,            -- clock answers delivered to a live renderer
   v769_dropped = 0,             -- clock answers dropped after destroy
   v769_restore_conflict = 0,    -- _radiant.call was replaced during activate and left as found
}
V470Client.counters = _c

local GRACE_MS = 30000
local CLOCK_CALL = 'stonehearth:get_clock_object'

-- Track dead instances until delayed clock traces can no longer appear.
local SWEEP_MS = 15000
local SWEEPS_MAX = 40   -- 40 sweeps of 15 s
local _dead = {}
local _sweeper = nil

local function _ensure_sweeper()
   if _sweeper then
      return
   end
   _sweeper = radiant.set_realtime_interval('sperf z33 late-trace sweep', SWEEP_MS, function()
      -- V301-EXEMPT: Failures are reported through the owning result channel.
      local ok = pcall(function()
         local any = false
         for inst, left in pairs(_dead) do
            any = true
            if inst._clock_trace then
               inst._clock_trace:destroy()
               inst._clock_trace = nil
               _c.z33_late_traces_killed = _c.z33_late_traces_killed + 1
            end
            if left <= 1 then
               _dead[inst] = nil
            else
               _dead[inst] = left - 1
            end
         end
         if not any and _sweeper then
            _sweeper:destroy()
            _sweeper = nil
         end
      end)
      if not ok then _c.z33_err = _c.z33_err + 1 end
   end)
end

local _SPEC = {
   { path = 'stonehearth.data.weather.windy.windy_renderer',                        anchor = '_gust_anchor',  label = 'windy' },
   { path = 'stonehearth_ace.data.weather.windy_chilly.windy_chilly_renderer',      anchor = '_gust_anchor',  label = 'windy_chilly',   ace = true },
   { path = 'stonehearth_ace.data.weather.windy_springtime.windy_springtime_renderer', anchor = '_gust_anchor', label = 'windy_springtime', ace = true },
   { path = 'stonehearth_ace.data.weather.under_siege.under_siege_renderer',        anchor = '_gust_anchor',  label = 'under_siege',    ace = true },
   { path = 'stonehearth_ace.data.weather.sandy_drifts.sandy_drifts_renderer',      anchor = '_drift_anchor', label = 'sandy_drifts',   ace = true },
   { path = 'stonehearth_ace.data.weather.snow.snow_drifts_renderer',               anchor = '_drift_anchor', label = 'snow_drifts',    ace = true },
   -- V-730: stock destroy releases the meteor anchors itself; only the clock guard is added
   { path = 'stonehearth_ace.data.weather.event_meteor_shower.event_meteor_shower_renderer', label = 'meteor_shower', ace = true, guard_only = true },
}

local function _pack(...) return { n = select('#', ...), ... } end

-- Forwards every method to the real promise; done's callback runs only while the renderer is alive.
local function _guarded_promise(p, owner)
   local proxy = {}
   proxy.done = function(_, fn, ...)
      p:done(function(...)
         if rawget(owner, '_aoc_v769_dead') then
            _c.v769_dropped = _c.v769_dropped + 1
            return
         end
         _c.v769_admitted = _c.v769_admitted + 1
         return fn(...)
      end, ...)
      return proxy
   end
   return setmetatable(proxy, { __index = function(_, k)
      local v = p[k]
      if type(v) == 'function' then
         return function(_, ...) return v(p, ...) end
      end
      return v
   end })
end
V470Client._guarded_promise = _guarded_promise

local function _wrap_activate(Renderer)
   local old_activate = Renderer.activate
   Renderer.activate = function(self, ...)
      local real_call = _radiant.call
      local guarded = false
      local function call(name, ...)
         if not guarded and name == CLOCK_CALL then
            -- level 2 is the function that called _radiant.call (no pcall here: it would shift the level)
            local caller = debug.getinfo(2, 'f')
            if caller and caller.func == old_activate then
               guarded = true
               return _guarded_promise(real_call(name, ...), self)
            end
         end
         return real_call(name, ...)
      end
      _radiant.call = call
      local res = _pack(pcall(old_activate, self, ...))
      if _radiant.call == call then
         _radiant.call = real_call
      else
         _c.v769_restore_conflict = _c.v769_restore_conflict + 1
      end
      if guarded then
         _c.v769_guarded = _c.v769_guarded + 1
      else
         _c.v769_unguarded = _c.v769_unguarded + 1
         rawset(self, '_aoc_v769_unguarded', true)
      end
      if not res[1] then
         error(res[2], 0)
      end
      return unpack(res, 2, res.n)
   end
end

local function _patch_renderer(spec, guard)
   local Renderer = radiant.mods.require(spec.path)
   assert(type(Renderer) == 'table', spec.label .. ': class is missing')
   -- class() may expose destroy under its internal alias.
   local dname = type(rawget(Renderer, '__user_destroy')) == 'function' and '__user_destroy' or 'destroy'
   assert(type(Renderer[dname]) == 'function', spec.label .. ': destroy is missing')
   assert(type(Renderer.activate) == 'function', spec.label .. ': activate is missing')
   assert(rawget(Renderer, '_sperf_z33') == nil, spec.label .. ': already patched')
   Renderer._sperf_z33 = true

   local old_destroy = Renderer[dname]
   local anchor_field = spec.anchor
   if guard then
      _wrap_activate(Renderer)
   end

   Renderer[dname] = function(self, ...)
      -- an answer arriving from here on is dropped, also one delivered inside the stock destroy
      if guard then rawset(self, '_aoc_v769_dead', true) end
      local anchor = anchor_field and self[anchor_field]
      local ret = _pack(old_destroy(self, ...))
      -- only a renderer whose clock answer is not guarded can still grow a late trace
      if not guard or rawget(self, '_aoc_v769_unguarded') then
         -- V301-EXEMPT: Failures are reported through the owning result channel.
         local okg = pcall(function()
            _dead[self] = SWEEPS_MAX
            _ensure_sweeper()
         end)
         if not okg then _c.z33_err = _c.z33_err + 1 end
      end
      -- V301-EXEMPT: Failures are reported through the owning result channel.
      local ok = pcall(function()
         if anchor and anchor:is_valid() then
            _c.z33_anchors_scheduled = _c.z33_anchors_scheduled + 1
            -- Let active particles finish, then destroy the anchor and any
            -- clock trace recreated by a delayed async callback.
            radiant.set_realtime_timer('sperf z33 anchor grace', GRACE_MS, function()
               -- V301-EXEMPT: Failures are reported through the owning result channel.
               local ok2 = pcall(function()
                  if self._clock_trace then
                     self._clock_trace:destroy()
                     self._clock_trace = nil
                     _c.z33_late_traces_killed = _c.z33_late_traces_killed + 1
                  end
                  if anchor:is_valid() then
                     radiant.entities.destroy_entity(anchor)
                     _c.z33_anchors_destroyed = _c.z33_anchors_destroyed + 1
                  end
               end)
               if not ok2 then _c.z33_err = _c.z33_err + 1 end
            end)
         end
      end)
      if not ok then _c.z33_err = _c.z33_err + 1 end
      return unpack(ret, 1, ret.n)
   end
end

local function _fix(name, fn)
   local ok, err = pcall(fn)
   if ok then
      log:always('PATCH %s INSTALLED', name)
   else
      log:always('PATCH %s SKIPPED err=%s', name, tostring(err))
   end
end

function V470Client.install(ctx)
   if ctx ~= 'client' or _installed then
      return
   end
   _installed = true

   log:always('v0.47.0 client bundle installing (%s)', tostring(ctx))
   local ace = rawget(_G, 'stonehearth_ace') ~= nil
   local guard = radiant.util.get_config('v769_fix', true) == true
   if guard then
      log:always('PATCH v769_fix INSTALLED (a clock answer after a weather renderer is destroyed is dropped; unguarded renderers keep the sweep)')
   else
      log:always('PATCH v769_fix SKIPPED (kill switch v769_fix=false)')
   end
   for _, spec in ipairs(_SPEC) do
      if spec.ace and not ace then
         log:always('PATCH z33_%s SKIPPED (ACE not present)', spec.label)
      elseif spec.guard_only and not guard then
         log:always('PATCH z33_%s SKIPPED (kill switch v769_fix=false)', spec.label)
      else
         _fix('z33_' .. spec.label, function() _patch_renderer(spec, guard) end)
      end
   end

   -- V301-EXEMPT: Failures are reported through the owning result channel.
   pcall(function()
      local PC = require 'lib.perf_counters'
      PC.register('v470c', _c)
   end)

   if radiant.util.get_config('v769_cell', false) == true then
      V470Client._start_cell(tostring(radiant.util.get_config('v769_nonce', 'none')))
   end
end

-- ==== Cell (mods.aoc.v769_cell, harness only) ===================================================================
-- On the game screen, per class (stock windy, ACE sandy drifts, ACE meteor shower): one renderer is activated and
-- destroyed only after its clock answer arrived (live), one is destroyed right after activate, before the answer
-- (late). 5 s later the live one must hold a trace that stock destroy then releases, and the late one must hold none
-- (fix) or one (control, the late admission the finding describes); 20 s later the control's R-091 sweep must have
-- killed the late traces of the six it covers. One RESULT row.
local CELL_CLASSES = {
   { key = 'windy', path = 'stonehearth.data.weather.windy.windy_renderer' },
   { key = 'sandy', path = 'stonehearth_ace.data.weather.sandy_drifts.sandy_drifts_renderer' },
   { key = 'meteor', path = 'stonehearth_ace.data.weather.event_meteor_shower.event_meteor_shower_renderer' },
}

function V470Client._start_cell(nonce)
   local k = { err = 0, first_err = '' }
   local insts = {}
   local function fail(e) k.err = k.err + 1; if k.first_err == '' then k.first_err = tostring(e) end end
   local function new(path)
      local C = radiant.mods.require(path)
      local r = C()
      if type(r.initialize) == 'function' then r:initialize() end
      return r
   end
   local function step3()
      local ok, e = pcall(function()
         for _, c in ipairs(CELL_CLASSES) do
            k[c.key .. '_swept'] = (insts[c.key].late._clock_trace == nil) and 1 or 0
         end
      end)
      if not ok then fail(e) end
      log:always('V769CELL RESULT nonce=%s guard=%s windy=%d/%d/%d sandy=%d/%d/%d meteor=%d/%d/%d guarded=%d unguarded=%d admitted=%d dropped=%d err=%d first_err=%s',
         nonce, tostring(radiant.util.get_config('v769_fix', true) == true),
         k.windy_live or -1, k.windy_late or -1, k.windy_swept or -1, k.sandy_live or -1, k.sandy_late or -1, k.sandy_swept or -1,
         k.meteor_live or -1, k.meteor_late or -1, k.meteor_swept or -1,
         _c.v769_guarded, _c.v769_unguarded, _c.v769_admitted, _c.v769_dropped, k.err, k.first_err)
   end
   local function step2()
      local ok, e = pcall(function()
         for _, c in ipairs(CELL_CLASSES) do
            local s = insts[c.key]
            local had = s.live._clock_trace ~= nil
            s.live:destroy()
            k[c.key .. '_live'] = (had and s.live._clock_trace == nil) and 1 or 0
            k[c.key .. '_late'] = (s.late._clock_trace ~= nil) and 1 or 0
         end
      end)
      if not ok then fail(e) end
      radiant.set_realtime_timer('v769 cell sweep check', 20000, step3)
   end
   local function step1()
      local ok, e = pcall(function()
         for _, c in ipairs(CELL_CLASSES) do
            local live, late = new(c.path), new(c.path)
            live:activate()
            late:activate()
            late:destroy()
            insts[c.key] = { live = live, late = late }
         end
      end)
      if not ok then fail(e) end
      radiant.set_realtime_timer('v769 cell check', 5000, step2)
   end
   local tries = 0
   local function wait_game_screen()
      tries = tries + 1
      local okS, screen = pcall(function() return _radiant.client.get_current_ui_screen() end)
      if okS and screen == 'game_screen' then
         radiant.set_realtime_timer('v769 cell start', 10000, step1)
      elseif tries < 60 then
         radiant.set_realtime_timer('v769 cell wait', 5000, wait_game_screen)
      else
         fail('no game screen')
         step3()
      end
   end
   radiant.set_realtime_timer('v769 cell wait', 5000, wait_game_screen)
end

return V470Client
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 90c919be
