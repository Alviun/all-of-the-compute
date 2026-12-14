--[[
   V-1124 the catalog from a record bound to the mods' content hashes (kill switch mods.aoc.v1124_fix=false; census
   mods.aoc.v1124_verify; needs V-785, whose wrapper is this module's seam).

   ACE's catalog_lib.load_catalog (stonehearth_ace/lib/catalog/catalog_lib.lua:32-135) reads the JSON of every entity
   alias of every mod, and of every iconic and ghost form, in the first catalog of each session: the server's at the
   title screen and the client's in every load. The native resource manager canonicalises each path it has not seen
   in the session against the file system (FUN_180726960 -> boost::filesystem::relative), so the cost is per file:
   sampled on New Sumter 2026-11-13, 11 s of a 21 s game start and 11 s of a 38 s load, almost all of it in
   ZwQueryAttributesFile.

   The catalog is a function of the mods' files alone. The engine hashes every module at each session reset (a .smod
   as a whole, a folder file by file) and serves the result synchronously: the simulation as
   radiant:discover_mods_and_version, the client core as radiant:get_all_mods (census 2026-11-13, both VMs at catalog
   time; the save's server_metadata.json records the same values). The record is bound to the ordered mod list with
   every mod's hash and type, the VM kind and the shop's SALE_MULTIPLIER (catalog_lib.lua:201); AOC is one of the
   mods, so the record never outlives the code that wrote it. One changed file in any mod gives another binding and
   a full stock build that writes a new record. Both catalogs are built before a biome's applied_manifests reach the
   resource manager (server: `catalog` precedes `world_generation` in SERVICE_CREATION_ORDER, whose initialize
   applies them, world_generation_service.lua:91-97; client: its catalog is built before the server's services), and
   every session starts from a reset resource manager, so the files the build reads are the mods' own.
   Not covered: a mod whose own Lua rewrites entity data before the catalog is built, depending on a setting.

   Recording (no valid record): the stock build runs unchanged. The wrapper on _update_catalog_data notes each
   alias-loop call and its result flags; V-785's wrapper reports the iconic and ghost loads made inside it, which
   gives the order in which stock inserted the catalog's keys; the wrapper on _set_alternate_uris notes the
   alternate groups. After the build (the mod entry script) the catalog is written to AOC's saved_objects.

   Replaying (valid record): at load_catalog's alias-loop call (line 79 of the pinned body) V-785's wrapper returns a
   sentinel entity for every alias the recorded build called _update_catalog_data for, and nil for every other
   alias, without a native load. The wrapper on _update_catalog_data fills the catalog once -- the recorded entries
   in the recorded insertion order, so the catalog's own pairs order is the stock one, then the recorded
   _set_alternate_uris calls through the original -- and returns the recorded result for each alias. Stock's own
   loop makes the callbacks and stock's own post-processing (104-125) links the iconic groups. Tables shared between
   entries stay shared; a table an entry shared with the resource manager's JSON cache becomes a private copy, and
   the pairs order inside an entry is not certified. Stock's log lines about entities without materials are not
   repeated.

   Refused (stock build, nothing recorded): a multiplayer session, a catalog script that is not AOC's, a drifted
   catalog_lib function, a caller of load_catalog other than the two catalog services, a mod without a content
   hash, two enabled copies of a mod, a manifest hot-loaded before the build, an unreadable or malformed record.

   This file is required from inside ACE's catalog build: nothing may escape (V-785's lesson).
]]

local R = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1124'))

local Codec = require 'lib.tree_codec'
local Pack = require 'lib.scalar_pack'

local SCHEMA = 4
-- the record's lists of scalars: on disk they are one lib/scalar_pack object (`pack`)
local LISTS = { 's', 'names', 'calls', 'facts', 'altcalls', 'groups', 'loaded' }
-- V-1390: the two token streams are read in place (lib/scalar_pack views: s[i] decodes a block of codes into one
-- reused buffer) instead of as lists of several hundred thousand values that die after the build
local VIEWED = { s = true, facts = true }
local function len(l) return rawget(l, 'n') or #l end
local OBJECT = { server = 'v1124_catalog_server', client = 'v1124_catalog_client' }
-- each VM calls only the route its own core registers: a dispatch failure is a C++ exception pcall does not contain
local ROUTE = { server = 'radiant:discover_mods_and_version', client = 'radiant:get_all_mods' }
local CL_FILES = { 'stonehearth_ace/lib/catalog/catalog_lib.lua', 'stonehearth/lib/catalog/catalog_lib.lua' }
-- ACE 0.9.6.22, as the game loads it
R.PINS = {
   { '_update_catalog_data', 173, 175, '6532096f:291' },
   { '_add_catalog_description', 177, 563, '9cfc12b2:14478' },
   { 'set_alternate_uris', 569, 589, 'ba93efcd:749' },
   { '_set_alternate_uris', 591, 598, 'b74144be:254' },
}
-- the functions whose load_catalog call may be recorded or replayed
R.CALLERS = {
   { { 'stonehearth_ace/services/server/catalog/catalog_service.lua' }, 6, 48, '5dc0645c:1705' },
   { { 'stonehearth/services/client/catalog_client/catalog_client_service.lua' }, 5, 12, '1a291235:278' },
}
R.OWN_SCRIPTS = { ['aoc.patches.v786_catalog_reserve'] = true, ['aoc.patches.v785_catalog'] = true,
                  ['aoc.patches.v529_matsubsets'] = true, ['aoc.patches.v791_templates'] = true }
local ALT_FIELDS = { alternate_uris = true, alternate_iconic_uris = true }
local SENTINEL = { type = 'entity' }
R.SENTINEL = SENTINEL

local _c = { attached = 0, replay = 0, record = 0, alias_hits = 0, alias_nil = 0, fills = 0, entries = 0, fill_us = -1,
             read_us = -1, unpack_us = -1, unpack_bad = 0, write_us = -1, written = 0, write_err = 0, faults = 0,
             fallback = 0, foreign_calls = 0, delivered = 0, census_same = -1, census_diff = -1, released = 0,
             facts_skipped = 0, flags_released = 0 }
R.counters = _c

