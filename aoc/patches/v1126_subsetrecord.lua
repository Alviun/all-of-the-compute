--[[
   V-1126 the material subset ids of a tag list from a record (kill switch mods.aoc.v1126_fix=false; census
   mods.aoc.v1126_verify with v529_verify; server, single player; V-529's constructor replica is this module's seam).

   Material's constructor keeps, per sorted tag list, the hash of every non-empty subset of the tags
   (stonehearth/components/material/material.lua:8-30; V-529 computes them by extension). ACE's catalog service
   builds a Material for every catalog entity while the server catalog loads, in every server session: sampled on
   New Sumter 2026-11-13 after V-1124, 552 ms of the catalog service's 821 ms (1823 tag lists, 586530 subsets).

   The ids are a function of the tag list's text and radiant.util.hash_str alone. The record keeps, per tag list
   ('+tag+tag..', the string the constructor hashes), the ids in the order the generator first inserted them and
   the generator's subset count. Inserting those ids in that order into a fresh table is the sequence of insertions
   the generator makes (a repeated id changes nothing), so the table, its pairs order and material_subsets_list
   are the generator's own. The record is bound to the pinned bodies of the constructor, util.power_set and
   util.hash_str; no mod's content enters it, so another mod list only adds tag lists.

   On disk: every id (below 2^32) as six characters of the 57 from '#' to '[', all ids of all tag lists in one
   string cut into pieces; the tag lists and three numbers per list (subset count, number of ids, sum of the ids)
   in a lib/scalar_pack object. A list whose ids do not add up to its sum is computed instead and written again.
   The record is used until the entry script's report after the catalog build and then released; a tag list first
   met later is computed as before.

   Required from inside ACE's catalog build (through V-529): nothing may escape.
]]

local S = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1126'))
local Pack = require 'lib.scalar_pack'

local SCHEMA = 1
local OBJECT = 'v1126_subsets_server'
local BASE, LOW = 57, 35
local OFF = ((((LOW * BASE + LOW) * BASE + LOW) * BASE + LOW) * BASE + LOW) * BASE + LOW
S.PIECE = 60000              -- a multiple of 6
local byte, char, sub, concat, floor = string.byte, string.char, string.sub, table.concat, math.floor

local _c = { attached = 0, stored = 0, pieces = 0, from_record = 0, computed = 0, record_bad = 0, unreadable = 0, read_us = -1,
             open_us = -1, build_us = -1, written = 0, write_err = 0, write_us = -1, faults = 0 }
S.counters = _c

local _state, _why = 'idle', nil
local _binding = nil
local _verify = false
local _closed = false
local _ids = ''                  -- every stored id, six characters each
local _pieces = nil              -- V-1386: the record's pieces of that text, read in place instead of joined
local _v1386 = true
local _index = {}                -- tag list -> its position in the lists below
local _keys, _count, _unique, _sum, _at = {}, {}, {}, {}, {}
local _new = {}                  -- { tag list, subset count, ids in insertion order } computed in this session
local _latched = function() return true end
local HC = nil

local function now() return HC and HC.now_us() or nil end
local function span(t0) local t1 = now(); return (t0 and t1) and (t1 - t0) or -1 end

local function enc(id)
   if type(id) ~= 'number' or id < 0 or id ~= floor(id) then error('an id the record cannot hold') end
   local f = id % BASE; id = (id - f) / BASE
   local e = id % BASE; id = (id - e) / BASE
   local d = id % BASE; id = (id - d) / BASE
   local c = id % BASE; id = (id - c) / BASE
   local b = id % BASE; id = (id - b) / BASE
   if id >= BASE then error('an id the record cannot hold') end
   return char(LOW + id, LOW + b, LOW + c, LOW + d, LOW + e, LOW + f)
end

