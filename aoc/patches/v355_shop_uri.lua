--[[
   V355SHOPURI -- transient canonical-path memo for ACE shop stocking
   (V-355).

   ACE's stock_shop walks the whole buyable catalog for every shop
   inventory entry (ace_shop.lua:94-278) and every
   _item_matches_inventory_spec call converts the candidate URI plus
   every explicit spec URI again through native
   convert_to_canonical_path (ace_shop.lua:48-68,
   radiant/modules/resources.lua:53-55). The result depends only on
   the URI string and the resource generation, so one stock call may
   reuse successful string results without changing catalog, rarity or
   RNG order.

   Fix (gate v355_fix, default ON after G-1013's BUILD/TEST-GO for policy C;
   kill switch mods.aoc.v355_fix=false; SP-only via lib.mp_gate):
   pinned replica of ACE's _item_matches_inventory_spec (:48-91,
   verbatim except the two conversion sites) plus a stock_shop wrap
   that owns a transient uri-to-canonical map for exactly one stock
   call. The map is never published and is cleared unconditionally --
   also when the original throws, in which case the error is rethrown
   exactly once. Policy C (v355_memo_nil, default on): string results
   AND nil results are memoized for that one call -- several ACE shop
   items name aliases that do not resolve, and stock repeats that slow
   failing lookup for every catalog candidate. Native throws, other
   return types and out-of-call conversions are never memoized, and
   nothing is memoized unless radiant.resources.convert_to_canonical_path
   is still the pinned ACE function (an unknown wrapper is called as
   is). A reentrant stock_shop call runs the original body with the
   outer map SUSPENDED (G-386) and restored in finally. MPGate.latched_for('v355_fix')
   is the first branch of both wrapped bodies -> the captured originals.
   The rarity, filter, quantity, WeightedSet and RNG bodies are
   untouched; no alias is renamed and nothing is cached across calls.

   Receipt: one bounded `V355 DELIVERED #1` after the first real
   (non-cell) restock that completed and reused at least one memoized
   conversion. Restocks under V355._cell_active (cell, bench) never
   consume it.

   Cell (gate v355_cell): mechanical arms -- old-vs-new outcome parity
   across an alias/exact/duplicate/mismatch/rarity/shopkeeper/
   non-string matrix (each case pcall-compared so error parity counts
   too), cache hit accounting on repeat calls, wrapper success and
   fault paths both leaving cache=nil with the fault rethrown once,
   reentrancy taking the original path, and no memoization of failed
   conversions. The full shop/RNG/save digest and the positive
   walltime net are the booked bench legs.
]]

local MPGate = require 'lib.mp_gate'

local V355 = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v355'))

local _installed = false
local _c = { stocks = 0, faults = 0, conv_native = 0, conv_cached = 0, nil_cached = 0, conv_unpinned = 0,
             shadow_checked = 0, shadow_mismatch = 0, delegated_mp = 0, cell_stocks = 0, delivered = 0 }
V355.counters = _c
V355._cell_active = false