local _state = 'idle'        -- idle | replay | record | off
local _why = nil
local _vm = nil
local _binding = nil
local _cl, _v785 = nil, nil
local _orig_update, _orig_setalt = nil, nil
local _rec = nil             -- the stored record (replay)
local _catalog = nil         -- the catalog table of the build this module took part in
local _filled = setmetatable({}, { __mode = 'k' })
local _caller_ok = setmetatable({}, { __mode = 'k' })
-- this session's alias-loop calls of _update_catalog_data, in order (V-098 reads them)
local _calls = { n = 0, alias = {}, flags = {} }
-- recording
local _order, _known = {}, {}
local _in_update, _pending = false, nil
local _alt_calls = {}
local _alt_ids, _alt_next = setmetatable({}, { __mode = 'k' }), 0
local _abort = nil
-- what ACE's crafter info reads from a product's file (crafter_info_controller.lua:201-229): alias -> false (no
-- stonehearth:catalog entity data) or { category or false, material_tags or false }
local _facts, _synth = {}, {}
-- V-1373 (gate v1373_fix, default on): only V-789 on the server reads product facts (R.product_json), so the client
-- neither collects them in a build nor decodes them from its record
local _keep_facts = true
local _discard = false       -- the stored record could not be used: it is replaced by an empty one after the build
local _released = false      -- V-1219: the record's lists were let go after the build; a later alias loop runs stock
local _bypass = false        -- census: the stock build
local HC = nil

local function now()
   return HC and HC.now_us() or nil
end

local function span(t0)
   local t1 = now()
   return (t0 and t1) and (t1 - t0) or -1
end

