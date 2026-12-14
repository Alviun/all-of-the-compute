--[[
   V-1197: the host's microsecond clock without its wrap.

   _host:get_realtime_us() keeps only the low 32 bits of the engine's microsecond count (stonehearthd 0xc60c60:
   `mov eax, eax` before the conversion to a Lua number; the count is Windows' performance counter since the PC
   started), so it falls back to 0 every 2^32 us = 71.6 minutes and a time taken across that point comes out
   4 295 s short (cells_fix_20261117_003134: a 120 s window read as -1 876 ms per tick). now_us() adds 2^32 for every
   wrap this VM has seen: a read more than half the range below the previous read is a wrap. A wrap is only seen by a
   read on each side of it, so a span longer than 35 minutes without any read in this VM is not guaranteed.
   Kill switch mods.aoc.v1197_fix=false (and baseline mode): the raw value, as before.
]]

local M = {}

local WRAP = 4294967296
local HALF = WRAP / 2
M.WRAP = WRAP

M._deps = {
   raw = function() return _host:get_realtime_us() end,
}
M.counters = { reads = 0, wraps = 0, delivered = 0 }
M._cell_active = false

local _last, _base = nil, 0
local _on = nil
local _log = nil

local function _logger()
   if _log == nil then
      local ok, l = pcall(function() return require('lib.quiet_log').wrap(radiant.log.create_logger('v1197')) end)
      _log = ok and l or false
   end
   return _log or nil
end

-- read once per VM; get_config resolves the mod from its caller's frame, so it is called here, never tail-called
local function _read_switch()
   if type(radiant) ~= 'table' or type(radiant.util) ~= 'table' or type(radiant.util.get_config) ~= 'function' then
      return true
   end
   local patches = radiant.util.get_config('patches_enabled', true)
   local fix = radiant.util.get_config('v1197_fix', true)
   return patches ~= false and fix ~= false
end

function M.enabled()
   if _on == nil then
      local ok, v = pcall(_read_switch)
      _on = not ok or v ~= false
   end
   return _on
end

function M.now_us()
   local raw = M._deps.raw()
   if not M.enabled() or type(raw) ~= 'number' then
      return raw
   end
   local c = M.counters
   c.reads = c.reads + 1
   if _last ~= nil and raw < _last - HALF then
      _base = _base + WRAP
      c.wraps = c.wraps + 1
      if c.delivered == 0 and not M._cell_active then
         c.delivered = 1
         local l = _logger()
         if l then pcall(function() l:always('V1197 DELIVERED #1 the host microsecond clock wrapped; times measured across it stay whole') end) end
      end
   end
   _last = raw
   return raw + _base
end

-- the install row of this VM (the clock works without it)
function M.install(ctx)
   local l = _logger()
   if not l then return end
   if M.enabled() then
      l:always('PATCH v1197_fix INSTALLED (%s: times read from the host microsecond clock stay whole across its 71.6-minute wrap)', tostring(ctx))
   else
      l:always('PATCH v1197_fix SKIPPED (kill switch mods.aoc.v1197_fix=false or baseline mode: the raw clock, as before)')
   end
end

-- tests only: forget the VM state
function M._reset()
   _last, _base, _on = nil, 0, nil
   M.counters = { reads = 0, wraps = 0, delivered = 0 }
end

return M
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 17007168
