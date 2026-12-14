
local V301 = {}

local _installed = false

local function _run_cell(k, log)
   local RF = require 'lib.runtime_fault'

   RF._reset_for_test()
   RF.once('v301_cell.probe', 'cellfel A')
   RF.once('v301_cell.probe', 'cellfel A')
   RF.once('v301_cell.probe', 'cellfel A')
   k.three_faults_counted = (RF.count('v301_cell.probe') == 3) and 1 or 0

   RF.once('v301_cell.other', 'cellfel B')
   k.per_id_epoch = (RF.count('v301_cell.other') == 1) and 1 or 0

   RF._reset_for_test()
   RF.once('v301_cell.probe', 'cellfel C efter epokreset')
   k.new_epoch_logs = (RF.count('v301_cell.probe') == 1) and 1 or 0

   local ok4 = false
   local okr, err = pcall(function()
      local WSC = radiant.mods.require('stonehearth_ace.components.signals.wilderness_signal_component')
      if rawget(WSC, '_sperf_z13') ~= nil then
         return
      end
      local before = RF.count('v064_fix.classify')
      local listeners = { n = 0 }
      local f = setmetatable({
         _sv = { _wilderness_values = {}, wilderness_value = 0, signal_region = nil },
         _wild_listeners = {},
      }, { __index = WSC })
      f._create_wild_listener = function() listeners.n = listeners.n + 1 end
      local bomb = { get_id = function() return 31337 end,
                     get_uri = function() error('v301 cellbomb') end,
                     get_component = function() error('v301 cellbomb') end,
                     is_valid = function() return true end }
      pcall(function() f:_add_entity(31337, bomb) end)
      ok4 = RF.count('v064_fix.classify') == before + 1
   end)
   if not okr then
      log:always('V301CELL leg4-fel: %s', tostring(err))
   end
   k.wired_site = ok4 and 1 or 0
end

function V301.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v301'))

   if radiant.util.get_config('v301_cell', false) == true then
      local nonce = tostring(radiant.util.get_config('v301_nonce', 'none'))
      radiant.set_realtime_timer('v301 cell start', 25000, function()
         local k = { three_faults_counted = -1, per_id_epoch = -1,
                     new_epoch_logs = -1, wired_site = -1, err = 0 }
         local okc, errc = pcall(_run_cell, k, log)
         if not okc then
            k.err = k.err + 1
            log:always('V301CELL korfel: %s', tostring(errc))
         end
         log:always('V301CELL RESULT nonce=%s schema=1 three_faults_counted=%d per_id_epoch=%d new_epoch_logs=%d wired_site=%d err=%d',
            nonce, k.three_faults_counted, k.per_id_epoch, k.new_epoch_logs,
            k.wired_site, k.err)
      end)
   end
end

return V301
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 986022e1
