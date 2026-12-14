--[[
   Load-hitch meter (diagnostic, client; gate mods.aoc.frame_meter, default off and silent). From client init (the
   save load included) for frame_meter_seconds (default 120): the wall time between consecutive render frames
   (_host:get_realtime_us at each _radiant.client.trace_render_frame on_frame_start), as a histogram, one row per
   10 s slice and the 12 longest frames with their offset from the start. radiant:client:game_joined does not fire on
   a save loaded from the command line, so it is only the fallback start when the trace is not available at init; its
   offset is logged when it fires. The engine's own frame_time_wallclock argument is logged beside the first frames,
   to bind its unit. Read-only; the trace is destroyed when the window ends.
   Rows: FRAMEMETER ARMED / START / JOINED / UNIT / SLICE / LONG / DONE (nonce frame_meter_nonce).
]]

local FM = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('frame_meter'))
local BUCKETS = { 17, 33, 50, 100, 250, 1000 }   -- ms upper bounds; the last bucket is everything above
local SLICE_S = 10
local KEEP_LONG = 12

local function now_us()
   return require('lib.clock_us').now_us()   -- V-1197
end

-- Pure accumulator (also used by the offline test): feed(dt_ms, offset_s) per frame, rows() at the end.
function FM.new()
   local A = { frames = 0, hist = {}, slices = {}, long = {}, max_ms = 0, total_ms = 0 }
   for i = 1, #BUCKETS + 1 do A.hist[i] = 0 end
   function A.feed(dt_ms, off_s)
      A.frames = A.frames + 1
      A.total_ms = A.total_ms + dt_ms
      if dt_ms > A.max_ms then A.max_ms = dt_ms end
      local b = #BUCKETS + 1
      for i = 1, #BUCKETS do
         if dt_ms <= BUCKETS[i] then b = i; break end
      end
      A.hist[b] = A.hist[b] + 1
      local si = math.floor(off_s / SLICE_S) + 1
      local s = A.slices[si]
      if not s then
         s = { frames = 0, max_ms = 0, over50 = 0, over100 = 0, over50_ms = 0 }
         A.slices[si] = s
      end
      s.frames = s.frames + 1
      if dt_ms > s.max_ms then s.max_ms = dt_ms end
      if dt_ms > 50 then s.over50 = s.over50 + 1; s.over50_ms = s.over50_ms + dt_ms end
      if dt_ms > 100 then s.over100 = s.over100 + 1 end
      -- keep the KEEP_LONG longest frames
      if #A.long < KEEP_LONG or dt_ms > A.long[#A.long].ms then
         table.insert(A.long, { ms = dt_ms, at = off_s })
         table.sort(A.long, function(x, y) return x.ms > y.ms end)
         if #A.long > KEEP_LONG then table.remove(A.long) end
      end
   end
   function A.hist_text()
      local parts = {}
      for i = 1, #BUCKETS do parts[#parts + 1] = string.format('le%d:%d', BUCKETS[i], A.hist[i]) end
      parts[#parts + 1] = string.format('gt%d:%d', BUCKETS[#BUCKETS], A.hist[#BUCKETS + 1])
      return table.concat(parts, ',')
   end
   return A
end

function FM.start(seconds, nonce)
   local A = FM.new()
   local t0 = now_us()
   local last = nil
   local unit_rows = 0
   local trace
   local done = false
   local function finish()
      if done then return end
      done = true
      for i, s in pairs(A.slices) do
         log:always('FRAMEMETER SLICE nonce=%s t=%d-%ds frames=%d max_ms=%.1f over50=%d over100=%d over50_ms=%.0f',
            nonce, (i - 1) * SLICE_S, i * SLICE_S, s.frames, s.max_ms, s.over50, s.over100, s.over50_ms)
      end
      for i, l in ipairs(A.long) do
         log:always('FRAMEMETER LONG nonce=%s rank=%d ms=%.1f at_s=%.1f', nonce, i, l.ms, l.at)
      end
      log:always('FRAMEMETER DONE nonce=%s seconds=%d frames=%d mean_ms=%.2f max_ms=%.1f hist=%s', nonce, seconds, A.frames,
         A.frames > 0 and A.total_ms / A.frames or 0, A.max_ms, A.hist_text())
      if trace then pcall(function() trace:destroy() end) end
      trace = nil
   end
   trace = _radiant.client.trace_render_frame():on_frame_start('aoc frame meter', function(now, alpha, frame_time, wall)
      if done then return end
      local t = now_us()
      if last then
         local dt_ms = (t - last) / 1000
         local off_s = (t - t0) / 1000000
         if unit_rows < 5 then
            unit_rows = unit_rows + 1
            log:always('FRAMEMETER UNIT nonce=%s dt_ms=%.3f frame_time=%s frame_time_wallclock=%s', nonce, dt_ms,
               tostring(frame_time), tostring(wall))
         end
         A.feed(dt_ms, off_s)
         if off_s >= seconds then finish() end
      end
      last = t
   end)
   log:always('FRAMEMETER START nonce=%s seconds=%d', nonce, seconds)
end

function FM.install()
   if radiant.util.get_config('frame_meter', false) ~= true then return end
   local seconds = tonumber(radiant.util.get_config('frame_meter_seconds', 120)) or 120
   local nonce = tostring(radiant.util.get_config('frame_meter_nonce', 'none'))
   log:always('FRAMEMETER ARMED seconds=%d nonce=%s', seconds, nonce)
   local t_install = now_us()
   local ok, err = pcall(FM.start, seconds, nonce)
   if not ok then log:always('FRAMEMETER ERROR start at init: %s', tostring(err)) end
   radiant.events.listen_once(radiant, 'radiant:client:game_joined', function()
      log:always('FRAMEMETER JOINED nonce=%s at_s=%.1f', nonce, (now_us() - t_install) / 1000000)
      if not ok then
         ok, err = pcall(FM.start, seconds, nonce)
         if not ok then log:always('FRAMEMETER ERROR start: %s', tostring(err)) end
      end
   end)
end

return FM
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 8a8822c5
