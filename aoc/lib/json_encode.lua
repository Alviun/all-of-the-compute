--[[
   Minimal deterministic JSON encoder for log lines.
   Tables with only array-part become arrays; everything else becomes objects
   with keys sorted alphabetically (stable output = diffable benchmarks).
   Handles: nil, boolean, number, string, table. No cycles (depth-capped).
]]

local M = {}

local function escape_str(s)
   s = s:gsub('\\', '\\\\'):gsub('"', '\\"'):gsub('\n', '\\n'):gsub('\r', '\\r'):gsub('\t', '\\t')
   return s
end

local function is_array(t)
   local n = 0
   for k in pairs(t) do
      if type(k) ~= 'number' then
         return false
      end
      n = n + 1
   end
   return n == #t
end

local encode_value

local function encode_table(t, depth)
   if depth > 6 then
      return '"<depth>"'
   end
   local parts = {}
   if is_array(t) then
      for _, v in ipairs(t) do
         parts[#parts + 1] = encode_value(v, depth + 1)
      end
      return '[' .. table.concat(parts, ',') .. ']'
   end
   local keys = {}
   for k in pairs(t) do
      keys[#keys + 1] = tostring(k)
   end
   table.sort(keys)
   for _, k in ipairs(keys) do
      local v = rawget(t, k) or t[k]
      parts[#parts + 1] = '"' .. escape_str(k) .. '":' .. encode_value(v, depth + 1)
   end
   return '{' .. table.concat(parts, ',') .. '}'
end

encode_value = function(v, depth)
   local tv = type(v)
   if tv == 'nil' then
      return 'null'
   elseif tv == 'boolean' then
      return v and 'true' or 'false'
   elseif tv == 'number' then
      if v ~= v or v == math.huge or v == -math.huge then
         return '0'
      end
      if v == math.floor(v) and math.abs(v) < 1e14 then
         return string.format('%d', v)
      end
      return string.format('%.3f', v)
   elseif tv == 'string' then
      return '"' .. escape_str(v) .. '"'
   elseif tv == 'table' then
      return encode_table(v, depth or 0)
   else
      return '"' .. escape_str(tostring(v)) .. '"'
   end
end

function M.encode(v)
   return encode_value(v, 0)
end

return M
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 6b56284d
