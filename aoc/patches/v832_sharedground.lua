--[[
   V-832 (core; gate mods.aoc.v832_fix, default on since its fix/control pair on Ottoman, kill switch
   mods.aoc.v832_fix=false; census mods.aoc.v832_census with the fix off, default off; SP-only via lib.mp_gate; ACE-only).

   ACE's restock director builds a fresh closure per errand (best_filter_fn, restock_director.lua:792-798, minted by
   V-567's replica) and NearbyItemSearch keys a native spatial cache with it (nearby_item_search.lua:82-84). Every new
   cache evaluates the closure over the engine's whole start list (about 11 400 calls per cache on Ottoman, CR-87) to
   serve one ground item finder limited to 16 path steps, and the engine never destroys the cache (R-047).

   For every item the ground finder can deliver, the closure's value depends only on the director, the destination
   storage's input-bin priority and the storage filter function. _is_higher_priority_for_item (:898-917) compares the
   item's container with the search source, which is the target item or the target's crate: a world-located item is
   never inside a crate, so for those items the comparison never matches. Input-bin priority and ignore_restock are
   fixed per entity type (ace_storage_component.lua:124, 139-146); a storage add or remove reconsiders the item
   (:635, :683), so a shared cache is kept current by the engine like every other shared filter cache.

   Fix: the ground phase of a minted closure's search uses one shared closure per (inventory, storage filter function,
   priority), whose cache is created once; the storage phase keeps the errand's own closure.
   V-865 (G-1216): the first form keyed the pool on the director. ACE's watchdog destroys a stuck director and builds a
   new one on the same inventory (ace_inventory.lua:180-186), so every generation created new permanent native caches
   for the same family, and each cache's closure held its dead director. _is_higher_priority_for_item (pinned) reads only
   self._inventory, and the storage filter functions come from stonehearth.ai:filter_from_key, so the same inventory,
   filter and priority give the same predicate in every generation: the closure calls the pinned method on a view that
   holds only the inventory. A director whose priority method is not the pinned body keeps the director key. The rest is ACE's _search
   body (:75-92, pinned by span and body hash). Other searches, closures V-567 did not mint and MP keep the inner _search.
   Deliberate difference (census CR-88): a fresh per-errand cache is still working through its start list when its
   finder runs, so stock often misses nearby items its filter accepts; the shared cache is filled, so those are found,
   and items at equal path distance can come in another order (two caches order ties differently).

   Census (fix off): beside each real ground search, one finder on the shared cache (m) and one control finder on the
   real search's own cache (k) record the item ids they deliver. Each is compared with the real search's deliveries
   (equal, order only, membership). An item only m delivers is checked against the errand's own closure at delivery,
   an item only the real search delivers against the shared closure. LATE_S after the real search ends, when its own
   cache has worked through its start list, a late pair (L on the real search's cache, M2 on the shared cache) runs
   from the same source at the same moment and is compared with itself. V832SUM rows report the counts once a minute.
]]

local MPGate = require 'lib.mp_gate'

local V832 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v832'))
local _installed = false
local _c = { searches = 0, shared = 0, created = 0, by_inventory = 0, by_director = 0, nolocation = 0, mp = 0, delivered = 0,
             c_searches = 0, c_judged = 0, c_incomplete = 0, c_err = 0,
             m_equal = 0, m_order = 0, m_member = 0, k_equal = 0, k_order = 0, k_member = 0,
             cold_judged = 0, cold_m_div = 0, p_both_equal = 0, p_m_only = 0, p_k_only = 0, p_both_div = 0,
             ne_judged = 0, ne_m_div = 0, ne_k_div = 0,
             dm_items = 0, dm_errand_ok = 0, dr_items = 0, dr_shared_ok = 0,
             late_started = 0, late_equal = 0, late_order = 0, late_member = 0, late_incomplete = 0, late_ne = 0, late_ne_div = 0 }
V832.counters = _c