-- Pinned bodies (span + string.dump body hash): ACE's matcher and stock_shop, and ACE's Lua converter in front of the
-- native one (stonehearth_ace/radiant/modules/resources.lua overrides radiant's module).
local PINS = {
   matches = { 'ace_shop.lua', 48, 91, '51d69487:1413' },
   stock_shop = { 'ace_shop.lua', 94, 278, '6aba12a9:7235' },
   convert = { 'resources.lua', 58, 60, '43b3d029:178' },
}
V355.PINS = PINS
V355._pinned_conv = nil   -- the live converter that passed its pin at install

function V355.body_hash(fn)
   if type(fn) ~= 'function' or type(string.dump) ~= 'function' then return nil, 'no dump' end
   local ok, d = pcall(require('lib.body_dump').dump, fn)
   if not ok or type(d) ~= 'string' or #d < 21 then return nil, 'dump failed' end
   local sizet = d:byte(9)
   if sizet ~= 4 and sizet ~= 8 then return nil, 'unexpected size_t ' .. tostring(sizet) end
   local len = 0
   for k = sizet, 1, -1 do len = len * 256 + d:byte(12 + k) end
   local body = d:sub(12 + sizet + len + 1)
   if #body == 0 then return nil, 'empty body' end
   local h = 5381
   for k = 1, #body do
      h = (h * 33 + body:byte(k)) % 4294967296
   end
   return string.format('%08x:%d', h, #body)
end

local function _basename(short_src)
   local s = tostring(short_src):gsub('\\', '/')
   return (s:match('([^/]+)%.lua$') or s) .. '.lua'
end

local function _pin(fn, name)
   local p = PINS[name]
   assert(type(fn) == 'function', name .. ' missing')
   local d = debug.getinfo(fn, 'S')
   assert(_basename(d.short_src) == p[1] and d.linedefined == p[2] and d.lastlinedefined == p[3],
      name .. ' drifted: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   local h, why = V355.body_hash(fn)
   assert(h == p[4], name .. ' body differs: read ' .. tostring(h or why) .. ' pinned ' .. tostring(p[4]))
end
V355._pin = _pin

-- Digest-by-construction shadow (gate v355_shadow): the memo touches
-- ONLY the pure uri->canonical-path string function, so if every cache
-- hit equals a fresh native conversion, every downstream shop/RNG
-- decision receives identical inputs -- shop/RNG digest parity follows
-- by construction. The shadow verifies exactly that on the real
-- merchant carrier.
V355._shadow = false

-- Policy C (gate v355_memo_nil, default on): also memoize a nil result for the same one stock call. An alias that does
-- not resolve (ACE merchant data names several in the wrong namespace or not at all) takes the native slow path, and
-- stock repeats it for every catalog candidate. nil is as deterministic as a string within one call; a native throw
-- or any other return type is never memoized.
V355._memo_nil = true
local NIL_MARK = {}
V355.NIL_MARK = NIL_MARK

-- Conversion seam: memoizes string (and, under policy C, nil) results only while an owned stock_shop call holds the
-- transient map, and only through the pinned converter.
function V355._canon(self, uri)
   local conv = radiant.resources.convert_to_canonical_path
   local cache = self._sperf_uri_cache
   if cache == nil or type(uri) ~= 'string' then
      -- Outside an owned stock call, or a non-string key: stock path.
      return conv(uri)
   end
   if conv ~= V355._pinned_conv then
      -- an unknown wrapper replaced the converter after install: call it as is, memoize nothing
      _c.conv_unpinned = _c.conv_unpinned + 1
      return conv(uri)
   end
   local hit = cache[uri]
   if hit ~= nil then
      _c.conv_cached = _c.conv_cached + 1
      if hit == NIL_MARK then
         _c.nil_cached = _c.nil_cached + 1
         hit = nil
      end
      if V355._shadow then
         _c.shadow_checked = _c.shadow_checked + 1
         local fresh = conv(uri)
         if fresh ~= hit then
            _c.shadow_mismatch = _c.shadow_mismatch + 1
         end
      end
      return hit
   end
   _c.conv_native = _c.conv_native + 1
   local v = conv(uri)   -- A native throw propagates unchanged and is not memoized.
   if type(v) == 'string' then
      cache[uri] = v
   elseif v == nil and V355._memo_nil then
      cache[uri] = NIL_MARK
   end
   return v
end

-- Transactional install body (V-302 adoption).
function V355.txn_body(t)
   local Shop
   t:preflight(function()
      Shop = radiant.mods.require('stonehearth.services.server.shop.shop')
      assert(type(Shop) == 'table', 'Shop saknas')
      assert(type(Shop._item_matches_inventory_spec) == 'function', '_item_matches_inventory_spec saknas')
      assert(type(Shop.stock_shop) == 'function', 'stock_shop saknas')
      assert(type(radiant.resources.convert_to_canonical_path) == 'function', 'convert_to_canonical_path saknas')
      assert(rawget(Shop, '_sperf_v355') == nil, 'already patched')
      -- Both live bodies must be ACE's exact ones (ACE mixes AceShop into Shop), and the converter ACE's Lua front.
      _pin(Shop._item_matches_inventory_spec, 'matches')
      _pin(Shop.stock_shop, 'stock_shop')
      _pin(radiant.resources.convert_to_canonical_path, 'convert')
   end)
   t:mut(V355, '_pinned_conv', radiant.resources.convert_to_canonical_path)
   t:sentinel(Shop, '_sperf_v355', true)
   t:fault('after_sentinel')

   -- Replica of _item_matches_inventory_spec (ace_shop.lua:48-91):
   -- verbatim except the two conversion sites go through V355._canon.
   t:mut(Shop, '_sperf_old_item_matches', Shop._item_matches_inventory_spec)
   t:mut(Shop, '_item_matches_inventory_spec', function(self, inventory_spec, uri, entity_description, is_material_sellable)
      if MPGate.latched_for('v355_fix') then
         return Shop._sperf_old_item_matches(self, inventory_spec, uri, entity_description, is_material_sellable)
      end
      -- check if entity matches shop rarity
      local rarities = self._sv.rarity
      if entity_description.rarity then
         if not rarities[entity_description.rarity] then
            return false
         end
      end

      local matches = false
      -- check if the entity in the list of items
      if inventory_spec.items then
         local entity_path = V355._canon(self, uri)   -- V-355: transient memo.
         for _, sellable_uri in ipairs(inventory_spec.items) do
            local item_path = V355._canon(self, sellable_uri)   -- V-355: transient memo.
            if item_path == entity_path then
               matches = true
               break
            end
         end
      end

      if not matches then
         -- check if the entity passes any filter
         if is_material_sellable and inventory_spec.items_matching then
            for key, filter in pairs(inventory_spec.items_matching) do
               if stonehearth.shop:inventory_filter_fn(entity_description, filter) then
                  matches = true
                  break
               end
            end
         end
      end

      if not matches then
         return false
      end

      if entity_description.shopkeeper_level and entity_description.shopkeeper_level > self._sv.shopkeeper_level then
         return false
      end

      return true
   end)
   t:fault('after_matches')

   -- stock_shop wrap: owns the transient map for exactly one call.
   t:mut(Shop, '_sperf_old_stock_shop', Shop.stock_shop)
   t:mut(Shop, 'stock_shop', function(self, ...)
      if MPGate.latched_for('v355_fix') then
         _c.delegated_mp = _c.delegated_mp + 1
         return self._sperf_old_stock_shop(self, ...)
      end
      -- Explicit depth state (G-391): only depth 1 ever owns a map.
      -- The earlier cache-nil test broke at depth 2+: with the outer
      -- map suspended, a nested call looked outermost and created its
      -- OWN map. Every depth > 1 is genuinely original -- suspend
      -- whatever map is visible, run old, restore in finally, rethrow
      -- exactly once.
      local depth = (self._sperf_stock_depth or 0) + 1
      self._sperf_stock_depth = depth
      if depth > 1 then
         local outer = self._sperf_uri_cache
         self._sperf_uri_cache = nil
         local res = { pcall(self._sperf_old_stock_shop, self, ...) }
         self._sperf_uri_cache = outer
         self._sperf_stock_depth = depth - 1
         if not res[1] then
            _c.faults = _c.faults + 1
            error(res[2], 0)
         end
         return unpack(res, 2, table.maxn(res))
      end
      _c.stocks = _c.stocks + 1
      local h0, n0 = _c.conv_cached, _c.nil_cached
      self._sperf_uri_cache = {}
      local res = { pcall(self._sperf_old_stock_shop, self, ...) }
      -- Unconditional clear: the map never outlives one stock call.
      self._sperf_uri_cache = nil
      self._sperf_stock_depth = 0
      if not res[1] then
         _c.faults = _c.faults + 1
         error(res[2], 0)   -- Rethrown exactly once.
      end
      -- receipt only after the restock completed, and only for a real one that reused a memoized conversion
      if V355._cell_active then
         _c.cell_stocks = _c.cell_stocks + 1
      elseif _c.delivered == 0 and _c.conv_cached > h0 then
         _c.delivered = 1
         log:always('V355 DELIVERED #1 shop restock reused %d memoized canonical-path conversions (%d of them failed aliases) instead of converting again',
            _c.conv_cached - h0, _c.nil_cached - n0)
      end
      return unpack(res, 2, table.maxn(res))
   end)
   t:commit()
end

local function _install()
   local TXN = require 'lib.txn_install'
   local ok, err = TXN.run('v355_fix', V355.txn_body)
   if not ok then
      error(err, 0)
   end
end

pcall(function()
   require('lib.txn_registry').add{
      name = 'v355_fix',
      body = V355.txn_body,
      faults = { 'after_sentinel', 'after_matches' },
      is_stock = function()
         local Shop = radiant.mods.require('stonehearth.services.server.shop.shop')
         return rawget(Shop, '_sperf_v355') == nil
            and debug.getinfo(Shop._item_matches_inventory_spec, 'S').short_src:find('ace_shop', 1, true) ~= nil
      end,
      is_installed = function()
         local Shop = radiant.mods.require('stonehearth.services.server.shop.shop')
         return rawget(Shop, '_sperf_v355') == true
            and debug.getinfo(Shop._item_matches_inventory_spec, 'S').short_src:find('aoc/patches/', 1, true) ~= nil
            and debug.getinfo(Shop.stock_shop, 'S').short_src:find('aoc/patches/', 1, true) ~= nil
      end,
   }
end)

-- ==========================================================================
-- Mechanical cell (gate v355_cell).
-- ==========================================================================
local BED = 'stonehearth:furniture:comfy_bed'

local function _mk_shop(Shop)
   return setmetatable({
      _sv = { rarity = { common = true }, shopkeeper_level = 2 },
   }, { __index = Shop })
end

local function _run_cell()
   local Shop = radiant.mods.require('stonehearth.services.server.shop.shop')
   local fails = {}
   local function check(cond, name)
      if not cond then fails[#fails + 1] = name end
   end
   if rawget(Shop, '_sperf_v355') == nil then
      log:always('V355CELL FAIL fails=[fixen inte installerad (v355_fix=true kravs)]')
      return
   end
   local old_matches = Shop._sperf_old_item_matches
   local d0 = _c.delivered

   -- Arm 1: outcome parity (result or error) across the URI matrix,
   -- with and without an active cache.
   local matrix = {
      { name = 'exact-alias', spec = { items = { BED } }, uri = BED, desc = {}, mat = false },
      { name = 'mismatch', spec = { items = { BED } }, uri = 'stonehearth:decoration:wall_lantern', desc = {}, mat = false },
      { name = 'duplicate-items', spec = { items = { BED, BED } }, uri = BED, desc = {}, mat = false },
      { name = 'rarity-gate', spec = { items = { BED } }, uri = BED, desc = { rarity = 'rare' }, mat = false },
      { name = 'shopkeeper-gate', spec = { items = { BED } }, uri = BED, desc = { shopkeeper_level = 5 }, mat = false },
      { name = 'filter-skipped', spec = { items_matching = { any = {} } }, uri = BED, desc = {}, mat = false },
      { name = 'nil-uri', spec = { items = { BED } }, uri = nil, desc = {}, mat = false },
   }
   for _, case in ipairs(matrix) do
      local si = _mk_shop(Shop)
      local sok, sres = pcall(old_matches, si, case.spec, case.uri, case.desc, case.mat)
      local pi = _mk_shop(Shop)
      pi._sperf_uri_cache = {}
      local pok, pres = pcall(Shop._item_matches_inventory_spec, pi, case.spec, case.uri, case.desc, case.mat)
      pi._sperf_uri_cache = nil
      local pi2 = _mk_shop(Shop)
      local p2ok, p2res = pcall(Shop._item_matches_inventory_spec, pi2, case.spec, case.uri, case.desc, case.mat)
      check(sok == pok and (not sok or sres == pres)
         and sok == p2ok and (not sok or sres == p2res),
         'arm1/' .. case.name .. ': paritet old=' .. tostring(sres) .. ' new=' .. tostring(pres))
   end

   -- Arm 2: repeat call under one active map hits the cache and keeps
   -- the result stable.
   local ci = _mk_shop(Shop)
   ci._sperf_uri_cache = {}
   local spec = { items = { BED } }
   local n0, h0 = _c.conv_native, _c.conv_cached
   local r1 = Shop._item_matches_inventory_spec(ci, spec, BED, {}, false)
   local n1 = _c.conv_native
   local r2 = Shop._item_matches_inventory_spec(ci, spec, BED, {}, false)
   check(r1 == true and r2 == true and n1 > n0
      and _c.conv_native == n1 and _c.conv_cached >= h0 + 2,
      'arm2: andra anropet gar helt pa cache')
   ci._sperf_uri_cache = nil

   -- Arm 3: wrapper success path -- map exists during the call, is
   -- cleared after, and return values pass through.
   local wi = _mk_shop(Shop)
   wi._sperf_old_stock_shop = function(s)
      s._sperf_probe = (s._sperf_uri_cache ~= nil)
      return 'ok1', 'ok2'
   end
   local a, b = wi:stock_shop()
   check(a == 'ok1' and b == 'ok2' and wi._sperf_probe == true
      and wi._sperf_uri_cache == nil,
      'arm3: success rensar mapen + returer passerar')

   -- Arm 4: wrapper fault path -- map cleared, error rethrown once.
   local fi = _mk_shop(Shop)
   fi._sperf_old_stock_shop = function() error('v355boom') end
   local f0 = _c.faults
   local fok, ferr = pcall(fi.stock_shop, fi)
   check(not fok and tostring(ferr):find('v355boom', 1, true) ~= nil
      and fi._sperf_uri_cache == nil and _c.faults == f0 + 1,
      'arm4: fault rensar mapen + kastas om exakt en gang')

   -- Arm 5 (G-386): a reentrant stock call runs with the outer map
   -- SUSPENDED (genuinely original path), and the outer map -- same
   -- table, same contents -- is restored after the nested call.
   local ri = _mk_shop(Shop)
   local depth = 0
   local outer_seen, nested_seen, restored_seen
   ri._sperf_old_stock_shop = function(s)
      depth = depth + 1
      if depth == 1 then
         outer_seen = s._sperf_uri_cache
         outer_seen['aoc:marker'] = '/kept'
         s:stock_shop()   -- Reentrant: must suspend the outer map.
         restored_seen = s._sperf_uri_cache
      else
         nested_seen = s._sperf_uri_cache
      end
      return depth
   end
   local s0 = _c.stocks
   ri:stock_shop()
   check(depth == 2 and _c.stocks == s0 + 1 and ri._sperf_uri_cache == nil,
      'arm5: reentrans gar originalvagen med EN agd stock')
   check(outer_seen ~= nil and nested_seen == nil
      and restored_seen == outer_seen
      and restored_seen['aoc:marker'] == '/kept',
      'arm5b: yttre mapen suspenderad i nested och exakt aterstalld')

   -- Arm 5c (G-386): a nested fault restores-then-rethrows; the outer
   -- wrapper then clears and rethrows exactly once.
   local fi2 = _mk_shop(Shop)
   local depth2 = 0
   fi2._sperf_old_stock_shop = function(s)
      depth2 = depth2 + 1
      if depth2 == 1 then
         s:stock_shop()   -- Nested call throws below.
      end
      error('v355nested')
   end
   local f2 = _c.faults
   local fok2, ferr2 = pcall(fi2.stock_shop, fi2)
   check(not fok2 and tostring(ferr2):find('v355nested', 1, true) ~= nil
      and fi2._sperf_uri_cache == nil and _c.faults == f2 + 2,
      'arm5c: nested fault aterstall+rethrow, yttre clear+rethrow')

   -- Arm 5d (G-391): third-level reentrance NEVER creates a map --
   -- the depth state, not cache visibility, decides ownership.
   local ti = _mk_shop(Shop)
   local d3seen = {}
   local depth3 = 0
   ti._sperf_old_stock_shop = function(s)
      depth3 = depth3 + 1
      d3seen[depth3] = s._sperf_uri_cache
      if depth3 < 3 then s:stock_shop() end
      return depth3
   end
   ti:stock_shop()
   check(d3seen[1] ~= nil and d3seen[2] == nil and d3seen[3] == nil
      and ti._sperf_uri_cache == nil and ti._sperf_stock_depth == 0,
      'arm5d: djup 2 och 3 far aldrig egen map')

   -- Arm 6 (policy C): through a stub converter that is also the pinned one, a nil result is memoized and returned as
   -- nil on the hit; a throw and a non-string/non-nil result are never memoized; an unknown wrapper memoizes nothing.
   local R = radiant.resources
   -- the shadow re-converts on every hit, so it is off for the exact call counts below and restored after
   local real_conv, real_pin, real_memo, real_shadow = R.convert_to_canonical_path, V355._pinned_conv, V355._memo_nil, V355._shadow
   V355._shadow = false
   local ok6, err6 = pcall(function()
      local calls = 0
      local stub = function(u)
         calls = calls + 1
         if u == 'aoc:v355:throws' then error('v355 conv throw') end
         if u == 'aoc:v355:number' then return 7 end
         return nil
      end
      R.convert_to_canonical_path, V355._pinned_conv, V355._memo_nil = stub, stub, true
      local ni = _mk_shop(Shop)
      ni._sperf_uri_cache = {}
      local a1 = V355._canon(ni, 'aoc:v355:nil')
      local a2 = V355._canon(ni, 'aoc:v355:nil')
      check(a1 == nil and a2 == nil and calls == 1 and ni._sperf_uri_cache['aoc:v355:nil'] == NIL_MARK,
         'arm6a: nil memoiseras som markor och ges tillbaka som nil')
      local tok = pcall(V355._canon, ni, 'aoc:v355:throws')
      local tok2 = pcall(V355._canon, ni, 'aoc:v355:throws')
      check(not tok and not tok2 and ni._sperf_uri_cache['aoc:v355:throws'] == nil and calls == 3,
         'arm6b: kast memoiseras aldrig')
      local num = V355._canon(ni, 'aoc:v355:number')
      check(num == 7 and ni._sperf_uri_cache['aoc:v355:number'] == nil, 'arm6c: annan returtyp memoiseras inte')
      V355._pinned_conv = real_conv   -- the live converter is now an unknown wrapper
      local u0 = _c.conv_unpinned
      V355._canon(ni, 'aoc:v355:other')
      V355._canon(ni, 'aoc:v355:other')
      check(ni._sperf_uri_cache['aoc:v355:other'] == nil and _c.conv_unpinned == u0 + 2, 'arm6d: okand wrapper memoiseras inte')
      ni._sperf_uri_cache = nil
   end)
   R.convert_to_canonical_path, V355._pinned_conv, V355._memo_nil, V355._shadow = real_conv, real_pin, real_memo, real_shadow
   check(ok6, 'arm6: ' .. tostring(err6))
   check(_c.delivered == d0, 'provenance: cellens restocks tar aldrig kvittot')

   log:always('V355CELL %s arms=19 conv_native=%d conv_cached=%d%s',
      #fails == 0 and 'PASS' or 'FAIL', _c.conv_native, _c.conv_cached,
      #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
end

V355._run_cell = _run_cell   -- the offline test drives the same arms

-- Live leg (gate v355_live): REAL stock_shop against the REAL catalog
-- via the stock shop service, using a production shop-encounter
-- inventory. The mechanical cell owns exact parity; this leg owns
-- realism -- fewer native conversions, positive walltime, clean cache
-- lifecycle, and a plausible stocked inventory. RNG draws differ per
-- stocking, so item COUNTS are reported, never compared exactly.
local function _run_liveleg()
   local Shop = radiant.mods.require('stonehearth.services.server.shop.shop')
   if rawget(Shop, '_sperf_v355') == nil then
      log:always('V355LIVE FAIL fails=[fixen inte installerad (v355_fix=true kravs)]')
      return
   end
   local clock = require('lib.sub_profiler').pick_clock(2000, 0.0001)
   local enc = radiant.resources.load_json('/stonehearth/data/gm/campaigns/trader/arcs/encounters/tier_1_shops/farming_shop_1.json')
   local options = enc and enc.shop_info and enc.shop_info.inventory
   if not options or not options.entries then
      log:always('V355LIVE FAIL fails=[shopoptions saknas i encountern]')
      return
   end

   V355._cell_active = true
   local shop = stonehearth.shop:create_shop('player_1', 'aoc v355 live', options)
   local function count_items(s)
      local n = 0
      for _ in pairs(s._sv.shop_inventory or {}) do n = n + 1 end
      return n
   end

   -- Timed LIVE restock (memoized matcher under the owned map).
   local n0, c0 = _c.conv_native, _c.conv_cached
   local t0 = clock and clock() or 0
   shop:stock_shop()
   local t1 = clock and clock() or 0
   local items_live = count_items(shop)
   local nA, cA = _c.conv_native - n0, _c.conv_cached - c0
   local cache_clean = shop._sperf_uri_cache == nil

   -- Timed STOCK restock: the captured original body directly -- no
   -- owned map, so every conversion goes native (uncounted by design).
   local t2 = clock and clock() or 0
   Shop._sperf_old_stock_shop(shop)
   local t3 = clock and clock() or 0
   local items_stock = count_items(shop)

   pcall(function() stonehearth.shop:destroy_shop(shop) end)
   V355._cell_active = false

   log:always('V355LIVE %s fast=%.1fms stock=%.1fms items_live=%d items_stock=%d native=%d cached=%d cache_clean=%s shadow=%d/%d',
      (cache_clean and items_live > 0 and items_stock > 0
         and _c.shadow_mismatch == 0) and 'PASS' or 'FAIL',
      clock and (t1 - t0) * 1000 or -1, clock and (t3 - t2) * 1000 or -1,
      items_live, items_stock, nA, cA, tostring(cache_clean),
      _c.shadow_checked, _c.shadow_mismatch)
end

-- Bench (started by the cell route aoc:drive_v355 'bench'; preregistered order-balanced pair for the R-355 reopen
-- rule; needs v355_fix=true). Every ACE merchant the
-- mercantile service loaded (sorted keys) gets one real shop (create_shop stocks it once: warm-up, not timed), then
-- three timed restocks of that shop in a rotating arm order (all six permutations in turn):
--   A  ACE's original stock_shop with ACE's original matcher (native conversion every call)
--   B  the memo wrapper, string results only (the retired R-355 policy)
--   C  the memo wrapper, string and nil results (_memo_nil)
-- One merchant per realtime callback keeps the game loop running between merchants. Every restock draws RNG, so
-- inventories differ between arms; timing, native conversion counts and errors are what is compared.
local PERMS = { 'ABC', 'BCA', 'CAB', 'ACB', 'BAC', 'CBA' }
local function _run_bench()
   local Shop = radiant.mods.require('stonehearth.services.server.shop.shop')
   local mercantile = rawget(_G, 'stonehearth_ace') and stonehearth_ace.mercantile
   local all = mercantile and rawget(mercantile, '_all_merchants')
   if rawget(Shop, '_sperf_v355') == nil or type(all) ~= 'table' or not (_host and _host.get_realtime_us) then
      log:always('V355BENCH FAIL fails=[fix not installed, no merchant data or no microsecond clock]')
      return
   end
   local keys = {}
   for key, data in pairs(all) do
      if type(data) == 'table' and type(data.shop_info) == 'table' and type(data.shop_info.inventory) == 'table' then
         keys[#keys + 1] = key
      end
   end
   table.sort(keys)
   local sum = { A = 0, B = 0, C = 0 }
   local nat = { A = 0, B = 0, C = 0 }
   local errs, done = 0, 0
   local orig_matches = Shop._sperf_old_item_matches
   local replica = rawget(Shop, '_item_matches_inventory_spec')
   local function us() return require('lib.clock_us').now_us() end   -- V-1197

   local function one(i)
      local key = keys[i]
      local data = all[key]
      local options = radiant.shallow_copy(data.shop_info.inventory)
      options.merchant_options = data.shoptions or {}
      local ok_c, shop = pcall(function() return stonehearth.shop:create_shop('player_1', 'aoc v355 bench', options) end)
      if not ok_c or not shop then
         errs = errs + 1
         log:always('V355BENCH ROW i=%d key=%s err=create %s', i, key, tostring(shop))
         return
      end
      local perm = PERMS[(i - 1) % #PERMS + 1]
      local ms, nv, err = {}, {}, nil
      for k = 1, 3 do
         local arm = perm:sub(k, k)
         local n0 = _c.conv_native
         local t0, ok, e
         if arm == 'A' then
            rawset(Shop, '_item_matches_inventory_spec', orig_matches)
            t0 = us()
            ok, e = pcall(Shop._sperf_old_stock_shop, shop)
            ms[arm] = (us() - t0) / 1000
            rawset(Shop, '_item_matches_inventory_spec', replica)
         else
            local policy = V355._memo_nil
            V355._memo_nil = (arm == 'C')
            t0 = us()
            ok, e = pcall(shop.stock_shop, shop)
            ms[arm] = (us() - t0) / 1000
            V355._memo_nil = policy
         end
         nv[arm] = _c.conv_native - n0
         if not ok then err = (err or '') .. arm .. ':' .. tostring(e) .. ' ' end
      end
      pcall(function() stonehearth.shop:destroy_shop(shop) end)
      if err then
         errs = errs + 1
      else
         done = done + 1
         for _, arm in ipairs({ 'A', 'B', 'C' }) do
            sum[arm] = sum[arm] + ms[arm]
            nat[arm] = nat[arm] + nv[arm]
         end
      end
      log:always('V355BENCH ROW i=%d key=%s perm=%s A=%.2f B=%.2f C=%.2f natB=%d natC=%d err=%s', i, key, perm,
         ms.A or -1, ms.B or -1, ms.C or -1, nv.B or -1, nv.C or -1, tostring(err))
   end

   local i = 0
   local function step()
      i = i + 1
      if i > #keys then
         log:always('V355BENCH DONE merchants=%d timed=%d errors=%d sumA=%.1f sumB=%.1f sumC=%.1f natB=%d natC=%d shadow=%d/%d',
            #keys, done, errs, sum.A, sum.B, sum.C, nat.B, nat.C, _c.shadow_checked, _c.shadow_mismatch)
         return
      end
      V355._cell_active = true   -- bench restocks (and create_shop's warm-up) never take the receipt
      local ok, e = pcall(one, i)
      V355._cell_active = false
      if not ok then
         errs = errs + 1
         log:always('V355BENCH ROW i=%d key=%s err=%s', i, tostring(keys[i]), tostring(e))
      end
      radiant.set_realtime_timer('aoc v355 bench', 1500, step)
   end
   log:always('V355BENCH START merchants=%d perms=%s', #keys, table.concat(PERMS, ','))
   step()
   return #keys
end
V355.run_bench = _run_bench

function V355.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v355_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v355_fix', true) == false then
      log:always('PATCH v355_fix SKIPPED (kill switch mods.aoc.v355_fix=false)')
      return
   end
   if rawget(_G, 'stonehearth_ace') == nil then
      log:always('PATCH v355_fix SKIPPED (ACE not present)')
      return
   end
   V355._shadow = radiant.util.get_config('v355_shadow', false) == true
   V355._memo_nil = radiant.util.get_config('v355_memo_nil', true) ~= false
   local ok, err = pcall(_install)
   log:always('PATCH v355_fix %s%s',
      ok and ('INSTALLED (transient shop URI canonical-path memo per restock; policy ' .. (V355._memo_nil and 'C: string+nil' or 'B: string') .. '; MP delegates to stock)') or 'SKIPPED',
      ok and '' or (' err=' .. tostring(err)))
   if not ok then
      return
   end
   pcall(function()
      local PC = require 'lib.perf_counters'
      PC.register('v355', _c)
   end)
   if radiant.util.get_config('v355_live', false) == true then
      radiant.set_realtime_timer('sperf v355 live', 50000, function()
         local lok, lerr = pcall(_run_liveleg)
         V355._cell_active = false
         if not lok then
            log:always('V355LIVE FAIL err=%s', tostring(lerr))
         end
      end)
   end
   if radiant.util.get_config('v355_cell', false) == true then
      radiant.set_realtime_timer('sperf v355 cell', 45000, function()
         V355._cell_active = true
         local cok, cerr = pcall(_run_cell)
         V355._cell_active = false
         if not cok then
            log:always('V355CELL FAIL err=%s', tostring(cerr))
         end
      end)
   end
end

return V355
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 49c0d45d
