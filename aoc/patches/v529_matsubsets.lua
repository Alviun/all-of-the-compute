--[[
   V-529 material subset cache built without the power set (kill switch mods.aoc.v529_fix=false; diagnostic census
   mods.aoc.v529_verify).

   Material's constructor (stonehearth/components/material/material.lua:33-67) caches, per sorted tag list, the
   radiant.util.hash_str of every non-empty subset of the tags (generate_subset_cache :8-30): util.power_set builds
   2^n - 1 index tables (one unpack each), every subset is sorted, concatenated as '+tag+tag...' and hashed in full.
   ACE's CatalogService builds a Material for every catalog entity's tags while the server catalog loads (sampled
   Ottoman load 2026-10-21: 2.7 s of the server's Lua start in material.lua:9/33, 2.0 s of it in util.lua:75),
   on the load's critical path in every session.

   In power_set order every new subset is an existing one plus a larger index, so its sorted string is that
   subset's string plus '+<tag>'. hash_str walks the string in 3-character chunks from the start with integer-exact
   double arithmetic (every intermediate value stays below 2^53), so the hash of the longer string continues from the
   shorter one's state (counter, 0-2 pending characters, length); the last partial chunk uses the same fill
   (len - i + 256) as hash_str. The generator therefore produces the same keys, inserted in the same order (so the
   same pairs order and material_subsets_list) and the same subpart count, from the new characters only.

   The constructor is a replica of :33-67 with that generator, using its own caches: a table is created for a new
   tag set only and never rewritten (as stock). Installed from the catalog_scripts mixinto (see V-785) before the
   catalog's alias loop; pins: the constructor body, util.power_set :60-72, util.hash_str :75-85. MPGate latched:
   the original constructor. Install under pcall; a fault leaves the original in place. V-098 pins the original
   through V529.registry().

   V-1126 (patches/v1126_subsetrecord.lua, server): for a tag list the record holds, the replica takes the subset
   table and count from it instead of running the generator; a computed list is handed to the record.

   V-1220 (gate v1220_fix, default on; kill switch false): a tag list with more than BIG_TAGS tags holds 2^n - 1
   subsets, and mods that add their animals' feed tags to the same fodder push it past a million (measured 2026-11-18
   on Cyber's town, cells_fix_20261118_175011: fodder:ground with 20 tags, 1 048 446 subsets; 1.85 M in all; ACE's
   catalog map _materials_to_matching_uris 1.46 M entries reaching 263 MB in a 82 MB hash). Every reader asks with
   the id of a Material it built (contains_all_parts, the inventory filters' lookups, the desires tracker, the
   catalog map), so such a list keeps, in power set order, its subsets of up to SMALL_K tags and the id of every tag
   list built in the session that is inside it; a tag list built later that is inside it joins it (its subset
   table, every Material list of it, and the catalog map entry with its catalog uris, as the catalog build would have
   added them). Every lookup by a built Material's id answers as stock. The subset count stays 2^n - 1. Big tag lists
   bypass V-1126's record. If the constructor is handed back to stock in multiplayer (v529_mp=false), the big lists
   are completed to their full power set at the latch.
]]

local V529 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v529'))

local MAT_FILES = { 'stonehearth/components/material/material.lua', 'components/material/material.lua' }
local UTIL_FILES = { 'radiant/lib/util.lua' }
V529.PIN_INIT = { 33, 67, 'a7bce071:1445' }
V529.PIN_POWER_SET = { 60, 72, 'f98bd532:595' }
V529.PIN_HASH_STR = { 75, 85, '0fa2c4ec:771' }

local _c = { built = 0, subsets = 0, census_ok = 0, census_bad = 0, fast_us = 0, stock_us = 0, original_calls = 0,
             from_record = 0, big_lists = 0, big_joined = 0, map_uris = 0, big_completed = 0, map_ordered = 0 }
V529.counters = _c
local _registry = nil
local _rec = nil             -- V-1126's record module while it is attached
local _state = 'not_run'

