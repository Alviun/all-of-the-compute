--[[
   V-1125 the recipe files and the game master's node files of a load come from a record bound to the mods' content
   (kill switch mods.aoc.v1125_fix=false; census mods.aoc.v1125_verify; server only, single player).

   Two stock places read one JSON file per item in every server session and keep nothing but a private deep copy:
     - AceJobInfoController:_build_craftable_recipe_list (stonehearth_ace/monkey_patches/ace_job_info_controller.lua
       :273-304): the recipe index of the job (:276, deep copy of its craftable_recipes) and every recipe file
       (:292-298, deep copy), for every job of the player, also in the title screen's session;
     - Node:load_json (stonehearth_ace/services/server/game_master/controllers/node.lua:372-379), mixed into
       Encounter, Arc, Campaign and GameMaster: the node's file, deep-copied into _sv._info, for every node of the
       save.
   Each read of a file the session has not seen costs the native path check (V-1124's note): sampled on New Sumter
   2026-11-13 after V-1124, 1.7 s for the recipes in the title session and again in the load, 0.9 s for the nodes
   in the load, 80-85 % of it ZwQueryAttributesFile.

   The record keeps each file's tree as lib/tree_codec's flat list, written from the table the stock read
   returned; on disk the lists of an epoch are one list (uri, n, the n tokens, ...) in a lib/scalar_pack object,
   read back per epoch when it is first asked for. Its decode builds the tree by the same insertions
   radiant.deep_copy makes (pinned,
   radiant/lib/util.lua:693-705), so the decoded tree IS the deep copy stock would have made, entry order
   included; an entry is stored only after that was checked for it against a real deep copy. With an entry:
     - inside the pinned builder, radiant.resources.load_json is a router that answers the builder's own two
       calls with a decoded tree, and radiant.deep_copy returns such a tree (or a table inside it) as it is when
       the builder asks, instead of copying the copy;
     - the node loader sets _sv._info to a decoded tree.
   Nothing enters ACE's or the engine's JSON cache, so every other reader of the same file gets the engine's own
   table as before.

   Binding: V-1124's (the ordered mod list with every mod's content hash and type). A file's content also depends
   on the manifests applied on top of the mods (a biome's applied_manifests, world_generation_service.lua:91-97),
   so entries are kept per epoch: the list of files this VM has passed to _radiant.res.apply_manifest so far,
   tracked from the catalog build on (before the first one). The record is used and written only until
   radiant:game_loaded or radiant:new_game: the window in which nothing but this VM's own start-up applies
   manifests. A manifest applied by the client VM inside that window is not seen from here; today's two (ACE's
   mountain-folk UI at server_ready, AOC's own drone alias) touch neither recipes nor nodes.

   New entries are written when the window closes. The title session never closes it (a load starts another VM)
   and runs no game loop, so no timer fires there: its entries (the recipe lists of the player the title screen
   adds) are written when PlayerService:add_player returns, through a pass-through instance wrapper.

   Refused (stock): multiplayer, a drifted body, a slot another owner holds, no binding, an unreadable record.
]]

local P = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1125'))
local Codec = require 'lib.tree_codec'
local Pack = require 'lib.scalar_pack'

local SCHEMA = 2
local OBJECT = 'v1125_json_server'
P.MAX_TOKENS = 20000        -- a larger tree is left to the engine
P.PIN_DEEP_COPY = { { 'radiant/lib/util.lua' }, 693, 705, 'a0e4c686:441' }
P.PIN_BUILD = { { 'stonehearth_ace/monkey_patches/ace_job_info_controller.lua' }, 273, 304, '0236a2fd:1769' }
P.PIN_NODE_LOAD = { { 'stonehearth_ace/services/server/game_master/controllers/node.lua' }, 372, 379, '07385179:367' }
-- V-1130 (kill switch mods.aoc.v1130_fix=false): NodeList:_create_node (stock, :103-137) reads a node's file for its
-- `type` field (:111-124) before it creates the node, whose own load then comes from the record. With that read
-- answered from the record too, a node file is not read from disk at all in a load.
P.PIN_LIST = { { 'stonehearth/services/server/game_master/controllers/node_list.lua' }, 103, 137, '01288882:1462' }
P.NODE_LIST = 'stonehearth.services.server.game_master.controllers.node_list'
P.JIC = 'stonehearth.services.server.job.job_info_controller'
P.NODE = 'stonehearth.services.server.game_master.controllers.node'
P.NODE_USERS = { 'stonehearth.services.server.game_master.controllers.encounter',
                 'stonehearth.services.server.game_master.controllers.arc',
                 'stonehearth.services.server.game_master.controllers.campaign',
                 'stonehearth.services.server.game_master.controllers.game_master' }

local _c = { installed = 0, recipe_hits = 0, node_hits = 0, misses = 0, recorded = 0, refused_order = 0, refused_shape = 0,
             faults = 0, written = 0, write_err = 0, read_us = -1, unpack_us = -1, write_us = -1, scopes = 0, node_slots = 0,
             applies = 0, stored = 0, census_ok = 0, census_bad = 0, list_hits = 0, list_slot = 0 }
P.counters = _c

local _state, _why = 'idle', nil
local _tracking = false       -- apply_manifest is wrapped: the epoch is known
local _epoch = ''
local _open = false           -- the window in which the record is used and written
local _binding = nil
local _reader = nil           -- the stored record's lists (lib/scalar_pack)
local _order = {}             -- the stored record's epochs, in its order
local _slot = {}              -- epoch -> the name of its list in the stored record
local _lists = {}             -- epoch -> its list once read back or written: uri, n, n tokens of lib/tree_codec, ...
local _index = {}             -- epoch -> uri -> { list, first, last }: where the file's tokens are
local _new, _new_n = {}, 0    -- epoch -> uri -> { flat, 1, #flat } (found in this session)
local _fresh = setmetatable({}, { __mode = 'k' })   -- tables of trees decoded for the builder
local _ace_load, _deep_copy, _build = nil, nil, nil
local _create = nil           -- the pinned NodeList._create_node while V-1130 holds its slot
local _router, _copy = nil, nil
local _verify = false
local _delivered = false      -- this session's receipt was written
local _latched = function() return true end
local HC = nil

local function now() return HC and HC.now_us() or nil end
local function span(t0) local t1 = now(); return (t0 and t1) and (t1 - t0) or -1 end

-- The catalog build's seam (V-785's install): before any service applies a manifest.
function P.early()
   if _tracking or not radiant.is_server then return end
   pcall(function()
      local res = _radiant.res
      local orig = res.apply_manifest
      if type(orig) ~= 'function' then return end
      res.apply_manifest = function(file, ...)
         _epoch = _epoch .. '|' .. tostring(file)
         _c.applies = _c.applies + 1
         return orig(file, ...)
      end
      _tracking = true
   end)
end

local function add_us(key, t0)
   local d = span(t0)
   if d >= 0 then _c[key] = math.max(_c[key], 0) + d end
end

-- The epoch's stored list, read back from the pack the first time it is asked for.
local function list_of(epoch)
   local list = _lists[epoch]
   if list == nil then
      list = {}
      local name = _slot[epoch]
      if name ~= nil and _reader ~= nil then
         local t0 = now()
         -- V-1390: read in place (a lib/scalar_pack view), not as a list of every token of the epoch
         local ok, got = pcall(_reader.view, name)
         if ok then list = got else _c.faults = _c.faults + 1 end
         add_us('unpack_us', t0)
      end
      _lists[epoch] = list
   end
   return list
end

local function index_of(epoch)
   local m = _index[epoch]
   if m == nil then
      m = {}
      local list = list_of(epoch)
      local at, total = 1, rawget(list, 'n') or #list
      while at < total do
         local uri, count = list[at], list[at + 1]
         if type(uri) ~= 'string' or type(count) ~= 'number' or count < 1 or at + 1 + count > total then break end
         m[uri] = { list, at + 2, at + 1 + count }
         at = at + 2 + count
      end
      _index[epoch] = m
   end
   return m
end

-- Where the file's tokens are ({ list, first, last }), or nil.
local function lookup(uri)
   if not _open then return nil end
   local e = index_of(_epoch)[uri]
   if e == nil then
      local fresh = _new[_epoch]
      e = fresh and fresh[uri]
   end
   return e
end

local function mark(t) _fresh[t] = true end

-- A file the stock read just returned: stored when its decoded list is the deep copy stock makes of it.
local function offer(uri, tree, copy)
   if not _open or type(uri) ~= 'string' or type(tree) ~= 'table' then return end
   if index_of(_epoch)[uri] ~= nil or (_new[_epoch] and _new[_epoch][uri] ~= nil) then return end
   local ok, flat = pcall(Codec.encode, tree)
   if not ok or #flat > P.MAX_TOKENS then
      _c.refused_shape = _c.refused_shape + 1
      return
   end
   local okd, back = pcall(Codec.decode, flat)
   if not okd or not Codec.same(back, copy or _deep_copy(tree)) then
      _c.refused_order = _c.refused_order + 1
      return
   end
   local m = _new[_epoch]
   if m == nil then m = {}; _new[_epoch] = m end
   m[uri] = { flat, 1, #flat }
   _new_n = _new_n + 1
   _c.recorded = _c.recorded + 1
end

local function census(uri, decoded)
   -- the engine's own table, deep-copied as stock would
   local ok, ref = pcall(function() return _deep_copy(_ace_load(uri, true, false)) end)
   if ok and Codec.same(decoded, ref) then _c.census_ok = _c.census_ok + 1 else
      _c.census_bad = _c.census_bad + 1
      if _c.census_bad <= 5 then log:always('V1125CENSUS mismatch %s', tostring(uri)) end
   end
end

local function make_router()
   local getinfo = debug.getinfo
   _router = function(uri, enable_caching, report, replace, ...)
      -- level 1 is this function, 2 its caller: only the pinned builder's own two reads (:276, :292) and the pinned
      -- node list's read of a node file (node_list.lua:111)
      if _open and select('#', ...) == 0 and replace == nil and (enable_caching == nil or enable_caching == true)
         and type(uri) == 'string' then
         local info = getinfo(2, 'f')
         local caller = info and info.func
         local list = _create ~= nil and caller == _create
         if caller ~= nil and (caller == _build or list) then
            local e = lookup(uri)
            if e ~= nil then
               -- only the builder's trees are marked: it is the one that asks radiant.deep_copy for a copy
               local ok, tree = pcall(Codec.decode, e[1], (not list) and mark or nil, e[2], e[3])
               if ok and type(tree) == 'table' then
                  if list then
                     _c.node_hits = _c.node_hits + 1
                     _c.list_hits = _c.list_hits + 1
                  else
                     _c.recipe_hits = _c.recipe_hits + 1
                  end
                  if _verify then census(uri, Codec.decode(e[1], nil, e[2], e[3])) end
                  return tree
               end
               _c.faults = _c.faults + 1
            end
            _c.misses = _c.misses + 1
            local tree = _ace_load(uri, enable_caching, report, replace)
            pcall(offer, uri, tree, nil)
            return tree
         end
      end
      return _ace_load(uri, enable_caching, report, replace, ...)
   end
   _copy = function(t)
      -- a tree decoded for the builder already is the copy the builder asks for (:276, :298)
      if _fresh[t] then
         local info = getinfo(2, 'f')
         if info and info.func == _build then
            _fresh[t] = nil
            return t
         end
      end
      return _deep_copy(t)
   end
end

-- Runs the recipe list builder chain with the two slots swapped; owner-exact on the way out.
local function scoped(fn, self, ...)
   local res = radiant.resources
   if _state ~= 'on' or not _open or _latched() or rawget(res, 'load_json') ~= _ace_load or radiant.deep_copy ~= _deep_copy then
      return fn(self, ...)
   end
   _c.scopes = _c.scopes + 1
   res.load_json = _router
   radiant.deep_copy = _copy
   local ok, r = pcall(fn, self, ...)
   if rawget(res, 'load_json') == _router then res.load_json = _ace_load end
   if radiant.deep_copy == _copy then radiant.deep_copy = _deep_copy end
   -- the marks only mean something to the builder that just returned
   _fresh = setmetatable({}, { __mode = 'k' })
   if not ok then error(r, 0) end
   return r
end

local function node_load(orig)
   return function(self)
      local path = self._sv and self._sv.json_path
      if _state ~= 'on' or not _open or type(path) ~= 'string' or _latched() then return orig(self) end
      local e = lookup(path)
      if e ~= nil then
         local ok, tree = pcall(Codec.decode, e[1], nil, e[2], e[3])
         if ok and type(tree) == 'table' then
            -- node.lua:376-377: the cached file's deep copy
            self._sv._info = tree
            _c.node_hits = _c.node_hits + 1
            if _verify then census(path, Codec.decode(e[1], nil, e[2], e[3])) end
            return
         end
         _c.faults = _c.faults + 1
      end
      _c.misses = _c.misses + 1
      orig(self)
      pcall(function()
         local info = self._sv._info
         if type(info) ~= 'table' then return end
         -- the table stock just copied: ACE's cache holds it
         offer(path, _ace_load(path, true, false), info)
      end)
   end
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

-- V-1366 (kill switch mods.aoc.v1366_fix=false, shared with V-1124's two slots): two records, as for the catalog.
-- A player who switched mod lists and back found the other list's record in the one slot and read every recipe and
-- node file from disk again (Cyber's town after the test list, 2026-11-25: 2 408 files at the title, 4 260 in the
-- load). A small index names the binding each slot holds and the slot written last; a session reads only the slot
-- its binding is listed in (neither: nothing is read) and writes the slot of the same binding, else the one written
-- earlier; without an index slot a is read and written as before. The index is a hint: the record's own binding is
-- still checked.
P.SLOT_INDEX, P.SLOT_B = 'v1125_slots_server', 'v1125_json_server_b'
local _slots = { on = false, index = nil, read = OBJECT, write = OBJECT, slot = nil, delivered = 0 }
P._slots = _slots

function P.slot_choose(binding)
   _slots.index, _slots.read, _slots.write, _slots.slot = nil, OBJECT, OBJECT, nil
   local on = radiant.util.get_config('v1366_fix', true)
   _slots.on = on ~= false
   if not _slots.on then return end
   _slots.slot = 'a'
   local idx = read_record(P.SLOT_INDEX)
   if type(idx) ~= 'table' or (idx.last ~= 'a' and idx.last ~= 'b') then return end
   _slots.index = idx
   if idx.a == binding then return end
   if idx.b == binding then
      _slots.read, _slots.write, _slots.slot = P.SLOT_B, P.SLOT_B, 'b'
      return
   end
   _slots.read = nil
   if idx.last == 'a' then _slots.write, _slots.slot = P.SLOT_B, 'b' end
end

-- the stored record of this binding was found in the slot not written last
function P.slot_used()
   local idx = _slots.index
   if _slots.delivered == 0 and idx and _slots.slot and _slots.slot ~= idx.last then
      _slots.delivered = 1
      log:always('V1366 DELIVERED #1 recipe and game master record from the earlier of two records: this mod list was used before the last one')
   end
end

function P.slot_write(obj)
   write_record(_slots.write, obj)
   if _slots.slot == nil then return end
   pcall(function()
      local idx = _slots.index or {}
      local new = { a = idx.a, b = idx.b, last = _slots.slot }
      new[_slots.slot] = obj.binding
      write_record(P.SLOT_INDEX, new)
      _slots.index = new
   end)
end

-- New entries into the record; called when the window closes, and when a player was added (the title session).
function P.flush(why)
   if _state ~= 'on' or _new_n == 0 then return end
   local t0 = now()
   local ok, err = pcall(function()
      -- every epoch of the stored record with this session's files added, then the epochs that are new
      local order, merged = {}, {}
      for _, ep in ipairs(_order) do
         local list, copy = list_of(ep), {}
         local w = rawget(list, 'window')
         if w then
            -- a view: a block at a time through its window (V-1390)
            local k, n = 1, rawget(list, 'n')
            while k <= n do
               local buf, lo, hi = w(k)
               for j = k, hi do copy[j] = buf[j - lo + 1] end
               k = hi + 1
            end
         else
            for k = 1, #list do copy[k] = list[k] end
         end
         order[#order + 1] = ep
         merged[ep] = copy
      end
      local files = _c.stored
      for ep, m in pairs(_new) do
         local list = merged[ep]
         if list == nil then
            list = {}
            order[#order + 1] = ep
            merged[ep] = list
         end
         for uri, e in pairs(m) do
            local flat, at = e[1], #list
            list[at + 1] = uri
            list[at + 2] = #flat
            for k = 1, #flat do list[at + 2 + k] = flat[k] end
            files = files + 1
         end
      end
      local lists, slot = { epochs = order }, {}
      for i, ep in ipairs(order) do
         lists['e' .. i] = merged[ep]
         slot[ep] = 'e' .. i
      end
      P.slot_write({ schema = SCHEMA, binding = _binding, files = files, pack = Pack.pack(lists) })
      -- the written lists are the record now
      _order, _slot, _lists, _index, _reader = order, slot, merged, {}, nil
      _c.stored = files
   end)
   _c.write_us = span(t0)
   if ok then
      _c.written = _c.written + 1
      log:always('V1125 recorded %d recipe and game master files for the next start (%s, %d ms)', _new_n, tostring(why),
                 math.floor(math.max(_c.write_us, 0) / 1000))
      _new, _new_n = {}, 0
   else
      _c.write_err = _c.write_err + 1
      log:always('V1125 the record could not be written: %s', tostring(err))
   end
end

-- The session's receipt (once) and, under the census gate, the counters as they stand.
local function receipt(why)
   if _state == 'on' and not _delivered and (_c.recipe_hits + _c.node_hits) > 0 then
      _delivered = true
      log:always('V1125 DELIVERED #1 %d recipe files and %d game master files from the record, %d read from disk (%s)',
                 _c.recipe_hits, _c.node_hits, _c.misses, tostring(why))
   end
   if _verify then
      local parts = {}
      for k, v in pairs(_c) do parts[#parts + 1] = string.format('%s=%s', k, tostring(v)) end
      table.sort(parts)
      log:always('V1125CENSUS state=%s why=%s epoch=[%s] %s', _state, tostring(why), _epoch, table.concat(parts, ' '))
   end
end

-- After the last write nothing reads the record in this VM again (every reader checks _open): its packed reader, the
-- decoded lists, the index and anything a failed write left are released (G-1332). The title's add_player write is not
-- a close and keeps them.
local function release()
   _reader, _order, _slot, _lists, _index, _new, _new_n = nil, {}, {}, {}, {}, {}, 0
   _c.released = (_c.released or 0) + 1
end
P._release = release

-- V-1569's encounter guard (K1): true when the pack, open for this epoch, holds the node file. Only a file a stock read
-- returned as a table is ever stored, and Node:load_json is served from that same entry, so the guard needs no read of
-- its own; anything else (not on, closed, multiplayer, not held) answers false and the guard reads as before.
function P.has_node(uri)
   return _state == 'on' and _open and type(uri) == 'string' and not _latched() and lookup(uri) ~= nil
end
-- tests: what the record still holds (a reader, decoded lists, index epochs, unwritten files)
function P.held()
   local nl, ni = 0, 0
   for _ in pairs(_lists) do nl = nl + 1 end
   for _ in pairs(_index) do ni = ni + 1 end
   return _reader ~= nil, nl, ni, _new_n
end

local function close(why)
   if not _open then return end
   pcall(P.flush, why)
   _open = false
   -- a session that already wrote its receipt at the title (a new game) reports the final count again
   _delivered = false
   receipt(why)
   release()
end
P._close = close

local function pinned(fn, pin, body_hash)
   if type(fn) ~= 'function' then return false end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   local file_ok = false
   for _, f in ipairs(pin[1]) do
      if src:sub(-#f) == f then file_ok = true end
   end
   return file_ok and d.linedefined == pin[2] and d.lastlinedefined == pin[3] and body_hash(fn) == pin[4]
end

local function _install()
   _verify = radiant.util.get_config('v1125_verify', false) == true
   if radiant.util.get_config('v1125_fix', true) == false and not _verify then
      _state, _why = 'off', 'kill switch'
      log:always('PATCH v1125_fix SKIPPED (kill switch mods.aoc.v1125_fix=false)')
      return
   end
   local MPG = require 'lib.mp_gate'   -- not a tail call: env.lua resolves the requiring module from this frame
   _latched = function()
      local ok, v = pcall(MPG.latched)
      return not ok or v == true
   end
   if _latched() then
      _state, _why = 'off', 'multiplayer'
      log:always('PATCH v1125_fix SKIPPED (multiplayer session: stock reads)')
      return
   end
   if not _tracking then
      _state, _why = 'off', 'no epoch'
      log:always('PATCH v1125_fix SKIPPED (applied manifests are not tracked in this session)')
      return
   end
   local V785 = require 'patches.v785_catalog'   -- not a tail call (see above)
   local REC = require 'patches.v1124_catalogrecord'
   local res = radiant.resources
   local ace_load, deep_copy = rawget(res, 'load_json'), radiant.deep_copy
   local JIC = radiant.mods.require(P.JIC)
   local Node = radiant.mods.require(P.NODE)
   assert(type(JIC) == 'table' and type(Node) == 'table', 'job info controller or game master node missing')
   -- the builder as ACE defines it: under V-210's wrapper when that fix is installed
   local old = rawget(JIC, '_aoc_v210_old')
   local build = type(old) == 'table' and old.build or rawget(JIC, '_build_craftable_recipe_list')
   local node_orig = rawget(Node, 'load_json')
   if not pinned(ace_load, { V785.RES_FILES, V785.PIN_RES_LOAD_JSON[1], V785.PIN_RES_LOAD_JSON[2], V785.PIN_RES_LOAD_JSON[3] }, V785.body_hash)
      or not pinned(deep_copy, P.PIN_DEEP_COPY, V785.body_hash) or not pinned(build, P.PIN_BUILD, V785.body_hash)
      or not pinned(node_orig, P.PIN_NODE_LOAD, V785.body_hash) then
      _state, _why = 'off', 'pin'
      log:always('PATCH v1125_fix SKIPPED (recipe builder, node loader, deep_copy or resources.load_json drifted from ACE 0.9.6.22)')
      return
   end
   local binding, why = REC.binding_now()
   if not binding then
      _state, _why = 'off', why
      log:always('PATCH v1125_fix SKIPPED (%s)', tostring(why))
      return
   end
   _binding = binding
   pcall(function()
      local m = require 'lib.host_clock'   -- not a tail call (see above)
      if m.certify() then HC = m end
   end)
   local t0 = now()
   P.slot_choose(binding)
   local rname = P._slots.read
   local obj = rname and read_record(rname) or nil
   _c.read_us = span(t0)
   if type(obj) == 'table' and obj.schema == SCHEMA and obj.binding == binding and type(obj.pack) == 'table' then
      t0 = now()
      local ok = pcall(function()
         local reader = Pack.open(obj.pack)
         local order, slot = reader.list('epochs'), {}
         for i, ep in ipairs(order) do
            if type(ep) ~= 'string' or slot[ep] ~= nil or reader.count('e' .. i) == nil then error('an epoch the record does not define') end
            slot[ep] = 'e' .. i
         end
         _reader, _order, _slot = reader, order, slot
      end)
      add_us('unpack_us', t0)
      if ok then
         _c.stored = type(obj.files) == 'number' and obj.files or 0
         P.slot_used()
      end
   end
   _ace_load, _deep_copy, _build = ace_load, deep_copy, build
   make_router()
   -- the recipe builder's slot: whatever holds it now (V-210's wrapper or the builder itself) runs inside the scope
   local slot = rawget(JIC, '_build_craftable_recipe_list')
   JIC._build_craftable_recipe_list = function(self, ...)
      return scoped(slot, self, ...)
   end
   P._slot_wrapper, P._slot_inner = JIC._build_craftable_recipe_list, slot
   -- the node loader: radiant.mixin copied it into each node class (radiant/lib/util.lua mixin)
   local wrapper = node_load(node_orig)
   P.node_wrapper = wrapper   -- V-1362 accepts this loader as one that sets _sv._info on every call
   local classes = { Node }
   for _, path in ipairs(P.NODE_USERS) do
      local ok, cls = pcall(radiant.mods.require, path)
      if ok and type(cls) == 'table' then classes[#classes + 1] = cls end
   end
   for _, cls in ipairs(classes) do
      if rawget(cls, 'load_json') == node_orig then
         cls.load_json = wrapper
         _c.node_slots = _c.node_slots + 1
      end
   end
   -- V-1130: the node list's own read of a node file. A drifted body or another owner of the slot leaves the list
   -- reading from disk as before; the rest of this module does not depend on it.
   if radiant.util.get_config('v1130_fix', true) == false then
      log:always('PATCH v1130_fix SKIPPED (kill switch mods.aoc.v1130_fix=false)')
   else
      local okl, whyl = pcall(function()
         local NL = radiant.mods.require(P.NODE_LIST)
         assert(type(NL) == 'table', 'node list class missing')
         local create = rawget(NL, '_create_node')
         assert(pinned(create, P.PIN_LIST, V785.body_hash), '_create_node is not the pinned stock body')
         _create = create
         NL._create_node = function(self, name, file, ...)
            -- a node that already exists is returned without a read (:105-108): no scope needed
            local sv = self._sv
            if type(sv) == 'table' and type(sv.nodes) == 'table' and sv.nodes[name] ~= nil then
               return create(self, name, file, ...)
            end
            return scoped(create, self, name, file, ...)
         end
         P._list_wrapper = NL._create_node
         _c.list_slot = 1
      end)
      log:always('PATCH v1130_fix %s', okl and 'INSTALLED (a node list takes a node file from the record instead of reading it from disk)'
         or ('SKIPPED err=' .. tostring(whyl)))
      if not okl then _create = nil end
   end
   _state, _open = 'on', true
   _c.installed = 1
   radiant.events.listen_once(radiant, 'radiant:game_loaded', function() close('game loaded') end)
   radiant.events.listen_once(radiant, 'radiant:new_game', function() close('new game') end)
   -- The title session: its recipe lists are built when the title screen's client joins and
   -- PlayerService:add_player runs (stonehearth_server.lua:116-122 -> player_service.lua:39-47 -> the job info of
   -- every job), and the session ends without an event when a save is loaded. Its server runs no game loop, so no
   -- timer fires there (radiant/modules/timer.lua:19): the new entries are written when add_player returns.
   pcall(function()
      local svc = stonehearth.player
      -- an instance field of another owner is left alone
      if type(svc) ~= 'table' or type(svc.add_player) ~= 'function' or rawget(svc, 'add_player') ~= nil then return end
      local inner = svc.add_player
      local function added(...)
         if _state == 'on' and _open and not _latched() then
            if _new_n > 0 then pcall(P.flush, 'player added') end
            pcall(receipt, 'player added')
         end
         return ...
      end
      svc.add_player = function(self, ...)
         return added(inner(self, ...))
      end
      P._add_player_inner = inner
   end)
   log:always('PATCH v1125_fix INSTALLED (recipe and game master files from the record bound to the mods\' content: %d stored)',
              _c.stored)
end

function P.install(ctx)
   if _state ~= 'idle' or ctx ~= 'server' then return end
   local ok, err = pcall(_install)
   if not ok then
      _state, _why = 'off', 'fault: ' .. tostring(err)
      _open = false
      log:always('PATCH v1125_fix SKIPPED (fault: %s)', tostring(err))
   end
end

function P.state()
   return _state, _why, _epoch, _open
end

return P
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 309d457c
