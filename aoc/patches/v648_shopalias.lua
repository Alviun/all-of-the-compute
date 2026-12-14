--[[
   V-648 (gate v648_fix, default ON -- adds sellable goods, Alviun's explicit YES (C-986); kill switch
   mods.aoc.v648_fix; SP-only via lib.mp_gate). Composes with V-355's conversion seam.

   Route: ACE MercantileService:_load_merchant_data (mercantile_service.lua:232-233) loads each
   merchant's `shop` file and copies its shop_info; the merchant's shop stocks through ACE
   stock_shop -> _item_matches_inventory_spec (ace_shop.lua:48-91), which converts every explicit
   spec item with convert_to_canonical_path. Fifteen ACE trader shop files, all bound to normal
   merchants in data/mercantile/merchants/{provisions,exotic_goods,wilderness}.json, name 16 aliases
   in 54 item fields that no manifest registers; each converts to nil, so those entries can never
   match and the slow failing lookup repeats per catalog candidate (V-355 memoizes it).

   Fix: V-355's replica converts spec items through V355._canon(self, uri). This module wraps that
   function: an exact registered broken alias is converted as its registered target instead. Only
   pairs whose source still does not resolve and whose target does are armed at install; entity
   URIs are catalog aliases that always resolve, so they never match a key. Rarity, material
   filters, quantities, RNG, saved shop options and V-355's memo are unchanged. Without V-355
   installed this module stays off (no second matcher replica).

   Receipt: one bounded `V648 DELIVERED #1` at the first non-cell lookup where a corrected alias
   resolved (ACE: unresolved). Whether an item was then stocked is not claimed by the receipt.
]]

local MPGate = require 'lib.mp_gate'

local V648 = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v648'))

local _installed = false
local _c = { translated = 0, resolved = 0, delegated_mp = 0, cell_resolved = 0, delivered = 0, dropped = 0 }
V648.counters = _c
V648._cell_active = false

-- Broken alias -> registered target (ACE 0.9.6.22 manifests). Basis: namespace-only (logs, bear and
-- cougar jerky), ACE's containers:* rename of the same entity folders, millet_bale's food:millet path,
-- the boar_jerky typo, and red_fox_jerky as the only fox jerky.
V648.ALIASES = {
   ['stonehearth_ace:barrel_small'] = 'stonehearth_ace:containers:barrel:small',
   ['stonehearth_ace:tank_small'] = 'stonehearth_ace:containers:tank:small',
   ['stonehearth_ace:amphora'] = 'stonehearth_ace:containers:amphora',
   ['stonehearth_ace:amphora_blue'] = 'stonehearth_ace:containers:amphora_blue',
   ['stonehearth_ace:amphora_green'] = 'stonehearth_ace:containers:amphora_green',
   ['stonehearth_ace:amphora_red'] = 'stonehearth_ace:containers:amphora_red',
   ['stonehearth_ace:barrel'] = 'stonehearth_ace:containers:barrel',
   ['stonehearth_ace:tank'] = 'stonehearth_ace:containers:tank',
   ['stonehearth_ace:resources:wood:oak_log'] = 'stonehearth:resources:wood:oak_log',
   ['stonehearth_ace:resources:wood:juniper_log'] = 'stonehearth:resources:wood:juniper_log',
   ['stonehearth_ace:resources:wood:pine_log'] = 'stonehearth:resources:wood:pine_log',
   ['stonehearth:fox_jerky'] = 'stonehearth:red_fox_jerky',
   ['stonehearth:boarjerky'] = 'stonehearth:boar_jerky',
   ['stonehearth:bear_jerky'] = 'stonehearth_ace:bear_jerky',
   ['stonehearth_ace:food:wheat:millet_bale'] = 'stonehearth_ace:food:millet:millet_bale',
   ['stonehearth:cougar_jerky'] = 'stonehearth_ace:cougar_jerky',
}
V648._active = {}   -- the armed subset

