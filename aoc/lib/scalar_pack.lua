--[[
   Lists of scalars (strings, numbers, booleans) as a few long strings of plain ASCII, and back.

   The native object writer stores a Lua array as a JSON array, and the native reader turns every element back
   into one node and one Lua value. A record of several hundred thousand elements pays that per element at every
   read (2026-11-13: 265 ms for the catalog record's 348 000 elements in 7.6 MB). Here every distinct value is
   stored once, as text in one long string, and a list is a string of three-character codes that name values;
   reading it back is string.sub and string.byte in Lua.

   Every character written is printable ASCII other than '"' and '\', so the text read back is the text written
   whatever the writer does with control characters and bytes above 127 (the engine's writer escapes '/' and
   nothing else in such text, and its reader undoes that). A string that holds any other byte is stored as hex
   digits. A number is stored as %.17g text and must read back equal. pack() reads its own result back and
   compares it with the lists it was given before it returns.

   The packed object holds strings and lists of strings only (long texts are cut into pieces of CHUNK characters):
     meta    'ns,nx,nn': the number of plain strings, hex strings and numbers
     b       the texts one after another: the plain strings, the hex strings, the numbers
     l       one code per text: its length
     lists   'name:count:pieces' per list, in the order of `t`
     t       the lists' codes
   A code is three characters of the 57 from '#' to '['. Code values: 0 false, 1 true, 2.. the texts in `b`'s
   order.

   Reading (V-1390): open() walks the pieces of `b` and `l` in place (a text that runs over a piece's end is the only
   one put together), list() decodes a list straight from its pieces, and view() gives a list without building it:
   view[i] decodes the block of codes that holds i into one reused buffer, so a pass over a list of several hundred
   thousand values makes no list of that size (each such list was 2-8 MB of load garbage, joined pieces another 6 MB).
]]

local K = {}

local byte, sub, char, format, find, gsub, match = string.byte, string.sub, string.char, string.format, string.find,
                                                   string.gsub, string.match
local concat, floor, min = table.concat, math.floor, math.min

local BASE, LOW = 57, 35
local OFF = (LOW * BASE + LOW) * BASE + LOW      -- the three bytes of code 0, read as a base-57 number
local MAX = BASE * BASE * BASE - 1
K.CHUNK = 60000                                  -- a multiple of 3
-- a byte a JSON writer may escape or change
local UNSAFE = '[%z\1-\31"\\\127-\255]'

local DIGIT = {}
for d = 0, BASE - 1 do DIGIT[d] = char(LOW + d) end

local function code(n)
   if n < 0 or n > MAX or n ~= floor(n) then error('a count a code cannot hold') end
   return DIGIT[floor(n / (BASE * BASE))] .. DIGIT[floor(n / BASE) % BASE] .. DIGIT[n % BASE]
end

local function pieces(text)
   local out = {}
   for i = 1, #text, K.CHUNK do out[#out + 1] = sub(text, i, i + K.CHUNK - 1) end
   return out
end

local function piece_list(list)
   if list == nil then return {} end
   if type(list) ~= 'table' then error('a text that is not a list of pieces') end
   for i = 1, #list do if type(list[i]) ~= 'string' then error('a piece that is not a text') end end
   return list
end

local UNDEFINED = { __index = function() error('a code without a value') end }

-- n codes of `text` from byte p on, as the values they name, into out[at..at + n - 1]
local function decode_into(text, p, n, vals, out, at)
   local i = at
   local last = at + n - 1
   local full = last - n % 8
   while i <= full do
      local a1, b1, c1, a2, b2, c2, a3, b3, c3, a4, b4, c4, a5, b5, c5, a6, b6, c6, a7, b7, c7, a8, b8, c8 = byte(text, p, p + 23)
      out[i] = vals[(a1 * BASE + b1) * BASE + c1 - OFF]
      out[i + 1] = vals[(a2 * BASE + b2) * BASE + c2 - OFF]
      out[i + 2] = vals[(a3 * BASE + b3) * BASE + c3 - OFF]
      out[i + 3] = vals[(a4 * BASE + b4) * BASE + c4 - OFF]
      out[i + 4] = vals[(a5 * BASE + b5) * BASE + c5 - OFF]
      out[i + 5] = vals[(a6 * BASE + b6) * BASE + c6 - OFF]
      out[i + 6] = vals[(a7 * BASE + b7) * BASE + c7 - OFF]
      out[i + 7] = vals[(a8 * BASE + b8) * BASE + c8 - OFF]
      i = i + 8
      p = p + 24
   end
   for k = i, last do
      local a, b, c = byte(text, p, p + 2)
      out[k] = vals[(a * BASE + b) * BASE + c - OFF]
      p = p + 3
   end
   return out
end
local BLOCK = 500   -- the codes a view decodes at a time

-- A reader of a packed object: list(name) gives a list back, count(name) its length. Raises on anything the
-- format does not define.
function K.open(obj)
   if type(obj) ~= 'table' or obj.v ~= 1 or type(obj.meta) ~= 'string' or type(obj.lists) ~= 'table' then error('not a pack') end
   local ns, nx, nn = match(obj.meta, '^(%d+),(%d+),(%d+)$')
   ns, nx, nn = tonumber(ns), tonumber(nx), tonumber(nn)
   if not ns then error('a pack without counts') end
   local total = ns + nx + nn
   local bp, lp = piece_list(obj.b), piece_list(obj.l)
   local nlen = 0
   for i = 1, #lp do
      if #lp[i] % 3 ~= 0 then error('the lengths do not add up') end
      nlen = nlen + #lp[i]
   end
   if nlen ~= 3 * total then error('the lengths do not add up') end
   local vals = setmetatable({}, UNDEFINED)
   vals[0], vals[1] = false, true
   -- the next length code (piece li, byte lpos) and the next text (piece bi, byte bpos)
   local li, lpos, bi, bpos = 1, 1, 1, 1
   local bcur = bp[1] or ''
   local function next_text(len)
      local avail = #bcur - bpos + 1
      if len <= avail then
         local s = sub(bcur, bpos, bpos + len - 1)
         bpos = bpos + len
         return s
      end
      -- a text over a piece's end: its parts put together
      local parts = { sub(bcur, bpos) }
      local need = len - avail
      while need > 0 do
         bi = bi + 1
         bcur = bp[bi]
         if bcur == nil then error('the texts do not add up') end
         local take = min(need, #bcur)
         parts[#parts + 1] = sub(bcur, 1, take)
         bpos = take + 1
         need = need - take
      end
      return concat(parts)
   end
   for i = 1, total do
      while lp[li] ~= nil and lpos > #lp[li] do li, lpos = li + 1, 1 end
      local a, b, c = byte(lp[li], lpos, lpos + 2)
      lpos = lpos + 3
      local len = (a * BASE + b) * BASE + c - OFF
      if len < 0 then error('a length the pack does not define') end
      local text = next_text(len)
      if i <= ns then
         vals[i + 1] = text
      elseif i <= ns + nx then
         if len % 2 ~= 0 or find(text, '%X') then error('a hex text the pack does not define') end
         vals[i + 1] = gsub(text, '%x%x', function(h) return char(tonumber(h, 16)) end)
      else
         local v = tonumber(text)
         if v == nil then error('a number that does not read back') end
         vals[i + 1] = v
      end
   end
   -- every byte of the texts used, no piece left over
   if bpos ~= #bcur + 1 then error('the texts do not add up') end
   for k = bi + 1, #bp do if #bp[k] > 0 then error('the texts do not add up') end end

   local t = obj.t == nil and {} or obj.t
   if type(t) ~= 'table' then error('codes that are not a list of pieces') end
   local dir, at = {}, 1
   for _, d in ipairs(obj.lists) do
      local name, n, count = match(tostring(d), '^([%w_]+):(%d+):(%d+)$')
      if not name or dir[name] ~= nil then error('a list the pack does not define') end
      dir[name] = { tonumber(n), at, tonumber(count) }
      at = at + tonumber(count)
   end
   if at ~= #t + 1 then error('the lists do not add up') end

   local reader = {}
   function reader.count(name)
      local d = dir[name]
      return d and d[1] or nil
   end
   -- the list's pieces: their code counts must add up to its length
   local function layout(name)
      local d = dir[name]
      if d == nil then error('no list ' .. tostring(name)) end
      local n, first, count = d[1], d[2], d[3]
      local sum = 0
      for k = first, first + count - 1 do
         local s = t[k]
         if type(s) ~= 'string' or #s % 3 ~= 0 then error('a list of another length') end
         sum = sum + #s / 3
      end
      if sum ~= n then error('a list of another length') end
      return n, first, count
   end
   function reader.list(name)
      local n, first, count = layout(name)
      local out, at = {}, 1
      for k = first, first + count - 1 do
         local m = #t[k] / 3
         decode_into(t[k], 1, m, vals, out, at)
         at = at + m
      end
      return out
   end
   -- The list read in place: rawget(v, 'n') is its length, v[i] the value at i (nil outside 1..n). The block of codes
   -- that holds i is decoded into one reused buffer; a block never runs over a piece's end.
   function reader.view(name)
      local n, first, count = layout(name)
      local starts, ends = {}, {}   -- the positions each piece holds
      local at = 1
      for k = 1, count do
         starts[k] = at
         at = at + #t[first + k - 1] / 3
         ends[k] = at - 1
      end
      local buf, lo, hi, pk = {}, 1, 0, 1
      local function fill(i)
         -- the piece holding i (the last one used first: passes go forward)
         if i < starts[pk] or i > ends[pk] then
            local a, b = 1, count
            while a < b do
               local m = floor((a + b) / 2)
               if ends[m] < i then a = m + 1 else b = m end
            end
            pk = a
         end
         local s0 = starts[pk]
         local b0 = s0 + floor((i - s0) / BLOCK) * BLOCK
         local b1 = min(b0 + BLOCK - 1, ends[pk])
         decode_into(t[first + pk - 1], (b0 - s0) * 3 + 1, b1 - b0 + 1, vals, buf, 1)
         lo, hi = b0, b1
      end
      local v = setmetatable({ n = n }, { __index = function(_, i)
         if type(i) ~= 'number' or i < 1 or i > n or i ~= floor(i) then return nil end
         if i < lo or i > hi then fill(i) end
         return buf[i - lo + 1]
      end })
      -- for a reader's hot loop: the buffer and the positions it holds once the block with i is in it
      -- (value at i = buf[i - lo + 1]); i must be within 1..n
      rawset(v, 'window', function(i)
         if i < lo or i > hi then fill(i) end
         return buf, lo, hi
      end)
      return v
   end
   return reader
end

-- `lists` (name -> list of scalars) as a packed object. Raises on a value a pack cannot hold.
function K.pack(lists)
   local names = {}
   for name, list in pairs(lists) do
      if type(name) ~= 'string' or not find(name, '^[%w_]+$') or type(list) ~= 'table' then error('a list without a plain name') end
      names[#names + 1] = name
   end
   if #names == 0 then error('nothing to pack') end
   table.sort(names)
   -- the distinct values, per kind, in the order they are met
   local plain, hex, nums = {}, {}, {}
   local seen_s, seen_n = {}, {}
   for _, name in ipairs(names) do
      local list = lists[name]
      for i = 1, #list do
         local v = list[i]
         local ty = type(v)
         if ty == 'string' then
            if not seen_s[v] then
               seen_s[v] = true
               if find(v, UNSAFE) then hex[#hex + 1] = v else plain[#plain + 1] = v end
            end
         elseif ty == 'number' then
            if v ~= v or v == math.huge or v == -math.huge then error('a number that is not finite') end
            if not seen_n[v] then
               seen_n[v] = true
               nums[#nums + 1] = v
            end
         elseif ty ~= 'boolean' then
            error('a value of type ' .. ty)
         end
      end
   end
   local ns, nx, nn = #plain, #hex, #nums
   if 1 + ns + nx + nn > MAX then error('more values than codes') end
   local texts, lens = {}, {}
   local code_s, code_n = {}, {}
   for i = 1, ns do
      texts[i] = plain[i]
      code_s[plain[i]] = code(1 + i)
   end
   for i = 1, nx do
      texts[ns + i] = gsub(hex[i], '.', function(c) return format('%02x', byte(c)) end)
      code_s[hex[i]] = code(1 + ns + i)
   end
   for i = 1, nn do
      local text = format('%.17g', nums[i])
      if tonumber(text) ~= nums[i] then error('a number that does not read back') end
      texts[ns + nx + i] = text
      code_n[nums[i]] = code(1 + ns + nx + i)
   end
   for i = 1, #texts do lens[i] = code(#texts[i]) end
   local FALSE, TRUE = code(0), code(1)
   local t, desc = {}, {}
   local per = K.CHUNK / 3
   for _, name in ipairs(names) do
      local list = lists[name]
      local n = #list
      local codes = {}
      for i = 1, n do
         local v = list[i]
         local ty = type(v)
         if ty == 'string' then codes[i] = code_s[v] elseif ty == 'number' then codes[i] = code_n[v] elseif v then codes[i] = TRUE else codes[i] = FALSE end
      end
      local count = 0
      for i = 1, n, per do
         t[#t + 1] = concat(codes, '', i, min(i + per - 1, n))
         count = count + 1
      end
      desc[#desc + 1] = format('%s:%d:%d', name, n, count)
   end
   local obj = { v = 1, meta = format('%d,%d,%d', ns, nx, nn), lists = desc, t = t, b = pieces(concat(texts)), l = pieces(concat(lens)) }
   -- what a reader gets from this object must be the lists themselves
   local reader = K.open(obj)
   for _, name in ipairs(names) do
      local list, back = lists[name], reader.list(name)
      if #back ~= #list then error('the pack does not read back') end
      for i = 1, #list do
         if back[i] ~= list[i] then error('the pack does not read back') end
      end
   end
   return obj
end

return K
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 9c8942bd