local function body_hash(fn)
   if type(fn) ~= 'function' or type(string.dump) ~= 'function' then return nil end
   local ok, d = pcall(require('lib.body_dump').dump, fn)
   if not ok or type(d) ~= 'string' or #d < 21 then return nil end
   local sizet = d:byte(9)
   if sizet ~= 4 and sizet ~= 8 then return nil end
   local len = 0
   for k = sizet, 1, -1 do len = len * 256 + d:byte(12 + k) end
   local body = d:sub(12 + sizet + len + 1)
   if #body == 0 then return nil end
   local h = 5381
   for k = 1, #body do h = (h * 33 + body:byte(k)) % 4294967296 end
   return string.format('%08x:%d', h, #body)
end
V529.body_hash = body_hash

local function pinned(fn, pin, files)
   if type(fn) ~= 'function' then return false end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   local file_ok = false
   for _, f in ipairs(files) do
      if src:sub(-#f) == f then file_ok = true end
   end
   return file_ok and d.linedefined == pin[1] and d.lastlinedefined == pin[2] and body_hash(fn) == pin[3]
end

-- hash_str (radiant/lib/util.lua:75-85), continued: process `s` after a prefix whose state is (counter, pending, len)
local P1, P2 = 4294967279, 4294967291
local fmod, sbyte = math.fmod, string.byte
local function extend(counter, pending, len, s)
   local text = pending .. s
   local n = #text
   local full = n - n % 3
   for i = 1, full, 3 do
      counter = fmod(counter * 8161, P1) + (sbyte(text, i) * 16776193) + (sbyte(text, i + 1) * 8372226)
         + (sbyte(text, i + 2) * 3932164)
   end
   return counter, text:sub(full + 1), len + #s
end
local function finish(counter, pending)
   local m = #pending
   if m > 0 then
      local fill = m - 1 + 256          -- len - i + 256 with i = len - m + 1, the last chunk's start
      counter = fmod(counter * 8161, P1) + (sbyte(pending, 1) * 16776193)
         + ((m >= 2 and sbyte(pending, 2) or fill) * 8372226) + (fill * 3932164)
   end
   return fmod(counter, P2)
end

-- subsets in power_set order: for each tag i, every existing subset (the empty one first) extended by tag i.
-- Third result: the ids in the order they were first inserted (V-1126 records it; a repeated id is a hash collision).
function V529.fast_subsets(mat_parts)
   local C, Pn, L = { 1 }, { '' }, { 0 }
   local subsets, count = {}, 0
   local order, unique = {}, 0
   for i = 1, #mat_parts do
      local piece = '+' .. mat_parts[i]
      local m = #C
      for j = 1, m do
         local c, p, l = extend(C[j], Pn[j], L[j], piece)
         C[m + j], Pn[m + j], L[m + j] = c, p, l
         local id = finish(c, p)
         if subsets[id] == nil then
            unique = unique + 1
            order[unique] = id
            subsets[id] = true
         end
         count = count + 1
      end
   end
   return subsets, count, order
end

-- V-1220: the subsets of at most k parts, in power_set order (the same extension, states larger than k are not grown)
function V529.bounded_subsets(mat_parts, k)
   local C, Pn, L, Z = { 1 }, { '' }, { 0 }, { 0 }
   local subsets, order, unique = {}, {}, 0
   for i = 1, #mat_parts do
      local piece = '+' .. mat_parts[i]
      local m = #C
      for j = 1, m do
         if Z[j] < k then
            local c, p, l = extend(C[j], Pn[j], L[j], piece)
            local n = #C + 1
            C[n], Pn[n], L[n], Z[n] = c, p, l, Z[j] + 1
            local id = finish(c, p)
            if subsets[id] == nil then
               unique = unique + 1
               order[unique] = id
               subsets[id] = true
            end
         end
      end
   end
   return subsets, order
end

V529.BIG_TAGS = 12
V529.SMALL_K = 4

local function tag_counts(parts)
   local c = { n = #parts, t = {} }
   for i = 1, #parts do c.t[parts[i]] = (c.t[parts[i]] or 0) + 1 end
   return c
end

-- every tag of `inner` (with its count) is in `outer`
local function inside(outer, inner)
   if inner.n > outer.n then return false end
   for tag, n in pairs(inner.t) do
      if (outer.t[tag] or 0) < n then return false end
   end
   return true
end

-- the stock generator (material.lua:8-30), for the census only
function V529.stock_subsets(mat_parts)
   local material_subsets, num_subparts = {}, 0
   local array_indices = {}
   for i = 1, #mat_parts do
      table.insert(array_indices, i)
   end
   local all_sets = radiant.util.power_set(array_indices)
   for _, set in pairs(all_sets) do
      local concat = ''
      table.sort(set)
      for _, index in pairs(set) do
         concat = concat .. '+' .. mat_parts[index]
      end
      material_subsets[radiant.util.hash_str(concat)] = true
      num_subparts = num_subparts + 1
   end
   return material_subsets, num_subparts
end

local function same_order(a, b)
   local ka, kb = radiant.keys(a), radiant.keys(b)
   if #ka ~= #kb then return false end
   for i = 1, #ka do
      if ka[i] ~= kb[i] then return false end
   end
   return true
end

local HC = nil
local function now()
   return HC and HC.now_us() or nil
end

-- `rec` (V-1126, may be nil): lookup(tags) gives a recorded subset table and count, note(tags, count, order) takes
-- a computed one
local _big = nil        -- V-1220 state of the installed replica (tests and the multiplayer completion)
local _pending = {}     -- V-1220: { big hash, id } catalog map joins waiting for the catalog service

-- V-1220: the alias loop's roots for `cat` in callback order (V-1124's record of this very catalog table), or nil
local function callback_roots(cat)
   local ok, o = pcall(function()
      local m = require 'patches.v1124_catalogrecord'   -- not a tail call: env.lua resolves the requiring module from this frame
      local order = m.order(cat)
      return order
   end)
   return ok and type(o) == 'table' and type(o.roots) == 'table' and o.roots or nil
end

-- V-1220: the catalog entries whose Material is `bh` add their uris to map[id], as ACE's build adds them. With the
-- callback order the entry is built afresh: every root whose Material holds `id`, its iconic uri then its alias
-- (catalog_service.lua:28-41), which is the entry a build whose big list held `id` from the start makes, keys and
-- pairs order (V-098 certifies the map against exactly that). Appending in pairs(cat) order after the uris already
-- there gave another order. Without the order (V-1124 off or aborted), or on V-098's proxy (it builds the entry in
-- that order itself), the uris are added to the entry.
local function map_join(bh, id)
   local sh = rawget(_G, 'stonehearth')
   local svc = sh and rawget(sh, 'catalog')
   local map = svc and rawget(svc, '_materials_to_matching_uris')
   local cat, mats = svc and rawget(svc, '_catalog'), svc and rawget(svc, '_materials')
   if type(map) ~= 'table' or type(cat) ~= 'table' or type(mats) ~= 'table' then return false end
   local roots = getmetatable(map) == nil and callback_roots(cat) or nil
   if roots then
      local fresh, n = {}, 0
      for _, alias in ipairs(roots) do
         local data = rawget(cat, alias)
         local ms = type(data) == 'table' and data.materials
         local m = ms ~= nil and rawget(mats, ms)
         local subs = type(m) == 'table' and rawget(m, 'material_subsets')
         if type(subs) == 'table' and subs[id] ~= nil then
            if data.iconic_uri then fresh[data.iconic_uri] = true end
            fresh[alias] = true
            n = n + 1
         end
      end
      if n > 0 then
         -- a uri the entry holds from elsewhere stays (after the ordered ones)
         local old = map[id]
         if type(old) == 'table' then
            for k, v in pairs(old) do
               if fresh[k] == nil then fresh[k] = v end
            end
         end
         map[id] = fresh
         _c.map_uris = _c.map_uris + n
         _c.map_ordered = _c.map_ordered + 1
         return true
      end
   end
   local entry = nil
   for alias, data in pairs(cat) do
      local ms = type(data) == 'table' and data.materials
      local m = ms ~= nil and rawget(mats, ms)
      if type(m) == 'table' and rawget(m, '_hash') == bh then
         if entry == nil then
            entry = map[id]
            if entry == nil then
               entry = {}
               map[id] = entry
            end
         end
         if data.iconic_uri then entry[data.iconic_uri] = true end
         entry[alias] = true
         _c.map_uris = _c.map_uris + 1
      end
   end
   return true
end

local function make_init(orig, verify, latched, rec, bounded)
   local SUBSETS_CACHE, NUM_SUBPARTS, LIST_CACHE = {}, {}, {}
   local KNOWN, BIG = {}, {}      -- V-1220: hash -> tag counts of every tag list built; hash -> big tag list state
   _big = { known = KNOWN, big = BIG, cache = SUBSETS_CACHE, lists = LIST_CACHE }
   -- V-1220: `id` (a tag list inside big list `bh`) joins it. Every Material of hash bh shares LIST_CACHE[bh] (V-1100),
   -- so the id goes into that one list once, also while no Material of the hash is alive.
   local function join(bh, b, id)
      b.subsets[id] = true
      local l = LIST_CACHE[bh]
      if l then l[#l + 1] = id end
      _c.big_joined = _c.big_joined + 1
      if not map_join(bh, id) then _pending[#_pending + 1] = { bh, id } end
   end
   -- replica of material.lua:33-67; only generate_subset_cache differs
   return function(self, material_string, ...)
      if latched() then
         _c.original_calls = _c.original_calls + 1
         return orig(self, material_string, ...)
      end
      self._hash = 0
      self._num_subparts = 0
      self.material_subsets = {}
      self.material_subsets_list = {}
      self._material_string = material_string or ''

      if self._material_string == '' then
         return
      end

      local mat_parts = {}
      if radiant.util.is_string(material_string) then
         material_string = radiant.util.split_string(material_string)
      end
      for _, tag in ipairs(material_string) do
         table.insert(mat_parts, tag)
      end

      table.sort(mat_parts)

      local concat = ''
      for _, s in ipairs(mat_parts) do
         concat = concat .. '+' .. s
      end
      self._hash = radiant.util.hash_str(concat)

      if not SUBSETS_CACHE[self._hash] then
         local t0 = now()
         local subsets, count = nil, nil
         local counts = tag_counts(mat_parts)
         local big = bounded and #mat_parts > V529.BIG_TAGS
         if big then
            -- V-1220: small subsets, then every tag list built so far that is inside this one
            subsets = V529.bounded_subsets(mat_parts, V529.SMALL_K)
            for h, kc in pairs(KNOWN) do
               if kc.n > V529.SMALL_K and subsets[h] == nil and inside(counts, kc) then subsets[h] = true end
            end
            -- the whole list is one of its subsets (stock's last one)
            if subsets[self._hash] == nil then subsets[self._hash] = true end
            count = 2 ^ #mat_parts - 1
            local parts = {}
            for i = 1, #mat_parts do parts[i] = mat_parts[i] end
            BIG[self._hash] = { parts = parts, counts = counts, subsets = subsets }
            _c.big_lists = _c.big_lists + 1
         elseif rec then
            subsets, count = rec.lookup(concat)
         end
         if big then
            -- the stock power set is not built for comparison
         elseif subsets ~= nil then
            _c.from_record = _c.from_record + 1
         else
            local order
            subsets, count, order = V529.fast_subsets(mat_parts)
            if rec then rec.note(concat, count, order) end
         end
         local t1 = now()
         if t0 and t1 then _c.fast_us = _c.fast_us + (t1 - t0) end
         if verify and not big then
            local ok, ref, rcount = pcall(V529.stock_subsets, mat_parts)
            local t2 = now()
            if t1 and t2 then _c.stock_us = _c.stock_us + (t2 - t1) end
            if ok and rcount == count and same_order(ref, subsets) then _c.census_ok = _c.census_ok + 1
            else
               _c.census_bad = _c.census_bad + 1
               if _c.census_bad <= 5 then log:always('V529CENSUS mismatch tags=%s', concat) end
            end
         end
         NUM_SUBPARTS[self._hash] = count
         SUBSETS_CACHE[self._hash] = subsets
         _c.built = _c.built + 1
         _c.subsets = _c.subsets + count
         if bounded then
            KNOWN[self._hash] = counts
            -- V-1220: a tag list larger than SMALL_K joins every big list it is inside
            if #mat_parts > V529.SMALL_K then
               for bh, b in pairs(BIG) do
                  if bh ~= self._hash and b.subsets[self._hash] == nil and inside(b.counts, counts) then join(bh, b, self._hash) end
               end
            end
         end
      end

      self.material_subsets = SUBSETS_CACHE[self._hash]
      -- V-1100: one ordered list per hash, beside the shared map it was taken from (readers only read it)
      local list = LIST_CACHE[self._hash]
      if not list then
         list = radiant.keys(self.material_subsets)  -- In filter functions, we iterate over these, so also make an array for faster access.
         LIST_CACHE[self._hash] = list
      end
      self.material_subsets_list = list
      self._num_subparts = NUM_SUBPARTS[self._hash]
   end
end

-- V-1220: waiting catalog map joins, once the catalog service is reachable
local function flush_pending()
   if #_pending == 0 then return end
   local left = {}
   for _, j in ipairs(_pending) do
      if not map_join(j[1], j[2]) then left[#left + 1] = j end
   end
   _pending = left
end

-- V-1220: every big list completed to its full power set (the constructor went back to stock in multiplayer)
local function complete_big()
   if not _big then return end
   for bh, b in pairs(_big.big) do
      local full = select(3, V529.fast_subsets(b.parts))
      for _, id in ipairs(full) do
         if b.subsets[id] == nil then
            b.subsets[id] = true
            -- the shared list of the hash, once (V-1100); Materials built by stock in multiplayer have their own full list
            local l = _big.lists[bh]
            if l then l[#l + 1] = id end
            map_join(bh, id)
            _c.big_completed = _c.big_completed + 1
         end
      end
   end
end
V529._complete_big = complete_big
function V529.big_state()
   return _big
end

local function latched_fn()
   local ok, MPG = pcall(function()
      local m = require 'lib.mp_gate'   -- not a tail call: env.lua resolves the requiring module from this frame
      return m
   end)
   if ok and type(MPG) == 'table' and type(MPG.latched_for) == 'function' then
      return function()
         local okl, v = pcall(MPG.latched_for, 'v529_fix')
         return not okl or v == true
      end
   end
   return function() return true end
end

local function _install()
   -- AOC's master switch; this module installs from the catalog build, outside aoc_server's install lists
   if radiant.util.get_config('patches_enabled', true) == false then
      _state = 'patches_disabled'
      log:always('PATCH v529_fix SKIPPED (mods.aoc.patches_enabled=false)')
      return
   end
   local verify = radiant.util.get_config('v529_verify', false) == true
   if radiant.util.get_config('v529_fix', true) == false and not verify then
      _state = 'kill_switch'
      log:always('PATCH v529_fix SKIPPED (kill switch mods.aoc.v529_fix=false)')
      return
   end
   local M = radiant.mods.require('stonehearth.components.material.material')
   if type(M) ~= 'table' then
      _state = 'no_class'
      log:always('PATCH v529_fix SKIPPED (Material class missing)')
      return
   end
   if _registry ~= nil or rawget(M, '__v529_registry') ~= nil then
      _state = 'second_instance'   -- the instance that replaced the constructor owns it
      return
   end
   local slot = rawget(M, '__user_init') ~= nil and '__user_init' or '__init'
   local orig = rawget(M, slot)
   if not pinned(orig, V529.PIN_INIT, MAT_FILES) or not pinned(radiant.util.power_set, V529.PIN_POWER_SET, UTIL_FILES)
      or not pinned(radiant.util.hash_str, V529.PIN_HASH_STR, UTIL_FILES) then
      _state = 'pin_mismatch'
      log:always('PATCH v529_fix SKIPPED (Material constructor / util.power_set / util.hash_str drifted)')
      return
   end
   if verify then
      pcall(function()
         local m = require 'lib.host_clock'   -- not a tail call (see above)
         if m.certify() then HC = m end
      end)
   end
   -- V-1126: on the server the subset ids of a tag list come from a record when it holds them
   local rec = nil
   if radiant.is_server then
      pcall(function()
         local m = require 'patches.v1126_subsetrecord'   -- not a tail call (see above)
         if m.attach(V529.PIN_INIT[3] .. '|' .. V529.PIN_POWER_SET[3] .. '|' .. V529.PIN_HASH_STR[3]) then rec = m end
      end)
   end
   _rec = rec
   local bounded = radiant.util.get_config('v1220_fix', true) ~= false
   local latched = latched_fn()
   local fn = make_init(orig, verify, latched, rec, bounded)
   _registry = { replica = fn, original = orig, slot = slot, mod = V529 }
   rawset(M, slot, fn)
   rawset(M, '__v529_registry', _registry)
   _state = verify and 'census_armed' or 'fix_armed'
   log:always('PATCH v529_fix INSTALLED (material subsets extend their parent subset hash instead of rebuilding the power set)')
   if bounded then
      log:always('PATCH v1220_fix INSTALLED (tag lists with more than %d tags keep the subsets a built Material can ask for)', V529.BIG_TAGS)
      -- the constructor hands new Materials to stock when multiplayer latches for v529_fix: the big lists become full
      pcall(function()
         local MPG = require 'lib.mp_gate'   -- not a tail call (see above)
         MPG.subscribe('v1220_fix', function()
            if latched() then pcall(complete_big) end
         end)
      end)
   else
      log:always('PATCH v1220_fix SKIPPED (kill switch mods.aoc.v1220_fix=false)')
   end
end

-- Required from inside ACE's load_catalog (catalog_scripts mixinto) in every session: nothing may escape.
function V529.install()
   local ok, err = pcall(_install)
   if not ok then
      _state = 'fault'
      pcall(function()
         local M = radiant.mods.require('stonehearth.components.material.material')
         if _registry and type(M) == 'table' then
            if rawget(M, _registry.slot) == _registry.replica then rawset(M, _registry.slot, _registry.original) end
            if rawget(M, '__v529_registry') == _registry then rawset(M, '__v529_registry', nil) end
         end
         _registry = nil
      end)
      pcall(function() log:always('PATCH v529_fix SKIPPED (fault: %s)', tostring(err)) end)
   end
end

-- { replica, original, slot, mod } while installed (V-098 pins the original through this), else nil
function V529.registry()
   return _registry
end

function V529.report(ctx)
   local M = radiant.mods.require('stonehearth.components.material.material')
   local reg = type(M) == 'table' and rawget(M, '__v529_registry')
   if type(reg) == 'table' and reg.mod ~= V529 and type(reg.mod) == 'table' then return reg.mod.report(ctx) end
   -- V-1126: the tag lists computed in this session are written, the record is released
   pcall(function()
      if _rec then _rec.finish(ctx) end
   end)
   -- V-1220: joins made during the catalog build reach the catalog map now
   pcall(flush_pending)
   if _c.big_lists > 0 and _c.big_delivered == nil then
      _c.big_delivered = 1
      pcall(function()
         log:always('V1220 DELIVERED #1 %s: %d tag lists with more than %d tags keep %d of their subsets instead of the full power set (%d joins)',
                    tostring(ctx), _c.big_lists, V529.BIG_TAGS, _big and (function()
                       local n = 0
                       for _, b in pairs(_big.big) do for _ in pairs(b.subsets) do n = n + 1 end end
                       return n
                    end)() or 0, _c.big_joined)
      end)
   end
   if radiant.util.get_config('v529_verify', false) ~= true then
      if _state == 'fix_armed' and _c.built > 0 then
         if _c.from_record > 0 then
            log:always('V529 DELIVERED #1 %s: %d material tag sets, %d subsets (%d sets from the record, the rest built by extension)',
                       tostring(ctx), _c.built, _c.subsets, _c.from_record)
         else
            log:always('V529 DELIVERED #1 %s: %d material tag sets, %d subsets built by extension', tostring(ctx), _c.built, _c.subsets)
         end
      end
      return
   end
   log:always('V529CENSUS ctx=%s state=%s built=%d subsets=%d census_ok=%d census_bad=%d fast_us=%d stock_us=%d original_calls=%d from_record=%d',
              tostring(ctx), _state, _c.built, _c.subsets, _c.census_ok, _c.census_bad, _c.fast_us, _c.stock_us, _c.original_calls,
              _c.from_record)
end

V529.install()
return V529
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 8eb115e7
