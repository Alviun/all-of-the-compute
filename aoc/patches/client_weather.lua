-- Avoid redundant snow renderer updates while preserving the stock callback.
-- Install before terrain_ready, when the weather frame trace is created.
--
-- V-268 (G-322, C; gate v268_fix, default ON since 0.95.0, kill switch v268_fix=false): with the upgrade armed,
-- the per-frame callback stops making its three client reads
-- (weather get_data + get_clip_enabled + get_xray_mode, ~163 Hz) and is
-- fed from a dirty snapshot instead: a weather-data trace updates the
-- cached snow amount, and synchronous wrappers on the two state setters
-- (SubterraneanViewService:set_clip_enabled :96-110 and
-- :toggle_xray_mode :196-215, both stock-owned -- ACE's
-- ace_subterranean_view_service touches neither) run the ORIGINAL
-- setter first and then refresh the cached end state via the original
-- getters. The frame callback keeps its exact renderer call order and
-- change-dedup. Partial install, unknown wrapper or body drift keeps
-- today's full frame poll (cache never arms). A setter that throws after its
-- mutation still refreshes the cache before its error propagates (CR-76), and the
-- weather trace updates the snapshot BEFORE the stock body; a failed refresh disarms
-- to the live per-frame poll.

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v100c'))

local ClientWeather = {}

local _installed = false
local _c = { cached_frames = 0, polled_frames = 0, fallback_frames = 0, snapshot_updates = 0 }
ClientWeather.counters = _c

-- V-268 snapshot state; armed only when every seam installed cleanly.
local _v268 = { armed = false, snow = nil, clip = false, xray = false }
ClientWeather._v268 = _v268