local CAP = 64           -- census: deliveries a shadow finder records before it stops
local TIMEOUT_S = 30     -- census: real seconds before an unfinished comparison counts as incomplete
local COLD_S = 10        -- census: a shared cache younger than this may still be filling its start list
local LATE_S = 10        -- census: real seconds after the real search ends before the late pair starts
local DETAIL_MAX = 12
-- ACE's _search, the body _ground_search reproduces
local SEARCH_PIN = { 'services/server/inventory/nearby_item_search.lua', 75, 92, 'b0509c92:1107' }
-- ACE's RestockDirector:_is_higher_priority_for_item, which reads only self._inventory (V-865)
local PRIO_PIN = { 'services/server/inventory/restock_director.lua', 898, 917 }
local _prio = nil        -- the pinned method, or nil: every shared closure then stays keyed on its director

-- The closure V-567 minted last and its parts; its ground search runs inside the constructor right after the mint.
local P = { fn = nil, director = nil, priority = nil, filter_fn = nil }
local _shared = {}       -- inventory (or director) -> storage filter function -> priority -> { fn, key, t }
local _pending = {}      -- census comparisons waiting for their finders
local _details = 0
local _fix, _census = false, false
local get_world_location, ItemSearch = nil, nil

local function _on_minted(fn, director, priority, filter_fn)
   P.fn, P.director, P.priority, P.filter_fn = fn, director, priority, filter_fn
end

-- The pool key: the director's inventory when the director runs the pinned priority method, else the director.
local function _owner(director)
   local inv = _prio and rawget(director, '_inventory')
   if inv ~= nil and rawequal(director._is_higher_priority_for_item, _prio) then return inv end
   return director
end
V832._owner = _owner

-- The shared closure for one (inventory or director, storage filter, priority); its native cache is created with it.
local function _shared_for(director, filter_fn, priority)
   local owner = _owner(director)
   local byf = _shared[owner]
   if byf == nil then byf = {}; _shared[owner] = byf end
   local byp = byf[filter_fn]
   if byp == nil then byp = {}; byf[filter_fn] = byp end
   local sh = byp[priority]
   if sh ~= nil then return sh end
   -- best_filter_fn (restock_director.lua:792-798) with a source that is never a world-located item's container
   local fn
   if owner ~= director then
      -- the pinned method on a view of the inventory: no director is kept alive by the cache
      local prio, view = _prio, { _inventory = owner }
      fn = function(item)
         if prio(view, item, nil, priority) then
            return filter_fn(item)
         else
            return false
         end
      end
      _c.by_inventory = _c.by_inventory + 1
   else
      fn = function(item)
         if director:_is_higher_priority_for_item(item, nil, priority) then
            return filter_fn(item)
         else
            return false
         end
      end
      _c.by_director = _c.by_director + 1
   end
   sh = { fn = fn, key = tostring(fn), t = radiant.get_realtime() }
   _radiant.sim.create_spatial_cache(fn, sh.key, 'NearbyItemSearch')
   byp[priority] = sh
   _c.created = _c.created + 1
   return sh
end
V832._shared_for = _shared_for

-- nearby_item_search.lua:75-92 with the shared cache's key; the cache already exists.
local function _ground_search(self, src_entity, location, sh, found_cb, exhausted_cb)
   local description = 'NearbyItemSearch'
   local item_finder = _radiant.sim.create_item_finder(src_entity, 'ifc', description, sh.key)
            :set_source(location)
            :set_should_sort(true)
            :set_max_distance(16)
   local ignore_leases = true  -- We would need an entity otherwise.
   return ItemSearch(src_entity, item_finder, description, sh.key, ignore_leases, self._player_id)
            :add_found_cb(found_cb)
            :add_exhausted_cb(exhausted_cb)
end

