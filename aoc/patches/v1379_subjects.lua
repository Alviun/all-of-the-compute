--[[
   V-1379 Conversation subjects keep only their own values (gate v1379_fix, default on; kill switch
   mods.aoc.v1379_fix=false; server; MPGate.latched_for first). Wrappers on pinned stock bodies, no body replica.

   SubjectMatterComponent (subject_matter_component.lua) keeps one entry per citizen per subject in _sv.table for good:
   { permanent, unvarying, sentiment, emote, sentiment_string, subject, timestamp }. Three of the seven are defaults or
   derived: permanent and unvarying are false unless an override set them, and sentiment_string is what add_subject
   (:77) computed from the sentiment. Seven keys take a node array of eight (Lua 5.1 rounds up), and every key is
   also serialized into the datastore's C++ copy, the client copy and the save.

   Here each entry carries a shared metatable instead: its __index table answers permanent = false, unvarying = false
   and the entry's sentiment_string (one metatable per string); its __newindex is reached only for a key the entry
   does not hold raw and keeps those three out of the raw table: a false flag is not stored, a sentiment_string
   selects its metatable. Every other write, a true flag and a string without a metatable are stored raw. A nil
   written to one of the three puts the defaults back raw and drops the metatable. An entry then holds sentiment,
   emote, subject and timestamp: a node array of four.
     _start_new_subject  stock body first (same RNG calls), its new entry then rebuilt compact (no sentiment_string
                         yet, as stock); add_subject's own writes then go through __newindex
     activate            before stock: a loaded entry without the metatable is adopted; one that holds a default or
                         derived value raw is rebuilt without it (old saves), one already compact gets the metatable
                         in place; marked changed when anything was rebuilt
     set_sentiment_transform_fn  after stock: an entry whose sentiment moved to another string keeps stock's older
                         string raw (stock rewrites it only in add_subject), so a save keeps it
   MP (MPGate.latched_for): nothing new is compacted (new entries and stock-shaped loaded ones stay as stock writes
   them); an entry compacted earlier still gets its metatable on load and its stale string kept, so it reads as stock.
   Every read through indexing returns what stock returns; the serializer (LuaToProtobuf 0x7BE680, V-1221) walks raw
   keys, so the save, the datastore and the client copy (no client or UI reader) hold the four. Its key probes
   (__type, __saved_variables, __tojson, __fields) miss in the __index table. A save made with the fix reads the same
   in stock (kill switch, AOC removed): a missing flag is nil, which every stock reader treats as false, and stock
   writes sentiment_string before every read of it. The metatables carry __aoc_v1379 for memory censuses: a census
   that skips tables with a metatable does not count these entries.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1379'))
local KEY = 'v1379_fix'
local _installed = false
local _c = { activations = 0, adopted = 0, rebuilt = 0, fields = 0, created = 0, stale = 0, expanded = 0, mp = 0,
             faults = 0, delivered = 0 }
V.counters = _c
V._cell_active = false

local CLASS = 'stonehearth.components.subject_matter.subject_matter_component'
local FILE = 'stonehearth/components/subject_matter/subject_matter_component.lua'
-- release-949 spans and string.dump body hashes of every method that reads or writes an entry
V.PINS = {
   activate = { 22, 32, '04359f51:1315' },
   create = { 17, 20, '23a5760e:207' },
   add_subject = { 57, 84, 'd047f16c:1110' },
   clear_subjects = { 86, 89, '3c132bd1:190' },
   get_actives = { 116, 125, 'ca0e75d9:582' },
   get_random_active = { 128, 132, '0d33be78:238' },
   get_subject = { 134, 136, 'f5b640ac:149' },
   set_sentiment_transform_fn = { 138, 146, '351c0d19:531' },
   _is_active = { 278, 280, '676198ce:267' },
   _sentiment_to_string = { 282, 290, 'ca7887c3:428' },
   _set_optionals = { 318, 330, '274e676c:360' },
   _start_new_subject = { 332, 339, 'bad5d9bf:462' },
   _update_existing_entry = { 349, 359, '5dc139c8:482' },
   _update_overridden_subject = { 361, 369, 'afde0561:467' },
}

local MAX_STRINGS = 8   -- stock has three sentiment strings; more are stored raw
local _by_string = {}
local _strings = 0
local _newindex, MT_NONE

local function _make_mt(s)
   return { __index = { sentiment_string = s, permanent = false, unvarying = false }, __newindex = _newindex,
            __aoc_v1379 = true }
end

local function _ours(mt)
   return type(mt) == 'table' and rawget(mt, '__aoc_v1379') == true
end
V.is_compact = function(e) return _ours(getmetatable(e)) end

local function _mt_for(s)
   if type(s) ~= 'string' then return nil end
   local mt = _by_string[s]
   if mt == nil and _strings < MAX_STRINGS then
      mt = _make_mt(s)
      _by_string[s] = mt
      _strings = _strings + 1
   end
   return mt
end

-- the defaults written back raw and the metatable dropped: the entry is stock-shaped from here on
local function _expand(t)
   local d = rawget(getmetatable(t), '__index')
   setmetatable(t, nil)
   for k, v in pairs(d) do
      if rawget(t, k) == nil then rawset(t, k, v) end
   end
   _c.expanded = _c.expanded + 1
end

-- reached only for a key the entry does not hold raw
function _newindex(t, k, v)
   if k == 'sentiment_string' then
      local mt = _mt_for(v)
      if mt then
         setmetatable(t, mt)
         return
      end
      if v == nil then
         _expand(t)
         rawset(t, k, nil)
         return
      end
   elseif k == 'permanent' or k == 'unvarying' then
      if v == false then return end
      if v == nil then
         _expand(t)
         rawset(t, k, nil)
         return
      end
   end
   rawset(t, k, v)
end
MT_NONE = _make_mt(nil)   -- a new entry before add_subject writes its string, as stock
V.MT_NONE = MT_NONE

local function _receipt(msg)
   if V._cell_active or _c.delivered ~= 0 then return end
   _c.delivered = 1
   pcall(function() log:always('V1379 DELIVERED #1 %s', msg) end)
end

-- _start_new_subject's plain entry rebuilt compact: sentiment, emote and room for subject and timestamp
function V.compact_new(e)
   if type(e) ~= 'table' or getmetatable(e) ~= nil then return e end
   local n = { sentiment = rawget(e, 'sentiment'), emote = rawget(e, 'emote'), subject = nil, timestamp = nil }
   for k, v in pairs(e) do
      if k ~= 'sentiment' and k ~= 'emote' and not ((k == 'permanent' or k == 'unvarying') and v == false) then
         n[k] = v
      end
   end
   return setmetatable(n, MT_NONE)
end

-- a loaded entry: nil when it is not adopted, else the compact entry and the count of raw values left out.
-- keep_shape (MP): nothing is rebuilt; an entry this fix wrote (one of the three keys missing raw, which stock
-- never leaves out) gets its metatable in place, a stock-shaped one stays as it is
function V.adopt(self, e, keep_shape)
   if type(e) ~= 'table' or getmetatable(e) ~= nil then return nil end
   local s = rawget(e, 'sentiment')
   if type(s) ~= 'number' then return nil end
   local derived = self:_sentiment_to_string(s)
   local mt = _mt_for(derived)
   if not mt then return nil end
   if keep_shape then
      if rawget(e, 'sentiment_string') == nil or rawget(e, 'permanent') == nil or rawget(e, 'unvarying') == nil then
         return setmetatable(e, mt), 0
      end
      return nil
   end
   local drop = 0
   for k, v in pairs(e) do
      if ((k == 'permanent' or k == 'unvarying') and v == false) or (k == 'sentiment_string' and v == derived) then
         drop = drop + 1
      end
   end
   if drop == 0 then
      return setmetatable(e, mt), 0
   end
   local n = { sentiment = s, emote = rawget(e, 'emote'), subject = rawget(e, 'subject'), timestamp = rawget(e, 'timestamp') }
   for k, v in pairs(e) do
      if k == 'sentiment' or k == 'emote' or k == 'subject' or k == 'timestamp' then
         -- copied above
      elseif ((k == 'permanent' or k == 'unvarying') and v == false) or (k == 'sentiment_string' and v == derived) then
         -- answered by the metatable
      else
         n[k] = v
      end
   end
   return setmetatable(n, mt), drop
end

function V.adopt_table(self, keep_shape)
   local sv = self._sv
   local t = type(sv) == 'table' and sv.table
   if type(t) ~= 'table' then return 0, 0 end
   local adopted, dropped, rebuilt = 0, 0, 0
   for subject, e in pairs(t) do
      local n, drop = V.adopt(self, e, keep_shape)
      if n then
         adopted = adopted + 1
         if n ~= e then
            t[subject] = n   -- an existing key: allowed during the traversal
            rebuilt = rebuilt + 1
            dropped = dropped + drop
         end
      end
   end
   _c.adopted = _c.adopted + adopted
   _c.rebuilt = _c.rebuilt + rebuilt
   _c.fields = _c.fields + dropped
   if rebuilt > 0 then
      self.__saved_variables:mark_changed()
   end
   if adopted > 0 then
      _receipt(string.format('a loaded subject table holds %d entries compact (%d rebuilt, %d stored values left out)',
         adopted, rebuilt, dropped))
   end
   return adopted, dropped
end

-- after stock set_sentiment_transform_fn: a string the sentiment no longer gives is kept raw, as stock keeps it
function V.keep_stale(self)
   local t = self._sv and self._sv.table
   if type(t) ~= 'table' then return 0 end
   local n = 0
   for _, e in pairs(t) do
      local mt = type(e) == 'table' and getmetatable(e) or nil
      if mt ~= nil and _ours(mt) and rawget(e, 'sentiment_string') == nil then
         local cur = rawget(mt, '__index').sentiment_string
         local s = rawget(e, 'sentiment')
         if cur ~= nil and type(s) == 'number' and self:_sentiment_to_string(s) ~= cur then
            rawset(e, 'sentiment_string', cur)
            n = n + 1
         end
      end
   end
   if n > 0 then
      _c.stale = _c.stale + n
      self.__saved_variables:mark_changed()
   end
   return n
end

local function _src(fn)
   local d = debug.getinfo(fn, 'S')
   return tostring(d.source or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower(), d
end

local function _pinned(fn, pin)
   if type(fn) ~= 'function' then return false, 'missing' end
   local src, d = _src(fn)
   local h = require('patches.thought_icon_guard').body_hash(fn)
   if src:sub(-#FILE) == FILE and d.linedefined == pin[1] and d.lastlinedefined == pin[2] and h == pin[3] then
      return true
   end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(h)
end
V._pinned = _pinned

function V._install_class(C)
   assert(type(C) == 'table', 'SubjectMatterComponent missing')
   assert(rawget(C, '_aoc_v1379') == nil, 'already patched')
   local names = {}
   for name in pairs(V.PINS) do names[#names + 1] = name end
   table.sort(names)
   for _, name in ipairs(names) do
      local ok, why = _pinned(rawget(C, name), V.PINS[name])
      assert(ok, name .. ' is not the stock body (' .. tostring(why) .. ')')
   end
   local activate = rawget(C, 'activate')
   local start_new = rawget(C, '_start_new_subject')
   local set_fn = rawget(C, 'set_sentiment_transform_fn')

   rawset(C, '_aoc_v1379', true)
   rawset(C, 'activate', function(self, ...)
      _c.activations = _c.activations + 1
      local mp = MPGate.latched_for(KEY)
      if mp then _c.mp = _c.mp + 1 end
      local ok, err = pcall(V.adopt_table, self, mp)
      if not ok then
         _c.faults = _c.faults + 1
         pcall(function() log:always('V1379 adoption failed, entries left as loaded: %s', tostring(err)) end)
      end
      return activate(self, ...)
   end)
   rawset(C, '_start_new_subject', function(self, sentiment_override, optionals)
      local e = start_new(self, sentiment_override, optionals)
      if MPGate.latched_for(KEY) then
         _c.mp = _c.mp + 1
         return e
      end
      _c.created = _c.created + 1
      _receipt('a new conversation subject was stored compact')
      return V.compact_new(e)
   end)
   -- MP too: it only keeps entries already compact equal to stock across a save
   rawset(C, 'set_sentiment_transform_fn', function(self, fn)
      set_fn(self, fn)
      local ok, err = pcall(V.keep_stale, self)
      if not ok then
         _c.faults = _c.faults + 1
         pcall(function() log:always('V1379 stale check failed: %s', tostring(err)) end)
      end
   end)
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config(KEY, true) == false then
      log:always('PATCH v1379_fix SKIPPED (kill switch mods.aoc.v1379_fix=false)')
      return
   end
   local ok, err = pcall(function()
      V._install_class(radiant.mods.require(CLASS))
   end)
   if not ok then
      log:always('PATCH v1379_fix SKIPPED (fault: %s)', tostring(err))
      return
   end
   pcall(function() require('lib.perf_counters').register('v1379', _c) end)
   log:always('PATCH v1379_fix INSTALLED (conversation subjects store sentiment, emote, subject and time; the false ' ..
      'flags and the sentiment text come from a shared table; when MP latches nothing new is compacted)')
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file b7a78ba9
