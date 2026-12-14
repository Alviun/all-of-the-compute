--[[
   V-449 (gate v449_fix, default ON since 0.79.0 -- G-814 default-GO after the
   native 19-arm cell; SP-only via lib.mp_gate; kill switch
   mods.aoc.v449_fix=false).

   Town type-task ledger (ACE monkey_patches/ace_town.lua): every
   is_place_item_type ghost requests a task in _add_to_town
   (ace_ghost_form_component.lua:82-89) regardless of any placement limit, but
   the only unrequest lives inside the _limited_registration_tag branch of
   _remove_from_town (:36-49). ACE's _request_placement_task (:1102-1134)
   buckets tasks[derived placement_tag or NO_TAG][uri|quality|exact] and
   counts, while _unrequest_placement_task (:1136-1149) indexes tasks[key] at
   the ROOT, so even the limited branch never reaches the leaf. Ordinary ghosts
   therefore keep their count for the whole session.

   Form (Codex ownership revision 2026-09-01, G-807 contract): the request site
   owns a post only when the ACE request ACTUALLY changed it -- the leaf is
   located exactly as ACE derives it (root-form placement tag, uri|quality|
   exact key) and its count must have grown by one across the original call.
   No root form, a moving placement, a non-place-type ghost or a throwing
   request own nothing. _remove_from_town then decrements exactly the owned
   post once -- unless the stock path already retired it inside the original
   call (count fell), so limited items never get both -- through a
   bucket-aware helper (never negative; prunes an empty leaf/bucket), keeping
   the recorded Town/ledger identity across an owner change. A failed cleanup
   (foreign leaf shape) keeps the owner record valid instead of dropping it.
   Limited-item unregister and the event sequence are unchanged; no removal
   wake, migration or reaper. Transient only: Town rebuilds the ledger from
   live ghosts on load and the restore path re-runs _add_to_town.
]]

local V449 = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v449'))
local _installed = false
local _c = { requests_owned = 0, requests_unowned = 0, moving_skipped = 0, unrequests = 0, cell_unrequests = 0,
             older_kept = 0, stock_decremented = 0, stale_ledger = 0, pruned_leaf = 0, pruned_bucket = 0, miss = 0, err = 0 }
V449.counters = _c

local NO_PLACEMENT_TAG = '__NO_PLACEMENT_TAG__'

local function pack(...) return { n = select('#', ...), ... } end

-- Seam (real by default; the cell injects a town resolver). bucket_of/key_of
-- mirror ACE :1099-1118 exactly.
V449._deps = {
   key_of = function(iconic_uri, quality, require_exact)
      local quality_str = quality and tostring(quality) or 'any'
      local require_exact_str = require_exact and '_exact' or ''
      return iconic_uri .. stonehearth.constants.item_quality.KEY_SEPARATOR .. quality_str .. require_exact_str
   end,
   bucket_of = function(iconic_uri)
      local cat = stonehearth.catalog:get_catalog_data(iconic_uri)
      local root_form = cat and cat.root_entity_uri
      if not root_form then return nil end
      local placement_data = radiant.entities.get_entity_data(root_form, 'stonehearth:placement')
      return (placement_data and placement_data.tag) or NO_PLACEMENT_TAG
   end,
   town_of = function(ghost)
      return stonehearth.town:get_town(radiant.entities.get_player_id(ghost._entity))
   end,
}

-- `tasks` is the ledger TABLE itself (identity, G-808), never looked up by name.
local function _count_in(tasks, bucket_key, key)
   local bucket = type(tasks) == 'table' and tasks[bucket_key] or nil
   local post = type(bucket) == 'table' and bucket[key] or nil
   if type(post) == 'table' and type(post.count) == 'number' then return post.count, post, bucket end
   return nil, post, bucket
end

