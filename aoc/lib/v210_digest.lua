--[[
   Server-side twin of the V-210 overlay's canonical()/fnv1a() (G-817 point 3:
   the ACK must be bound to the authoritative digest, not to a string length).
   Same rules as aoc/ui/perf_probe/v210_recipe_overlay.js: null/booleans as
   JSON literals, numbers as JavaScript's shortest round-trip text, strings
   with JSON.stringify escaping, Lua sequences as arrays, other tables as
   objects with sorted keys, empty tables skipped as object values; FNV-1a
   32-bit over UTF-16 code units (charCodeAt), lowercase 8-hex. Pure Lua 5.1,
   no bit library: the multiply form of FNV and a byte-wise XOR table.
]]

local M = {}

local ESC = { ['"'] = '\\"', ['\\'] = '\\\\', ['\b'] = '\\b', ['\f'] = '\\f', ['\n'] = '\\n', ['\r'] = '\\r', ['\t'] = '\\t' }

local function escape_str(s)
   return (s:gsub('[%c"\\]', function(c)
      return ESC[c] or string.format('\\u%04x', string.byte(c))
   end))
end

local function is_sequence(t)
   local n = 0
   for k in pairs(t) do
      if type(k) ~= 'number' or k ~= math.floor(k) or k < 1 then
         return false
      end
      n = n + 1
   end
   return n > 0 and n == #t
end

local function is_empty(v)
   return type(v) == 'table' and next(v) == nil
end

-- JavaScript's shortest round-trip number text (for the values recipe trees carry).
local function num_text(v)
   if v ~= v or v == math.huge or v == -math.huge then
      return 'null'
   end
   if v == math.floor(v) and math.abs(v) < 9007199254740992 then
      return string.format('%d', v)
   end
   for _, fmt in ipairs({ '%.15g', '%.16g', '%.17g' }) do
      local s = string.format(fmt, v)
      if tonumber(s) == v then
         return s
      end
   end
   return string.format('%.17g', v)
end

local canonical

local function canonical_table(t)
   if is_sequence(t) then
      local parts = {}
      for i = 1, #t do
         parts[i] = canonical(t[i])
      end
      return '[' .. table.concat(parts, ',') .. ']'
   end
   local keys = {}
   for k, v in pairs(t) do
      if not is_empty(v) then
         keys[#keys + 1] = tostring(k)
      end
   end
   table.sort(keys)
   local parts = {}
   for i, k in ipairs(keys) do
      local v = t[k]
      if v == nil then v = t[tonumber(k)] end
      parts[i] = '"' .. escape_str(k) .. '":' .. canonical(v)
   end
   return '{' .. table.concat(parts, ',') .. '}'
end

canonical = function(v)
   local tv = type(v)
   if tv == 'nil' then
      return 'null'
   elseif tv == 'boolean' then
      return v and 'true' or 'false'
   elseif tv == 'number' then
      return num_text(v)
   elseif tv == 'string' then
      return '"' .. escape_str(v) .. '"'
   elseif tv == 'table' then
      return canonical_table(v)
   end
   return '"' .. escape_str(tostring(v)) .. '"'
end
M.canonical = canonical

-- 8-bit XOR table, built once (65536 numbers).
local XOR8 = nil
local function build_xor8()
   XOR8 = {}
   for a = 0, 255 do
      local row = {}
      for b = 0, 255 do
         local x, y, r, bit = a, b, 0, 1
         for _ = 1, 8 do
            local xa, ya = x % 2, y % 2
            if xa ~= ya then r = r + bit end
            x, y, bit = (x - xa) / 2, (y - ya) / 2, bit * 2
         end
         row[b] = r
      end
      XOR8[a] = row
   end
end

-- One FNV-1a step for a UTF-16 unit u (< 65536): h ^= u, then h * 16777619 mod 2^32.
-- 16777619 = 2^24 + 403, so the product mod 2^32 is (h * 403 + (h mod 256) * 2^24) mod 2^32: every term
-- stays below 2^53 and exact in a double.
local function unit_step(h, u)
   local b0 = h % 256
   local b1 = ((h - b0) / 256) % 256
   local u0 = u % 256
   local t0 = XOR8[b0][u0]
   h = h - b0 - b1 * 256 + t0 + XOR8[b1][(u - u0) / 256] * 256
   return (h * 403 + t0 * 16777216) % 4294967296
end

local byte = string.byte

-- FNV-1a over the UTF-16 code units of a UTF-8 string, as the overlay computes it (charCodeAt). ASCII bytes take an
-- inline step; any other lead byte is decoded to its code point as before (invalid or cut sequences give U+FFFD,
-- code points above U+FFFF give a surrogate pair). V-210 addendum CR-840: about 2.5x faster than the per-unit
-- callback form it replaces, the same digests (tools/tests/v210_digest_fast.test.lua).
function M.fnv1a(s)
   if XOR8 == nil then build_xor8() end
   local X = XOR8
   local h = 2166136261
   local i, n = 1, #s
   while i <= n do
      local j = i + 255
      if j > n then j = n end
      local blk = { byte(s, i, j) }
      local k, m = 1, #blk
      while k <= m do
         local c = blk[k]
         if c >= 0x80 then break end
         local b0 = h % 256
         local t = X[b0][c]
         h = ((h - b0 + t) * 403 + t * 16777216) % 4294967296
         k = k + 1
      end
      i = i + k - 1
      if k <= m then
         local c = byte(s, i)
         local cp, len
         if c >= 0xF0 then cp, len = c % 8, 4
         elseif c >= 0xE0 then cp, len = c % 16, 3
         elseif c >= 0xC0 then cp, len = c % 32, 2
         else cp, len = 0xFFFD, 1 end
         for q = 1, len - 1 do
            local cc = byte(s, i + q)
            if cc == nil then cp = 0xFFFD; break end
            cp = cp * 64 + (cc % 64)
         end
         i = i + len
         if cp >= 0x10000 then
            cp = cp - 0x10000
            h = unit_step(h, 0xD800 + math.floor(cp / 1024))
            h = unit_step(h, 0xDC00 + (cp % 1024))
         else
            h = unit_step(h, cp)
         end
      end
   end
   return string.format('%08x', h)
end

function M.digest(v)
   return M.fnv1a(canonical(v))
end

return M
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file b79ffbca
