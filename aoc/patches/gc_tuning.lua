-- Optional Lua GC tuning. Larger pause and step multipliers trade higher heap
-- peaks for fewer, faster collection cycles. All settings are reversible.

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('gc'))

local GcTuning = {}

local _installed = false
local _pause_timer = nil
-- Retain the handle so the diagnostic sampler can be destroyed.
local _drift_probe = nil

local function _install_pause_collector()
   -- Run one full collection when the game transitions from running to paused.
   local was_running = true
   local last_collect = 0
   _pause_timer = radiant.set_realtime_interval('aoc gc pause watch', 5000, function()
      -- V301-EXEMPT: the error path logs every occurrence through log:warning.
      local ok, err = pcall(function()
         local running = radiant.gamestate.is_running()
         local now = radiant.get_realtime()
         if was_running and not running and (now - last_collect) > 30 then
            local before = collectgarbage('count') / 1024
            collectgarbage('collect')
            last_collect = now
            log:always('paused -> full collect: %.1fMB -> %.1fMB', before, collectgarbage('count') / 1024)
         end
         was_running = running
      end)
      if not ok then
         log:warning('pause collector error: %s', tostring(err))
      end
   end)
end

function GcTuning.install(ctx)
   if _installed then
      return
   end

   -- Default off: the engine owns normal GC pacing and pause collection can stall.
   if not radiant.util.get_config('gc_enabled', false) then
      log:always('PATCH gc_tuning SKIPPED (disabled via config)')
      return
   end

   local pause = radiant.util.get_config('gc_pause', 300)
   local stepmul = radiant.util.get_config('gc_stepmul', 400)

   if type(pause) ~= 'number' or pause < 100 or pause > 1000
         or type(stepmul) ~= 'number' or stepmul < 100 or stepmul > 2000 then
      log:error('PATCH gc_tuning SKIPPED (invalid config: pause=%s stepmul=%s)',
         tostring(pause), tostring(stepmul))
      return
   end

   -- collectgarbage returns the previous setting, which is included in the log.
   local old_pause = collectgarbage('setpause', pause)
   local old_stepmul = collectgarbage('setstepmul', stepmul)
   _installed = true

   log:always('PATCH gc_tuning INSTALLED (%s): pause %s->%d stepmul %s->%d heap=%.1fMB jit=%s',
      tostring(ctx), tostring(old_pause), pause, tostring(old_stepmul), stepmul,
      collectgarbage('count') / 1024, tostring(rawget(_G, 'jit') ~= nil))

   -- Report engine-level GC settings when available.
   local engine_keys = {
      'lua.gc_step_pause', 'lua.gc_step_mul', 'lua.force_full_gc',
      'lua.enable_luajit', 'lua.memory', 'lua.enable_memory_profiler',
   }
   for _, key in ipairs(engine_keys) do
      -- V301-EXEMPT: Failures are reported through the owning result channel.
      local ok, value = pcall(function()
         return radiant.util.get_global_config(key, '<unset>')
      end)
      log:always('GCPROBE %s = %s', key, ok and tostring(value) or ('<error: ' .. tostring(value) .. '>'))
   end

   -- This sampler reapplies the configured pause value; only its first read is
   -- an unbiased drift observation. Keep it diagnostic-only and destroyable.
   -- Keep the get_config caller frame for namespace resolution.
   local drift_on = radiant.util.get_config('gc_drift_probe', true)
   if drift_on == true then
      _drift_probe = radiant.set_realtime_interval('aoc gc drift probe', 60000, function()
         -- V301-EXEMPT: Failures are reported through the owning result channel.
         local ok, err = pcall(function()
            local current_pause = collectgarbage('setpause', pause)
            local current_stepmul = collectgarbage('setstepmul', stepmul)
            log:always('GCPROBE drift (%s): pause=%s stepmul=%s heap=%.1fMB',
               tostring(ctx), tostring(current_pause), tostring(current_stepmul),
               collectgarbage('count') / 1024)
         end)
         if not ok then
            log:warning('gc drift probe error: %s', tostring(err))
         end
      end)
   end

   if ctx == 'server' and radiant.util.get_config('gc_collect_on_pause', true) then
      _install_pause_collector()
   end
end

function GcTuning.is_installed()
   return _installed
end

return GcTuning
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 497546e6