-- `n` ids from position `p` of the text `ids` into `t`, in their order; returns their sum.
local function decode_into(t, ids, p, n)
   local total = 0
   local full = n - n % 4
   for _ = 1, full, 4 do
      local a1, b1, c1, d1, e1, f1, a2, b2, c2, d2, e2, f2, a3, b3, c3, d3, e3, f3, a4, b4, c4, d4, e4, f4 = byte(ids, p, p + 23)
      local i1 = ((((a1 * BASE + b1) * BASE + c1) * BASE + d1) * BASE + e1) * BASE + f1 - OFF
      local i2 = ((((a2 * BASE + b2) * BASE + c2) * BASE + d2) * BASE + e2) * BASE + f2 - OFF
      local i3 = ((((a3 * BASE + b3) * BASE + c3) * BASE + d3) * BASE + e3) * BASE + f3 - OFF
      local i4 = ((((a4 * BASE + b4) * BASE + c4) * BASE + d4) * BASE + e4) * BASE + f4 - OFF
      t[i1] = true
      t[i2] = true
      t[i3] = true
      t[i4] = true
      total = total + i1 + i2 + i3 + i4
      p = p + 24
   end
   for _ = full + 1, n do
      local a, b, c, d, e, f = byte(ids, p, p + 5)
      local id = ((((a * BASE + b) * BASE + c) * BASE + d) * BASE + e) * BASE + f - OFF
      t[id] = true
      total = total + id
      p = p + 6
   end
   return total
end

-- `n` ids from position `at` of `ids` into a fresh table, in their order; nil when they do not add up to `sum`.
local function build(ids, at, n, sum)
   local t = {}
   if decode_into(t, ids, at, n) ~= sum then return nil end
   return t
end