-- Census: a finder with the ground search's parameters that records what it delivers; check(item), when given, is
-- evaluated once per delivery and kept by id.
local function _shadow(player_id, src_entity, location, key, check)
   local arm = { ids = {}, ok = {}, done = false, exhausted = false }
   local finder = _radiant.sim.create_item_finder(src_entity, 'ifc', 'aoc v832 census', key)
            :set_source(location)
            :set_should_sort(true)
            :set_max_distance(16)
   arm.search = ItemSearch(src_entity, finder, 'aoc v832 census', key, true, player_id)
   arm.search:add_found_cb(function(item)
         local ids = arm.ids
         local id = item:get_id()
         ids[#ids + 1] = id
         if check then
            local okc, res = pcall(check, item)
            arm.ok[id] = okc and res and true or false
         end
         if #ids >= CAP then
            arm.done = true
            return true
         end
         return false
      end)
   arm.search:add_exhausted_cb(function() arm.exhausted = true end)
   return arm
end

-- equal: the first n deliveries match in order; order: the same items in another order; member: other items.
local function _class(real, ids, n)
   local same = true
   for i = 1, n do
      if real[i] ~= ids[i] then same = false; break end
   end
   if same then return 'equal' end
   local bag = {}
   for i = 1, n do
      bag[real[i]] = (bag[real[i]] or 0) + 1
      bag[ids[i]] = (bag[ids[i]] or 0) - 1
   end
   for _, v in pairs(bag) do
      if v ~= 0 then return 'member' end
   end
   return 'order'
end

-- nil while the arm cannot be judged yet, else the class and the number of the arm's deliveries compared. A real
-- search that exhausted delivered everything it found; one that stopped early stopped at its last delivery.
local function _judge_arm(rec, arm)
   local real, ids = rec.real, arm.ids
   local r = #real
   if rec.real_exhausted then
      if arm.done then
         if r < CAP then return 'member', #ids end
         return _class(real, ids, CAP), CAP
      end
      if not arm.exhausted then return nil end
      if #ids ~= r then return 'member', #ids end
      return _class(real, ids, r), r
   end
   if #ids >= r then return _class(real, ids, r), r end
   if arm.exhausted or arm.done then return 'member', #ids end
   return nil
end

-- nil until both late arms ended; they ran from the same source at the same moment
local function _judge_pair(a, b)
   if not ((a.exhausted or a.done) and (b.exhausted or b.done)) then return nil end
   if a.exhausted and b.exhausted then
      if #a.ids ~= #b.ids then return 'member' end
      return _class(a.ids, b.ids, #a.ids)
   end
   local n = math.min(#a.ids, #b.ids)
   if n < CAP then return 'member' end
   return _class(a.ids, b.ids, n)
end

-- ids among the first na of a that are not among the first nb of b
local function _only(a, na, b, nb)
   local set, out = {}, {}
   for i = 1, nb do set[b[i]] = true end
   for i = 1, na do
      if a[i] ~= nil and not set[a[i]] then out[#out + 1] = a[i] end
   end
   return out
end

local function _drop(rec)
   for _, arm in pairs(rec.arms) do
      pcall(function() arm.search:destroy() end)
   end
   rec.arms = {}
end

local function _judge_first(rec, v, nm)
   _c.c_judged = _c.c_judged + 1
   for tag, cls in pairs(v) do
      _c[tag .. '_' .. cls] = _c[tag .. '_' .. cls] + 1
   end
   local mdiv, kdiv = v.m ~= 'equal', v.k ~= 'equal'
   if mdiv and kdiv then _c.p_both_div = _c.p_both_div + 1
   elseif mdiv then _c.p_m_only = _c.p_m_only + 1
   elseif kdiv then _c.p_k_only = _c.p_k_only + 1
   else _c.p_both_equal = _c.p_both_equal + 1 end
   if rec.cold then
      _c.cold_judged = _c.cold_judged + 1
      if mdiv then _c.cold_m_div = _c.cold_m_div + 1 end
   end
   local m = rec.arms.m
   -- searches where some finder delivered anything; empty ones are trivially equal
   if #rec.real > 0 or #m.ids > 0 or #rec.arms.k.ids > 0 then
      _c.ne_judged = _c.ne_judged + 1
      if mdiv then _c.ne_m_div = _c.ne_m_div + 1 end
      if kdiv then _c.ne_k_div = _c.ne_k_div + 1 end
   end
   if v.m == 'member' then
      local nr = rec.real_exhausted and math.min(#rec.real, CAP) or #rec.real
      for _, id in ipairs(_only(m.ids, nm, rec.real, nr)) do
         _c.dm_items = _c.dm_items + 1
         if m.ok[id] then _c.dm_errand_ok = _c.dm_errand_ok + 1 end
      end
      for _, id in ipairs(_only(rec.real, nr, m.ids, nm)) do
         _c.dr_items = _c.dr_items + 1
         if rec.real_ok[id] then _c.dr_shared_ok = _c.dr_shared_ok + 1 end
      end
   end
   if (mdiv or kdiv) and _details < DETAIL_MAX then
      _details = _details + 1
      log:always('V832DIV m=%s k=%s cold=%s real_end=%s real=[%s] m=[%s] k=[%s]', v.m, v.k, tostring(rec.cold),
         rec.real_exhausted and 'exhausted' or 'stopped', table.concat(rec.real, ','),
         table.concat(m.ids, ','), table.concat(rec.arms.k.ids, ','))
   end
end

local function _sweep()
   local now = radiant.get_realtime()
   local keep = {}
   for _, rec in ipairs(_pending) do
      if rec.phase == 'first' then
         local ready = rec.real_done or rec.real_exhausted
         local v, nm = {}, 0
         if ready then
            for tag, arm in pairs(rec.arms) do
               local cls, n = _judge_arm(rec, arm)
               if cls == nil then ready = false; break end
               v[tag] = cls
               if tag == 'm' then nm = n end
            end
         end
         if ready then
            _judge_first(rec, v, nm)
            _drop(rec)
            rec.phase, rec.t_end = 'late_wait', now
            keep[#keep + 1] = rec
         elseif now - rec.t0 > TIMEOUT_S then
            _c.c_incomplete = _c.c_incomplete + 1
            _drop(rec)
         else
            keep[#keep + 1] = rec
         end
      elseif rec.phase == 'late_wait' then
         if now - rec.t_end < LATE_S then
            keep[#keep + 1] = rec
         else
            local location = rec.src:is_valid() and get_world_location(rec.src)
            if location then
               _c.late_started = _c.late_started + 1
               if _c.late_started % 2 == 0 then
                  rec.arms.L = _shadow(rec.pid, rec.src, location, rec.rkey)
                  rec.arms.M2 = _shadow(rec.pid, rec.src, location, rec.shkey)
               else
                  rec.arms.M2 = _shadow(rec.pid, rec.src, location, rec.shkey)
                  rec.arms.L = _shadow(rec.pid, rec.src, location, rec.rkey)
               end
               rec.phase, rec.t_late = 'late', now
               keep[#keep + 1] = rec
            end
         end
      else
         local cls = _judge_pair(rec.arms.L, rec.arms.M2)
         if cls ~= nil then
            _c['late_' .. cls] = _c['late_' .. cls] + 1
            if #rec.arms.L.ids > 0 or #rec.arms.M2.ids > 0 then
               _c.late_ne = _c.late_ne + 1
               if cls ~= 'equal' then _c.late_ne_div = _c.late_ne_div + 1 end
            end
            if cls ~= 'equal' and _details < 2 * DETAIL_MAX then
               _details = _details + 1
               log:always('V832LATE %s L=[%s] M2=[%s]', cls, table.concat(rec.arms.L.ids, ','), table.concat(rec.arms.M2.ids, ','))
            end
            _drop(rec)
         elseif now - rec.t_late > TIMEOUT_S then
            _c.late_incomplete = _c.late_incomplete + 1
            _drop(rec)
         else
            keep[#keep + 1] = rec
         end
      end
   end
   _pending = keep
end
V832._sweep = _sweep

local function _census_search(self, inner, src_entity, filter_fn, found_cb, exhausted_cb, director, priority, sfilter)
   local location = get_world_location(src_entity)
   if not location then
      return inner(self, src_entity, filter_fn, found_cb, exhausted_cb)
   end
   _c.c_searches = _c.c_searches + 1
   local rec = { phase = 'first', real = {}, real_ok = {}, t0 = radiant.get_realtime(), arms = {}, src = src_entity,
                 pid = self._player_id }
   local function rfound(item, flush)
      local id = item:get_id()
      rec.real[#rec.real + 1] = id
      if rec.shfn then
         local okc, res = pcall(rec.shfn, item)
         rec.real_ok[id] = okc and res and true or false
      end
      local r = found_cb(item, flush)
      if r == true then rec.real_done = true end
      return r
   end
   local function rexhausted()
      rec.real_exhausted = true
      return exhausted_cb()
   end
   local real = inner(self, src_entity, filter_fn, rfound, rexhausted)
   local ok, err = pcall(function()
      local rkey = real and rawget(real, '_filter_key')
      assert(type(rkey) == 'string', 'the real ground search has no cache key')
      local sh = _shared_for(director, sfilter, priority)
      rec.cold = rec.t0 - sh.t < COLD_S
      rec.rkey, rec.shkey, rec.shfn = rkey, sh.key, sh.fn
      -- alternate the start order so neither arm gets a systematic head start
      if _c.c_searches % 2 == 0 then
         rec.arms.m = _shadow(rec.pid, src_entity, location, sh.key, filter_fn)
         rec.arms.k = _shadow(rec.pid, src_entity, location, rkey)
      else
         rec.arms.k = _shadow(rec.pid, src_entity, location, rkey)
         rec.arms.m = _shadow(rec.pid, src_entity, location, sh.key, filter_fn)
      end
   end)
   if ok then
      _pending[#_pending + 1] = rec
   else
      _c.c_err = _c.c_err + 1
      _drop(rec)
      if _c.c_err <= 3 then log:always('V832 census fault: %s', tostring(err)) end
   end
   return real
end

local function _install()
   local NIS = radiant.mods.require('stonehearth.services.server.inventory.nearby_item_search')
   assert(type(NIS) == 'table' and type(NIS._search) == 'function', 'NearbyItemSearch._search missing')
   assert(rawget(NIS, '_aoc_v832') == nil, 'already patched')
   local V567 = require 'patches.v567_restockholes'
   assert(type(V567) == 'table' and V567.orig ~= nil, 'R567 not installed (it mints the closures)'); assert(not V567._ace23b, 'ACE 0.9.6.23b hands every search the shared filter; no closure per errand to share')
   assert(V567._on_minted == nil, 'the R567 mint hook is already taken')
   -- under R-334 the class slot is its wrapper and ACE's body is kept in _aoc_v334so_old
   local old = rawget(NIS, '_aoc_v334so_old')
   local ace_search = type(old) == 'table' and old.search or NIS._search
   local d = debug.getinfo(ace_search, 'S')
   local src = tostring(d.source):gsub('^@', ''):gsub('\\', '/'):lower()
   assert(src:sub(-#SEARCH_PIN[1]) == SEARCH_PIN[1] and d.linedefined == SEARCH_PIN[2] and d.lastlinedefined == SEARCH_PIN[3],
      '_search drifted: ' .. src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   local h = V567.body_hash(ace_search)
   assert(h == SEARCH_PIN[4], '_search body differs: read ' .. tostring(h) .. ' pinned ' .. SEARCH_PIN[4])
   -- V-865 (kill switch mods.aoc.v865_fix=false keeps the director key): the priority method the inventory-keyed
   -- closures call; another body keeps the director key
   if radiant.util.get_config('v865_fix', true) ~= false then pcall(function()
      local RD = radiant.mods.require('stonehearth_ace.services.server.inventory.restock_director')
      local m = type(RD) == 'table' and rawget(RD, '_is_higher_priority_for_item')
      local dm = type(m) == 'function' and debug.getinfo(m, 'S')
      local ms = dm and tostring(dm.source):gsub('^@', ''):gsub('\\', '/'):lower()
      if ms and ms:sub(-#PRIO_PIN[1]) == PRIO_PIN[1] and dm.linedefined == PRIO_PIN[2] and dm.lastlinedefined == PRIO_PIN[3] then
         _prio = m
      end
   end) end
   ItemSearch = require 'stonehearth.components.item_finder.item_search'
   assert(type(ItemSearch) == 'table', 'ItemSearch missing')
   assert(type(_radiant.sim.create_spatial_cache) == 'function' and type(_radiant.sim.create_item_finder) == 'function',
      'native spatial cache surface missing')
   get_world_location = radiant.entities.get_world_location
   local inner = NIS._search
   NIS._aoc_v832 = true
   V567._on_minted = _on_minted
   NIS._search = function(self, src_entity, filter_fn, found_cb, exhausted_cb)
      if P.fn == nil or not rawequal(filter_fn, rawget(self, '_filter_fn')) then
         return inner(self, src_entity, filter_fn, found_cb, exhausted_cb)
      end
      -- a ground phase: the slot is spent whether or not it belongs to this closure
      local mine = rawequal(filter_fn, P.fn)
      local director, priority, sfilter = P.director, P.priority, P.filter_fn
      P.fn, P.director, P.priority, P.filter_fn = nil, nil, nil, nil
      if not mine or type(sfilter) ~= 'function' or type(priority) ~= 'number' then
         return inner(self, src_entity, filter_fn, found_cb, exhausted_cb)
      end
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return inner(self, src_entity, filter_fn, found_cb, exhausted_cb)
      end
      if not _fix then
         return _census_search(self, inner, src_entity, filter_fn, found_cb, exhausted_cb, director, priority, sfilter)
      end
      _c.searches = _c.searches + 1
      local location = get_world_location(src_entity)
      if not location then
         _c.nolocation = _c.nolocation + 1
         exhausted_cb()
         return nil
      end
      local sh = _shared_for(director, sfilter, priority)
      _c.shared = _c.shared + 1
      if _c.delivered == 0 and not V567._cell_active then
         _c.delivered = 1
         log:always('V832 DELIVERED #1 restock ground search served by a shared spatial cache (%d shared, stock created one cache per errand)', _c.created)
      end
      return _ground_search(self, src_entity, location, sh, found_cb, exhausted_cb)
   end
end

function V832.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   _fix = radiant.util.get_config('v832_fix', true) ~= false
   _census = not _fix and radiant.util.get_config('v832_census', false) == true
   if not _fix and not _census then
      log:always('PATCH v832_fix SKIPPED (kill switch mods.aoc.v832_fix=false)')
      return
   end
   if rawget(_G, 'stonehearth_ace') == nil then
      log:always('PATCH v832_fix SKIPPED (ACE not present)')
      return
   end
   local ok, err = pcall(_install)
   if not ok then
      log:always('PATCH v832_fix SKIPPED (fault: %s)', tostring(err))
      return
   end
   pcall(function() require('lib.perf_counters').register('v832', _c) end)
   if _fix then
      log:always('PATCH v832_fix INSTALLED (restock ground searches share one spatial cache per %s, storage filter and priority instead of a new cache per errand; MP keeps stock)',
         _prio and 'inventory' or (radiant.util.get_config('v865_fix', true) == false and 'director (v865_fix=false)' or 'director (priority method not the pinned body)'))
      return
   end
   log:always('PATCH v832_fix SKIPPED (census only: v832_census compares a shared-cache finder and a control finder with each real ground search)')
   radiant.set_realtime_interval('v832 census sweep', 1000, function()
      local okc, errc = pcall(_sweep)
      if not okc then
         _c.c_err = _c.c_err + 1
         if _c.c_err <= 3 then log:always('V832 census sweep fault: %s', tostring(errc)) end
      end
   end)
   radiant.set_realtime_interval('v832 census summary', 60000, function()
      pcall(function()
         log:always('V832SUM searches=%d judged=%d incomplete=%d err=%d shared=%d pending=%d m_equal=%d m_order=%d m_member=%d k_equal=%d k_order=%d k_member=%d pairs_equal=%d m_only=%d k_only=%d both=%d cold=%d cold_m_div=%d nonempty=%d ne_m_div=%d ne_k_div=%d dm_items=%d dm_errand_ok=%d dr_items=%d dr_shared_ok=%d late=%d late_equal=%d late_order=%d late_member=%d late_incomplete=%d late_ne=%d late_ne_div=%d',
            _c.c_searches, _c.c_judged, _c.c_incomplete, _c.c_err, _c.created, #_pending, _c.m_equal, _c.m_order, _c.m_member,
            _c.k_equal, _c.k_order, _c.k_member, _c.p_both_equal, _c.p_m_only, _c.p_k_only, _c.p_both_div, _c.cold_judged, _c.cold_m_div,
            _c.ne_judged, _c.ne_m_div, _c.ne_k_div, _c.dm_items, _c.dm_errand_ok, _c.dr_items, _c.dr_shared_ok,
            _c.late_started, _c.late_equal, _c.late_order, _c.late_member, _c.late_incomplete, _c.late_ne, _c.late_ne_div)
      end)
   end)
end

return V832
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 3cad00bd
