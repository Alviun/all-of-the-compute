
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v171'))

local V171 = {}

local _installed = false
local KEY_H = 'mods.stonehearth.show_hearthling_paths'
local KEY_N = 'mods.stonehearth.show_npc_paths'
local _ferr = 0

local function _cfg()
   local v = radiant.util.get_global_config(KEY_H, false)
   return v
end

local function _set_flag(value)
   _radiant.call('radiant:set_config', KEY_H, value)
end

local function _notify()
   _radiant.call('stonehearth:on_client_config_changed')
end

local function _snap(tag)
   local V062 = require 'patches.v062_fix'
   local c = V062.counters
   local live, lazy = V062.registry_census()
   log:always('V171FIXTURE SNAP %s lazy_reg=%d full=%d enables=%d disables=%d rehydrates=%d terr=%d live=%d lazy=%d cfg=%s',
      tag, c.lazy_registered, c.full_inits, c.enables, c.disables,
      c.rehydrates, c.transition_err, live, lazy, tostring(_cfg()))
   return {
      lazy_reg = c.lazy_registered, full = c.full_inits,
      enables = c.enables, disables = c.disables,
      rehydrates = c.rehydrates, terr = c.transition_err,
      live = live, lazy = lazy, cfg = _cfg() and true or false,
   }
end

local function _step(fn)
   local ok = pcall(fn)
   if not ok then
      _ferr = _ferr + 1
   end
end

local function _run_toggle_sequence()
   local s0, s1, s2, s3
   _step(function() _set_flag(false); _notify() end)
   radiant.set_realtime_timer('v171 s0', 5000, function()
   _step(function() s0 = _snap('s0_off_baseline') end)
   _step(function() _set_flag(true); _notify() end)
   radiant.set_realtime_timer('v171 s1', 6000, function()
      _step(function() s1 = _snap('s1_after_on') end)
      _step(function() _set_flag(false); _notify() end)
      radiant.set_realtime_timer('v171 s2', 6000, function()
         _step(function() s2 = _snap('s2_after_off') end)
         _step(function() _set_flag(true); _notify() end)
         radiant.set_realtime_timer('v171 s3', 6000, function()
            _step(function() s3 = _snap('s3_after_second_on') end)
            _step(function() _set_flag(false); _notify() end)
            radiant.set_realtime_timer('v171 result', 2000, function()
               _step(function()
                  local d_en1 = s1.enables - s0.enables
                  local d_re1 = s1.rehydrates - s0.rehydrates
                  local d_dis2 = s2.disables - s1.disables
                  local d_en3 = s3.enables - s2.enables
                  log:always('V171FIXTURE RESULT mode=toggle lazy0=%d live0=%d cfg0=%s d_en1=%d d_re1=%d live1=%d cfg1=%s d_dis2=%d live2=%d d_en3=%d live3=%d terr=%d ferr=%d',
                     s0.lazy_reg, s0.live, tostring(s0.cfg),
                     d_en1, d_re1, s1.live, tostring(s1.cfg),
                     d_dis2, s2.live, d_en3, s3.live, s3.terr, _ferr)
               end)
               if not s3 then
                  log:always('V171FIXTURE RESULT mode=toggle INCOMPLETE ferr=%d', _ferr)
               end
            end)
         end)
      end)
   end)
   end)
end

local function _run_cold_sequence()
   _step(function()
      local s = _snap('cold')
      log:always('V171FIXTURE RESULT mode=cold full=%d live=%d lazy_reg=%d cfg=%s terr=%d ferr=%d',
         s.full, s.live, s.lazy_reg, tostring(s.cfg), s.terr, _ferr)
   end)
end

function V171.install(ctx)
   if _installed or ctx ~= 'client' then
      return
   end
   _installed = true
   local enabled = radiant.util.get_config('v171_fixture', false)
   if enabled ~= true then
      log:always('PATCH v171_fixture SKIPPED (gate off)')
      return
   end
   log:always('PATCH v171_fixture INSTALLED (armed; polling for pathfinder carriers)')

   local on_at_boot_early = _cfg()
   local tries = 0
   local poll = nil
   poll = radiant.set_realtime_interval('v171 arm poll', 5000, function()
      tries = tries + 1
      local carriers = 0
      pcall(function()
         local V062 = require 'patches.v062_fix'
         local c = V062.counters
         carriers = c.lazy_registered + c.full_inits + c.npc_bails
      end)
      if carriers > 0 then
         poll:destroy()
         poll = nil
         radiant.set_realtime_timer('v171 warmup', 20000, function()
            if on_at_boot_early then
               _run_cold_sequence()
            else
               _run_toggle_sequence()
            end
         end)
      elseif tries > 60 then
         poll:destroy()
         poll = nil
         log:always('V171FIXTURE RESULT INCONCLUSIVE (inga pathfinder-carriers inom 300 s)')
      end
   end)
end

return V171
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file ed549220
