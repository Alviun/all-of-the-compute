--[[
   V-334 search owner (gate v334_own_fix, default ON since G-818; kill switch
   mods.aoc.v334_own_fix=false; SP-only via lib.mp_gate).

   ACE's restock director hands a fresh per-errand closure (best_filter_fn,
   restock_director.lua:792-798) to NearbyItemSearch (:816) and nothing else.
   The search probes the ground (native finder) and then every public storage
   through eval_best_passing_item, which creates one cache entry per storage
   (ace_storage_component.lua:328-342) and one fast-call FilterResultCache in
   AiService's file-local FAST_CALL_CACHES (:570-585). Both live for the
   session although the closure cannot be called by anyone once the search
   has ended.

   Composition with V-417 (R-417 LEAK-FIX, default on, aoc/patches/v417_fix.lua):
   V-417 already owns this closure's fast-call cache -- it registers the
   target at NearbyItemSearch.__init by the strict creation-site identity
   (restock_director.lua:792-798), gives the search a private FilterResultCache
   and retires it at _cleanup/destroy. This module installs BEHIND V-417's
   wrappers (they are the pinned bodies here), reuses V417Fix._is_target for
   the classification and adds the two things V-417 does not do: the
   per-storage cache entries the closure created are removed by key when the
   search cleans up (after V-417 retired the FRC and both finders were
   destroyed), and the spatial-cache registration for the closure is a
   native-only create (_search replica :75-92) that never lands in
   AiService's SPATIAL_CACHES. Shared/unknown filters, safe_spatial_cache and
   MP go stock; without V-417 installed this module skips.

   Ownership records (G-818/G-819/G-820): a record leaves OWNED on its
   successful terminal release -- the engine pins every closure that ever
   became a spatial-cache key, so a weak key alone would keep records forever.
   Nothing is marked released before the work is done. Safe Lua-cache debt (the
   release itself threw; the finders are gone) is retried at the next search
   boundary and dropped after DEBT_MAX_RETRIES. Unsafe debt (a stock cleanup
   that threw, or an init throw after a partial init whose finder teardown
   threw) is never dropped: the former is paid only by that search's own next
   _cleanup, the latter carries the partial object, is parked at the cap and
   has its teardown retried every PARK_INTERVAL boundaries, releasing only
   after a confirmed destroy. An init throw with a successful teardown of the
   partial finders releases at once (the constructor never returns, so no
   cleanup follows). The receipt is emitted only from a real cleanup release.
   Cell history lives in the cell (V334SO._cell_sink), never in the records.

   What this does NOT release (batch72 pin cell): the closure itself and its
   native SpatialCache -- the engine pins every closure that ever became a
   spatial-cache key and exports no destroy. That memory is engine-bound.
]]

local V334SO = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v334so'))
local _installed = false
local _delivered = false
local DEBT_MAX_RETRIES = 3   -- safe Lua-cache debt: retries before it is dropped
local PARK_INTERVAL = 8      -- unsafe native-teardown debt: boundaries between retries once parked
local _c = { searches = 0, owned = 0, foreign = 0, spatial_created = 0,
             entries_touched = 0, entries_released = 0, releases = 0, mp_stock = 0, safe_stock = 0,
             init_throw = 0, cleanup_throw = 0, debt_retries = 0, debt_dropped = 0, debt_parked = 0, err = 0, cell_owned = 0 }
V334SO.counters = _c
V334SO._in_cell = false
V334SO._cell_private = nil          -- cell-registered closures accepted as private
V334SO._cell_sink = nil             -- cell-owned release history: fn, released storages (weak-valued), n
V334SO._deps = { latched = nil, old_init = nil, old_cleanup = nil }   -- bound at install; the cell swaps them
V334SO._v417 = nil                  -- patches.v417_fix, bound at install (owner of the FRC and the target identity)

-- fn -> { key, storages (weak-key set), spatial, debt, unsafe }. Weak keys so
-- the record never keeps a closure alive; a successful release removes it.
local OWNED = setmetatable({}, { __mode = 'k' })
V334SO._owned = OWNED
-- Records whose release or cleanup faulted, retried at a safe boundary.
local DEBT = {}
V334SO._debt = DEBT

-- The strict creation-site identity is V-417's (restock_director.lua:792-798,
-- full normalized d.source); the cell may register its own closures.
local function _is_private(fn)
   if type(fn) ~= 'function' then return false end
   if V334SO._in_cell and V334SO._cell_private and V334SO._cell_private[fn] then return true end
   local v417 = V334SO._v417
   if v417 == nil or type(v417._is_target) ~= 'function' then return false end
   local ok, res = pcall(v417._is_target, fn)
   return ok and res == true