local function src_of(fn)
   local d = debug.getinfo(fn, 'S')
   return tostring(d.source or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower(), d
end

local function pinned(fn, files, first, last, hash)
   if type(fn) ~= 'function' then return false end
   local src, d = src_of(fn)
   local file_ok = false
   for _, f in ipairs(files) do
      if src:sub(-#f) == f then file_ok = true end
   end
   return file_ok and d.linedefined == first and d.lastlinedefined == last and _v785.body_hash(fn) == hash
end

local function caller_ok(fn)
   if type(fn) ~= 'function' then return false end
   local v = _caller_ok[fn]
   if v == nil then
      v = false
      for _, c in ipairs(R.CALLERS) do
         if pinned(fn, c[1], c[2], c[3], c[4]) then v = true end
      end
      _caller_ok[fn] = v
   end
   return v
end

-- 64-bit (two 32-bit lanes) string hash
local function hash(s)
   local h1, h2 = 5381, 52711
   local n8 = #s - #s % 8
   for i = 1, n8, 8 do
      -- V-1389: eight bytes into locals, no table per block; the same arithmetic in the same order
      local b1, b2, b3, b4, b5, b6, b7, b8 = s:byte(i, i + 7)
      h1 = (h1 * 33 + b1) % 4294967296; h2 = (h2 * 31 + b1 + 7) % 4294967291
      h1 = (h1 * 33 + b2) % 4294967296; h2 = (h2 * 31 + b2 + 7) % 4294967291
      h1 = (h1 * 33 + b3) % 4294967296; h2 = (h2 * 31 + b3 + 7) % 4294967291
      h1 = (h1 * 33 + b4) % 4294967296; h2 = (h2 * 31 + b4 + 7) % 4294967291
      h1 = (h1 * 33 + b5) % 4294967296; h2 = (h2 * 31 + b5 + 7) % 4294967291
      h1 = (h1 * 33 + b6) % 4294967296; h2 = (h2 * 31 + b6 + 7) % 4294967291
      h1 = (h1 * 33 + b7) % 4294967296; h2 = (h2 * 31 + b7 + 7) % 4294967291
      h1 = (h1 * 33 + b8) % 4294967296; h2 = (h2 * 31 + b8 + 7) % 4294967291
   end
   for i = n8 + 1, #s do
      local b = s:byte(i)
      h1 = (h1 * 33 + b) % 4294967296
      h2 = (h2 * 31 + b + 7) % 4294967291
   end
   return string.format('%08x%08x', h1, h2)
end

-- The engine's content hash of every loaded mod, as one string; nil and a reason when it cannot be had.
function R._binding(deps)
   local vm = deps.is_server and 'server' or 'client'
   local r, fired = nil, false
   local d = deps.call(ROUTE[vm])
   d:done(function(x) r = x; fired = true end)
   if not fired or type(r) ~= 'table' then return nil, 'the engine gave no mod list' end
   local by = {}
   if vm == 'server' then
      if type(r.mods) ~= 'table' then return nil, 'the mod list has no mods' end
      -- a manifest hot-loaded before this point changed the resources behind the mods' hashes
      if type(r.hot_loaded_manifest_order) == 'table' and next(r.hot_loaded_manifest_order) ~= nil then
         return nil, 'a manifest was hot-loaded before the catalog was built'
      end
      for name, m in pairs(r.mods) do
         if type(m) == 'table' then by[name] = m end
      end
   else
      for _, m in pairs(r) do
         if type(m) == 'table' and m.userEnabled == true and type(m.name) == 'string' then
            if by[m.name] ~= nil then return nil, 'two enabled copies of ' .. m.name end
            by[m.name] = m
         end
      end
   end
   local mods = deps.get_mod_list()
   if type(mods) ~= 'table' or #mods == 0 then return nil, 'no mod list' end
   local parts = { 'schema=' .. SCHEMA, 'vm=' .. vm }
   for _, mod in ipairs(mods) do
      local m = by[mod]
      local h = m and m.hash
      if type(h) ~= 'string' or #h < 32 or not h:find('[^0]') then return nil, 'no content hash for ' .. tostring(mod) end
      parts[#parts + 1] = tostring(mod) .. '=' .. h .. ':' .. tostring(m.modType)
   end
   local sale = deps.sale_multiplier()
   if type(sale) ~= 'number' then return nil, 'no sale multiplier' end
   parts[#parts + 1] = 'sale=' .. string.format('%.17g', sale)
   return hash(table.concat(parts, '|')) .. ':' .. #mods
end

-- The binding of this VM now, for another record bound to the same mods (V-1125); nil and a reason without one.
function R.binding_now()
   local ok, b, why = pcall(function() return R._binding(R._deps or R._default_deps()) end)
   if not ok then return nil, tostring(b) end
   return b, why
end

local function is_point3(v, P3)
   local t = type(v)
   if t ~= 'userdata' and t ~= 'table' then return false end
   local mt = getmetatable(v)
   return mt ~= nil and mt == P3.mt
end

-- ---------------------------------------------------------------------------------------------------------------
-- encoding: every entry in ONE flat list of scalars (`s`). On disk that list and the record's other lists are a
-- lib/scalar_pack object: the native reader's work is per JSON element, and the pack is a few long strings.
--   entry             its key (a string), then its value
--   string            itself ('#s' .. s when it starts with '#')
--   number            itself when it is whole and of at most five digits, else '#n' .. %.17g
--   boolean           itself
--   table             '#a', n, v1 .. vn (keys 1..n)  |  '#m', n, k1, v1, .. kn, vn in pairs() order; a string key
--                     is its index in the record's `names` list, any other key is '#n..', '#b1' or '#b0'
--   a table met again '#r', k: the k-th table of the list, counted as they start
--   Point3            '#p', x, y, z
--   alternate group   '#g' .. id (only as an entry's alternate_uris / alternate_iconic_uris)
local SMALL = 99999
local floor, format = math.floor, string.format

local function esc(s)
   return s:byte(1) == 35 and ('#s' .. s) or s
end

local function unesc(x)
   if type(x) == 'string' then
      if x:byte(1) ~= 35 then return x end
      if x:byte(2) == 115 then return x:sub(3) end
   end
   error('a string the record does not define')
end

local function num_token(v)
   if v ~= v or v == math.huge or v == -math.huge then error('a number that is not finite') end
   if v == floor(v) and v >= -SMALL and v <= SMALL then return v end
   return '#n' .. format('%.17g', v)
end

local function to_num(x)
   if type(x) == 'number' then return x end
   if type(x) == 'string' and x:byte(1) == 35 and x:byte(2) == 110 then
      local v = tonumber(x:sub(3))
      if v ~= nil then return v end
   end
   error('a number that does not read back')
end

local function put(v, st)
   local out = st.out
   local t = type(v)
   if t == 'string' then
      st.bytes = st.bytes + #v
      out[#out + 1] = esc(v)
      return
   elseif t == 'number' then
      out[#out + 1] = num_token(v)
      return
   elseif t == 'boolean' then
      out[#out + 1] = v
      return
   end
   if t ~= 'table' and t ~= 'userdata' then error('a value of type ' .. t) end
   if is_point3(v, st.P3) then
      out[#out + 1] = '#p'
      out[#out + 1] = num_token(v.x)
      out[#out + 1] = num_token(v.y)
      out[#out + 1] = num_token(v.z)
      return
   end
   if t ~= 'table' then error('userdata that is not a Point3') end
   if getmetatable(v) ~= nil then error('a table with a metatable') end
   local seen = st.ids[v]
   if seen then
      out[#out + 1] = '#r'
      out[#out + 1] = num_token(seen)
      return
   end
   st.next = st.next + 1
   st.ids[v] = st.next
   local n, count = #v, 0
   for _ in pairs(v) do count = count + 1 end
   local array = count == n
   if array then
      for i = 1, n do
         if v[i] == nil then array = false end
      end
   end
   if array then
      out[#out + 1] = '#a'
      out[#out + 1] = num_token(n)
      for i = 1, n do put(v[i], st) end
      return
   end
   out[#out + 1] = '#m'
   out[#out + 1] = num_token(count)
   local entry = st.entry[v] == true
   for k, x in pairs(v) do
      local kt = type(k)
      if kt == 'string' then
         local ix = st.name_ix[k]
         if ix == nil then
            ix = #st.names + 1
            st.names[ix] = k
            st.name_ix[k] = ix
         end
         out[#out + 1] = ix
      elseif kt == 'number' then
         if k ~= k or k == math.huge or k == -math.huge then error('a key that is not finite') end
         out[#out + 1] = '#n' .. format('%.17g', k)
      elseif kt == 'boolean' then
         out[#out + 1] = k and '#b1' or '#b0'
      else
         error('a key of type ' .. kt)
      end
      if entry and ALT_FIELDS[k] then
         if type(x) ~= 'table' then error('alternates that are not a table') end
         out[#out + 1] = '#g' .. st.group(x)
      else
         put(x, st)
      end
   end
end

-- The list being read (V-1390): T_buf holds positions T_lo..T_hi, the whole list when it is a plain list, else one
-- block of the view, refilled through its window. Upvalues, not fields of st: the reads below are per token. Only
-- fill() sets them (read_begin) and lets them go (read_end), whatever the read's outcome.
local T_buf, T_lo, T_hi, T_w, T_n = nil, 1, 0, nil, 0
local function read_begin(s)
   T_n = len(s)
   T_w = rawget(s, 'window')
   if T_w then T_buf, T_lo, T_hi = nil, 1, 0 else T_buf, T_lo, T_hi = s, 1, math.huge end
end
local function read_end() T_buf, T_lo, T_hi, T_w, T_n = nil, 1, 0, nil, 0 end
local function tok(i)
   if i > T_hi or i < T_lo then
      if i > T_n or i < 1 then return nil end
      T_buf, T_lo, T_hi = T_w(i)
   end
   return T_buf[i - T_lo + 1]
end

-- One value off the list. Tables are built by inserting their entries in the recorded order.
local function take(st)
   local i = st.i
   local x
   if i <= T_hi and i >= T_lo then x = T_buf[i - T_lo + 1] else x = tok(i) end
   if x == nil then error('the list ends inside an entry') end
   st.i = i + 1
   local t = type(x)
   if t == 'number' or t == 'boolean' then return x end
   if t ~= 'string' then error('a token that is not a scalar') end
   if x:byte(1) ~= 35 then
      st.bytes = st.bytes + #x
      return x
   end
   local tag = x:byte(2)
   if tag == 110 then
      return to_num(x)
   elseif tag == 115 then
      st.bytes = st.bytes + #x - 2
      return x:sub(3)
   elseif x == '#a' or x == '#m' then
      local count = to_num(tok(st.i))
      st.i = st.i + 1
      if count < 0 or count ~= floor(count) then error('a table without a count') end
      local o = {}
      local k = st.tables + 1
      st.tables = k
      st.objs[k] = o
      if x == '#a' then
         for j = 1, count do o[j] = take(st) end
      else
         local names = st.names
         for _ = 1, count do
            local j = st.i
            local kt
            if j <= T_hi and j >= T_lo then kt = T_buf[j - T_lo + 1] else kt = tok(j) end
            j = j + 1
            st.i = j
            local key
            if type(kt) == 'number' then
               key = names[kt]
            elseif kt == '#b1' then
               key = true
            elseif kt == '#b0' then
               key = false
            else
               key = to_num(kt)
            end
            if key == nil then error('a key the record does not define') end
            local raw
            if j <= T_hi and j >= T_lo then raw = T_buf[j - T_lo + 1] else raw = tok(j) end
            if type(raw) == 'string' and raw:byte(1) == 35 and raw:byte(2) == 103 then
               st.i = st.i + 1
               st.deferred[#st.deferred + 1] = { o, key, raw:sub(3) }
            else
               o[key] = take(st)
            end
         end
      end
      return o
   elseif x == '#r' then
      local o = st.objs[to_num(tok(st.i))]
      st.i = st.i + 1
      if o == nil then error('a reference before its table') end
      return o
   elseif x == '#p' then
      local a, b, c = to_num(tok(st.i)), to_num(tok(st.i + 1)), to_num(tok(st.i + 2))
      st.i = st.i + 3
      return st.P3.new(a, b, c)
   end
   error('a token the record does not define')
end

-- ---------------------------------------------------------------------------------------------------------------

local function flags_of(result)
   if result == nil then return 0 end
   if type(result) ~= 'table' then return nil end
   local f = 1
   for k in pairs(result) do
      if k ~= 'buyable' and k ~= 'likeable' and k ~= 'specific_buyable' and k ~= 'catalog_data' then return nil end
   end
   local b, s, l = result.buyable, result.specific_buyable, result.likeable
   if b == true then f = f + 1 elseif b ~= false then return nil end
   if s == true then f = f + 2 elseif s ~= nil then return nil end
   if l == true then f = f + 4 elseif l == nil then f = f + 8 elseif l ~= false then return nil end
   return f
end

local function result_of(flags, data)
   if flags == 0 then return nil end
   local f = flags - 1
   local r = { buyable = f % 2 == 1, likeable = false, catalog_data = data }
   if math.floor(f / 2) % 2 == 1 then r.specific_buyable = true end
   if math.floor(f / 4) % 2 == 1 then r.likeable = true elseif math.floor(f / 8) % 2 == 1 then r.likeable = nil end
   return r
end
R._flags_of, R._result_of = flags_of, result_of

-- nil when the file holds a shape the crafter info would not read the plain way (left to the stock read)
local function fact_of(json)
   if type(json) ~= 'table' then return nil end
   local ed = json.entity_data
   if ed == nil then return false end
   if type(ed) ~= 'table' then return nil end
   local pc = ed['stonehearth:catalog']
   if pc == nil or pc == false then return false end
   if type(pc) ~= 'table' then return nil end
   local cat, tags = pc.category, pc.material_tags
   local tc = type(cat)
   if cat ~= nil and tc ~= 'string' and tc ~= 'number' and tc ~= 'boolean' then return nil end
   if tags == false then tags = nil end
   if type(tags) == 'table' then
      local n, count, list = #tags, 0, {}
      for _, v in pairs(tags) do
         count = count + 1
         if type(v) ~= 'string' then return nil end
      end
      if count ~= n then return nil end
      for i = 1, n do list[i] = tags[i] end
      tags = list
   elseif tags ~= nil and type(tags) ~= 'string' then
      return nil
   end
   -- false stands for "absent" in both places: stock treats a false category or tag field as a missing one
   if cat == nil then cat = false end
   if tags == nil then tags = false end
   return { cat, tags }
end
R._fact_of = fact_of

-- A product's file as far as ACE's crafter info reads it, from this session's catalog build or its record; nil
-- when this module holds no fact for the alias. The table is shared and must only be read.
function R.product_json(alias)
   if (_state ~= 'replay' and _state ~= 'record') or _bypass or _abort then return nil end
   local t = _synth[alias]
   if t ~= nil then return t end
   local f = _facts[alias]
   if f == nil then return nil end
   if f == false then
      t = {}
   else
      local cd = {}
      if f[1] ~= false then cd.category = f[1] end
      if f[2] ~= false then cd.material_tags = f[2] end
      t = { entity_data = { ['stonehearth:catalog'] = cd } }
   end
   _synth[alias] = t
   return t
end

local function note_call(alias, flags)
   local n = _calls.n + 1
   _calls.n = n
   _calls.alias[n] = alias
   _calls.flags[n] = flags
end

-- The recorded entries into `catalog`, in the order stock inserted them, then the alternate groups.
local function fill(catalog)
   local t0 = now()
   local rec = _rec
   local st = { s = rec.s, i = 1, names = rec.names, objs = {}, tables = 0, deferred = {}, bytes = 0, P3 = R._deps.P3 }
   -- everything is read back and checked before the catalog or catalog_lib's alternates are touched: a record that
   -- fails here leaves the build exactly where stock would be
   local n = rec.entries
   local dk, dv, seen = {}, {}, {}
   read_begin(rec.s)
   local okr, errr = pcall(function()
      for i = 1, n do
         local k = take(st)
         if type(k) ~= 'string' or seen[k] then error('a key the record does not define') end
         seen[k] = true
         dk[i] = k
         dv[i] = take(st)
         if type(dv[i]) ~= 'table' then error('an entry that is not a table') end
      end
   end)
   read_end()
   if not okr then error(errr, 0) end
   if st.i ~= len(rec.s) + 1 or st.bytes ~= rec.bytes then error('the record does not add up') end
   local ac = rec.altcalls
   local alt_uri, alt_gid, gids = {}, {}, {}
   for i = 1, #ac, 2 do
      local uri, gid = unesc(ac[i]), ac[i + 1]
      if type(uri) ~= 'string' or type(gid) ~= 'string' then error('alternates the record does not define') end
      alt_uri[#alt_uri + 1], alt_gid[#alt_gid + 1] = uri, gid
      gids[gid] = true
   end
   local og = rec.groups
   local late = {}        -- groups stock created in its post-processing: id -> members
   local at = 1
   while at <= #og do
      local gid, count = og[at], og[at + 1]
      if type(gid) ~= 'string' or type(count) ~= 'number' or count < 0 then error('a group the record does not define') end
      gids[gid] = true
      local g = {}
      for j = 1, count do g[unesc(og[at + 1 + j])] = true end
      late[gid] = g
      at = at + 2 + count
   end
   for _, dfr in ipairs(st.deferred) do
      if not gids[dfr[3]] then error('an alternate group without members') end
   end
   if next(catalog) ~= nil then error('the catalog is not empty') end
   for i = 1, n do catalog[dk[i]] = dv[i] end
   local groups = {}
   for i = 1, #alt_uri do
      local g = groups[alt_gid[i]]
      if g == nil then g = {}; groups[alt_gid[i]] = g end
      _orig_setalt(catalog, alt_uri[i], g)
   end
   -- the two fields as the recorded build left them: a group stock created in its post-processing gets its
   -- recorded members here, and the post-processing that follows this fill replaces it exactly as it did then
   for i = 1, #alt_uri do
      local e = catalog[alt_uri[i]]
      if e then e.alternate_uris = nil end
   end
   for gid, g in pairs(late) do
      if groups[gid] == nil then groups[gid] = g end
   end
   for _, dfr in ipairs(st.deferred) do
      dfr[1][dfr[2]] = groups[dfr[3]]
   end
   _filled[catalog] = true
   _c.fills = _c.fills + 1
   _c.entries = n
   _c.fill_us = span(t0)
end

local function update(catalog, full_alias, json, mod)
   if json == SENTINEL then
      if _state == 'replay' and not _bypass then
         if not _filled[catalog] then
            local ok, err = pcall(fill, catalog)
            if not ok then
               -- nothing was returned to stock yet for this catalog: the build goes on from the files
               _c.faults = _c.faults + 1
               _state, _why, _discard = 'off', 'fill: ' .. tostring(err), true
               pcall(function() log:always('V1124 the record could not be used (%s): the catalog is built from the files', tostring(err)) end)
            else
               _catalog = _catalog or catalog
            end
         end
         if _filled[catalog] then
            local flags = _rec.flags[full_alias]
            if catalog == _catalog then note_call(full_alias, flags) end
            return result_of(flags, catalog[full_alias])
         end
      end
      -- a sentinel this module may not answer from the record: the stock answer for this alias
      _c.fallback = _c.fallback + 1
      local real = _v785.load_real(full_alias)
      if type(real) ~= 'table' or real.type ~= 'entity' then return nil end
      return _orig_update(catalog, full_alias, real, mod)
   end
   if _state ~= 'record' or _bypass or _abort then return _orig_update(catalog, full_alias, json, mod) end
   if _catalog == nil then
      -- level 1 is this function, 2 load_catalog, 3 its caller
      local info = debug.getinfo(3, 'f')
      if caller_ok(info and info.func) then _catalog = catalog else _abort = 'load_catalog was called by a function that is not a catalog service' end
   end
   if catalog ~= _catalog or _abort then
      _c.foreign_calls = _c.foreign_calls + 1
      return _orig_update(catalog, full_alias, json, mod)
   end
   _in_update, _pending = true, {}
   local had = catalog[full_alias] ~= nil
   local ok, result = pcall(_orig_update, catalog, full_alias, json, mod)
   local pending = _pending
   _in_update, _pending = false, nil
   if not ok then
      _abort = 'the stock build raised'
      error(result, 0)
   end
   local flags = flags_of(result)
   if flags == nil or (flags ~= 0) == had or (flags ~= 0 and result.catalog_data ~= catalog[full_alias]) then
      _abort = 'a result the record does not define'
      return result
   end
   note_call(full_alias, flags)
   if _keep_facts then
      local okf, fact = pcall(fact_of, json)
      if okf and fact ~= nil then _facts[full_alias] = fact end
   end
   if flags ~= 0 then
      if _known[full_alias] then _abort = 'a key inserted twice'; return result end
      _known[full_alias] = true
      _order[#_order + 1] = full_alias
      for _, p in ipairs(pending) do
         if catalog[p] ~= nil and not _known[p] then
            _known[p] = true
            _order[#_order + 1] = p
         end
      end
   end
   return result
end

local function setalt(catalog, uri, alternates)
   if _state == 'record' and not _bypass and not _abort and catalog == _catalog then
      if type(uri) ~= 'string' or type(alternates) ~= 'table' then
         _abort = 'alternates the record does not define'
      else
         local id = _alt_ids[alternates]
         if id == nil then
            _alt_next = _alt_next + 1
            id = tostring(_alt_next)
            _alt_ids[alternates] = id
         end
         _alt_calls[#_alt_calls + 1] = uri
         _alt_calls[#_alt_calls + 1] = id
      end
   end
   return _orig_setalt(catalog, uri, alternates)
end

-- V-785's wrapper, at load_catalog's alias-loop call: handled, value
function R.alias(full_alias)
   if _state ~= 'replay' or _bypass or _released then return false end
   -- level 1 is this function, 2 V-785's wrapper, 3 load_catalog, 4 its caller
   local info = debug.getinfo(4, 'f')
   if not caller_ok(info and info.func) then
      _c.foreign_calls = _c.foreign_calls + 1
      return false
   end
   if _rec.flags[full_alias] ~= nil then
      _c.alias_hits = _c.alias_hits + 1
      return true, SENTINEL
   end
   _c.alias_nil = _c.alias_nil + 1
   return true, nil
end

-- V-785's wrapper, for a load that is not the alias-loop call (the iconic and ghost forms of the entity being added)
function R.note_load(input)
   if _in_update then _pending[#_pending + 1] = input end
end

function R.replaying()
   return _state == 'replay'
end

function R.state()
   return _state, _why or _abort
end

-- The session's alias-loop calls for `catalog`: roots (a result was returned) and entity (every call), in order.
function R.order(catalog)
   if catalog == nil or catalog ~= _catalog or _abort or _calls.n == 0 then return nil end
   if _state ~= 'replay' and _state ~= 'record' then return nil end
   local roots, entity = {}, {}
   for i = 1, _calls.n do
      entity[i] = _calls.alias[i]
      if _calls.flags[i] ~= 0 then roots[#roots + 1] = _calls.alias[i] end
   end
   return { roots = roots, entity = entity }
end

local function scripts_allow(load_json)
   local s = load_json('stonehearth_ace/scripts/catalog_scripts.json')
   if type(s) ~= 'table' then return false end
   for _, kind in ipairs({ 'entity_scripts', 'type_scripts' }) do
      for script, run in pairs(type(s[kind]) == 'table' and s[kind] or {}) do
         if run and not R.OWN_SCRIPTS[script] then return false end
      end
   end
   return true
end

local function read_record(name)
   local obj = nil
   -- radiant.mods.read_object names the calling mod from a Lua frame of this file (V-790's note)
   local ok = pcall(function()
      obj = radiant.mods.read_object(name)
   end)
   return ok and obj or nil
end

local function write_record(name, obj)
   radiant.mods.write_object(name, obj)
end

-- The record as it is written: the lists as one pack. Raises on a value a pack cannot hold.
local function packed(obj)
   local lists = {}
   for _, name in ipairs(LISTS) do lists[name] = obj[name] end
   return { schema = SCHEMA, vm = obj.vm, binding = obj.binding, entries = obj.entries, bytes = obj.bytes,
            pack = Pack.pack(lists) }
end

-- The stored record with its lists read back; nil when it is not this binding's record or its pack is damaged
-- (the stock build then runs and writes a new one).
local function unpacked(obj, binding)
   if type(obj) ~= 'table' or obj.schema ~= SCHEMA or obj.binding ~= binding or type(obj.pack) ~= 'table' then return nil end
   local ok = pcall(function()
      local reader = Pack.open(obj.pack)
      for _, name in ipairs(LISTS) do
         if VIEWED[name] then obj[name] = reader.view(name) else obj[name] = reader.list(name) end
      end
   end)
   obj.pack = nil
   if not ok then
      _c.unpack_bad = _c.unpack_bad + 1
      return nil
   end
   return obj
end
R._packed, R._unpacked = packed, unpacked

local function record_ok(obj, binding)
   if type(obj) ~= 'table' or obj.schema ~= SCHEMA or obj.binding ~= binding then return false end
   if type(obj.s) ~= 'table' or len(obj.s) == 0 then return false end
   if type(obj.calls) ~= 'table' or #obj.calls == 0 or #obj.calls % 2 ~= 0 then return false end
   if type(obj.entries) ~= 'number' or obj.entries < 1 or type(obj.bytes) ~= 'number' then return false end
   -- a list the native writer left out because it was empty
   for _, name in ipairs({ 'names', 'altcalls', 'groups', 'loaded', 'facts' }) do
      if obj[name] == nil then obj[name] = {} end
      if type(obj[name]) ~= 'table' then return false end
   end
   if #obj.altcalls % 2 ~= 0 then return false end
   return true
end

-- V-1366 (gate v1366_fix, default on; kill switch mods.aoc.v1366_fix=false): two record slots per VM. A player who
-- switches between two mod lists (A, then B, then A again) found B's record in the one slot and built A's catalog
-- from the files again. A small index object names the binding each slot holds and the slot written last. A
-- session reads only the slot its binding is listed in (neither: nothing is read); a recording replaces the slot of
-- the same binding, else the one written earlier; without an index (the first start of this version) slot a is
-- read and written as before. The index is only a hint: unpacked() still refuses a slot whose own binding differs.
local SLOT_INDEX = { server = 'v1124_slots_server', client = 'v1124_slots_client' }
local SLOT_B = { server = 'v1124_catalog_server_b', client = 'v1124_catalog_client_b' }
local _slots = { on = false, index = nil, name = nil, slot = nil, delivered = 0 }
R._slots = _slots
R.SLOT_INDEX, R.SLOT_B = SLOT_INDEX, SLOT_B

-- The object this binding's record would be in; nil when neither slot holds it.
function R.slot_read_name(deps, binding)
   _slots.index, _slots.name, _slots.slot = nil, OBJECT[_vm], 'a'
   local on = radiant.util.get_config('v1366_fix', true)
   _slots.on = on ~= false
   if not _slots.on then
      _slots.slot = nil
      log:always('PATCH v1366_fix SKIPPED (kill switch mods.aoc.v1366_fix=false)')
      return _slots.name
   end
   log:always('PATCH v1366_fix INSTALLED (two %s catalog records: a mod list used before the last one is replayed too)', _vm)
   local idx = deps.read(SLOT_INDEX[_vm])
   if type(idx) ~= 'table' or (idx.last ~= 'a' and idx.last ~= 'b') then return _slots.name end
   _slots.index = idx
   if idx.a == binding then return _slots.name end
   if idx.b == binding then
      _slots.name, _slots.slot = SLOT_B[_vm], 'b'
      return _slots.name
   end
   _slots.name, _slots.slot = nil, nil
   return nil
end

-- A replay from the slot not written last: the one record a single slot would no longer have held.
function R.slot_replayed(ctx)
   local idx = _slots.index
   if _slots.delivered == 0 and idx and _slots.slot and _slots.slot ~= idx.last then
      _slots.delivered = 1
      log:always('V1366 DELIVERED #1 %s catalog from the earlier of two records: this mod list was used before the last one',
                 tostring(ctx or _vm))
   end
end

-- Where a recording goes: the object and its slot (nil slot: the index is not kept).
function R.slot_write_name(binding)
   if not _slots.on then return OBJECT[_vm], nil end
   local idx = _slots.index
   local slot = 'a'
   if idx ~= nil then
      if idx.a == binding then slot = 'a'
      elseif idx.b == binding then slot = 'b'
      elseif idx.last == 'a' then slot = 'b'
      else slot = 'a' end
   end
   return slot == 'a' and OBJECT[_vm] or SLOT_B[_vm], slot
end

-- The index after a recording went to `slot`.
function R.slot_written(deps, binding, slot)
   if slot == nil then return end
   local idx = _slots.index or {}
   local new = { a = idx.a, b = idx.b, last = slot }
   new[slot] = binding
   deps.write(SLOT_INDEX[_vm], new)
   _slots.index = new
end

-- The object a damaged record is replaced in: the one this session read.
function R.slot_discard_name()
   return _slots.name or OBJECT[_vm]
end

local function default_deps()
   local P3 = _radiant.csg.Point3
   return {
      is_server = radiant.is_server and true or false,
      call = function(route) return _radiant.call(route) end,
      get_mod_list = function() return radiant.resources.get_mod_list() end,
      sale_multiplier = function() return stonehearth.constants.shop.SALE_MULTIPLIER end,
      load_json = function(p) return radiant.resources.load_json(p) end,
      read = read_record,
      write = write_record,
      latched = function()
         local MPG = require 'lib.mp_gate'   -- not a tail call: env.lua resolves the requiring module from this frame
         return MPG.latched() == true
      end,
      P3 = { mt = getmetatable(P3(0, 0, 0)), new = function(x, y, z) return P3(x, y, z) end },
   }
end

R._default_deps = default_deps

local function _attach(cl, v785, deps)
   _cl, _v785 = cl, v785
   R._deps = deps
   _vm = deps.is_server and 'server' or 'client'
   _keep_facts = _vm == 'server' or radiant.util.get_config('v1373_fix', true) == false
   local verify = radiant.util.get_config('v1124_verify', false) == true
   if radiant.util.get_config('v1124_fix', true) == false and not verify then
      _state, _why = 'off', 'kill switch'
      log:always('PATCH v1124_fix SKIPPED (kill switch mods.aoc.v1124_fix=false)')
      return false
   end
   if rawget(cl, '__v1124') ~= nil then
      _state, _why = 'off', 'second instance'
      return false
   end
   local okl, lat = pcall(deps.latched)
   if not okl or lat then
      _state, _why = 'off', 'multiplayer'
      log:always('PATCH v1124_fix SKIPPED (multiplayer session: stock catalog)')
      return false
   end
   for _, p in ipairs(R.PINS) do
      if not pinned(rawget(cl, p[1]), CL_FILES, p[2], p[3], p[4]) then
         _state, _why = 'off', 'pin ' .. p[1]
         log:always('PATCH v1124_fix SKIPPED (catalog_lib.%s drifted from ACE 0.9.6.22)', p[1])
         return false
      end
   end
   if not scripts_allow(deps.load_json) then
      _state, _why = 'off', 'foreign catalog script'
      log:always('PATCH v1124_fix SKIPPED (a catalog script of another mod is enabled)')
      return false
   end
   local binding, why = R._binding(deps)
   if not binding then
      _state, _why = 'off', why
      log:always('PATCH v1124_fix SKIPPED (%s)', tostring(why))
      return false
   end
   _binding = binding
   pcall(function()
      local m = require 'lib.host_clock'   -- not a tail call (see above)
      if m.certify() then HC = m end
   end)
   local t0 = now()
   local name = R.slot_read_name(deps, binding)
   local obj = name and deps.read(name) or nil
   _c.read_us = span(t0)
   t0 = now()
   obj = unpacked(obj, binding)
   _c.unpack_us = span(t0)
   if record_ok(obj, binding) then
      local flags = {}
      local calls = obj.calls
      for i = 1, #calls, 2 do flags[calls[i]] = calls[i + 1] end
      obj.flags = flags
      local facts = type(obj.facts) == 'table' and obj.facts or {}
      local at, skipped = 1, 0
      local nfacts = len(facts)
      while at <= nfacts do
         -- alias, n, then the n tokens of lib/tree_codec (n = 0: the file has no catalog data)
         local alias, count = facts[at], facts[at + 1]
         if type(alias) ~= 'string' or type(count) ~= 'number' or count < 0 then break end
         if not _keep_facts then
            skipped = skipped + 1
         elseif count == 0 then
            _facts[alias] = false
         else
            local okd, f = pcall(Codec.decode, facts, nil, at + 2, at + 1 + count)
            if okd and type(f) == 'table' then _facts[alias] = f end
         end
         at = at + 2 + count
      end
      _c.facts_skipped = skipped
      _rec = obj
      _state = 'replay'
      _c.replay = 1
      R.slot_replayed(_vm)
   else
      _state = 'record'
      _c.record = 1
   end
   _orig_update, _orig_setalt = cl._update_catalog_data, cl._set_alternate_uris
   cl._update_catalog_data = update
   cl._set_alternate_uris = setalt
   rawset(cl, '__v1124', { update = update, update_original = _orig_update, setalt = setalt,
                           setalt_original = _orig_setalt, mod = R })
   _c.attached = 1
   if _state == 'replay' then
      pcall(function() v785.mark_loaded(obj.loaded) end)
      log:always('PATCH v1124_fix INSTALLED (the %s catalog comes from the record bound to the mods\' content: %d entries)',
                 _vm, obj.entries)
   else
      log:always('PATCH v1124_fix INSTALLED (the %s catalog is built from the files and recorded for the next start)', _vm)
   end
   if radiant.util.get_config('v1219_fix', true) == false then
      log:always('PATCH v1219_fix SKIPPED (kill switch mods.aoc.v1219_fix=false)')
   else
      log:always('PATCH v1219_fix INSTALLED (the %s catalog record lists are released after the build)', _vm)
   end
   if radiant.util.get_config('v1373_fix', true) == false then
      log:always('PATCH v1373_fix SKIPPED (kill switch mods.aoc.v1373_fix=false)')
   else
      log:always('PATCH v1373_fix INSTALLED (%s: %s; the alias map is released with the record lists)', _vm,
         _keep_facts and 'product facts kept for the crafter info' or 'no product facts, only the server reads them')
   end
   return true
end

-- Called by V-785's install (inside the catalog build, before the alias loop). Returns true when attached.
function R.attach(cl, v785, deps)
   local ok, r = pcall(_attach, cl, v785, deps or default_deps())
   if not ok then
      _c.faults = _c.faults + 1
      pcall(function()
         if _orig_update and cl._update_catalog_data == update then cl._update_catalog_data = _orig_update end
         if _orig_setalt and cl._set_alternate_uris == setalt then cl._set_alternate_uris = _orig_setalt end
         local reg = rawget(cl, '__v1124')
         if type(reg) == 'table' and reg.mod == R then rawset(cl, '__v1124', nil) end
      end)
      _state, _why = 'off', 'fault: ' .. tostring(r)
      pcall(function() log:always('PATCH v1124_fix SKIPPED (fault: %s)', tostring(r)) end)
      return false
   end
   return r
end

-- The finished catalog as a record, or nil and a reason.
local function capture(catalog)
   if _abort then return nil, _abort end
   if catalog ~= _catalog then return nil, 'the service holds another catalog than the one that was built' end
   local count = 0
   for k in pairs(catalog) do
      count = count + 1
      if not _known[k] then return nil, 'a key this module did not see inserted: ' .. tostring(k) end
   end
   if count ~= #_order then return nil, 'the catalog lost keys' end
   local next_group = _alt_next
   local group_tables = {}
   local st = { ids = setmetatable({}, { __mode = 'k' }), next = 0, bytes = 0, entry = {}, out = {}, names = {}, name_ix = {},
                P3 = R._deps.P3 }
   st.group = function(t)
      local id = _alt_ids[t]
      if id == nil then
         next_group = next_group + 1
         id = tostring(next_group)
         _alt_ids[t] = id
      end
      group_tables[id] = t
      return id
   end
   for _, k in ipairs(_order) do
      local e = catalog[k]
      if type(e) ~= 'table' then return nil, 'an entry that is not a table' end
      st.entry[e] = true
   end
   for _, k in ipairs(_order) do
      put(k, st)
      put(catalog[k], st)
   end
   local altcalls = {}
   for i = 1, #_alt_calls, 2 do
      altcalls[i] = esc(_alt_calls[i])
      altcalls[i + 1] = _alt_calls[i + 1]
   end
   -- id, n, then the n members in the group's pairs() order
   local groups = {}
   for id, t in pairs(group_tables) do
      local members = {}
      for uri, v in pairs(t) do
         if type(uri) ~= 'string' or v ~= true then return nil, 'an alternate group the record does not define' end
         members[#members + 1] = esc(uri)
      end
      groups[#groups + 1] = id
      groups[#groups + 1] = #members
      for _, m in ipairs(members) do groups[#groups + 1] = m end
   end
   local calls = {}
   for i = 1, _calls.n do
      calls[2 * i - 1] = _calls.alias[i]
      calls[2 * i] = _calls.flags[i]
   end
   local facts = {}
   for i = 1, _calls.n do
      local a = _calls.alias[i]
      local f = _facts[a]
      if f ~= nil then
         facts[#facts + 1] = a
         if f == false then
            facts[#facts + 1] = 0
         else
            local list = Codec.encode(f)
            facts[#facts + 1] = #list
            for _, tok in ipairs(list) do facts[#facts + 1] = tok end
         end
      end
   end
   return { schema = SCHEMA, vm = _vm, binding = _binding, entries = #_order, s = st.out, names = st.names, calls = calls,
            facts = facts, altcalls = altcalls, groups = groups, loaded = _v785.loaded_list(), bytes = st.bytes }
end

-- ---------------------------------------------------------------------------------------------------------------
-- census (v1124_verify): the replayed catalog against a stock build made in the same session

local function same(a, b, seen, depth, P3)
   if a == b then return true end
   local ta, tb = type(a), type(b)
   if ta ~= tb then return false end
   if is_point3(a, P3) or is_point3(b, P3) then
      return is_point3(a, P3) and is_point3(b, P3) and a.x == b.x and a.y == b.y and a.z == b.z
   end
   if ta ~= 'table' or depth > 12 then return false end
   if seen[a] ~= nil then return seen[a] == b end
   seen[a] = b
   for k, v in pairs(a) do
      if not same(v, b[k], seen, depth + 1, P3) then return false end
   end
   for k in pairs(b) do
      if a[k] == nil then return false end
   end
   return true
end
R._same = same

local function census(catalog)
   local cl = _cl
   local live_alt = {}
   for k in pairs(catalog) do
      local g = cl.get_alternate_uris(k)
      if g then
         local n = 0
         for _ in pairs(g) do n = n + 1 end
         live_alt[k] = n
      end
   end
   local scratch, seen_calls = {}, {}
   _bypass = true
   local ok, err = pcall(cl.load_catalog, scratch, function(alias, result) seen_calls[#seen_calls + 1] = { alias, flags_of(result) } end)
   _bypass = false
   if not ok then return 'census build failed: ' .. tostring(err) end
   local P3 = R._deps.P3
   local n, diff, example = 0, 0, nil
   local seen = {}
   for k, v in pairs(scratch) do
      n = n + 1
      if not same(v, catalog[k], seen, 0, P3) then
         diff = diff + 1
         example = example or k
      end
   end
   local extra = 0
   for k in pairs(catalog) do
      if scratch[k] == nil then extra = extra + 1; example = example or k end
   end
   local order_same = true
   local ka, kb = next(scratch), next(catalog)
   while ka ~= nil or kb ~= nil do
      if ka ~= kb then order_same = false; break end
      ka, kb = next(scratch, ka), next(catalog, kb)
   end
   local calls_same = #seen_calls == _calls.n
   if calls_same then
      for i = 1, _calls.n do
         if seen_calls[i][1] ~= _calls.alias[i] or seen_calls[i][2] ~= _calls.flags[i] then calls_same = false; break end
      end
   end
   local alt_same = true
   for k in pairs(scratch) do
      local g = cl.get_alternate_uris(k)
      local m = nil
      if g then
         m = 0
         for _ in pairs(g) do m = m + 1 end
      end
      if m ~= live_alt[k] then alt_same = false end
   end
   _c.census_same, _c.census_diff = n - diff, diff + extra
   return string.format('entries=%d same=%d diff=%d extra=%d order_same=%s calls=%d calls_same=%s alternates_same=%s example=%s',
                        n, n - diff, diff, extra, tostring(order_same), #seen_calls, tostring(calls_same), tostring(alt_same),
                        tostring(example))
end

-- Called from the mod's entry script, after the catalog service was created.
function R.finish(ctx, catalog)
   if _c.attached ~= 1 then return end
   local ok, err = pcall(function()
      if _discard then
         _discard = false
         pcall(R._deps.write, R.slot_discard_name(), { schema = SCHEMA, binding = 'discarded' })
      end
      if _state == 'record' then
         if type(catalog) ~= 'table' then return end
         local t0 = now()
         local obj, why = capture(catalog)
         if not obj then
            log:always('V1124 the %s catalog was not recorded (%s)', tostring(ctx), tostring(why))
            return
         end
         local name, slot = R.slot_write_name(obj.binding)
         local okw, errw = pcall(function() R._deps.write(name, packed(obj)) end)
         _c.write_us = span(t0)
         if okw then
            _c.written = 1
            pcall(R.slot_written, R._deps, obj.binding, slot)
            log:always('V1124 recorded the %s catalog for the next start: %d entries (%d ms)', tostring(ctx), obj.entries,
                       math.floor(math.max(_c.write_us, 0) / 1000))
         else
            _c.write_err = _c.write_err + 1
            log:always('V1124 the %s catalog could not be written: %s', tostring(ctx), tostring(errw))
         end
      elseif _state == 'replay' and _c.fills > 0 then
         _c.delivered = 1
         log:always('V1124 DELIVERED #1 %s catalog from the record: %d entries filled in %d ms, no entity file read (record read in %d ms)',
                    tostring(ctx), _c.entries, math.floor(math.max(_c.fill_us, 0) / 1000),
                    math.floor((math.max(_c.read_us, 0) + math.max(_c.unpack_us, 0)) / 1000))
         if radiant.util.get_config('v1124_verify', false) == true and type(catalog) == 'table' then
            log:always('V1124CENSUS ctx=%s %s', tostring(ctx), census(catalog))
         end
         -- V-1219: the catalog is filled; only flags (alias lookups) and the facts decoded at attach are read again, so
         -- the record's raw lists go (several MB per VM). The census above still had them.
         if radiant.util.get_config('v1219_fix', true) ~= false and type(_rec) == 'table' then
            local freed = 0
            for _, name in ipairs(LISTS) do
               local l = _rec[name]
               if type(l) == 'table' then freed = freed + len(l) end
               _rec[name] = nil
            end
            _released = true
            -- V-1373: R.alias answers false from here on, so the alias map (one entry per catalog call) goes too
            if radiant.util.get_config('v1373_fix', true) ~= false and type(_rec.flags) == 'table' then
               _rec.flags = nil
               _c.flags_released = 1
            end
            _c.released = freed
            log:always('V1219 DELIVERED #1 the %s catalog record lists released after the build (%d items)', tostring(ctx), freed)
         end
         if not _keep_facts and next(_facts) == nil then
            log:always('V1373 DELIVERED #1 the %s catalog holds no product facts (only the server reads them; %d in an older record left unread), alias map %s',
                       tostring(ctx), _c.facts_skipped, _c.flags_released == 1 and 'released' or 'kept')
         end
      end
   end)
   if not ok then
      _c.faults = _c.faults + 1
      pcall(function() log:always('V1124 finish fault: %s', tostring(err)) end)
   end
end

function R.report(ctx)
   if radiant.util.get_config('v1124_verify', false) ~= true and radiant.util.get_config('v785_digest', false) ~= true then return end
   local parts = {}
   for k, v in pairs(_c) do parts[#parts + 1] = string.format('%s=%s', k, tostring(v)) end
   table.sort(parts)
   log:always('V1124STATE ctx=%s state=%s why=%s binding=%s calls=%d %s', tostring(ctx), _state, tostring(_why or _abort),
              tostring(_binding), _calls.n, table.concat(parts, ' '))
end

return R
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file c6fab528
