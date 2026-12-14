--[[
   A plain data tree (tables of strings, numbers and booleans, as the engine's JSON loader gives) as one flat list
   of scalars, and back. The list holds no table as an element, so it passes the native object writer as a single
   JSON array whatever the tree's keys are.

   decode() builds every table by inserting its entries into a fresh table in the order encode() met them with
   pairs(). That is the construction radiant.deep_copy performs (radiant/lib/util.lua:693-705), so
   decode(encode(t)) and radiant.deep_copy(t) are the same tables, entry order included: a Lua table's iteration
   order is fixed by its insertion history, and string hashes do not vary between sessions in Lua 5.1.
   same() checks exactly that claim for one pair of trees.

   Tokens:
     '#a', n, v1..vn            a table whose pairs() order is 1, 2, .. n
     '#t', n, k1, v1, .. kn, vn any other table, entries in pairs() order
     a string                   itself; one that starts with '#' as '#s' .. string
     a number                   itself when it is a whole number of at most five digits (safe under any number
                                formatting), else '#n' .. %.17g
     true / false               itself
]]

local C = {}

local floor, format, byte, sub = math.floor, string.format, string.byte, string.sub
local SMALL = 99999

local function put_scalar(v, out, n)
   local t = type(v)
   if t == 'string' then
      out[n] = byte(v, 1) == 35 and ('#s' .. v) or v
   elseif t == 'number' then
      if v ~= v or v == math.huge or v == -math.huge then error('a number that is not finite') end
      if v == floor(v) and v >= -SMALL and v <= SMALL then out[n] = v else out[n] = '#n' .. format('%.17g', v) end
   elseif t == 'boolean' then
      out[n] = v
   else
      error('a value of type ' .. t)
   end
   return n + 1
end

local function put(v, out, n, depth)
   if type(v) ~= 'table' then return put_scalar(v, out, n) end
   if depth > 40 then error('a tree deeper than 40 levels') end
   if getmetatable(v) ~= nil then error('a table with a metatable') end
   -- an array is a table whose pairs() order is exactly 1..count
   local count, in_order = 0, true
   for k in pairs(v) do
      count = count + 1
      if k ~= count then in_order = false end
   end
   if in_order then
      out[n] = '#a'
      out[n + 1] = count
      n = n + 2
      for i = 1, count do n = put(v[i], out, n, depth + 1) end
      return n
   end
   out[n] = '#t'
   out[n + 1] = count
   n = n + 2
   for k, x in pairs(v) do
      if type(k) == 'table' then error('a table as a key') end
      n = put_scalar(k, out, n)
      n = put(x, out, n, depth + 1)
   end
   return n
end

-- The tree as a flat list. Raises on a value a JSON tree cannot hold.
function C.encode(tree)
   local out = {}
   put(tree, out, 1, 0)
   return out
end

local function take_scalar(x)
   if type(x) ~= 'string' or byte(x, 1) ~= 35 then return x end
   local tag = byte(x, 2)
   if tag == 110 then
      local v = tonumber(sub(x, 3))
      if v == nil then error('a number that does not read back') end
      return v
   elseif tag == 115 then
      return sub(x, 3)
   end
   error('an unknown token ' .. sub(x, 1, 8))
end

-- the tree being decoded: module state instead of a closure per call (V-1390); a decode inside on_table saves and
-- restores it
local D_flat, D_i, D_total, D_on = nil, 1, 0, nil
-- the positions D_lo..D_hi are in D_buf: the whole list when it is a plain list, else one block of a view, refilled
-- through its window (no call per token)
local D_buf, D_lo, D_hi, D_win, D_n = nil, 1, 0, nil, 0

local function d_tok(i)
   if i > D_hi or i < D_lo then
      if i > D_n or i < 1 then return nil end
      D_buf, D_lo, D_hi = D_win(i)
   end
   return D_buf[i - D_lo + 1]
end

local function d_take(depth)
   local i = D_i
   local x
   if i <= D_hi and i >= D_lo then x = D_buf[i - D_lo + 1] else x = d_tok(i) end
   if i > D_total or x == nil then error('the list ends inside a tree') end
   i = i + 1
   if x == '#a' or x == '#t' then
      if depth > 40 then error('a tree deeper than 40 levels') end
      local count
      if i <= D_hi and i >= D_lo then count = D_buf[i - D_lo + 1] else count = d_tok(i) end
      if type(count) ~= 'number' or count < 0 or count ~= floor(count) then error('a table without a count') end
      D_i = i + 1
      local o = {}
      if x == '#a' then
         for k = 1, count do o[k] = d_take(depth + 1) end
      else
         for _ = 1, count do
            local j, kx = D_i, nil
            if j <= D_hi and j >= D_lo then kx = D_buf[j - D_lo + 1] else kx = d_tok(j) end
            local k = take_scalar(kx)
            if k == nil then error('a table entry without a key') end
            D_i = D_i + 1
            o[k] = d_take(depth + 1)
         end
      end
      if D_on then D_on(o) end
      return o
   end
   D_i = i
   return take_scalar(x)
end

-- `on_table`, when given, is called with every table built (the root last). With `first` and `last` the tree is
-- read from that part of a longer list. `flat` may be a list read in place (lib/scalar_pack's view: its length is
-- rawget(flat, 'n')).
function C.decode(flat, on_table, first, last)
   local sf, si, st, so = D_flat, D_i, D_total, D_on
   local sb, sl, sh, sw, sn = D_buf, D_lo, D_hi, D_win, D_n
   D_flat, D_i, D_on = flat, first or 1, on_table
   D_n = rawget(flat, 'n') or #flat
   D_total = last or D_n
   D_win = rawget(flat, 'window')
   if D_win then D_buf, D_lo, D_hi = nil, 1, 0 else D_buf, D_lo, D_hi = flat, 1, math.huge end
   local ok, tree = pcall(d_take, 0)
   local i, total = D_i, D_total
   D_flat, D_i, D_total, D_on = sf, si, st, so
   D_buf, D_lo, D_hi, D_win, D_n = sb, sl, sh, sw, sn
   if not ok then error(tree, 0) end
   if i ~= total + 1 then error('the list holds more than one tree') end
   return tree
end

-- True when a and b hold the same values in the same pairs() order at every level.
function C.same(a, b, depth)
   depth = depth or 0
   if type(a) ~= 'table' or type(b) ~= 'table' then return a == b and type(a) == type(b) end
   if depth > 40 then return false end
   local kb, vb = next(b)
   for ka, va in pairs(a) do
      if ka ~= kb or type(ka) ~= type(kb) then return false end
      if not C.same(va, vb, depth + 1) then return false end
      kb, vb = next(b, kb)
   end
   return kb == nil
end

return C
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 2e5bc2ac
