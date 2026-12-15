--[[
   V-585 A new world's tree size passes a size threshold only when the value reaches it (gate v585_fix, default on;
   kill switch mods.aoc.v585_fix=false; server, MPGate first).

   The game's NonUniformQuantizer:quantize_down (lib/math/non_uniform_quantizer.lua:65-78) is the threshold lookup
   ("used for threshold code") behind Landscaper:_get_tree_size (landscaper.lua:450-462), its only caller. It rounds
   the value to the nearest integer before looking up its interval, so a value in the half unit below an inner
   threshold already counts as past it: an oak at 7.5-7.99 with thresholds 0/8/18 is medium instead of small, and the
   same for every tree type's inner thresholds.

   Fix: the same lookup with math.floor, so the highest threshold the value has reached decides. Clamps at the lowest
   and highest threshold, quantize and quantize_up are the game's. A value that is not a finite number, an interval
   map that is not the plain one the constructor builds, or a missing interval goes to the game's body. Only new
   worlds change; trees already in a save are never touched. A large size draws one more random number for "ancient",
   so the rest of a new world's generation can differ from the same seed before the fix (the fixed seed replays alike).
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v585'))
local _installed = false
local _c = { lookups = 0, changed = 0, delegated = 0, delegated_mp = 0, delivered = 0 }
V.counters = _c
V._cell_active = false

local SRC = 'stonehearth/lib/math/non_uniform_quantizer.lua'
local FROM, TO = 65, 78

function V._wrap(Q)
   if type(Q) ~= 'table' then error('NonUniformQuantizer missing', 0) end
   if rawget(Q, '_aoc_v585') ~= nil then error('already patched', 0) end
   local old = rawget(Q, 'quantize_down')
   if type(old) ~= 'function' then error('quantize_down missing', 0) end
   local d = debug.getinfo(old, 'S')
   local src = tostring(d.source):gsub('\\', '/')
   if not src:find(SRC, 1, true) or src:find('stonehearth_ace/', 1, true) or d.linedefined ~= FROM or d.lastlinedefined ~= TO then
      error('quantize_down is not the expected body: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined), 0)
   end
   Q._aoc_v585 = true
   V._old = old
   Q.quantize_down = function(self, value)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return old(self, value)
      end
      local lo, hi, map = self._min, self._max, self._interval_map
      if type(value) ~= 'number' or value ~= value or value == math.huge or value == -math.huge
         or type(lo) ~= 'number' or type(hi) ~= 'number' or type(map) ~= 'table' or getmetatable(map) ~= nil then
         _c.delegated = _c.delegated + 1
         return old(self, value)
      end
      if value <= lo then return lo end
      if value >= hi then return hi end
      local interval = rawget(map, math.floor(value))
      local lower = type(interval) == 'table' and interval.lower
      if type(lower) ~= 'number' then
         _c.delegated = _c.delegated + 1
         return old(self, value)
      end
      _c.lookups = _c.lookups + 1
      local rounded = rawget(map, math.floor(value + 0.5))
      if rounded ~= interval then
         _c.changed = _c.changed + 1
         if not V._cell_active and _c.delivered == 0 then
            _c.delivered = 1
            log:always('V585 DELIVERED #1 a new tree below its size threshold kept the smaller size')
         end
      end
      return lower
   end
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v585_fix', true) == false then
      log:always('PATCH v585_fix SKIPPED (kill switch mods.aoc.v585_fix=false)')
      return
   end
   local ok, err = pcall(function()
      V._wrap(radiant.mods.require('stonehearth.lib.math.non_uniform_quantizer'))
   end)
   if ok then pcall(function() require('lib.perf_counters').register('v585', _c) end) end
   log:always('PATCH v585_fix %s', ok and 'INSTALLED (a new tree passes a size threshold only when it reaches it; MP runs the game\'s)'
      or ('SKIPPED (' .. tostring(err) .. ')'))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 3eddec87