local function _install()
   local Shop = radiant.mods.require('stonehearth.services.server.shop.shop')
   assert(type(Shop) == 'table' and rawget(Shop, '_sperf_v355') == true, 'V-355 seam not installed (v355_fix)')
   local V355 = require 'patches.v355_shop_uri'
   assert(type(V355) == 'table' and type(V355._canon) == 'function', 'V355._canon missing')
   assert(rawget(V355, '_v648_old_canon') == nil, 'already patched')
   local conv = radiant.resources.convert_to_canonical_path
   assert(type(conv) == 'function' and rawequal(conv, V355._pinned_conv), 'converter is not the V-355 pinned one')

   local active, n, drops = {}, 0, {}
   for src, dst in pairs(V648.ALIASES) do
      local a = conv(src)
      local b = conv(dst)
      if a == nil and type(b) == 'string' then
         active[src] = dst
         n = n + 1
      else
         _c.dropped = _c.dropped + 1
         drops[#drops + 1] = src .. (a ~= nil and ':now-registered' or ':target-unresolved')
      end
   end
   table.sort(drops)
   assert(n > 0, 'no armed pair (' .. table.concat(drops, ', ') .. ')')
   V648._active = active

   local old = V355._canon
   V355._v648_old_canon = old
   V355._canon = function(self, uri)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return old(self, uri)
      end
      local dst = type(uri) == 'string' and active[uri]
      if not dst then
         return old(self, uri)
      end
      _c.translated = _c.translated + 1
      local v = old(self, dst)   -- memoized by V-355 under the target key
      if type(v) == 'string' then
         if V648._cell_active or V355._cell_active then
            _c.cell_resolved = _c.cell_resolved + 1
         else
            _c.resolved = _c.resolved + 1
            if _c.delivered == 0 then
               _c.delivered = 1
               log:always('V648 DELIVERED #1 shop spec alias %s resolved through %s (ACE: unresolved)', uri, dst)
            end
         end
      end
      return v
   end
   return n, drops
end

-- V648CELL (gate v648_cell): every loaded ACE merchant whose shop entries name an armed alias. For each such
-- entry the registered target, offered as catalog candidate, must match through the live matcher (fix) and
-- not through ACE's original matcher (control); a candidate outside the targets must agree in both.
local function _run_cell()
   local Shop = radiant.mods.require('stonehearth.services.server.shop.shop')
   local mercantile = rawget(_G, 'stonehearth_ace') and stonehearth_ace.mercantile
   local all = mercantile and rawget(mercantile, '_all_merchants')
   local fails = {}
   local function check(cond, name) if not cond then fails[#fails + 1] = name end end
   if type(all) ~= 'table' or type(Shop._sperf_old_item_matches) ~= 'function' then
      log:always('V648CELL FAIL fails=[no merchant data or V-355 original matcher]')
      return
   end
   local shop = setmetatable({ _sv = { rarity = { common = true, uncommon = true, rare = true }, shopkeeper_level = 99 } }, { __index = Shop })
   local fixed, entries, merchants = 0, 0, {}
   V648._cell_active = true
   local ok, err = pcall(function()
      for key, data in pairs(all) do
         local inv = type(data) == 'table' and type(data.shop_info) == 'table' and data.shop_info.inventory
         for _, spec in pairs(inv and inv.entries or {}) do
            for _, item in ipairs(spec.items or {}) do
               local dst = V648._active[item]
               if dst then
                  entries = entries + 1
                  merchants[key] = true
                  shop._sperf_uri_cache = {}
                  local f = Shop._item_matches_inventory_spec(shop, spec, dst, {}, false)
                  shop._sperf_uri_cache = nil
                  local c = Shop._sperf_old_item_matches(shop, spec, dst, {}, false)
                  check(f == true and c == false, key .. ':' .. item .. ' fix=' .. tostring(f) .. ' control=' .. tostring(c))
                  if f == true and c == false then fixed = fixed + 1 end
               end
            end
         end
      end
   end)
   shop._sperf_uri_cache = nil
   V648._cell_active = false
   check(ok, 'cell body: ' .. tostring(err))
   check(entries > 0, 'no merchant names an armed alias')
   local m = 0
   for _ in pairs(merchants) do m = m + 1 end
   log:always('V648CELL %s merchants=%d alias_fields=%d fixed=%d delivered=%d%s', #fails == 0 and 'PASS' or 'FAIL', m, entries, fixed, _c.delivered,
      #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
end
V648._run_cell = _run_cell

function V648.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v648_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v648_fix', true) == false then
      log:always('PATCH v648_fix SKIPPED (kill switch mods.aoc.v648_fix=false)')
      return
   end
   if rawget(_G, 'stonehearth_ace') == nil then
      log:always('PATCH v648_fix SKIPPED (ACE not present)')
      return
   end
   local ok, n, drops = pcall(_install)
   if not ok then
      log:always('PATCH v648_fix SKIPPED err=%s', tostring(n))
      return
   end
   log:always('PATCH v648_fix INSTALLED (%d broken ACE shop aliases convert as their registered targets through V355._canon%s; MP delegates to V-355)',
      n, (#drops > 0) and (' dropped=[' .. table.concat(drops, ', ') .. ']') or '')
   pcall(function() require('lib.perf_counters').register('v648', _c) end)
   if radiant.util.get_config('v648_cell', false) == true then
      radiant.set_realtime_timer('aoc v648 cell', 46000, function()
         local cok, cerr = pcall(_run_cell)
         V648._cell_active = false
         if not cok then log:always('V648CELL FAIL err=%s', tostring(cerr)) end
      end)
   end
end

return V648
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 15fe839c