local function _v268_arm_setters()
   local SV = require 'stonehearth.services.client.subterranean_view.subterranean_view_service'
   assert(type(SV) == 'table', 'SubterraneanViewService saknas')
   assert(rawget(SV, '_sperf_v268') == nil, 'already wrapped')
   local seams = {
      { name = 'set_clip_enabled', from = 96, to = 110 },
      { name = 'toggle_xray_mode', from = 196, to = 215 },
   }
   for _, s in ipairs(seams) do
      local fn = SV[s.name]
      assert(type(fn) == 'function', s.name .. ' saknas')
      local d = debug.getinfo(fn, 'S')
      assert(d.short_src:find('subterranean_view_service', 1, true)
         and not d.short_src:find('ace_', 1, true)
         and d.linedefined == s.from and d.lastlinedefined == s.to,
         s.name .. ' moved/wrapped: ' .. tostring(d.short_src)
         .. '@' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   end
   assert(type(SV.get_clip_enabled) == 'function'
      and type(SV.get_xray_mode) == 'function', 'getters saknas')
   SV._sperf_v268 = true

   local function refresh(self)
      -- End state via the original getters, after the original setter.
      _v268.clip = self:get_clip_enabled() and true or false
      _v268.xray = self:get_xray_mode() and true or false
      _c.snapshot_updates = _c.snapshot_updates + 1
   end
   for _, s in ipairs(seams) do
      local old = SV[s.name]
      SV[s.name] = function(self, ...)
         -- V301-EXEMPT: the setter's error is rethrown unchanged after the cache follows its end state.
         local okS, a, b, c = pcall(old, self, ...)
         -- the end state, also when the setter threw after its mutation (CR-76); on a refresh error the
         -- frame callback's fail-open poll reads the live getters
         local ok = pcall(refresh, self)
         if not ok then
            _v268.armed = false
         end
         if not okS then error(a, 0) end
         return a, b, c
      end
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

local function _g6_snow_uniform_gate()
   local WeatherRenderService = require 'stonehearth.services.client.weather_render.weather_render_service'
   assert(type(WeatherRenderService._trace_weather_service) == 'function', '_trace_weather_service missing')
   assert(type(WeatherRenderService._on_weather_changed) == 'function', '_on_weather_changed missing')
   assert(rawget(WeatherRenderService, '_sperf_old__trace_weather_service') == nil, 'already patched')

   -- Refuse a partial install if the service already owns a live frame trace.
   local svc = rawget(stonehearth, 'weather_render')
   if svc and svc._snow_update_on_frame_trace then
      error('frame trace already live -- patch would not apply this session')
   end

   local v268_wanted = radiant.util.get_config('v268_fix', true) ~= false

   WeatherRenderService._sperf_old__trace_weather_service = WeatherRenderService._trace_weather_service
   -- Stock weather trace with a value-change gate around renderer writes.
   WeatherRenderService._trace_weather_service = function(self)
      _radiant.call('stonehearth:get_service', 'weather'):done(function(response)
            self._weather_service = response.result
            self._weather_service_trace = self._weather_service:trace_data('weather render')
               :on_changed(function()
                     if _v268.armed then
                        -- Dirty snapshot BEFORE the stock body (CR-76): the only snow read per change,
                        -- instead of one per frame, and current even if the stock body throws.
                        -- V301-EXEMPT: snapshot failure just disarms to
                        -- the fail-open per-frame poll.
                        local ok = pcall(function()
                           _v268.snow = self._weather_service:get_data().current_snow_amount
                        end)
                        if not ok then
                           _v268.armed = false
                        end
                     end
                     self:_on_weather_changed()
                  end)
               :push_object_state()

            -- Arm once per VM; setter wraps survive F5, the snapshot
            -- values re-seed on every session join. A failed arm (R305: a
            -- sibling counter had wrapped the line-locked setters; any
            -- service-order race lands here too) is logged with its reason
            -- and retried from the frame callback that already runs -- no
            -- second scheduling route -- for a bounded number of frames
            -- before the poll is kept for good.
            local function try_arm()
               local SVs = rawget(stonehearth, 'subterranean_view')
               -- V301-EXEMPT: outcome feeds the PATCH v268_fix log line.
               local ok, err = pcall(function()
                  local SVc = require 'stonehearth.services.client.subterranean_view.subterranean_view_service'
                  if rawget(SVc, '_sperf_v268') == nil then
                     _v268_arm_setters()
                  end
                  assert(SVs, 'subterranean_view saknas')
                  _v268.clip = SVs:get_clip_enabled() and true or false
                  _v268.xray = SVs:get_xray_mode() and true or false
                  _v268.snow = self._weather_service:get_data().current_snow_amount
               end)
               _v268.armed = ok
               return ok, err
            end
            local arm_retries_left = 0
            if not v268_wanted and not _v268.reported_off then
               _v268.reported_off = true
               log:always('PATCH v268_fix SKIPPED (kill switch mods.aoc.v268_fix=false; frame poll kept)')
            end
            if v268_wanted and not _v268.armed then
               local ok, err = try_arm()
               if ok then
                  log:always('PATCH v268_fix INSTALLED (snapshot-fed snow frame callback)')
               else
                  arm_retries_left = 30   -- one attempt per 60 frames, ~30 s at 60 fps
                  log:always('PATCH v268_fix DEFERRED (arming failed: %s; retrying from the frame callback, frame poll retained meanwhile)', tostring(err))
               end
            end
            local arm_frame_counter = 0

            local last_snow = nil
            local last_enabled = nil
            -- Verification row (gate v268_report, default OFF). It rides
            -- the callback that already runs; no timer and no second
            -- scheduling route. Emitted exactly once, after enough
            -- frames that the armed/polled split is unambiguous.
            local want_report = radiant.util.get_config('v268_report', false) == true
            local report_at = 600
            local reported = false
            self._snow_update_on_frame_trace = _radiant.client.trace_render_frame()
               :on_frame_start('update snow amount', function(now, alpha, frame_time, frame_time_wallclock)
                  if not self._weather_service then
                     return
                  end
                  if arm_retries_left > 0 and not _v268.armed then
                     arm_frame_counter = arm_frame_counter + 1
                     if arm_frame_counter >= 60 then
                        arm_frame_counter = 0
                        arm_retries_left = arm_retries_left - 1
                        local ok, err = try_arm()
                        if ok then
                           arm_retries_left = 0
                           log:always('PATCH v268_fix INSTALLED (snapshot-fed snow frame callback; armed from the frame callback)')
                        elseif arm_retries_left == 0 then
                           log:always('PATCH v268_fix SKIPPED (arming failed after retries: %s; frame poll retained)', tostring(err))
                        end
                     end
                  end
                  local snow_amount
                  if _v268.armed then
                     -- V-268: locals only; same effective value as the
                     -- three live reads, same order below.
                     snow_amount = _v268.snow
                     if snow_amount == nil then
                        -- G-531: this IS a live read, so it counts as a
                        -- poll, never as a cached frame. Counting it as
                        -- cached would make a future "zero polls" claim
                        -- false.
                        snow_amount = self._weather_service:get_data().current_snow_amount
                        _c.fallback_frames = _c.fallback_frames + 1
                        _c.polled_frames = _c.polled_frames + 1
                     else
                        _c.cached_frames = _c.cached_frames + 1
                     end
                     if _v268.clip or _v268.xray then
                        snow_amount = 0  -- Disabled in slice/xray mode because heightmap is buggy.
                     end
                  else
                     snow_amount = self._weather_service:get_data().current_snow_amount
                     if stonehearth.subterranean_view:get_clip_enabled() or stonehearth.subterranean_view:get_xray_mode() then
                        snow_amount = 0  -- Disabled in slice/xray mode because heightmap is buggy.
                     end
                     _c.polled_frames = _c.polled_frames + 1
                  end
                  -- Cross the renderer boundary only when the value changes.
                  if snow_amount ~= last_snow then
                     last_snow = snow_amount
                     _radiant.renderer.set_global_uniform('snow_amount', snow_amount)
                  end
                  local enabled = snow_amount > 0
                  if enabled ~= last_enabled then
                     last_enabled = enabled
                     _radiant.renderer.set_pipeline_stage_enabled('SnowCover', enabled)
                  end
                  if want_report and not reported
                     and (_c.cached_frames + _c.polled_frames) >= report_at then
                     reported = true
                     -- V301-EXEMPT: a failed report must never disturb
                     -- the render frame.
                     pcall(function()
                        log:always('V268REPORT armed=%s cached_frames=%d polled_frames=%d fallback_frames=%d snapshot_updates=%d snow=%s clip=%s xray=%s',
                           tostring(_v268.armed), _c.cached_frames,
                           _c.polled_frames, _c.fallback_frames, _c.snapshot_updates,
                           tostring(_v268.snow), tostring(_v268.clip),
                           tostring(_v268.xray))
                     end)
                  end
               end)
         end)
   end
end

function ClientWeather.install(ctx)
   if _installed or ctx ~= 'client' then
      return
   end
   _installed = true

   log:always('client weather bundle installing (%s)', tostring(ctx))
   _fix('g6_snow_uniform_gate', _g6_snow_uniform_gate)
end

return ClientWeather
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 07fdfaa2
