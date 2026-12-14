--[[
   V-1418 A bee skep's next pollination keeps its time over a save and a load (gate v1418_fix, default on; kill switch
   mods.aoc.v1418_fix=false; server, with ACE 0.9.6.22, MPGate first).

   ACE's BeeSkepComponent:_create_timers (bee_skep_component.lua:77-82) keeps its update in a plain calendar interval,
   which a save does not keep. After a load the handle is gone, _seasonality_check (:236-249) makes a new one, and the
   next pollination is a full random period (6h+90m) from the load: it is pushed back by up to a whole period, or comes
   earlier, at every load (Codex G-1377/G-1411, research/roadmap_evidence_20261202c/world/skep.lua).

   Fix: the same interval as a persistent one (calendar set_persistent_interval with radiant.bind(self, '_update')), so the
   save keeps it with its next time and drawn period, and the load finds the handle and leaves it. Winter pause,
   destroy and every other path are ACE's (they destroy the handle as before). A skep saved before this fix gets one new
   interval at its first load, as ACE does. MP runs ACE's.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1418'))
local _installed = false
local _c = { created = 0, delegated_mp = 0, delivered = 0 }
V.counters = _c
V._cell_active = false

local SRC = 'components/bee_skep/bee_skep_component'

function V._wrap(C)
   if type(C) ~= 'table' then error('BeeSkepComponent missing', 0) end
   if rawget(C, '_aoc_v1418') ~= nil then error('already patched', 0) end
   local old = C._create_timers
   if type(old) ~= 'function' then error('_create_timers missing', 0) end
   local d = debug.getinfo(old, 'S')
   if not (tostring(d.source):gsub('\\', '/'):find(SRC, 1, true) and d.linedefined == 77 and d.lastlinedefined == 82) then
      error('_create_timers is not the expected body: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined), 0)
   end
   if type(stonehearth.calendar.set_persistent_interval) ~= 'function' then error('no persistent calendar interval', 0) end
   C._aoc_v1418 = true
   V._old = old
   C._create_timers = function(self, ...)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return old(self, ...)
      end
      self._sv._update_timer = stonehearth.calendar:set_persistent_interval('bee skep update timer', self._update_period,
         radiant.bind(self, '_update'))
      _c.created = _c.created + 1
      if not V._cell_active and _c.delivered == 0 then
         _c.delivered = 1
         log:always('V1418 DELIVERED #1 a bee skep keeps its pollination timer in the save')
      end
   end
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1418_fix', true) == false then
      log:always('PATCH v1418_fix SKIPPED (kill switch mods.aoc.v1418_fix=false)')
      return
   end
   local ok, err = pcall(function()
      V._wrap(radiant.mods.require('stonehearth_ace.components.bee_skep.bee_skep_component'))
   end)
   if ok then pcall(function() require('lib.perf_counters').register('v1418', _c) end) end
   log:always('PATCH v1418_fix %s', ok and 'INSTALLED (a bee skep keeps its pollination timer in the save; MP runs ACE\'s)'
      or ('SKIPPED (' .. tostring(err) .. ')'))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 58eb525b
