--[[
   Faithful JSON encoder for data that must survive the wire byte-exact
   (V-210: recipe trees in an RPC reply). lib/json_encode is a log encoder
   (depth cap 6, %.3f floats) and unsuitable for that. This one keeps every
   boolean, integer and float (%.17g), nests without a cap (a visited set
   guards cycles), encodes Lua sequences as arrays, everything else as objects
   with sorted string keys, and passes UTF-8 bytes through unchanged (CEF's
   JSON.parse accepts them). Strings carried this way are immune to the
   V-360 boolean hole: the engine's encoder never sees the booleans.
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

local encode_value

local function encode_table(t, seen)
   if seen[t] then
      error('cycle')
   end
   seen[t] = true
   local parts = {}
   if is_sequence(t) then
      for i = 1, #t do
         parts[i] = encode_value(t[i], seen)
      end
      seen[t] = nil
      return '[' .. table.concat(parts, ',') .. ']'
   end
   local keys = {}
   for k in pairs(t) do
      keys[#keys + 1] = k
   end
   table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
   for i, k in ipairs(keys) do
      parts[i] = '"' .. escape_str(tostring(k)) .. '":' .. encode_value(t[k], seen)
   end
   seen[t] = nil
   return '{' .. table.concat(parts, ',') .. '}'
end

encode_value = function(v, seen)
   local tv = type(v)
   if tv == 'nil' then
      return 'null'
   elseif tv == 'boolean' then
      return v and 'true' or 'false'
   elseif tv == 'number' then
      if v ~= v or v == math.huge or v == -math.huge then
         return 'null'
      end
      if v == math.floor(v) and math.abs(v) < 1e15 then
         return string.format('%d', v)
      end
      return string.format('%.17g', v)
   elseif tv == 'string' then
      return '"' .. escape_str(v) .. '"'
   elseif tv == 'table' then
      return encode_table(v, seen)
   end
   error('unencodable ' .. tv)
end

-- Returns the JSON text, or nil plus the error (cycle / unencodable value).
function M.encode(v)
   local ok, res = pcall(encode_value, v, {})
   if ok then
      return res
   end
   return nil, res
end

return M
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file c33a117c