-- V-1386: the same from the record's pieces, as if they were joined. Every piece but the last holds S.PIECE
-- characters, a multiple of six, so no id is cut; a list may continue in the next piece.
local function build_pieces(pieces, at, n, sum)
   local t, total, left = {}, 0, n
   local k, o = floor((at - 1) / S.PIECE) + 1, (at - 1) % S.PIECE + 1
   while left > 0 do
      local s = pieces[k]
      if type(s) ~= 'string' then return nil end
      local here = floor((#s - o + 1) / 6)
      if here > left then here = left end
      if here < 1 then return nil end
      total = total + decode_into(t, s, o, here)
      left = left - here
      k, o = k + 1, 1
   end
   if total ~= sum then return nil end
   return t
end

-- `len` characters from position `at` of the stored ids (joined or in pieces)
local function ids_sub(at, len)
   if _pieces == nil then return sub(_ids, at, at + len - 1) end
   local out, left = {}, len
   local k, o = floor((at - 1) / S.PIECE) + 1, (at - 1) % S.PIECE + 1
   while left > 0 do
      local s = _pieces[k]
      local take = #s - o + 1
      if take > left then take = left end
      if take < 1 then error('the ids end early') end
      out[#out + 1] = sub(s, o, o + take - 1)
      left = left - take
      k, o = k + 1, 1
   end
   return concat(out)
end
S._build, S._enc, S._build_pieces = build, enc, build_pieces

local function read_record()
   local obj = nil
   -- radiant.mods.read_object names the calling mod from a Lua frame of this file (V-790's note)
   local ok = pcall(function()
      obj = radiant.mods.read_object(OBJECT)
   end)
   return ok and obj or nil
end

local function write_record(obj)
   radiant.mods.write_object(OBJECT, obj)
end

-- The stored record into the lookup tables. Raises on a record the format does not define; a record of another
-- binding (or none) leaves them empty.
local function open(obj)
   if type(obj) ~= 'table' or obj.schema ~= SCHEMA or obj.binding ~= _binding or type(obj.pack) ~= 'table' then return end
   local reader = Pack.open(obj.pack)
   local keys, nums = reader.list('keys'), reader.list('nums')
   if #nums ~= 3 * #keys then error('the numbers do not add up') end
   if type(obj.ids) ~= 'table' then error('no ids') end
   -- V-1386: joining the pieces made a 10 MB text (and luaL_Buffer's partial joins) that every load threw away
   local pieces, chars, whole = obj.ids, 0, _v1386
   for i = 1, #pieces do
      local p = pieces[i]
      if type(p) ~= 'string' then error('an id piece that is not text') end
      if i < #pieces and #p ~= S.PIECE then whole = false end
      chars = chars + #p
   end
   local ids = (not whole) and concat(pieces) or ''
   local index, count, unique, sum, pos = {}, {}, {}, {}, {}
   local at = 1
   for i = 1, #keys do
      local k, c, u, s = keys[i], nums[3 * i - 2], nums[3 * i - 1], nums[3 * i]
      if type(k) ~= 'string' or index[k] ~= nil or type(c) ~= 'number' or type(u) ~= 'number' or type(s) ~= 'number'
         or u < 1 or u ~= floor(u) or c < u then
         error('a tag list the record does not define')
      end
      index[k] = i
      count[i], unique[i], sum[i], pos[i] = c, u, s, at
      at = at + 6 * u
   end
   if at ~= chars + 1 then error('the ids do not add up') end
   _keys, _count, _unique, _sum, _at, _index, _ids = keys, count, unique, sum, pos, index, ids
   _pieces = whole and pieces or nil
   _c.stored = #keys
   _c.pieces = whole and #pieces or 0
end

-- V-529's constructor, for a tag list it has no table for: the recorded table and subset count, or nil.
function S.lookup(key)
   if _state ~= 'on' or _closed then return nil end
   local i = _index[key]
   if i == nil or _latched() then return nil end
   local t0 = now()
   local t
   if _pieces then t = build_pieces(_pieces, _at[i], _unique[i], _sum[i]) else t = build(_ids, _at[i], _unique[i], _sum[i]) end
   local d = span(t0)
   if d >= 0 then _c.build_us = math.max(_c.build_us, 0) + d end
   if t == nil then
      -- computed by the caller, which reports it through note(): the next record holds the computed ids
      _c.record_bad = _c.record_bad + 1
      _index[key] = nil
      return nil
   end
   _c.from_record = _c.from_record + 1
   return t, _count[i]
end

-- V-529's constructor, after it computed a tag list: `order` holds the ids as the generator first inserted them.
function S.note(key, count, order)
   if _state ~= 'on' or _closed or _latched() then return end
   -- a tag list without tags has no ids: nothing to record
   if type(key) ~= 'string' or type(count) ~= 'number' or type(order) ~= 'table' or #order < 1 then return end
   _c.computed = _c.computed + 1
   _new[#_new + 1] = { key, count, order }
end

-- The stored lists that are still good and this session's computed ones, as the object to write.
local function merged()
   local keys, nums, parts, seen = {}, {}, {}, {}
   for i = 1, #_keys do
      local k = _keys[i]
      if _index[k] == i then
         seen[k] = true
         keys[#keys + 1] = k
         nums[#nums + 1], nums[#nums + 2], nums[#nums + 3] = _count[i], _unique[i], _sum[i]
         parts[#parts + 1] = ids_sub(_at[i], 6 * _unique[i])
      end
   end
   for _, e in ipairs(_new) do
      local k, order = e[1], e[3]
      if not seen[k] then
         seen[k] = true
         local codes, total = {}, 0
         for j = 1, #order do
            codes[j] = enc(order[j])
            total = total + order[j]
         end
         local text = concat(codes)
         -- what a later session builds from this text must be the generator's table: the same ids, each once
         local back = build(text, 1, #order, total)
         local n = 0
         for _ in pairs(back or {}) do n = n + 1 end
         if back == nil or n ~= #order then error('ids that do not read back') end
         keys[#keys + 1] = k
         nums[#nums + 1], nums[#nums + 2], nums[#nums + 3] = e[2], #order, total
         parts[#parts + 1] = text
      end
   end
   local ids, pieces = concat(parts), {}
   for i = 1, #ids, S.PIECE do pieces[#pieces + 1] = sub(ids, i, i + S.PIECE - 1) end
   return { schema = SCHEMA, binding = _binding, sets = #keys, pack = Pack.pack({ keys = keys, nums = nums }), ids = pieces }
end

local function _attach(pins)
   _verify = radiant.util.get_config('v1126_verify', false) == true
   if radiant.util.get_config('v1126_fix', true) == false and not _verify then
      _state, _why = 'off', 'kill switch'
      log:always('PATCH v1126_fix SKIPPED (kill switch mods.aoc.v1126_fix=false)')
      return false
   end
   _v1386 = radiant.util.get_config('v1386_fix', true) ~= false
   local MPG = require 'lib.mp_gate'   -- not a tail call: env.lua resolves the requiring module from this frame
   _latched = function()
      local ok, v = pcall(MPG.latched)
      return not ok or v == true
   end
   if _latched() then
      _state, _why = 'off', 'multiplayer'
      log:always('PATCH v1126_fix SKIPPED (multiplayer session: subset ids are computed)')
      return false
   end
   if type(pins) ~= 'string' or #pins < 8 then
      _state, _why = 'off', 'no binding'
      log:always('PATCH v1126_fix SKIPPED (no binding)')
      return false
   end
   _binding = 'v' .. SCHEMA .. '|' .. pins
   pcall(function()
      local m = require 'lib.host_clock'   -- not a tail call (see above)
      if m.certify() then HC = m end
   end)
   local t0 = now()
   local obj = read_record()
   _c.read_us = span(t0)
   t0 = now()
   if not pcall(open, obj) then
      -- nothing is used from it; every list is computed and the record written again
      _c.unreadable = 1
      _keys, _count, _unique, _sum, _at, _index, _ids, _pieces = {}, {}, {}, {}, {}, {}, '', nil
      _c.stored = 0
   end
   _c.open_us = span(t0)
   _state = 'on'
   _c.attached = 1
   log:always('PATCH v1126_fix INSTALLED (material subset ids from the record: %d tag lists stored)', _c.stored)
   if _v1386 then
      log:always('PATCH v1386_fix INSTALLED (inside v1126: the ids of the record are read from their pieces, not joined)')
      if _c.pieces > 0 then
         log:always('V1386 DELIVERED #1 the ids of the subset record were read from their %d pieces without joining them', _c.pieces)
      end
   else
      log:always('PATCH v1386_fix SKIPPED (kill switch mods.aoc.v1386_fix=false)')
   end
   return true
end

-- Called by V-529's install on the server (inside the catalog build). `pins` names the pinned bodies the ids
-- depend on. Returns true when lookup() and note() are live.
function S.attach(pins)
   if _state ~= 'idle' then return _state == 'on' end
   local ok, r = pcall(_attach, pins)
   if not ok then
      _c.faults = _c.faults + 1
      _state, _why = 'off', 'fault: ' .. tostring(r)
      pcall(function() log:always('PATCH v1126_fix SKIPPED (fault: %s)', tostring(r)) end)
      return false
   end
   return r
end

-- Called through V-529's report from the mod's entry script, after the catalog service was created: writes the
-- lists computed in this session and releases the record.
function S.finish(ctx)
   if _state ~= 'on' or _closed then return end
   local ok, err = pcall(function()
      if #_new > 0 and not _latched() then
         local t0 = now()
         local sets = 0
         local okw, errw = pcall(function()
            local obj = merged()
            sets = obj.sets
            write_record(obj)
         end)
         _c.write_us = span(t0)
         if okw then
            _c.written = 1
            log:always('V1126 recorded the subset ids of %d material tag lists for the next start (%d new, %d ms)',
                       sets, _c.computed, floor(math.max(_c.write_us, 0) / 1000))
         else
            _c.write_err = _c.write_err + 1
            log:always('V1126 the record could not be written: %s', tostring(errw))
         end
      end
      if _c.from_record > 0 then
         log:always('V1126 DELIVERED #1 %s: subset ids of %d material tag lists from the record, %d computed',
                    tostring(ctx), _c.from_record, _c.computed)
      end
      if _verify then
         local parts = {}
         for k, v in pairs(_c) do parts[#parts + 1] = string.format('%s=%s', k, tostring(v)) end
         table.sort(parts)
         log:always('V1126CENSUS ctx=%s state=%s %s', tostring(ctx), _state, concat(parts, ' '))
      end
   end)
   _closed = true
   _ids, _pieces, _index, _keys, _count, _unique, _sum, _at, _new = '', nil, {}, {}, {}, {}, {}, {}, {}
   if not ok then
      _c.faults = _c.faults + 1
      pcall(function() log:always('V1126 finish fault: %s', tostring(err)) end)
   end
end

function S.state()
   return _state, _why
end

return S
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file aa9fab5a
