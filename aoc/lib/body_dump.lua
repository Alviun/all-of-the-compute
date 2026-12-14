--[[
   string.dump for body pins, the same bytes in the 32-bit and the 64-bit game.

   AOC pins the game's and ACE's functions by a hash of string.dump (minus the chunk name). The hashes in the patches
   were read in the 64-bit game. A Lua 5.1 dump writes every string (source name, string constants, local and upvalue
   names) behind a size_t length: 8 bytes in the 64-bit build, 4 in the 32-bit build (the game's root Stonehearth.exe,
   which players run with Force 32-bit, many of them because the 64-bit build crashes on their Intel CPU). Code,
   constants and line info are the same, but the bytes and their count are not, so in the 32-bit game every pin read
   "body differs" and its patch was skipped (benchmarks/logs/v763_x32_patch_inventory.json, 2026-10-12: 66 of 466).

   BD.dump(fn) returns string.dump(fn) and, when the running game writes 4-byte lengths, widens every length to 8
   bytes and marks the header as 8. The callers' own code (read the size at byte 9, skip the chunk name, hash the
   rest) then sees what the 64-bit game writes. In the 64-bit game the dump is returned untouched. A dump that is not
   the plain little-endian Lua 5.1 layout (int 4, instruction 4, number 8) is returned untouched too: its pin then
   differs and the patch is skipped, as before.

   Kill switch mods.aoc.pins_32bit=false: the raw dump everywhere, so the 32-bit game skips those patches again.
   BD.report(logger, ctx) writes one PATCH pins_32bit row per VM after the install loop, in a 32-bit game only (the
   64-bit game has nothing to widen and gets no row).
]]

local BD = {}
local _c = { dumps = 0, widened = 0, unknown = 0, raw4 = 0 }
BD.counters = _c
local _on = nil

local function _enabled()
   if _on == nil then
      -- not a tail call: get_config finds the mod by the frame that calls it
      local ok, v = pcall(function()
         local value = radiant.util.get_config('pins_32bit', true)
         return value
      end)
      _on = not (ok and v == false)
   end
   return _on
end
BD._reset = function() _on = nil end

local function _u32(d, i)
   local a, b, c, e = d:byte(i, i + 3)
   return a + b * 256 + c * 65536 + e * 16777216
end

-- One function of a size_t 4 dump from pos, its strings' lengths widened into out. Returns the position after it, or nil.
local function _fn(d, pos, out, depth)
   local n = #d
   if depth > 200 then return nil end
   local function str()
      if pos + 3 > n then return false end
      local len = _u32(d, pos)
      if pos + 3 + len > n then return false end
      out[#out + 1] = d:sub(pos, pos + 3)
      out[#out + 1] = '\0\0\0\0'
      if len > 0 then out[#out + 1] = d:sub(pos + 4, pos + 3 + len) end
      pos = pos + 4 + len
      return true
   end
   local function copy(k)
      if k < 0 or pos + k - 1 > n then return false end
      if k > 0 then out[#out + 1] = d:sub(pos, pos + k - 1) end
      pos = pos + k
      return true
   end
   local function count()
      if pos + 3 > n then return nil end
      local c = _u32(d, pos)
      out[#out + 1] = d:sub(pos, pos + 3)
      pos = pos + 4
      return c
   end
   if not str() then return nil end        -- source name
   if not copy(12) then return nil end     -- linedefined, lastlinedefined, nups, numparams, is_vararg, maxstacksize
   local c = count()                       -- code
   if not c or not copy(c * 4) then return nil end
   c = count()                             -- constants
   if not c then return nil end
   for _ = 1, c do
      if pos > n then return nil end
      local t = d:byte(pos)
      if not copy(1) then return nil end
      if t == 1 then
         if not copy(1) then return nil end
      elseif t == 3 then
         if not copy(8) then return nil end
      elseif t == 4 then
         if not str() then return nil end
      elseif t ~= 0 then
         return nil
      end
   end
   c = count()                             -- nested functions
   if not c then return nil end
   for _ = 1, c do
      pos = _fn(d, pos, out, depth + 1)
      if not pos then return nil end
   end
   c = count()                             -- line info
   if not c or not copy(c * 4) then return nil end
   c = count()                             -- local variables: name, startpc, endpc
   if not c then return nil end
   for _ = 1, c do
      if not str() or not copy(8) then return nil end
   end
   c = count()                             -- upvalue names
   if not c then return nil end
   for _ = 1, c do
      if not str() then return nil end
   end
   return pos
end

-- The size_t 8 form of a size_t 4 dump; nil when d is not a plain little-endian Lua 5.1 dump with 4-byte lengths.
function BD.widen(d)
   if type(d) ~= 'string' or #d < 13 or d:sub(1, 4) ~= '\27Lua' then return nil end
   local version, format, little, int, sizet, instr, number, integral = d:byte(5, 12)
   if version ~= 0x51 or format ~= 0 or little ~= 1 or int ~= 4 or sizet ~= 4 or instr ~= 4 or number ~= 8 or integral ~= 0 then
      return nil
   end
   local out = { d:sub(1, 8), '\8', d:sub(10, 12) }
   local ok, pos = pcall(_fn, d, 13, out, 0)
   if not ok or pos ~= #d + 1 then return nil end
   return table.concat(out)
end

-- string.dump(fn) in the 64-bit game's layout. Errors of string.dump pass through, as the callers expect under pcall.
function BD.dump(fn)
   local d = string.dump(fn)
   _c.dumps = _c.dumps + 1
   if type(d) == 'string' and #d >= 12 and d:byte(9) == 4 then
      if not _enabled() then
         _c.raw4 = _c.raw4 + 1
         return d
      end
      local w = BD.widen(d)
      if w then
         _c.widened = _c.widened + 1
         return w
      end
      _c.unknown = _c.unknown + 1
   end
   return d
end

-- One row per VM after the install loop, only where the game dumps 4-byte lengths.
function BD.report(logger, ctx)
   if _c.widened + _c.unknown + _c.raw4 == 0 or type(logger) ~= 'table' or type(logger.always) ~= 'function' then return end
   if _c.raw4 > 0 then
      logger:always('PATCH pins_32bit SKIPPED (kill switch mods.aoc.pins_32bit=false; %s: %d body pins read in the 32-bit layout, their patches keep the original)',
         tostring(ctx), _c.raw4)
   else
      logger:always('PATCH pins_32bit INSTALLED (%s: 32-bit game, %d body pins read in the 64-bit layout so the same fixes install as in the 64-bit game; %d unreadable)',
         tostring(ctx), _c.widened, _c.unknown)
   end
end

return BD
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 8c9c1e74