-- Before the original: where ACE will put the post and how big it is now.
local function _probe(self, moving_placed_item)
   if moving_placed_item then _c.moving_skipped = _c.moving_skipped + 1; return nil end
   local info = self._sv and self._sv.placement_info
   if not info or not self:is_place_item_type() then return nil end
   local deps = V449._deps
   local town = deps.town_of(self)
   if not town then return nil end
   local ledger = self:is_building_fixture() and '_build_placement_tasks' or '_placement_tasks'
   local tasks = town[ledger]
   if type(tasks) ~= 'table' then return nil end
   local bucket_key = deps.bucket_of(info.iconic_uri)
   if bucket_key == nil then return { no_root = true } end
   local key = deps.key_of(info.iconic_uri, self._sv.quality, false)
   local before = _count_in(tasks, bucket_key, key) or 0
   return { ledger = ledger, tasks = tasks, bucket = bucket_key, key = key, town = town, before = before }
end

local _stale   -- defined below; used by _own_after for the kept-older-debt decision

-- After the original: own the post only if the request actually grew it by one.
local function _own_after(self, probe)
   if probe == nil then return end
   if probe.no_root then _c.requests_unowned = _c.requests_unowned + 1; return end
   local after, post, bucket_tbl = _count_in(probe.tasks, probe.bucket, probe.key)
   if after ~= nil and after == probe.before + 1 then
      local req = self._aoc_v449_req
      if req ~= nil and req.tasks == probe.tasks and req.bucket_tbl == bucket_tbl and req.post == post then
         req.n = req.n + 1        -- a second request of the same leaf: one more unrequest owed
      else
         if req ~= nil then
            -- A different leaf while an older debt is still live (owner change,
            -- re-request on another Town): the older debt is kept, never
            -- overwritten (G-812). A stale older record owns nothing any more.
            if _stale(req) then
               _c.stale_ledger = _c.stale_ledger + 1
            else
               local older = self._aoc_v449_older or {}
               older[#older + 1] = req
               self._aoc_v449_older = older
               _c.older_kept = _c.older_kept + 1
            end
         end
         -- Identity at every level (G-808/G-809): root table, bucket table, leaf table.
         self._aoc_v449_req = { ledger = probe.ledger, tasks = probe.tasks, bucket = probe.bucket, bucket_tbl = bucket_tbl,
                                key = probe.key, post = post, town = probe.town, n = 1 }
      end
      _c.requests_owned = _c.requests_owned + 1
   else
      _c.requests_unowned = _c.requests_unowned + 1
   end
end

-- The owned root, bucket and leaf tables must all still be the Town's live
-- ones: a replacement at ANY level (Town reset/load, a rebuilt bucket, a
-- re-created leaf) owns nothing of ours any more, and the rebuild re-runs
-- _add_to_town, which records a fresh owner.
function _stale(req)
   if req.town == nil or req.town[req.ledger] ~= req.tasks then return true end
   if type(req.tasks) ~= 'table' or req.tasks[req.bucket] ~= req.bucket_tbl then return true end
   if type(req.bucket_tbl) ~= 'table' or req.bucket_tbl[req.key] ~= req.post then return true end
   return false
end

-- Exactly the owed decrements of one recorded post. Returns 'released',
-- 'stale' (owns nothing any more) or 'miss' (unknown shape: the record stays
-- valid, G-807, and the ledger is left alone).
local function _release_record(req)
   if _stale(req) then
      _c.stale_ledger = _c.stale_ledger + 1
      return 'stale'
   end
   local count, post, bucket = _count_in(req.tasks, req.bucket, req.key)
   if count == nil then
      _c.miss = _c.miss + 1
      return 'miss'
   end
   local n = math.min(req.n or 1, count)
   post.count = count - n
   if post.count <= 0 then
      bucket[req.key] = nil
      _c.pruned_leaf = _c.pruned_leaf + 1
      if next(bucket) == nil then
         req.tasks[req.bucket] = nil
         _c.pruned_bucket = _c.pruned_bucket + 1
      end
   end
   -- Cell traffic is counted apart so it can never consume the real receipt (G-812).
   if V449._in_cell then
      _c.cell_unrequests = _c.cell_unrequests + n
   else
      _c.unrequests = _c.unrequests + n
      if _c.unrequests == n then
         -- One bounded receipt per VM at the first real delivery: ACE's unrequest
         -- never reached this leaf (root-key lookup, limited branch only).
         log:always('V449 DELIVERED #1 town type-task retired with its ghost (%s %s -> count %d)', req.ledger, req.key, post.count)
      end
   end
   return 'released'
end

-- The current debt and every kept older one; a 'miss' record is retained for
-- the next teardown, everything else is settled.
local function _release_owner(self)
   local any = false
   local req = self._aoc_v449_req
   if req ~= nil then
      local r = _release_record(req)
      if r ~= 'miss' then self._aoc_v449_req = nil end
      any = any or r == 'released'
   end
   local older = self._aoc_v449_older
   if older ~= nil then
      local keep = {}
      for _, o in ipairs(older) do
         local r = _release_record(o)
         if r == 'miss' then keep[#keep + 1] = o end
         any = any or r == 'released'
      end
      self._aoc_v449_older = (#keep > 0) and keep or nil
   end
   return any
end
V449._release_owner = _release_owner

-- Shared by the product wrappers and the cell: `body` is the original call.
function V449._wrap_add(self, moving_placed_item, body)
   local okp, probe = pcall(_probe, self, moving_placed_item)
   if not okp then _c.err = _c.err + 1; probe = nil end
   local r = pack(body())                         -- a throwing request owns nothing
   local ok, err = pcall(_own_after, self, probe)
   if not ok then _c.err = _c.err + 1; log:always('V449 own err=%s', tostring(err)) end
   return unpack(r, 1, r.n)
end

function V449._wrap_remove(self, body)
   local req = self._aoc_v449_req
   local before = nil
   if req ~= nil and not _stale(req) then before = _count_in(req.tasks, req.bucket, req.key) end
   local r = pack(body())
   local ok, err = pcall(function()
      if req == nil and self._aoc_v449_older == nil then return end
      if req ~= nil and before ~= nil then
         local after = _count_in(req.tasks, req.bucket, req.key)
         -- Whatever the stock/ACE path retired inside the original is owed no
         -- more; the remaining n (G-808) is released below, never both.
         local stock_dec = (after == nil) and req.n or math.max(0, before - after)
         if stock_dec > 0 then
            _c.stock_decremented = _c.stock_decremented + stock_dec
            req.n = req.n - stock_dec
            if req.n <= 0 or after == nil then
               self._aoc_v449_req = nil   -- the older debts below are still ours
            end
         end
      end
      _release_owner(self)
   end)
   if not ok then _c.err = _c.err + 1; log:always('V449 release err=%s', tostring(err)) end
   return unpack(r, 1, r.n)
end

local function _pin(C, name, lo, hi)
   local fn = C[name]
   assert(type(fn) == 'function', name .. ' missing')
   local d = debug.getinfo(fn, 'S')
   assert(d.short_src:find('ace_ghost_form_component', 1, true) and d.linedefined == lo and d.lastlinedefined == hi,
      name .. ' is not the ACE body: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   return fn
end

local function _install()
   local GF = radiant.mods.require('stonehearth.components.ghost_form.ghost_form_component')
   assert(type(GF) == 'table', 'GhostFormComponent missing')
   assert(rawget(GF, '_aoc_v449') == nil, 'already patched')
   local old_add = _pin(GF, '_add_to_town', 53, 91)
   local old_remove = _pin(GF, '_remove_from_town', 25, 51)
   assert(type(GF.is_place_item_type) == 'function' and type(GF.is_building_fixture) == 'function', 'ghost predicates missing')
   local Town = radiant.mods.require('stonehearth.services.server.town.town')
   local dq = debug.getinfo(Town._request_placement_task, 'S')
   assert(dq.short_src:find('ace_town', 1, true) and dq.linedefined == 1102 and dq.lastlinedefined == 1134,
      '_request_placement_task is not the ACE body: ' .. tostring(dq.short_src) .. ':' .. tostring(dq.linedefined))
   local MPG = require 'lib.mp_gate'
   GF._aoc_v449 = true
   GF._aoc_v449_old = { add = old_add, remove = old_remove }

   GF._add_to_town = function(self, moving_placed_item)
      if MPG.latched() then return old_add(self, moving_placed_item) end   -- SP-only, stock first
      return V449._wrap_add(self, moving_placed_item, function() return old_add(self, moving_placed_item) end)
   end
   GF._remove_from_town = function(self, ...)
      if MPG.latched() then return old_remove(self, ...) end   -- SP-only, stock first
      local args = pack(...)
      return V449._wrap_remove(self, function() return old_remove(self, unpack(args, 1, args.n)) end)
   end
end

function V449.row(tag)
   return string.format('V449 %s requests_owned=%d requests_unowned=%d moving_skipped=%d unrequests=%d cell_unrequests=%d older_kept=%d stock_decremented=%d stale_ledger=%d pruned_leaf=%d pruned_bucket=%d miss=%d err=%d',
      tag, _c.requests_owned, _c.requests_unowned, _c.moving_skipped, _c.unrequests, _c.cell_unrequests, _c.older_kept, _c.stock_decremented, _c.stale_ledger,
      _c.pruned_leaf, _c.pruned_bucket, _c.miss, _c.err)
end

-- V449CELL (gate v449_cell): the real ACE request/unrequest bodies on a fake
-- Town (catalog/placement data stubbed for aoc:test URIs so ACE derives the
-- tag itself), the module's own wrappers around them, ACE's unrequest as the
-- control. Never touches the live Town.
local function _run_cell()
   local GF = radiant.mods.require('stonehearth.components.ghost_form.ghost_form_component')
   assert(rawget(GF, '_aoc_v449') == true, 'cell requires the fix installed')
   local Town = radiant.mods.require('stonehearth.services.server.town.town')
   local fails = {}
   local real_u0 = V449.counters.unrequests   -- real receipts before the cell; the cell must not move it
   local function check(cond, name) if not cond then fails[#fails + 1] = name end end
   local saved_deps = V449._deps
   local cat, ent = stonehearth.catalog, radiant.entities
   local sv_cat, sv_ent = cat.get_catalog_data, ent.get_entity_data
   cat.get_catalog_data = function(c, uri)
      if type(uri) == 'string' and uri:find('^aoc:test:') then
         if uri:find('noroot', 1, true) then return {} end
         return { root_entity_uri = uri .. ':root' }
      end
      return sv_cat(c, uri)
   end
   ent.get_entity_data = function(uri, key, ...)
      if type(uri) == 'string' and uri:find('^aoc:test:') and key == 'stonehearth:placement' then
         if uri:find('tagged', 1, true) then return { tag = 'shelf' } end
         return nil
      end
      return sv_ent(uri, key, ...)
   end
   local function mk_town()
      -- ACE's no-root branch logs self._sv.player_id (:1104): the fake carries it.
      return setmetatable({ _placement_tasks = {}, _build_placement_tasks = {}, _sv = { player_id = 'aoc_v449_cell' },
                            _log = require('lib.quiet_log').wrap(radiant.log.create_logger('v449cell')) }, { __index = Town })
   end
   local townA, townB = mk_town(), mk_town()
   local current_town = townA
   V449._deps = { key_of = saved_deps.key_of, bucket_of = saved_deps.bucket_of, town_of = function() return current_town end }
   local SEP = stonehearth.constants.item_quality.KEY_SEPARATOR
   local function mk_ghost(uri, build, place_type)
      return { _sv = { placement_info = { iconic_uri = uri }, quality = nil },
               is_place_item_type = function() return place_type ~= false end,
               is_building_fixture = function() return build == true end }
   end
   local function add(g, moving, argtag, town)
      town = town or current_town
      return V449._wrap_add(g, moving, function()
         local uri = g._sv.placement_info.iconic_uri
         if g:is_building_fixture() then town:request_build_placement_task(uri, nil, false, argtag)
         else town:request_placement_task(uri, nil, false, argtag) end
      end)
   end
   local noop = function() end
   local ok, err = pcall(function()
      local key = 'aoc:test:chair' .. SEP .. 'any'
      -- Arm 1: two equal ordinary ghosts -> 2 -> 1 -> 0 with leaf and bucket pruned.
      local g1, g2 = mk_ghost('aoc:test:chair'), mk_ghost('aoc:test:chair')
      add(g1, false); add(g2, false)
      check(g1._aoc_v449_req ~= nil and g2._aoc_v449_req ~= nil and townA._placement_tasks[NO_PLACEMENT_TAG][key].count == 2
         and V449.counters.requests_owned == 2, 'arm1a: bada ghosts ager sin post (ACE-harledd NO_TAG-bucket, count 2)')
      V449._wrap_remove(g1, noop)
      check(townA._placement_tasks[NO_PLACEMENT_TAG][key].count == 1 and g1._aoc_v449_req == nil, 'arm1b: forsta teardown 2->1')
      V449._wrap_remove(g2, noop)
      check(townA._placement_tasks[NO_PLACEMENT_TAG] == nil, 'arm1c: sista teardown 1->0, leaf och bucket prunade')
      -- Arm 2: double teardown is inert.
      local m0 = V449.counters.miss
      V449._wrap_remove(g2, noop)
      check(V449.counters.miss == m0 and townA._placement_tasks[NO_PLACEMENT_TAG] == nil, 'arm2: dubbel teardown ror inte ledgern')
      -- Arm 3: tagged build ghost with an ARGUMENT tag that differs from the derived one.
      local g3 = mk_ghost('aoc:test:tagged_lamp', true)
      add(g3, false, 'other')
      local key3 = 'aoc:test:tagged_lamp' .. SEP .. 'any'
      check(g3._aoc_v449_req and g3._aoc_v449_req.ledger == '_build_placement_tasks' and g3._aoc_v449_req.bucket == 'shelf'
         and townA._build_placement_tasks['shelf'][key3].count == 1 and townA._build_placement_tasks['other'] == nil,
         'arm3a: build-ghost: agaren foljer ACE:s harledda tagg (shelf), inte argumentet (other)')
      V449._wrap_remove(g3, noop)
      check(townA._build_placement_tasks['shelf'] == nil and townA._placement_tasks[NO_PLACEMENT_TAG] == nil, 'arm3b: build-posten prunad, place-ledgern orord')
      -- Arm 4: no root form -> ACE logs and requests nothing; no owner.
      local g4 = mk_ghost('aoc:test:noroot_thing')
      local u0 = V449.counters.requests_unowned
      add(g4, false)
      check(g4._aoc_v449_req == nil and V449.counters.requests_unowned == u0 + 1 and next(townA._placement_tasks) == nil, 'arm4: no-root ager inget')
      -- Arm 5: moving placement requests nothing and owns nothing.
      local g5 = mk_ghost('aoc:test:chair')
      local ms0 = V449.counters.moving_skipped
      V449._wrap_add(g5, true, noop)
      check(g5._aoc_v449_req == nil and V449.counters.moving_skipped == ms0 + 1, 'arm5: moving ghost ager inget')
      -- Arm 6: a non-place-type ghost owns nothing even if a request happens.
      local g6 = mk_ghost('aoc:test:chair', false, false)
      add(g6, false)
      check(g6._aoc_v449_req == nil and townA._placement_tasks[NO_PLACEMENT_TAG][key].count == 1, 'arm6: icke-place-type ager inget')
      townA._placement_tasks[NO_PLACEMENT_TAG] = nil
      -- Arm 7: a throwing request propagates and owns nothing.
      local g7 = mk_ghost('aoc:test:chair')
      local ok7 = pcall(V449._wrap_add, g7, false, function() error('syntetiskt request-kast', 0) end)
      check(ok7 == false and g7._aoc_v449_req == nil and townA._placement_tasks[NO_PLACEMENT_TAG] == nil, 'arm7: kastande request -> felet propagerar, ingen agare')
      -- Arm 8: limited item whose stock unrequest is ACE's root-key no-op -> exactly one decrement (ours).
      local g8 = mk_ghost('aoc:test:chair')
      add(g8, false)
      V449._wrap_remove(g8, function() townA:unrequest_placement_task('aoc:test:chair', nil, false, nil) end)
      check(townA._placement_tasks[NO_PLACEMENT_TAG] == nil and g8._aoc_v449_req == nil, 'arm8: limited + ACE-helper (no-op) -> exakt en decrement')
      -- Arm 9: a stock path that DOES retire the post -> ours stands down (never both).
      local g9 = mk_ghost('aoc:test:chair')
      add(g9, false)
      local sd0 = V449.counters.stock_decremented
      V449._wrap_remove(g9, function() townA._placement_tasks[NO_PLACEMENT_TAG][key].count = 0; townA._placement_tasks[NO_PLACEMENT_TAG][key] = nil end)
      check(V449.counters.stock_decremented == sd0 + 1 and g9._aoc_v449_req == nil and V449.counters.miss == m0, 'arm9: stockvagen dekrementerade -> ingen andra decrement')
      townA._placement_tasks[NO_PLACEMENT_TAG] = nil
      -- Arm 9b (G-808): partial stock decrement of an n=2 owner -> the remaining one is still released.
      local g9b = mk_ghost('aoc:test:chair')
      add(g9b, false); add(g9b, false)
      V449._wrap_remove(g9b, function() townA._placement_tasks[NO_PLACEMENT_TAG][key].count = townA._placement_tasks[NO_PLACEMENT_TAG][key].count - 1 end)
      check(g9b._aoc_v449_req == nil and townA._placement_tasks[NO_PLACEMENT_TAG] == nil and V449.counters.stock_decremented == sd0 + 2,
         'arm9b: stock tog en av tva -> resterande en slapps, posten prunad')
      -- Arm 9c (G-808): a rebuilt ledger table -> the owner is stale; the new table is untouched.
      local g9c = mk_ghost('aoc:test:chair')
      add(g9c, false)
      local rebuilt = {}
      townA._placement_tasks = rebuilt
      local st0 = V449.counters.stale_ledger
      V449._wrap_remove(g9c, noop)
      check(g9c._aoc_v449_req == nil and next(rebuilt) == nil and V449.counters.stale_ledger == st0 + 1, 'arm9c: ombyggd ledgertabell -> agaren stale, nya tabellen orord')
      -- Arm 9d (G-809): same root, replaced bucket table -> stale; foreign count untouched.
      local g9d = mk_ghost('aoc:test:chair')
      add(g9d, false)
      townA._placement_tasks[NO_PLACEMENT_TAG] = { [key] = { count = 7, iconic_uri = 'aoc:test:chair', quality = -1, require_exact = false } }
      V449._wrap_remove(g9d, noop)
      check(g9d._aoc_v449_req == nil and townA._placement_tasks[NO_PLACEMENT_TAG][key].count == 7 and V449.counters.stale_ledger == st0 + 2,
         'arm9d: ersatt bucket under samma rot -> stale, frammande count 7 orord')
      townA._placement_tasks[NO_PLACEMENT_TAG] = nil
      -- Arm 9e (G-809): same root and bucket, replaced leaf -> stale; foreign leaf untouched.
      local g9e = mk_ghost('aoc:test:chair')
      add(g9e, false)
      townA._placement_tasks[NO_PLACEMENT_TAG][key] = { count = 7, iconic_uri = 'aoc:test:chair', quality = -1, require_exact = false }
      V449._wrap_remove(g9e, noop)
      check(g9e._aoc_v449_req == nil and townA._placement_tasks[NO_PLACEMENT_TAG][key].count == 7 and V449.counters.stale_ledger == st0 + 3,
         'arm9e: ersatt leaf under samma bucket -> stale, frammande leaf orord')
      townA._placement_tasks[NO_PLACEMENT_TAG] = nil
      -- Arm 10: owner change -- the recorded Town/ledger identity is what gets decremented.
      local g10 = mk_ghost('aoc:test:chair')
      add(g10, false)
      current_town = townB
      V449._wrap_remove(g10, noop)
      check(townA._placement_tasks[NO_PLACEMENT_TAG] == nil and next(townB._placement_tasks) == nil, 'arm10: agarbyte -> den registrerade Townens post retireras')
      current_town = townA
      -- Arm 11: failed cleanup on the OWNED leaf (same identity, foreign shape)
      -- keeps the owner record valid; a replaced leaf is the stale case (9e).
      local g11 = mk_ghost('aoc:test:chair')
      add(g11, false)
      local realpost = townA._placement_tasks[NO_PLACEMENT_TAG][key]
      realpost.count = 'foreign'
      V449._wrap_remove(g11, noop)
      check(g11._aoc_v449_req ~= nil and V449.counters.miss == m0 + 1 and realpost.count == 'foreign', 'arm11a: frammande form pa den agda leafen -> miss, agarposten behalls, ledgern orord')
      realpost.count = 1
      V449._wrap_remove(g11, noop)
      check(g11._aoc_v449_req == nil and townA._placement_tasks[NO_PLACEMENT_TAG] == nil, 'arm11b: nasta teardown slapper posten')
      -- Arm 12: two requests by the same ghost owe two decrements.
      local g12 = mk_ghost('aoc:test:chair')
      add(g12, false); add(g12, false)
      check(g12._aoc_v449_req.n == 2 and townA._placement_tasks[NO_PLACEMENT_TAG][key].count == 2, 'arm12a: dubbel request -> n=2')
      V449._wrap_remove(g12, noop)
      check(townA._placement_tasks[NO_PLACEMENT_TAG] == nil, 'arm12b: bada dekrementeras, posten prunad')
      -- Arm 13 (control): ACE's own unrequest never reaches the bucketed leaf.
      local townC = mk_town()
      townC:request_placement_task('aoc:test:chair', nil, false, nil)
      townC:unrequest_placement_task('aoc:test:chair', nil, false, nil)
      check(townC._placement_tasks[NO_PLACEMENT_TAG][key].count == 1, 'arm13: ACE:s unrequest lamnar leafen orord -- defekten')
      -- Arm 14 (G-812): a second request on ANOTHER live Town keeps the older debt; teardown settles both.
      local g14 = mk_ghost('aoc:test:chair')
      add(g14, false)
      current_town = townB
      local ok14 = V449.counters.older_kept
      add(g14, false)
      check(g14._aoc_v449_req ~= nil and g14._aoc_v449_req.town == townB and g14._aoc_v449_older and #g14._aoc_v449_older == 1
         and g14._aoc_v449_older[1].town == townA and V449.counters.older_kept == ok14 + 1
         and townA._placement_tasks[NO_PLACEMENT_TAG][key].count == 1 and townB._placement_tasks[NO_PLACEMENT_TAG][key].count == 1,
         'arm14a: ny request pa annan levande Town -> aldre skuld behalls, bada posterna lever')
      V449._wrap_remove(g14, noop)
      check(g14._aoc_v449_req == nil and g14._aoc_v449_older == nil and townA._placement_tasks[NO_PLACEMENT_TAG] == nil and townB._placement_tasks[NO_PLACEMENT_TAG] == nil,
         'arm14b: teardown retirerar bada skulderna, bada posterna prunade')
      current_town = townA
      check(V449.counters.unrequests == real_u0 and V449.counters.cell_unrequests > 0, 'arm15: cellens unrequests raknas separat, det riktiga kvittot ororts')
   end)
   cat.get_catalog_data, ent.get_entity_data = sv_cat, sv_ent
   V449._deps = saved_deps
   if not ok then fails[#fails + 1] = 'kast: ' .. tostring(err) end
   log:always('V449CELL %s arms=19 %s%s', #fails == 0 and 'PASS' or 'FAIL', V449.row('CELL'),
      #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
end

-- V449PULSE (gate v449_pulse_cell): a GENUINE ghost/Town retirement through
-- the player's own path in the disposable world. Town:place_item_type (the
-- body behind stonehearth:place_item_type_in_world) creates a real type-
-- placement ghost whose ACE request the wrappers own; destroying that ghost
-- (what the ghost's destroy_item command does) retires the post through ACE's
-- own _remove_from_town. V449._in_cell stays false: these are real unrequests
-- and the first one is the bounded V449 DELIVERED #1 receipt. Provenance: an
-- automated correctness world, not play.
local function _run_pulse_cell()
   local GF = radiant.mods.require('stonehearth.components.ghost_form.ghost_form_component')
   assert(rawget(GF, '_aoc_v449') == true, 'pulse cell requires the fix installed')
   local Point3 = _radiant.csg.Point3
   local fails, notes = {}, {}
   local function check(cond, name) if not cond then fails[#fails + 1] = name end end
   local u0, ro0, e0 = _c.unrequests, _c.requests_owned, _c.err
   local ok, err = pcall(function()
      local town = stonehearth.town:get_town('player_1')
      assert(town and type(town._placement_tasks) == 'table', 'no player_1 town with a placement ledger')
      local uri = 'stonehearth:furniture:comfy_bed'
      local origin = radiant.terrain.get_point_on_terrain(Point3(17, 0, -11))
      assert(origin, 'terrain point for the ghost')
      local function cycle(n, dz)
         local info = { location = origin + Point3(0, 0, dz), normal = Point3(0, 1, 0), rotation = 0, structure = radiant._root_entity, preserve_destination = true }
         local ghost = town:place_item_type(uri, nil, info)
         assert(ghost and ghost:is_valid(), 'place_item_type returned no ghost')
         local gf = ghost:get_component('stonehearth:ghost_form')
         local req = gf and rawget(gf, '_aoc_v449_req')
         local after = req and _count_in(req.tasks, req.bucket, req.key) or nil
         check(req ~= nil and after ~= nil and after >= 1 and req.tasks == town._placement_tasks and _c.requests_owned == ro0 + n,
            string.format('arm%da: real type-placement ghost %s owns its Town post (ledger=%s key=%s count=%s owned=%d)',
               n, tostring(ghost:get_id()), tostring(req and req.ledger), tostring(req and req.key), tostring(after), _c.requests_owned - ro0))
         notes[#notes + 1] = string.format('ghost%d=%d key=%s count=%s', n, ghost:get_id(), tostring(req and req.key), tostring(after))
         local bucket, key = req and req.bucket, req and req.key
         radiant.entities.destroy_entity(ghost)   -- ACE _remove_from_town runs inside the component destroy
         local left = (bucket and key) and _count_in(town._placement_tasks, bucket, key) or nil
         check(_c.unrequests == u0 + n and (left == nil or left == after - 1) and _c.err == e0,
            string.format('arm%db: destroying the ghost retired exactly its post through the real path (unrequests=%d left=%s err=%d)',
               n, _c.unrequests - u0, tostring(left), _c.err - e0))
      end
      cycle(1, 0)
      check(u0 == 0 and _c.unrequests >= 1, string.format('arm3: V449 DELIVERED #1 emitted by this boot (real unrequests before the cell=%d)', u0))
      cycle(2, 2)
   end)
   if not ok then fails[#fails + 1] = 'kast: ' .. tostring(err) end
   log:always('V449PULSE %s arms=5 %s %s%s', #fails == 0 and 'PASS' or 'FAIL', table.concat(notes, ' '), V449.row('PULSE'),
      #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
end

function V449.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   -- Default ON since 0.79.0 (G-814: native 19/19 + older-debt/cell separation accepted, blue B, G-803 default-GO).
   if radiant.util.get_config('v449_fix', true) ~= true then
      log:always('PATCH v449_fix SKIPPED (kill switch mods.aoc.v449_fix=false)')
      return
   end
   if rawget(_G, 'stonehearth_ace') == nil then
      log:always('PATCH v449_fix SKIPPED (ACE not present; vanilla form not built)')
      return
   end
   local ok, err = pcall(_install)
   if not ok then
      log:always('PATCH v449_fix SKIPPED err=%s', tostring(err))
      return
   end
   log:always('PATCH v449_fix INSTALLED (ghost owns its town type-task post when the request grew it and retires it exactly once)')
   pcall(function() require('lib.perf_counters').register('v449', _c) end)
   local want_cell = radiant.util.get_config('v449_cell', false)
   if want_cell == true or want_cell == 'true' then
      local fired = false
      local function arm()
         if fired then return end
         fired = true
         V449._in_cell = true
         local okc, errc = pcall(_run_cell)
         V449._in_cell = false
         if not okc then log:always('V449CELL FAIL err=%s', tostring(errc)) end
      end
      radiant.events.listen_once(radiant, 'aoc:benchmark:world_ready', arm)
      radiant.events.listen_once(radiant, 'radiant:new_game', arm)
      radiant.events.listen_once(radiant, 'radiant:game_loaded', arm)
   end
   local want_pulse = radiant.util.get_config('v449_pulse_cell', false)
   if want_pulse == true or want_pulse == 'true' then
      local fired = false
      local function arm()
         if fired then return end
         fired = true
         local okc, errc = pcall(_run_pulse_cell)
         if not okc then log:always('V449PULSE FAIL arms=5 err=%s', tostring(errc)) end
      end
      radiant.events.listen_once(radiant, 'aoc:benchmark:world_ready', arm)
      radiant.events.listen_once(radiant, 'radiant:new_game', arm)
      radiant.events.listen_once(radiant, 'radiant:game_loaded', arm)
   end
end

return V449
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 8a3a1735
