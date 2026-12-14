
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v131'))

local V131 = {}

local _installed = false
local _c = {
   v131_scans = 0,       -- Full scans from thinking, job, level, or role wakes.
   v131_pieces = 0,      -- Total item checks.
   v131_hits = 0,        -- Ready transitions with a selected upgrade.
   v131_err = 0,
}
local _picked = {}

local function _census()
   local FEU = require 'stonehearth.ai.actions.upgrade_equipment.find_equipment_upgrade_action'
   assert(type(FEU) == 'table', 'FindEquipmentUpgrade is missing')
   assert(type(FEU._check_all_tracker_equipment) == 'function', '_check_all_tracker_equipment is missing')
   assert(type(FEU._check_equipment_piece) == 'function', '_check_equipment_piece is missing')
   assert(rawget(FEU, '_sperf_v131') == nil, 'already probed')
   FEU._sperf_v131 = true

   local old_scan = FEU._check_all_tracker_equipment
   FEU._check_all_tracker_equipment = function(self, ...)
      _c.v131_scans = _c.v131_scans + 1
      local ret = old_scan(self, ...)
      return ret
   end

   local old_piece = FEU._check_equipment_piece
   FEU._check_equipment_piece = function(self, item, ...)
      _c.v131_pieces = _c.v131_pieces + 1
      local before = self._ready
      local ret = old_piece(self, item, ...)
      local ok = pcall(function()
         if not before and self._ready then
            _c.v131_hits = _c.v131_hits + 1
            if #_picked < 5 and item and item.is_valid and item:is_valid() then
               _picked[#_picked + 1] = tostring(item:get_uri())
            end
         end
      end)
      if not ok then _c.v131_err = _c.v131_err + 1 end
      return ret
   end
end

function V131.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if not require('lib.telemetry_gate').enabled() then
      log:always('PATCH v131_census SKIPPED (telemetry off)')
      return
   end
   -- the V-131 cell turns it off: its wrapper over the V219 scan is foreign to V131Fix's call-time pin
   if radiant.util.get_config('v131_census', true) == false then
      log:always('PATCH v131_census SKIPPED (gate off)')
      return
   end
   local ok, err = pcall(_census)
   log:always('PATCH v131_census %s%s', ok and 'INSTALLED' or 'SKIPPED',
      ok and '' or (' err=' .. tostring(err)))

   local ticks = 0
   radiant.set_realtime_interval('v131 summary', 60000, function()
      ticks = ticks + 1
      log:always('V131CENSUS %s scans=%d pieces=%d hits=%d err=%d picked=[%s]',
         (rawget(_G, 'aoc') and aoc.benchmark_done) and 'FINAL' or 'SUMMARY',
         _c.v131_scans, _c.v131_pieces, _c.v131_hits, _c.v131_err,
         table.concat(_picked, ' '))
   end)

   pcall(function()
      local PC = require 'lib.perf_counters'
      PC.register('v131', _c)
   end)
end

return V131
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 3914ac49
