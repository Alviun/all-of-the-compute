--[[
   V-954 A buff's duration statistic no longer streams the buff to every client (gate v954_fix, default on since its
   fix/control cells c115, tools/cells/v954stat.ps1; kill switch mods.aoc.v954_fix=false; server, MPGate first).

   ACE's Buff:_update_duration_stat (ace_buff.lua:336-349) runs every 25-35 game minutes for each buff with a
   duration_statistics_key (sleep, hunger, thirst, weather, swimming, drunkenness) on a citizen with ACE's statistics
   component. It moves the server-side prev_duration_time and adds the elapsed time to the statistic, then marks the
   buff's datastore changed (:343), which streams the whole buff to every client. No client file reads
   prev_duration_time (stock and ACE ui: 0 references), and the buff's countdown in the UI runs on its own timer
   (buff_item.js:30). The datastore is saved whole (R-945), so the value is kept in saves without the mark.

   Fix: the same body without the mark. Everything else is ACE's: the statistics component lookup, the stored time and
   the increment. Installed only on the pinned ACE body; MP latch runs it.
]]

local MPGate = require 'lib.mp_gate'

local V954 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v954'))
local _installed = false
local _c = { calls = 0, skipped_marks = 0, mp = 0, delivered = 0 }
V954.counters = _c

local CLASS = 'stonehearth.components.buffs.buff'
-- stonehearth_ace 0.9.6.22
local PIN = { 'stonehearth_ace/monkey_patches/ace_buff.lua', 336, 349, '544e7786:737' }

local function _matches(fn)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or d.short_src or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   local h = require('patches.thought_icon_guard').body_hash(fn)
   if src:sub(-#PIN[1]) == PIN[1] and d.linedefined == PIN[2] and d.lastlinedefined == PIN[3] and h == PIN[4] then return true end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(h)
end

function V954._wrap(orig)
   return function(self)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return orig(self)
      end
      _c.calls = _c.calls + 1
      -- ace_buff.lua:337-348 without :343
      local stats_comp = self._sv._entity:get_component('stonehearth_ace:statistics')
      if stats_comp then
         -- if we already have a prev_duration_time then add the difference
         -- otherwise, simply record the current time
         local prev_time = self._sv.prev_duration_time
         self._sv.prev_duration_time = stonehearth.calendar:get_elapsed_time()
         _c.skipped_marks = _c.skipped_marks + 1
         if _c.delivered == 0 then
            _c.delivered = 1
            log:always('V954 DELIVERED #1 a buff duration statistic updated without streaming the buff')
         end

         if prev_time then
            stats_comp:increment_stat('buffs_duration', self._json.duration_statistics_key, math.max(0, self._sv.prev_duration_time - prev_time))
         end
      end
   end
end

function V954._install(Buff)
   assert(type(Buff) == 'table', 'Buff class missing')
   assert(rawget(Buff, '_aoc_v954') == nil, 'already patched')
   local f = rawget(Buff, '_update_duration_stat')
   local ok, why = _matches(f)
   assert(ok, '_update_duration_stat is not the pinned ACE body: ' .. tostring(why))
   Buff._aoc_v954 = true
   Buff._update_duration_stat = V954._wrap(f)
end

function V954.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v954_fix', true) == false then
      log:always('PATCH v954_fix SKIPPED (kill switch mods.aoc.v954_fix=false)')
      return
   end
   local ok, err = pcall(function()
      assert(rawget(_G, 'stonehearth_ace'), 'ACE not present')
      V954._install(radiant.mods.require(CLASS))
   end)
   log:always('PATCH v954_fix %s', ok and 'INSTALLED (a buff duration statistic no longer marks the buff for streaming)'
      or ('SKIPPED err=' .. tostring(err)))
end

return V954
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 0eb9c6e5
