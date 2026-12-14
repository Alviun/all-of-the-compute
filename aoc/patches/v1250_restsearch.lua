--[[
   V-1250 (gate v1250_fix, default on; kill switch mods.aoc.v1250_fix=false; server). After every topology
   processing the engine wakes all item finders,
   and that wake (FUN_1807780c0) copies the set of ALL living item finders once and then twice more per finder: 3.4 %
   of the server thread's work in calm play and 5.9 % after a load on the 105-citizen town, in blocks of 40-50 ms
   (2026-11-20). About 800 item searches lived there at any time, and 788 of 794 had exhausted the world, 734 of them
   without ever finding anything: citizens waiting for an item to place, grain, a node to harvest, that does not exist.

   An exhausted search stays alive in the engine for two reasons: a new entity may come to pass its filter (the
   filter's spatial cache wakes the finder), and a topology change may open a path to an entity that passes it
   already. When NO entity in the world passes the filter, the second cannot happen and the first can be seen from
   one place: _radiant.sim.create_item_filter_finder(source, filter_key), the engine's own watcher that reports,
   without path finding, every entity that comes to pass a filter or stops passing it (the restock director uses it
   the same way, restock_director.lua:330-342). It is no item finder: the topology wake does not visit it.

   So: a search that has reported exhausted, has found nothing and whose filter no entity in the world passes RESTS.
   Its native finder is destroyed (only destroy takes a finder out of the engine's set) and a stand-in takes its
   place in the search. One watcher per filter key counts the entities that pass. When the watcher reports an entity
   (added or reappraised), every resting search of that key gets a new native finder with the search's own callbacks
   at the next poll and starts again, as the engine's wake would have restarted it. Searches whose filter anything
   passes are never touched: the engine handles them, topology wakes included.

   The watcher has no "world exhausted" callback. It covers the world in rings of 20 blocks per work call
   (FUN_180b83480) from where its source entity stood when it started, so a search rests only when its filter's
   watcher has reported nothing for QUIET_S real seconds (which also keeps a filter whose items come and go, grain
   during a harvest, awake). Should a watcher still be on its way out then, an entity far from its source is
   reported late and the resting searches start late. A watcher report wakes the resting searches of its key at the
   next game loop (G-1332); an entity that passes the filter for less than that can still be missed where
   the engine's own finder might have offered it. A filter that more than WATCH_MAX entities
   pass is no candidate (its watcher is destroyed and the key is left alone for BUSY_S, twice as long each time).

   What the module knows about a search (its source, options, callbacks and whether it rests) is kept in a record ON
   the search (`_aoc1250`), never in a side table: Lua 5.1 has no ephemeron tables, so a weak-keyed table whose value
   holds the search's own closures would keep every search alive for ever (the first build did, 250 MB in 20 minutes
   on the 105-citizen town, 2026-11-20).

   Nothing is destroyed or created inside a native callback: the callbacks only mark, and a poll every POLL_MS does
   the work, at most BATCH finders at a time. A stand-in answers the calls Lua makes on a finder (the three callback
   setters, start, destroy, get_start_location, the option setters). MP, the switch going off, a watcher's source
   entity leaving the world: every resting search concerned starts again. One bounded `V1250 DELIVERED #1` outside
   a cell.
]]

local MPGate = require 'lib.mp_gate'
local SR = require 'lib.search_rest'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1250'))
local _installed = false
local _hooked = false    -- the hooks are in place (the gate was on at install)
local _on = false        -- searches may rest
local _c = { noted = 0, candidates = 0, rested = 0, woken = 0, resting = 0, watchers = 0, watchers_made = 0, watcher_adds = 0,
             watcher_removes = 0, busy_keys = 0, source_lost = 0, faults = 0, delivered = 0, kicks = 0,
             walks = 0, walks_skipped = 0 }
V.counters = _c
V._cell_active = false

-- Census (gate v1250_census, default off; read-only): how long the engine takes to report "exhausted" for a search
-- that found nothing, and how many searches are made for a filter that is already known to be empty (its watcher
-- has stood at zero for QUIET_S). One V1250CENSUS row a minute.
V.census = false
V.CENSUS_EDGES = { 0.05, 0.1, 0.25, 0.5, 1, 2, 5 }      -- seconds; the last bucket is everything longer
local _cen = { made = 0, known_empty = 0, all = {}, known = {}, all_s = 0, known_s = 0, all_n = 0, known_n = 0, desc = {} }

V.POLL_MS = 250
V.QUIET_S = 10
V.WATCH_MAX = 64
V.BUSY_S = 300
V.BUSY_MAX_S = 3600
V.IDLE_S = 60
V.BATCH = 200
V.RESCAN_S = 1           -- V-1297: a key whose searches were walked with none coming to rest is walked again after this long
V.lean_poll = false      -- V-1297 (gate v1297_fix, default on): the poll walks a key's searches only when one could rest

V._deps = {
   create_finder = function(entity, description, filter_key) return _radiant.sim.create_item_finder(entity, 'ifc', description, filter_key) end,
   create_watcher = function(entity, filter_key) return _radiant.sim.create_item_filter_finder(entity, filter_key) end,
   interval = function(reason, ms, fn) return radiant.set_realtime_interval(reason, ms, fn) end,
   now = function() return radiant.get_realtime() end,
   -- the next game loop, through radiant's pure-Lua event listener: nothing native is made in the watcher callback that
   -- asks for it (a realtime timer would construct a native timer object there)
   soon = function(fn) return radiant.on_game_loop_once('aoc v1250 wake', fn) end,
   in_world = function(entity) return radiant.entities.get_world_grid_location(entity) ~= nil end,
}

local weak = { __mode = 'k' }
-- search._aoc1250 = { location, should_sort, max_distance, found, reappraise, resting = filter key or nil }
local _cand = {}                            -- filter key -> { [search] = true } (weak): exhausted, nothing found, awake
local _rest_by_key = {}                     -- filter key -> { [search] = true } (weak)
local _watch = {}                           -- filter key -> watcher record
local _busy = {}                            -- filter key -> time until which the key is left alone
local _busy_n = {}                          -- filter key -> times it was found busy (the time doubles)
local _known_empty, _wake                   -- defined below

local function _set(tbl, key)
   local s = tbl[key]
   if not s then
      s = setmetatable({}, weak)
      tbl[key] = s
   end
   return s
end

-- V-1297: the poll asks this of every watcher's source four times a second; a helper with an explicit argument
-- instead of a closure made on every call (the closures were 44 % of the poll's own time on the 105-citizen town)
local function _is_valid(entity) return entity:is_valid() end
local function _get_id(entity) return entity:get_id() end
local function _valid(entity)
   if entity == nil then return false end
   local ok, v = pcall(_is_valid, entity)
   return ok and v == true
end

-- ---------------------------------------------------------------------------------------------------------------------
-- the stand-in a resting search holds instead of a native finder

local Proxy = {}
Proxy.__index = Proxy

function Proxy:set_found_cb(fn) self.rec.found = fn; return self end
function Proxy:set_reappraise_cb(fn) self.rec.reappraise = fn; return self end
-- A search reports exhausted once, and one that rests has done so already.
function Proxy:set_exhausted_cb() return self end
function Proxy:set_should_sort(v) self.rec.should_sort = v; return self end
function Proxy:set_max_distance(v) self.rec.max_distance = v; return self end
function Proxy:set_source(location) self.rec.location = location; return self end
function Proxy:get_start_location() return self.rec.location end
-- Nothing passes its filter: it starts when the watcher says so.
function Proxy:start() return self end
function Proxy:stop() return self end
function Proxy:destroy()
   local rec = self.rec
   local key = rec.resting
   if key then
      rec.resting = nil
      local set = _rest_by_key[key]
      if set then set[self.search] = nil end
      _c.resting = _c.resting - 1
   end
end
V._Proxy = Proxy

-- ---------------------------------------------------------------------------------------------------------------------
-- watchers: one engine ItemFilterFinder per filter key

local function _drop_watcher(key)
   local w = _watch[key]
   if not w then return end
   _watch[key] = nil
   _c.watchers = _c.watchers - 1
   pcall(function() w.finder:destroy() end)
   local set = _rest_by_key[key]
   if set and next(set) == nil then _rest_by_key[key] = nil end
end

local function _set_busy(key, now)
   local n = (_busy_n[key] or 0) + 1
   _busy_n[key] = n
   _busy[key] = now + math.min(V.BUSY_S * 2 ^ (n - 1), V.BUSY_MAX_S)
   _c.busy_keys = _c.busy_keys + 1
end

local function _make_watcher(key, entity)
   local now = V._deps.now()
   local w = { count = 0, ids = {}, born = now, zero_since = now, used = now, dirty = false, src = entity }
   local function added(e)
      w.dirty = true
      -- G-1332: searches resting on this key are woken at the next game loop, not up to POLL_MS later, so an entity
      -- that passes the filter only briefly is still offered to a resting consumer, as the engine's own wake would
      local set = _rest_by_key[key]
      if not w.kick and set ~= nil and next(set) ~= nil then
         w.kick = true
         _c.kicks = _c.kicks + 1
         pcall(V._deps.soon, function()
            w.kick = false
            if _on then
               local ok = pcall(V.poll)
               if not ok then _c.faults = _c.faults + 1 end
            end
         end)
      end
      if w.count > V.WATCH_MAX then return end   -- a busy filter: the next poll destroys this watcher
      local okid, id = pcall(_get_id, e)
      if okid and id ~= nil and not w.ids[id] then
         w.ids[id] = true
         w.count = w.count + 1
         _c.watcher_adds = _c.watcher_adds + 1
      end
   end
   local function removed(e)
      local okid, id = pcall(_get_id, e)
      if okid and id ~= nil and w.ids[id] then
         w.ids[id] = nil
         w.count = w.count - 1
         _c.watcher_removes = _c.watcher_removes + 1
         if w.count == 0 then w.zero_since = V._deps.now() end
      end
   end
   w.finder = V._deps.create_watcher(entity, key)
      :set_added_cb(added)
      :set_reappraise_cb(added)
      :set_removed_cb(removed)
      :start()
   _watch[key] = w
   _c.watchers = _c.watchers + 1
   _c.watchers_made = _c.watchers_made + 1
   return w
end

-- ---------------------------------------------------------------------------------------------------------------------
-- rest and wake

local function _alive(search)
   return search._item_finder ~= nil
end

local function _eligible(search)
   local rec = search._aoc1250
   if not rec or rec.resting or not rec.found then return false end
   local finder = search._item_finder
   if finder == nil or getmetatable(finder) == Proxy or search._has_exhausted ~= true then return false end
   if type(search._found_items) ~= 'table' or next(search._found_items) ~= nil then return false end
   if search:empty() then return false end
   return _valid(search._entity)
end

local function _rest(search, key)
   local native = search._item_finder
   local rec = search._aoc1250
   search._item_finder = setmetatable({ search = search, rec = rec }, Proxy)
   rec.resting = key
   _set(_rest_by_key, key)[search] = true
   _c.resting = _c.resting + 1
   _c.rested = _c.rested + 1
   native:destroy()
end

function _wake(search)
   local rec = search._aoc1250
   local key = rec and rec.resting
   if not key then return false end
   rec.resting = nil
   local set = _rest_by_key[key]
   if set then set[search] = nil end
   _c.resting = _c.resting - 1
   if not (rec.found and _valid(search._entity)) then
      -- its owner is gone: the search's own destroy finds the stand-in, which has nothing to release
      return false
   end
   local f = V._deps.create_finder(search._entity, search._description, key):set_source(rec.location)
   if rec.should_sort ~= nil then f:set_should_sort(rec.should_sort) end
   if rec.max_distance ~= nil then f:set_max_distance(rec.max_distance) end
   search._item_finder = f
   f:set_found_cb(rec.found)
      :set_exhausted_cb(function()
            -- exhausted again after a wake (the search itself reported exhausted long ago): a candidate once more
            if next(search._found_items) == nil then
               _set(_cand, key)[search] = true
               local w = _watch[key]
               if w then w.scan_after = nil end
            end
         end)
      :set_reappraise_cb(rec.reappraise)
      :start()
   _c.woken = _c.woken + 1
   return true
end

local function _wake_key(key, budget)
   local set = _rest_by_key[key]
   if not set then return budget end
   for search in pairs(set) do
      if budget <= 0 then return 0 end
      local ok = pcall(_wake, search)
      if not ok then
         _c.faults = _c.faults + 1
         set[search] = nil
      end
      budget = budget - 1
   end
   return budget
end

local function _has_resting(key)
   local set = _rest_by_key[key]
   return set ~= nil and next(set) ~= nil
end

function V.wake_all()
   for key in pairs(_rest_by_key) do _wake_key(key, math.huge) end
end

-- ---------------------------------------------------------------------------------------------------------------------
-- the hooks (lib.search_rest). They record while the run-time switch is off too, so that switching it on again
-- (the A/B on a real town) finds the searches made meanwhile.

-- true when nothing in the world passes this filter as far as its watcher knows: the watcher exists, counts zero,
-- has reported nothing since the last poll and has stood at zero for the quiet time, and the key is not left alone
function _known_empty(key, now)
   if type(key) ~= 'string' or _busy[key] then return false end
   local w = _watch[key]
   if not w or w.count ~= 0 or w.dirty or w.kick then return false end
   return (now - w.zero_since) >= V.QUIET_S and _valid(w.src)
end
V._known_empty = _known_empty

local function _note(search, location, options)
   local rec = { location = location, should_sort = options and options.should_sort, max_distance = options and options.max_distance }
   search._aoc1250 = rec
   _c.noted = _c.noted + 1
   local key = search._filter_key
   if V.census then
      local known = _known_empty(key, V._deps.now())
      _cen.made = _cen.made + 1
      if known then
         rec.cen_known = true
         _cen.known_empty = _cen.known_empty + 1
         local d = tostring(search._description)
         _cen.desc[d] = (_cen.desc[d] or 0) + 1
      end
   end
end

local function _started(search, found, reappraise)
   local rec = search._aoc1250     -- only searches the item finder component made are noted
   if rec then
      rec.found, rec.reappraise = found, reappraise
      if V.census then rec.cen_t0 = V._deps.now() end
   end
end

local function _census_exhausted(search, rec)
   if not rec.cen_t0 or next(search._found_items) ~= nil then return end
   local dt = V._deps.now() - rec.cen_t0
   rec.cen_t0 = nil
   local b = #V.CENSUS_EDGES + 1
   for i, edge in ipairs(V.CENSUS_EDGES) do
      if dt < edge then b = i; break end
   end
   _cen.all[b] = (_cen.all[b] or 0) + 1
   _cen.all_n, _cen.all_s = _cen.all_n + 1, _cen.all_s + dt
   if rec.cen_known then
      _cen.known[b] = (_cen.known[b] or 0) + 1
      _cen.known_n, _cen.known_s = _cen.known_n + 1, _cen.known_s + dt
   end
end

function V.census_row()
   local function hist(t)
      local parts = {}
      for i = 1, #V.CENSUS_EDGES + 1 do parts[i] = tostring(t[i] or 0) end
      return table.concat(parts, '/')
   end
   local keys = {}
   for d in pairs(_cen.desc) do keys[#keys + 1] = d end
   table.sort(keys, function(a, b) return _cen.desc[a] > _cen.desc[b] end)
   local top = {}
   for i = 1, math.min(8, #keys) do top[i] = keys[i] .. '=' .. _cen.desc[keys[i]] end
   return string.format('made=%d known_empty=%d resting=%d watchers=%d exhausted_without_finds[n=%d mean_ms=%d buckets=%s] of_known_empty[n=%d mean_ms=%d buckets=%s] edges_s=%s top=[%s]',
      _cen.made, _cen.known_empty, _c.resting, _c.watchers, _cen.all_n, _cen.all_n > 0 and math.floor(1000 * _cen.all_s / _cen.all_n) or 0, hist(_cen.all),
      _cen.known_n, _cen.known_n > 0 and math.floor(1000 * _cen.known_s / _cen.known_n) or 0, hist(_cen.known),
      table.concat(V.CENSUS_EDGES, '/'), table.concat(top, '; '))
end

local function _exhausted(search)
   local rec = search._aoc1250
   if not rec then return end
   if V.census then _census_exhausted(search, rec) end
   local key = search._filter_key
   if type(key) ~= 'string' then return end
   local busy = _busy[key]
   if busy then
      if V._deps.now() < busy then return end
      _busy[key] = nil
   end
   if next(search._found_items) ~= nil then return end
   _set(_cand, key)[search] = true
   _c.candidates = _c.candidates + 1
   local w = _watch[key]
   if w then w.scan_after = nil end    -- V-1297: a new candidate: the key's searches are walked at the next poll
end

-- ---------------------------------------------------------------------------------------------------------------------
-- the poll: everything that creates or destroys a native finder happens here

function V.poll()
   if not _on then return end
   if MPGate.latched() then
      V.wake_all()
      for key in pairs(_watch) do _drop_watcher(key) end
      return
   end
   local now = V._deps.now()
   local budget = V.BATCH

   -- watchers first: a waiting search must not wait longer than it has to
   for key, w in pairs(_watch) do
      if not _valid(w.src) then
         -- the engine's watcher died with its source; whatever it missed since is found by the searches themselves
         _c.source_lost = _c.source_lost + 1
         _wake_key(key, math.huge)
         _drop_watcher(key)
      elseif w.count > V.WATCH_MAX then
         _set_busy(key, now)
         _wake_key(key, math.huge)
         _drop_watcher(key)
         _cand[key] = nil
      elseif w.dirty or w.count > 0 then
         budget = _wake_key(key, budget)
         if not _has_resting(key) then
            if w.dirty and w.count == 0 then w.zero_since = now end   -- came and went between two polls
            w.dirty = false
         end
      end
   end

   -- candidates: rest the ones whose filter nothing in the world passes
   for key, set in pairs(_cand) do
      local busy = _busy[key]
      if busy and now >= busy then
         _busy[key] = nil
         busy = nil
      end
      if busy then
         _cand[key] = nil
      else
         local w = _watch[key]
         -- V-1297: while the filter's watcher counts something, has reported since the last poll, has not been quiet
         -- long enough, or its searches were walked less than RESCAN_S ago with none coming to rest and no new
         -- candidate since, no search of this key can come to rest now: the searches are not walked
         if V.lean_poll and w and (w.count ~= 0 or w.dirty or (now - w.zero_since) < V.QUIET_S or (w.scan_after ~= nil and now < w.scan_after)) then
            _c.walks_skipped = _c.walks_skipped + 1
            if _c.walks_skipped == 1 and not V._cell_active then
               pcall(function() log:always('V1297 DELIVERED #1 the poll of the resting item searches left a filter\'s waiting searches unwalked: none of them could come to rest') end)
            end
            if next(set) == nil then
               _cand[key] = nil
               if _has_resting(key) then w.used = now end
            else
               w.used = now
            end
         else
         _c.walks = _c.walks + 1
         local any = false
         local rested = 0
         for search in pairs(set) do
            if not _alive(search) or search._aoc1250.resting then
               set[search] = nil
            elseif not w then
               any = true
               -- the engine's watcher starts from where its source entity stands
               if _eligible(search) and V._deps.in_world(search._entity) then
                  local okw, made = pcall(_make_watcher, key, search._entity)
                  if okw then
                     w = made
                  else
                     _c.faults = _c.faults + 1
                     _set_busy(key, now)
                     break
                  end
               end
            else
               any = true
               if budget > 0 and w.count == 0 and not w.dirty and (now - w.zero_since) >= V.QUIET_S and _eligible(search) then
                  set[search] = nil
                  local okr = pcall(_rest, search, key)
                  if not okr then _c.faults = _c.faults + 1 end
                  budget = budget - 1
                  rested = rested + 1
               end
            end
         end
         if w and (any or _has_resting(key)) then w.used = now end
         if not any then _cand[key] = nil end
         if w and any and rested == 0 then w.scan_after = now + V.RESCAN_S end
         end
      end
   end

   for key, till in pairs(_busy) do
      if now >= till then _busy[key] = nil end
   end

   -- a watcher nobody needs any more
   for key, w in pairs(_watch) do
      if _has_resting(key) then
         w.used = now
      elseif (now - w.used) >= V.IDLE_S then
         _drop_watcher(key)
      end
   end

   if _c.resting > 0 and _c.delivered == 0 and not V._cell_active then
      _c.delivered = 1
      log:always('V1250 DELIVERED #1 %d item searches whose filter nothing in the world passes rest without an engine finder (%d filters watched)',
         _c.resting, _c.watchers)
   end
end

-- the run-time switch: off wakes every resting search and destroys the watchers; the candidates stay
function V.set(on)
   on = on == true and _hooked
   if _on and not on then
      V.wake_all()
      for key in pairs(_watch) do _drop_watcher(key) end
   end
   _on = on
end

function V.is_on() return _on end
function V.is_resting(search) local rec = search._aoc1250; return rec ~= nil and rec.resting ~= nil end
function V.watcher(key) return _watch[key] end

function V.state()
   local keys, cand = 0, 0
   for _ in pairs(_watch) do keys = keys + 1 end
   for _, set in pairs(_cand) do
      for _ in pairs(set) do cand = cand + 1 end
   end
   return { on = _on and 1 or 0, noted = _c.noted, candidates = _c.candidates, waiting = cand, rested = _c.rested, woken = _c.woken,
            resting = _c.resting, watchers = keys, watchers_made = _c.watchers_made, watcher_adds = _c.watcher_adds,
            watcher_removes = _c.watcher_removes, busy_keys = _c.busy_keys, source_lost = _c.source_lost, faults = _c.faults, kicks = _c.kicks,
            delivered = _c.delivered, walks = _c.walks, walks_skipped = _c.walks_skipped }
end

function V._reset()
   _installed, _hooked, _on = false, false, false
   _cand, _rest_by_key, _watch, _busy, _busy_n = {}, {}, {}, {}, {}
   V.lean_poll = false
   V._timer = nil
   for k in pairs(_c) do _c[k] = 0 end
   V._cell_active = false
   V.census = false
   _cen = { made = 0, known_empty = 0, all = {}, known = {}, all_s = 0, known_s = 0, all_n = 0, known_n = 0, desc = {} }
   SR.reset()
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v1250_fix SKIPPED (patches disabled -- baseline mode)')
      log:always('PATCH v1297_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v1250_fix', true) == false then
      log:always('PATCH v1250_fix SKIPPED (kill switch mods.aoc.v1250_fix=false)')
      log:always('PATCH v1297_fix SKIPPED (resting item searches are off; that row names why)')
      return
   end
   local ok, err = pcall(function()
      assert(type(_radiant.sim.create_item_filter_finder) == 'function', 'create_item_filter_finder missing')
      assert(type(_radiant.sim.create_item_finder) == 'function', 'create_item_finder missing')
      local S = radiant.mods.require('stonehearth.components.item_finder.item_search')
      assert(type(S) == 'table' and rawget(S, '_aoc_v879') == true, 'V-879 does not hold ItemSearch._start_item_finder')
      local C = radiant.mods.require('stonehearth.components.item_finder.item_finder')
      assert(type(C) == 'table' and rawget(C, '_sperf_old_find_reachable_entity_type') ~= nil,
         'V-130 does not hold the item finder component')
   end)
   if not ok then
      log:always('PATCH v1250_fix SKIPPED (fault: %s)', tostring(err))
      log:always('PATCH v1297_fix SKIPPED (resting item searches are off; that row names why)')
      return
   end
   _hooked, _on = true, true
   if radiant.util.get_config('v1297_fix', true) == false then
      log:always('PATCH v1297_fix SKIPPED (kill switch mods.aoc.v1297_fix=false)')
   else
      V.lean_poll = true
      log:always('PATCH v1297_fix INSTALLED (the poll of the resting item searches walks a filter\'s waiting searches only when one of them could come to rest)')
   end
   SR.note, SR.started, SR.exhausted = _note, _started, _exhausted
   V._timer = V._deps.interval('aoc v1250 resting searches', V.POLL_MS, function()
      local okp = pcall(V.poll)
      if not okp then _c.faults = _c.faults + 1 end
   end)
   pcall(function() require('lib.perf_counters').register('v1250', _c) end)
   if radiant.util.get_config('v1250_census', false) == true then
      V.census = true
      V._census_timer = V._deps.interval('aoc v1250 census', 60000, function()
         pcall(function() log:always('V1250CENSUS %s', V.census_row()) end)
      end)
   end
   log:always('PATCH v1250_fix INSTALLED (an exhausted item search whose filter nothing in the world passes rests without an engine finder until the watcher of its filter reports an entity; MP runs stock)')
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file fcb8b6d7