end
V334SO._is_private = _is_private

-- Terminal release of one owned closure: every storage entry it created is
-- removed by key. Success removes the record (and any debt); a throw keeps the
-- record as debt and reports it. Returns entries removed, success.
local function _release(fn, why)
   local rec = OWNED[fn]
   if rec == nil then return 0, true end
   local n = 0
   local released = V334SO._in_cell and setmetatable({}, { __mode = 'v' }) or nil
   local ok, err = pcall(function()
      if rec.storages then
         for storage in pairs(rec.storages) do
            local t = rawget(storage, '_storage_filter_cache')
            if type(t) == 'table' and t[fn] ~= nil then
               t[fn] = nil
               n = n + 1
               if released then released[#released + 1] = storage end
            end
         end
      end
   end)
   _c.entries_released = _c.entries_released + n
   if not ok then
      rec.debt = (rec.debt or 0) + 1
      DEBT[fn] = rec
      _c.err = _c.err + 1
      log:always('V334SO release fault (%s, kept as debt %d): %s', tostring(why), rec.debt, tostring(err))
      return n, false
   end
   OWNED[fn] = nil
   DEBT[fn] = nil
   _c.releases = _c.releases + 1
   -- V-775 hook (nil unless patches/v775_shim installed it): the search is over and its finders are gone
   if V334SO._on_release then pcall(V334SO._on_release, fn, rec) end
   if released and V334SO._cell_sink then V334SO._cell_sink(fn, released, n) end
   -- The receipt names a search cleanup: only a release at a real cleanup emits it.
   if not V334SO._in_cell and n > 0 and not _delivered and why == 'cleanup' then
      -- One bounded receipt per VM at the first real delivery.
      _delivered = true
      log:always('V334 DELIVERED #1 restock filter closure released %d per-storage filter cache entries at its search cleanup (stock kept them for the session)', n)
   end
   return n, true
end
V334SO._release = _release

-- Debt retry at a safe boundary (a new search, or a cleanup that succeeded).
-- Two kinds of debt (G-820):
--  * SAFE Lua-cache debt (the release itself threw; the finders are gone) is
--    retried up to DEBT_MAX_RETRIES and then dropped -- its entries then stay,
--    as stock keeps them.
--  * UNSAFE native-teardown debt (a partial-init object whose finder destroy
--    throws) is never dropped: at the cap the owner is PARKED as an explicitly
--    owned retry residue and its teardown is retried every PARK_INTERVAL
--    boundaries; the entries are released only after a confirmed destroy.
--  Unsafe records without a partial object (a stock cleanup that threw) are
--  paid only by that search's own next _cleanup and are skipped here.
local function _drain_debt()
   if next(DEBT) == nil then return end
   local fns = {}
   for fn in pairs(DEBT) do fns[#fns + 1] = fn end
   for _, fn in ipairs(fns) do
      local rec = DEBT[fn]
      if rec ~= nil and rec.partial ~= nil then
         local due = true
         if rec.parked then
            rec.skip_left = (rec.skip_left or 0) - 1
            due = rec.skip_left <= 0
            if due then rec.skip_left = PARK_INTERVAL end
         end
         if due then
            _c.debt_retries = _c.debt_retries + 1
            local partial = rec.partial
            if pcall(V334SO._deps.old_cleanup, partial) then
               partial._aoc_v334so_fn = nil
               rec.unsafe = nil
               rec.partial = nil
               rec.parked = nil
               _release(fn, 'debt retry')   -- entries only after the confirmed teardown
            else
               rec.debt = rec.debt + 1
               if not rec.parked and rec.debt > DEBT_MAX_RETRIES then
                  rec.parked = true
                  rec.skip_left = PARK_INTERVAL
                  _c.debt_parked = _c.debt_parked + 1
                  log:always('V334SO partial-init debt parked after %d teardown faults (%s): owner kept, retried every %d boundaries', rec.debt, tostring(rec.key), PARK_INTERVAL)
               end
            end
         end
      elseif rec ~= nil and not rec.unsafe then
         if (rec.debt or 0) > DEBT_MAX_RETRIES then
            DEBT[fn] = nil
            OWNED[fn] = nil
            _c.debt_dropped = _c.debt_dropped + 1
            log:always('V334SO debt dropped after %d retries (%s): its entries stay, as stock keeps them', rec.debt, tostring(rec.key))
         else
            _c.debt_retries = _c.debt_retries + 1
            _release(fn, 'debt retry')
         end
      end
   end
end
V334SO._drain_debt = _drain_debt

local function _pin(fn, name, file, lo, hi)
   assert(type(fn) == 'function', name .. ' missing')
   local d = debug.getinfo(fn, 'S')
   assert(d.short_src:find(file, 1, true) and d.linedefined == lo and d.lastlinedefined == hi,
      name .. ' is not the expected body: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   return fn
end

local function _install()
   local NIS = radiant.mods.require('stonehearth_ace.services.server.inventory.nearby_item_search')
   assert(type(NIS) == 'table', 'NearbyItemSearch missing')
   assert(rawget(NIS, '_aoc_v334so') == nil, 'already patched')
   -- V-417 must own the search first: its wrappers are the pinned bodies for
   -- __init and _cleanup (aoc/patches/v417_fix.lua :229-239 / :243-257) and
   -- its target identity is reused; _search is ACE's untouched body.
   local v417 = require('patches.v417_fix')
   assert(type(v417) == 'table' and type(v417._is_target) == 'function' and type(v417._private) == 'table', 'patches.v417_fix seam missing')
   assert(rawget(NIS, '_sperf_v417f') == true, 'V-417 not installed on NearbyItemSearch (required owner of the FRC)')
   local old_init = _pin(NIS.__init, 'NearbyItemSearch.__init (V-417 wrapper)', 'v417_fix', 229, 239)
   local old_cleanup = _pin(NIS._cleanup, 'NearbyItemSearch._cleanup (V-417 wrapper)', 'v417_fix', 243, 257)
   local old_search = _pin(NIS._search, 'NearbyItemSearch._search', 'nearby_item_search', 75, 92)
   local ItemSearch = require 'stonehearth.components.item_finder.item_search'
   assert(type(ItemSearch) == 'table', 'ItemSearch missing')
   local SC = require 'stonehearth.components.storage.storage_component'
   assert(type(SC._get_filter_cache) == 'function', '_get_filter_cache missing')
   assert(type(_radiant.sim.create_spatial_cache) == 'function', 'create_spatial_cache missing')
   local safe = radiant.util.get_global_config('safe_spatial_cache', false)
   local MPG = require 'lib.mp_gate'
   V334SO._deps.latched = MPG.latched
   V334SO._deps.old_init = old_init
   V334SO._deps.old_cleanup = old_cleanup
   V334SO._v417 = v417
   local get_world_location = radiant.entities.get_world_location

   NIS._aoc_v334so = true
   NIS._aoc_v334so_old = { init = old_init, search = old_search, cleanup = old_cleanup }

   -- 1. Constructor: classify BEFORE the first synchronous search (old_init =
   --    V-417's wrapper, which registers the private FRC and runs ACE's body).
   NIS.__init = function(self, player_id, src_entity, filter_fn, ...)
      if V334SO._deps.latched() then _c.mp_stock = _c.mp_stock + 1; return V334SO._deps.old_init(self, player_id, src_entity, filter_fn, ...) end
      if safe then _c.safe_stock = _c.safe_stock + 1; return V334SO._deps.old_init(self, player_id, src_entity, filter_fn, ...) end
      _drain_debt()
      _c.searches = _c.searches + 1
      local rec = nil
      if _is_private(filter_fn) and OWNED[filter_fn] == nil then
         rec = { key = tostring(filter_fn), storages = setmetatable({}, { __mode = 'k' }), spatial = false, debt = 0 }
         OWNED[filter_fn] = rec
         self._aoc_v334so_fn = filter_fn
         if V334SO._in_cell then _c.cell_owned = _c.cell_owned + 1 else _c.owned = _c.owned + 1 end
      else
         _c.foreign = _c.foreign + 1
      end
      local ok, err = pcall(V334SO._deps.old_init, self, player_id, src_entity, filter_fn, ...)
      if not ok then
         -- Init throw after a PARTIAL init (G-819): ACE assigns the ground finder
         -- before its timer (:21-31); V-417 retires the FRC on the throw but leaves
         -- that finder alive, and the constructor never returns, so no owner will
         -- ever call _cleanup. The partial finders are torn down here through the
         -- real (idempotent, nil-guarded) cleanup body; only a successful teardown
         -- releases the entries. A failed teardown keeps the record as unsafe
         -- debt carrying the partial object, retried (bounded) at the next
         -- search boundary. The original error is rethrown verbatim either way.
         if rec ~= nil then
            _c.init_throw = _c.init_throw + 1
            local okc = pcall(V334SO._deps.old_cleanup, self)
            if okc then
               self._aoc_v334so_fn = nil
               _release(filter_fn, 'init throw')
            else
               _c.cleanup_throw = _c.cleanup_throw + 1
               rec.debt = (rec.debt or 0) + 1
               rec.unsafe = true
               rec.partial = self
               DEBT[filter_fn] = rec
            end
         end
         error(err, 0)
      end
   end

   -- 2. _search replica (:75-92) for an owned closure: the spatial cache is
   --    created natively once per closure and never registered in AiService's
   --    SPATIAL_CACHES. Everything else is the stock body.
   NIS._search = function(self, src_entity, filter_fn, found_cb, exhausted_cb)
      local rec = OWNED[filter_fn]
      if rec == nil or V334SO._deps.latched() then
         return old_search(self, src_entity, filter_fn, found_cb, exhausted_cb)
      end
      local description = 'NearbyItemSearch'
      local location = get_world_location(src_entity)
      if not location then
         exhausted_cb()
         return nil
      end
      local filter_key = rec.key
      if not rec.spatial then
         -- V-775 hook (nil unless patches/v775_shim installed it): the function the engine pins for this cache, and its
         -- key. The shim's own address keys the cache: the engine pins the shim, so that address is never reused,
         -- while the released closure's address can be after a collection.
         local reg = filter_fn
         if V334SO._spatial_fn then
            local okh, shim, skey = pcall(V334SO._spatial_fn, filter_fn, rec)
            if okh and type(shim) == 'function' and type(skey) == 'string' then
               reg = shim
               filter_key = skey
               rec.key = skey
            end
         end
         _radiant.sim.create_spatial_cache(reg, filter_key, description)
         rec.spatial = true
         _c.spatial_created = _c.spatial_created + 1
      end
      local item_finder = _radiant.sim.create_item_finder(src_entity, 'ifc', description, filter_key)
               :set_source(location)
               :set_should_sort(true)
               :set_max_distance(16)
      local ignore_leases = true  -- We would need an entity otherwise.
      return ItemSearch(src_entity, item_finder, description, filter_key, ignore_leases, self._player_id)
               :add_found_cb(found_cb)
               :add_exhausted_cb(exhausted_cb)
   end

   -- 3. _cleanup, finally-form: stock (V-417's wrapper, which retires the FRC and
   --    destroys both finders) runs protected; on success the owned holders are
   --    released, on a throw the record becomes unsafe debt and the error is
   --    rethrown verbatim.
   NIS._cleanup = function(self, ...)
      local rets = { pcall(V334SO._deps.old_cleanup, self, ...) }
      local fn = rawget(self, '_aoc_v334so_fn')
      if fn ~= nil then
         if rets[1] then
            self._aoc_v334so_fn = nil
            local rec = OWNED[fn]
            if rec then rec.unsafe = nil end
            local _, okr = _release(fn, 'cleanup')
            if okr then _drain_debt() end
         else
            -- The finders may still be alive: entries stay, the record is paid
            -- only by this search's own next _cleanup (its owner's destroy).
            _c.cleanup_throw = _c.cleanup_throw + 1
            local rec = OWNED[fn]
            if rec then rec.debt = (rec.debt or 0) + 1; rec.unsafe = true; DEBT[fn] = rec end
         end
      end
      if not rets[1] then error(rets[2], 0) end
      return unpack(rets, 2)
   end

   -- 4. The fast-call cache is V-417's (private FRC per search, retired at its
   --    _cleanup wrapper, which runs inside old_cleanup above). Nothing here.

   -- 5. Storage entries: remember which storages created an entry for an owned closure.
   local old_get = SC._get_filter_cache
   SC._get_filter_cache = function(self, filter_fn)
      local rec = OWNED[filter_fn]
      if rec ~= nil and rec.storages ~= nil then
         local t = rawget(self, '_storage_filter_cache')
         if type(t) == 'table' and t[filter_fn] == nil then
            rec.storages[self] = true
            _c.entries_touched = _c.entries_touched + 1
         end
      end
      return old_get(self, filter_fn)
   end
end

-- ---------------------------------------------------------------- V334SOCELL
-- Runs real NearbyItemSearches in the world with cell-registered private
-- closures against a seeded storage item of known id, and checks ownership,
-- ordered result parity, release, record removal, the three fault paths and MP.
local function _run_cell()
   local NIS = radiant.mods.require('stonehearth_ace.services.server.inventory.nearby_item_search')
   assert(rawget(NIS, '_aoc_v334so') == true, 'cell requires the fix installed')
   local fails, notes = {}, {}
   local function check(cond, name) if not cond then fails[#fails + 1] = name end end
   local history = {}   -- cell-owned release history: fn -> { storages (weak-valued), n }
   local function finish(extra)
      V334SO._in_cell = false
      V334SO._cell_private = nil
      V334SO._cell_sink = nil
      log:always('V334SOCELL %s arms=15 %s%s', #fails == 0 and 'PASS' or 'FAIL', table.concat(notes, ' ') .. (extra or ''),
         #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
   end
   V334SO._in_cell = true
   V334SO._cell_private = setmetatable({}, { __mode = 'k' })
   V334SO._cell_sink = function(fn, released, n) history[fn] = { storages = released, n = n } end
   local ok, err = pcall(function()
      -- Search source: the first public storage with a world location, seeded
      -- with one log whose id is the cell's known target (G-818: the parity
      -- probe needs a positive hit, not two empty results). NearbyItemSearch
      -- probes the source itself in its storage phase (:66-68) whatever the
      -- world geometry; the village's storages are empty at world-ready.
      local entity = nil
      local inv0 = stonehearth.inventory:get_inventory('player_1')
      for _, group in pairs((inv0 and inv0._sv and inv0._sv._storage) or {}) do
         for _, se in pairs(group) do
            local sc = se and se:is_valid() and se:get_component('stonehearth:storage')
            if sc and sc:is_public() and radiant.entities.get_world_location(se) then entity = se; break end
         end
         if entity then break end
      end
      assert(entity, 'no public storage with a world location')
      local seed = radiant.entities.create_entity('stonehearth:resources:wood:oak_log', { owner = 'player_1' })
      local sc0 = entity:get_component('stonehearth:storage')
      sc0:add_item(seed, true)
      assert(not sc0:is_empty(), 'seeded storage is still empty')
      local seed_id = seed:get_id()
      notes[#notes + 1] = 'source=storage ' .. tostring(entity:get_id()) .. ' seed=' .. tostring(seed_id)
      local ledger = setmetatable({}, { __mode = 'k' })
      -- Predicate: exactly the seeded item, so the ordered result of both
      -- searches is known ([seed]) and the storage probe has a positive hit.
      local function mk(tag)
         local fn = function(item) return item:get_id() == seed_id end
         ledger[fn] = tag
         return fn
      end
      local owned_fn = mk('owned')
      V334SO._cell_private[owned_fn] = true
      local foreign_fn = mk('foreign')   -- identical body, not registered: stock path
      local incl = stonehearth.ai:filter_from_key('aoc:v334so:cell', 'incl', function(item) return true end)
      local o0, f0, sp0, r0 = _c.cell_owned, _c.foreign, _c.spatial_created, _c.releases
      local done_owned, done_foreign = nil, nil
      local s1 = NIS('player_1', entity, owned_fn, incl, {}, 50, function(results) done_owned = results end, nil)
      local s2 = NIS('player_1', entity, foreign_fn, incl, {}, 50, function(results) done_foreign = results end, nil)
      check(_c.cell_owned == o0 + 1 and _c.foreign == f0 + 1, 'arm1: private closure classified in the constructor, identical foreign closure stays stock')
      check(_c.spatial_created == sp0 + 1 and OWNED[owned_fn] and OWNED[owned_fn].spatial == true, 'arm2: owned _search created the spatial cache natively once')
      -- Wait for both searches (native finders; a few seconds in the village), then judge.
      local waited = 0
      local timer
      timer = radiant.set_realtime_interval('v334so cell wait', 1000, function()
         waited = waited + 1
         if (done_owned ~= nil and done_foreign ~= nil) or waited >= 40 then
            timer:destroy()
            local ok2, err2 = pcall(function()
               local function ids(list)
                  local t = {}
                  for i, it in ipairs(list or {}) do t[i] = it:get_id() end
                  return t
               end
               local io, if_ = ids(done_owned), ids(done_foreign)
               local same_res = done_owned ~= nil and done_foreign ~= nil and #io == #if_
               if same_res then for i = 1, #io do if io[i] ~= if_[i] then same_res = false end end end
               check(same_res and #io >= 1 and io[1] == seed_id,
                  string.format('arm3: both searches finished with identical ordered results and the seeded item first (owned=%d foreign=%d)', #io, #if_))
               local touched = _c.entries_touched
               local h = history[owned_fn]
               -- Parity: synchronous storage probe with owned vs stock closure on every
               -- storage the owned closure's entries were released from, with the
               -- seeded item found on the source (positive hit, G-818).
               local same, probed, hits = true, 0, 0
               for _, storage in ipairs((h and h.storages) or {}) do
                  probed = probed + 1
                  local a, b = nil, nil
                  storage:eval_best_passing_item(owned_fn, function(id, item) a = id; return true end)
                  storage:eval_best_passing_item(foreign_fn, function(id, item) b = id; return true end)
                  if a ~= b then same = false end
                  if a == seed_id then hits = hits + 1 end
                  -- The probe itself re-created an entry for the released closure: drop it again (cell hygiene).
                  local t = rawget(storage, '_storage_filter_cache')
                  if type(t) == 'table' then t[owned_fn] = nil; t[foreign_fn] = nil end
               end
               check(same and probed >= 1 and hits >= 1, string.format('arm4: storage probe parity owned vs stock closure on every released storage with the seed found (probed=%d hits=%d)', probed, hits))
               check(touched >= 1, 'arm4b: the search reached the storage phase (at least one entry touched)')
               notes[#notes + 1] = string.format('touched=%d probed=%d hits=%d results_owned=%d results_foreign=%d', touched, probed, hits, #io, #if_)
               -- Release happened in _cleanup (_done_searching): entries gone by key, record removed.
               check(OWNED[owned_fn] == nil and DEBT[owned_fn] == nil and h ~= nil and h.n >= 1 and _c.releases >= r0 + 1,
                  'arm5: _cleanup released the owned record terminally (record gone, entries released >= 1)')
               local leftover = 0
               -- Re-scan every storage the inventory knows (inventory.lua:410-425 keeps them in _sv._storage[type][id]).
               local inv = stonehearth.inventory:get_inventory('player_1')
               local groups = (inv and inv._sv and inv._sv._storage) or {}
               local scanned = 0
               for _, group in pairs(groups) do
                  for _, storage_entity in pairs(group) do
                     local sc = storage_entity and storage_entity:is_valid() and storage_entity:get_component('stonehearth:storage')
                     local t = sc and rawget(sc, '_storage_filter_cache')
                     if type(t) == 'table' then
                        scanned = scanned + 1
                        if t[owned_fn] ~= nil then leftover = leftover + 1 end
                     end
                  end
               end
               notes[#notes + 1] = 'storages_scanned=' .. scanned
               check(leftover == 0, 'arm6: no storage keeps an entry for the released closure')
               -- The FRC is V-417's: its registration for the owned closure must be retired by now.
               check(V334SO._v417 and V334SO._v417._private[owned_fn] == nil, 'arm7: V-417 retired the private FilterResultCache at cleanup')
               -- Native pin (batch72): the closure itself survives; documented, not claimed.
               s1 = nil; s2 = nil
               collectgarbage('collect'); collectgarbage('collect')
               local survivors = 0
               for _ in pairs(ledger) do survivors = survivors + 1 end
               notes[#notes + 1] = 'closures_alive_after_release=' .. survivors .. ' (native spatial pin, engine-bound)'
               -- Arm 8: MP latched -> stock path: a new private closure is not classified.
               local saved = V334SO._deps.latched
               V334SO._deps.latched = function() return true end
               local mp0, o1 = _c.mp_stock, _c.cell_owned
               local fn3 = mk('mp'); V334SO._cell_private[fn3] = true
               local s3 = NIS('player_1', entity, fn3, incl, {}, 1, function() end, nil)
               V334SO._deps.latched = saved
               check(_c.mp_stock == mp0 + 1 and _c.cell_owned == o1 and OWNED[fn3] == nil, 'arm8: MP latched -> constructor goes stock, nothing owned')
               pcall(function() s3:destroy() end)
               -- Arm 9: stock cleanup throws before the release -> unsafe debt (record kept,
               -- not drained by another boundary), paid by this search's own next _cleanup.
               local fn4 = mk('cleanup_throw'); V334SO._cell_private[fn4] = true
               local ct0 = _c.cleanup_throw
               local s4 = NIS('player_1', entity, fn4, incl, {}, 50, function() end, nil)
               local rec4 = OWNED[fn4]
               local real_cleanup = V334SO._deps.old_cleanup
               V334SO._deps.old_cleanup = function() error('cell cleanup boom', 0) end
               local okT, eT = pcall(function() s4:destroy() end)
               V334SO._deps.old_cleanup = real_cleanup
               local debt_seen = rec4 ~= nil and OWNED[fn4] == rec4 and DEBT[fn4] == rec4 and rec4.unsafe == true
                  and okT == false and tostring(eT):find('cell cleanup boom', 1, true) ~= nil
               V334SO._drain_debt()
               local still = OWNED[fn4] == rec4 and DEBT[fn4] == rec4
               local okD = pcall(function() s4:destroy() end)
               check(debt_seen and still and okD and OWNED[fn4] == nil and DEBT[fn4] == nil and _c.cleanup_throw == ct0 + 1,
                  'arm9: cleanup throw -> unsafe debt kept (error verbatim), untouched by another boundary, paid by the search\'s own destroy')
               -- Arm 10: init throw -> released at once, error rethrown verbatim, no record left.
               local fn5 = mk('init_throw'); V334SO._cell_private[fn5] = true
               local real_init = V334SO._deps.old_init
               local it0 = _c.init_throw
               V334SO._deps.old_init = function() error('cell init boom', 0) end
               local okI, eI = pcall(function() return NIS('player_1', entity, fn5, incl, {}, 50, function() end, nil) end)
               V334SO._deps.old_init = real_init
               check(okI == false and tostring(eI):find('cell init boom', 1, true) ~= nil and OWNED[fn5] == nil and DEBT[fn5] == nil and _c.init_throw == it0 + 1,
                  'arm10: init throw -> record released at once, error rethrown verbatim')
               -- Arm 10b (G-819): init throw AFTER a partial init -- a live ground finder and
               -- an already-created storage entry exist when the throw comes. The finder is
               -- torn down, the entry released, the record gone, the original error verbatim.
               local sc_src = entity:get_component('stonehearth:storage')
               local tcache = sc_src and rawget(sc_src, '_storage_filter_cache')
               local function partial_init_stub(fake)
                  return function(self, _, _, filter_fn)
                     self._ground_item_finder = fake
                     local rec_p = V334SO._owned[filter_fn]
                     if rec_p and type(tcache) == 'table' then tcache[filter_fn] = {}; rec_p.storages[sc_src] = true end
                     error('cell partial init boom', 0)
                  end
               end
               local fake_ok = { destroyed = false, destroy = function(s) s.destroyed = true end }
               local fn8 = mk('partial_init'); V334SO._cell_private[fn8] = true
               local it1, ct1 = _c.init_throw, _c.cleanup_throw
               V334SO._deps.old_init = partial_init_stub(fake_ok)
               local okP, eP = pcall(function() return NIS('player_1', entity, fn8, incl, {}, 50, function() end, nil) end)
               V334SO._deps.old_init = real_init
               check(okP == false and tostring(eP):find('cell partial init boom', 1, true) ~= nil and fake_ok.destroyed == true
                  and OWNED[fn8] == nil and DEBT[fn8] == nil and (type(tcache) ~= 'table' or tcache[fn8] == nil) and _c.init_throw == it1 + 1 and _c.cleanup_throw == ct1,
                  'arm10b: init throw after a partial init -> live finder torn down, entry released, record gone, original error verbatim')
               -- Arm 10c: the partial finder's own destroy throws -> unsafe debt with the partial
               -- object, entry kept, original error still verbatim; a later boundary retries the
               -- teardown and only then releases.
               local fake_bad = { destroyed = false, fail = true, destroy = function(s) if s.fail then error('cell finder destroy boom', 0) end; s.destroyed = true end }
               local fn9 = mk('partial_init_fault'); V334SO._cell_private[fn9] = true
               local dr1 = _c.debt_retries
               V334SO._deps.old_init = partial_init_stub(fake_bad)
               local okQ, eQ = pcall(function() return NIS('player_1', entity, fn9, incl, {}, 50, function() end, nil) end)
               V334SO._deps.old_init = real_init
               local rec9 = OWNED[fn9]
               local kept9 = okQ == false and tostring(eQ):find('cell partial init boom', 1, true) ~= nil and rec9 ~= nil and DEBT[fn9] == rec9
                  and rec9.unsafe == true and rec9.partial ~= nil and fake_bad.destroyed == false and (type(tcache) ~= 'table' or tcache[fn9] ~= nil)
                  and _c.cleanup_throw == ct1 + 1
               V334SO._drain_debt()   -- destroy still failing: stays as debt
               local still9 = OWNED[fn9] == rec9 and fake_bad.destroyed == false
               fake_bad.fail = false
               V334SO._drain_debt()
               check(kept9 and still9 and fake_bad.destroyed == true and OWNED[fn9] == nil and DEBT[fn9] == nil and (type(tcache) ~= 'table' or tcache[fn9] == nil) and _c.debt_retries >= dr1 + 2,
                  'arm10c: partial-init finder whose destroy throws -> unsafe debt kept (entry kept, error verbatim), teardown retried at a boundary, released only after it succeeded')
               -- Arm 10d (G-820): the partial finder's destroy keeps throwing PAST the retry cap ->
               -- the owner is parked, never dropped (finder alive, entry kept, no drop); once the
               -- destroy heals, a due boundary tears it down and only then releases.
               local fake_park = { destroyed = false, fail = true, destroy = function(s) if s.fail then error('cell finder destroy boom', 0) end; s.destroyed = true end }
               local fn10 = mk('partial_init_parked'); V334SO._cell_private[fn10] = true
               local dp0, dd0 = _c.debt_parked, _c.debt_dropped
               V334SO._deps.old_init = partial_init_stub(fake_park)
               local okR2, eR2 = pcall(function() return NIS('player_1', entity, fn10, incl, {}, 50, function() end, nil) end)
               V334SO._deps.old_init = real_init
               local rec10 = OWNED[fn10]
               for _ = 1, DEBT_MAX_RETRIES + 2 do V334SO._drain_debt() end   -- past the cap
               local parked = okR2 == false and tostring(eR2):find('cell partial init boom', 1, true) ~= nil and rec10 ~= nil and OWNED[fn10] == rec10 and DEBT[fn10] == rec10
                  and rec10.parked == true and fake_park.destroyed == false and (type(tcache) ~= 'table' or tcache[fn10] ~= nil) and _c.debt_parked == dp0 + 1 and _c.debt_dropped == dd0
               fake_park.fail = false
               local healed = false
               for _ = 1, PARK_INTERVAL + 2 do V334SO._drain_debt(); if OWNED[fn10] == nil then healed = true; break end end
               check(parked and healed and fake_park.destroyed == true and DEBT[fn10] == nil and (type(tcache) ~= 'table' or tcache[fn10] == nil) and _c.debt_dropped == dd0,
                  'arm10d: teardown faults past the retry cap park the owner (finder alive, entry kept, never dropped); after the destroy heals a due boundary tears down and only then releases')
               -- Arm 11: the release itself throws -> record kept as debt (nothing marked
               -- released), paid at the next boundary once the fault is gone.
               local fn6 = mk('release_fault'); V334SO._cell_private[fn6] = true
               local dr0, e0 = _c.debt_retries, _c.err
               local s6 = NIS('player_1', entity, fn6, incl, {}, 50, function() end, nil)
               local rec6 = OWNED[fn6]
               local poison = { _storage_filter_cache = setmetatable({}, { __index = function() error('cell release boom', 0) end }) }
               rec6.storages[poison] = true
               local okR = pcall(function() s6:destroy() end)
               local kept = okR and OWNED[fn6] == rec6 and DEBT[fn6] == rec6 and (rec6.debt or 0) >= 1 and rec6.unsafe == nil and _c.err >= e0 + 1
               rec6.storages[poison] = nil
               V334SO._drain_debt()
               check(kept and OWNED[fn6] == nil and DEBT[fn6] == nil and _c.debt_retries >= dr0 + 1,
                  'arm11: release fault -> record kept as debt, paid by the next boundary')
               -- Arm 12: debt bound -> a record past DEBT_MAX_RETRIES is dropped, never retried forever.
               local fn7 = mk('debt_bound'); V334SO._cell_private[fn7] = true
               local dd0 = _c.debt_dropped
               local s7 = NIS('player_1', entity, fn7, incl, {}, 50, function() end, nil)
               local rec7 = OWNED[fn7]
               rec7.storages[poison] = true
               pcall(function() s7:destroy() end)
               for _ = 1, DEBT_MAX_RETRIES + 1 do V334SO._drain_debt() end
               check(OWNED[fn7] == nil and DEBT[fn7] == nil and _c.debt_dropped == dd0 + 1, 'arm12: debt past the bound is dropped and counted')
            end)
            if not ok2 then fails[#fails + 1] = 'kast: ' .. tostring(err2) end
            finish()
         end
      end)
   end)
   if not ok then
      fails[#fails + 1] = 'kast: ' .. tostring(err)
      finish()
   end
end

function V334SO.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v334_own_fix', true) ~= true then
      log:always('PATCH v334_own_fix SKIPPED (kill switch mods.aoc.v334_own_fix=false)')
      return
   end
   if rawget(_G, 'stonehearth_ace') == nil then
      log:always('PATCH v334_own_fix SKIPPED (ACE not present)')
      return
   end
   local ok, err = pcall(_install)
   if not ok then
      log:always('PATCH v334_own_fix SKIPPED err=%s', tostring(err))
      return
   end
   log:always('PATCH v334_own_fix INSTALLED (restock private filters owned by their NearbyItemSearch: per-storage cache entries released at cleanup behind V-417; closure and native spatial cache stay, engine-bound)')
   pcall(function() require('lib.perf_counters').register('v334so', _c) end)
   local want_cell = radiant.util.get_config('v334_own_cell', false)
   if want_cell == true or want_cell == 'true' then
      local fired = false
      local function arm()
         if fired then return end
         fired = true
         local okc, errc = pcall(_run_cell)
         if not okc then log:always('V334SOCELL FAIL arms=15 kast=%s', tostring(errc)) end
      end
      radiant.events.listen_once(radiant, 'aoc:benchmark:world_ready', arm)
      radiant.events.listen_once(radiant, 'radiant:new_game', arm)
      radiant.events.listen_once(radiant, 'radiant:game_loaded', arm)
   end
end

return V334SO
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file c5e8cc35
