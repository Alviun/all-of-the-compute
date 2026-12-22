--[[
   V-098 candidate (gate v098_lazy_matmap, default OFF, under the patches_enabled master; server only; not installed).

   ACE's CatalogService:initialize (stonehearth_ace/services/server/catalog/catalog_service.lua:16-47) fills
   _materials_to_matching_uris with one table per subset id of every entity's material tags (Material.material_subsets:
   2^n - 1 ids for n tags) holding that entity's iconic and root uri. After the catalog is built this module replays
   load_catalog's callback order, records (root uri, iconic uri, the entity Material's subset table) per entity, proves
   the records rebuild EVERY stock entry with the same keys, values and pairs order (partitioned full rebuild), and then
   replaces the map by an owned proxy whose __index builds a requested entry with the stock insertion sequence.

   Consumer contract (supported = identical to stock):
     - map[id] through the getter or a held alias of the map: the stock entry (keys, values, pairs order), nil for an
       id no entity provides; built entries are cached, so identity is stable from the first read on.
     - rawget(map, id) after map[id] was read once; pairs/next/rawget on an entry; writes into an entry persist (as
       stock).
     NOT transparent while lazy: pairs/next over the whole map, rawget of an id not read yet, getmetatable(map).
     Known consumers (craft_order.lua:216-218, ace_craft_order.lua:367-369/430-432, ace_farming_service.lua:222-224,
     find_field_to_fertilize_with_quality_fertilizer.lua:21-23, aoc v133_cachegate/v350_fix/v643_feasibility) use
     only the supported forms; v643 is order-sensitive (first N uris), hence the full order proof. A mod that walks
     the whole map must not run with this gate on.

   Ownership: the proxy is owned by one generation. Multiplayer latch (or a failed latch restore) completes the OWNED
   proxy in place -- remaining entries built in stock order, built entries kept with their identity and mutations, the
   metatable removed -- so the field and every held alias become the full stock-identical map. The service field is
   written once, at commit, and only while it still holds the verified stock map; it is never written again, so a
   foreign replacement is never overwritten. Refused (stock kept) when an entity/type catalog script is enabled, a
   catalog/resources/material function drifted, or a native resource function is foreign.
   Nothing here is saved or remoted: the server catalog keeps the map in a plain field, not in _sv.
   Diagnostic gate v098_pin_census (default off, independent of every other gate) logs one V098PIN row per pinned or
   called function, class dispatcher and native entry point at install and arms nothing.
]]

local V098 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v098'))
local _installed = false
local _c = { records = 0, stock_ids = 0, stock_pairs = 0, verify_ms = -1, built = 0, built_uris = 0, absent = 0,
             receipt_err = 0, completed = 0, complete_err = 0, restore_stale = 0, delivered = 0 }
V098.counters = _c
V098.ABSENT_CAP = 4096      -- negative-cached numeric ids; beyond it a miss is recomputed, never stored
V098.VERIFY_PARTS = 4       -- full order proof in this many passes (transient memory ~ 1/parts of the map)

local CS_FILES = { 'stonehearth_ace/services/server/catalog/catalog_service.lua',
                   'stonehearth/services/server/catalog/catalog_service.lua' }
local CL_FILES = { 'stonehearth_ace/lib/catalog/catalog_lib.lua', 'stonehearth/lib/catalog/catalog_lib.lua' }
-- radiant.resources as the game loads it: ACE overrides radiant/modules/resources.lua (manifest.json:7565) with
-- stonehearth_ace/radiant/modules/resources.lua (load_json gains replace_existing_cache; same caching for the
-- defaults the catalog uses). All four functions must match ONE variant; anything else is refused.
V098.RES_VARIANTS = {
   ace = { files = { 'stonehearth_ace/radiant/modules/resources.lua' },
           get_mod_list = { 24, 26, '1a08c21f:113' }, load_json = { 28, 45, 'f1db75b4:582' },
           load_manifest = { 47, 56, '66826ae4:265' }, convert_to_canonical_path = { 58, 60, '43b3d029:178' } },
   stock = { files = { 'radiant/modules/resources.lua' },
             get_mod_list = { 19, 21, '5647691c:113' }, load_json = { 23, 40, '796ee0d9:527' },
             load_manifest = { 42, 51, '1556d014:265' }, convert_to_canonical_path = { 53, 55, 'e7192d1c:178' } },
}
V098.RES_FNS = { 'get_mod_list', 'load_json', 'load_manifest', 'convert_to_canonical_path' }
local UTIL_FILES = { 'radiant/lib/util.lua' }
local MAT_FILES = { 'stonehearth/components/material/material.lua', 'components/material/material.lua' }
-- owner, name, { files, linedefined, lastlinedefined, body hash } as the game loads them (ACE 0.9.6.22). Every pin is
-- read with rawget from the owner. Under unclasslib (ACE overrides radiant/lib/unclasslib.lua, whose class
-- __newindex renames a user __init to __user_init, :83-89/112-135), Material.__init read through the class is the
-- generic class_mt:__init dispatcher, so Material's own constructor is pinned as the raw __user_init. The replay and
-- verify never call Material; the pin only binds that existing subset tables are never rewritten (Material.__init ->
-- generate_subset_cache creates a table for a new hash only, material.lua:9-30/60-62).
V098.PINS = {
   { 'CS', 'initialize', CS_FILES, 6, 48, '5dc0645c:1705' },
   { 'CS', 'get_materials_to_matching_uris', CS_FILES, 58, 60, 'e8610e9b:118' },
   { 'CS', 'get_material_object', CS_FILES, 108, 115, 'fdd4c9cd:316' },
   { 'CL', 'load_catalog', CL_FILES, 32, 135, '05aafc14:4267' },
   { 'CL', '_load_json', CL_FILES, 148, 158, '35f0f720:432' },
   { 'CL', '_update_catalog_data', CL_FILES, 173, 175, '6532096f:291' },
   { 'CL', '_add_catalog_description', CL_FILES, 177, 563, '9cfc12b2:14478' },
   { 'UTIL', 'merge_into_table', UTIL_FILES, 279, 284, '2ad98c2a:303' },
   { 'MAT', '__user_init', MAT_FILES, 33, 67, 'a7bce071:1445' },
}

function V098.body_hash(fn)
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

local function _src(fn)
   local d = debug.getinfo(fn, 'S')
   return tostring(d.source or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower(), d
end

function V098.matches(fn, pin)
   if type(fn) ~= 'function' then return false, 'missing' end
   local src, d = _src(fn)
   local file_ok = false
   for _, f in ipairs(pin[3]) do
      if src:sub(-#f) == f then file_ok = true end
   end
   local h = V098.body_hash(fn)
   if file_ok and d.linedefined == pin[4] and d.lastlinedefined == pin[5] and h == pin[6] then return true end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(h)
end

-- A native resource entry point: a C function, or exactly AOC's res_probe timing wrapper (G-1070): the pinned wrapper
-- body, registered in res_probe's own wrapper -> original registry, whose original is itself a C function. A path
-- match alone is never enough.
V098.RES_PROBE_PIN = { 'ResProbe', 'res wrapper', { 'aoc/monitor/res_probe.lua' }, 921, 921, 'bccaf6c1:271' }

local function _res_originals()
   local ok, rp = pcall(function()
      local m = require 'monitor.res_probe'   -- not a tail call: env.lua resolves the requiring module from this frame
      return m
   end)
   if ok and type(rp) == 'table' and type(rp.res_originals) == 'table' then return rp.res_originals end
   return nil
end

function V098.native_ok(fn, originals)
   if type(fn) ~= 'function' then return false end
   local _, d = _src(fn)
   if d.what == 'C' then return true end
   if not V098.matches(fn, V098.RES_PROBE_PIN) then return false end
   originals = originals or _res_originals()
   local orig = type(originals) == 'table' and rawget(originals, fn) or nil
   if type(orig) ~= 'function' then return false end
   local _, od = _src(orig)
   return od.what == 'C'
end

-- The name of the radiant.resources variant all four replay-relevant functions match, or nil.
function V098.res_variant(RES)
   if type(RES) ~= 'table' then V098._res_why = 'missing'; return nil end
   local whys = {}
   for _, vname in ipairs({ 'ace', 'stock' }) do
      local v = V098.RES_VARIANTS[vname]
      local all = true
      for _, fname in ipairs(V098.RES_FNS) do
         local p = v[fname]
         local ok, why = V098.matches(rawget(RES, fname), { 'RES', fname, v.files, p[1], p[2], p[3] })
         if not ok then
            all = false
            whys[#whys + 1] = vname .. '.' .. fname .. '=' .. tostring(why)
            break
         end
      end
      if all then return vname end
   end
   V098._res_why = table.concat(whys, '; ')
   return nil
end

-- Refusals for shapes the side-effect-free replay cannot reproduce. owners = { CS, CL, RES, UTIL, MAT }.
function V098.guard(owners, deps)
   for _, pin in ipairs(V098.PINS) do
      local owner = owners[pin[1]]
      assert(type(owner) == 'table', pin[1] .. ' missing')
      local fn = rawget(owner, pin[2])
      if pin[1] == 'CL' and pin[2] == '_load_json' then fn = V098.v785_original(owner, fn) end
      if pin[1] == 'CL' and pin[2] == '_update_catalog_data' then fn = V098.v1124_original(owner, fn) end
      if pin[1] == 'MAT' and pin[2] == '__user_init' then fn = V098.v529_original(owner, fn) end
      local ok, why = V098.matches(fn, pin)
      assert(ok, pin[1] .. '.' .. pin[2] .. ' drifted: ' .. tostring(why))
   end
   assert(V098.res_variant(owners.RES), 'radiant.resources is neither the ACE override nor stock: ' .. tostring(V098._res_why))
   local res = deps.native_res
   assert(type(res) == 'table', 'native resources missing')
   local native_ok = deps.native_ok or V098.native_ok
   for _, name in ipairs({ 'load_json', 'convert_to_canonical_path', 'load_manifest' }) do
      assert(native_ok(res[name]), 'native ' .. name .. ' is foreign')
   end
   local scripts = owners.RES.load_json('stonehearth_ace/scripts/catalog_scripts.json')
   if type(scripts) == 'table' then
      for _, kind in ipairs({ 'entity_scripts', 'type_scripts' }) do
         for script, run in pairs(scripts[kind] or {}) do
            assert(not run or V098.aoc_script_inert(script), 'catalog ' .. kind .. ' enabled: ' .. tostring(script))
         end
      end
   end
end

-- V-785 replaces catalog_lib._load_json by a resolver that returns the original's result for every input (its census
-- and suite); the pin then applies to the original it registered, and only for exactly that registered wrapper.
function V098.v785_original(cl, fn)
   local reg = rawget(cl, '__v785')
   if type(reg) == 'table' and fn ~= nil and reg.wrapper == fn and type(reg.original) == 'function' then return reg.original end
   return fn
end

-- V-1124 wraps catalog_lib._update_catalog_data: it returns the original's result while it records a build, and the
-- recorded result when it replays one (its census and suite); the pin then applies to the original it registered, and
-- only for exactly that registered wrapper.
function V098.v1124_original(cl, fn)
   local reg = rawget(cl, '__v1124')
   if type(reg) == 'table' and fn ~= nil and reg.update == fn and type(reg.update_original) == 'function' then return reg.update_original end
   return fn
end

-- The alias-loop calls V-1124 saw load_catalog make for this very catalog table, in order: the roots and entities the
-- replay below would derive from the files. witness() and the full verify certify them like a replay's.
function V098.session_order(deps, svc)
   if type(deps.order) ~= 'function' then return nil end
   local ok, o = pcall(deps.order, rawget(svc, '_catalog'))
   if ok and type(o) == 'table' and type(o.roots) == 'table' and type(o.entity) == 'table' and #o.entity > 0 then return o end
   return nil
end

-- V-529 replaces Material's constructor by a replica whose subset tables equal stock (same keys, order and count; its
-- census and suite) and are never rewritten; the pin then applies to the original it registered on the class.
function V098.v529_original(mat, fn)
   local reg = type(mat) == 'table' and rawget(mat, '__v529_registry')
   if type(reg) == 'table' and fn ~= nil and reg.replica == fn and type(reg.original) == 'function' then return reg.original end
   return fn
end

-- V-894 replaces CraftOrder._has_multiple_qualities_material_ingredient by a replica that reads the map entry the same
-- way (pairs only, never writes; its suite); the consumer pin then applies to the original it registered on the class.
function V098.v894_original(co, fn)
   local reg = type(co) == 'table' and rawget(co, '__v894')
   if type(reg) == 'table' and fn ~= nil and reg.replica == fn and type(reg.original) == 'function' then return reg.original end
   return fn
end

-- AOC's own catalog scripts (V-785, V-529, V-791, V-786; enabled by AOC's mixinto) are inert for this map only while load_catalog
-- adds no per-alias callback for them: no update_catalog_data (catalog_lib.lua:41-58).
function V098.aoc_script_inert(script)
   local ok, m = pcall(function()
      local mod = nil
      if script == 'aoc.patches.v785_catalog' then
         mod = require 'patches.v785_catalog'      -- not a tail call: env.lua resolves the requiring module from this frame
      elseif script == 'aoc.patches.v529_matsubsets' then
         mod = require 'patches.v529_matsubsets'   -- not a tail call (see above)
      elseif script == 'aoc.patches.v791_templates' then
         mod = require 'patches.v791_templates'    -- not a tail call (see above)
      elseif script == 'aoc.patches.v786_catalog_reserve' then
         mod = require 'patches.v786_catalog_reserve'   -- V-786's config reserve write; not a tail call (see above)
      end
      return mod
   end)
   return ok and type(m) == 'table' and m.update_catalog_data == nil
end

-- Root aliases in the order the stock load_catalog callback received a result for them (catalog_lib.lua:66-101;
-- _add_catalog_description returns nothing for a key already in the catalog, :177-180, and adds iconic and ghost
-- forms recursively, :258-287). Also returns every entity alias the callback saw (result or not).
function V098.replay_roots(deps)
   local cl = deps.catalog_lib
   local seen, roots, entity = {}, {}, {}
   local function add(key, json)
      seen[key] = true
      local comps = json.components
      local forms = comps and comps['stonehearth:entity_forms']
      if forms then
         local iconic = forms.iconic_form
         if iconic then
            local j = cl._load_json(iconic)
            if j and not seen[iconic] then add(iconic, j) end
         end
         local ghost = forms.ghost_form
         if ghost then
            local j = cl._load_json(ghost)
            if j and not seen[ghost] then add(ghost, j) end
         end
      end
   end
   for _, mod in ipairs(deps.get_mod_list()) do
      local manifest = deps.load_manifest(mod)
      local aliases = {}
      if manifest.aliases then deps.merge_into_table(aliases, manifest.aliases) end
      if manifest.deprecated_aliases then deps.merge_into_table(aliases, manifest.deprecated_aliases) end
      for alias in pairs(aliases) do
         local full = string.format('%s:%s', mod, alias)
         local json = cl._load_json(full)
         if json and json.type == 'entity' then
            entity[#entity + 1] = full
            if not seen[full] then
               add(full, json)
               roots[#roots + 1] = full
            end
         end
      end
   end
   return roots, entity
end

-- Records in callback order for every root whose catalog entry has materials (catalog_service.lua:17-44). The subset
-- tables are the ones the stock build iterated: the Material cached in the service for that key.
function V098.records(svc, roots)
   local catalog, mats = rawget(svc, '_catalog'), rawget(svc, '_materials')
   assert(type(catalog) == 'table' and type(mats) == 'table', 'catalog shape')
   local rec = { n = 0, aliases = {}, iconics = {}, subsets = {} }
   for _, full in ipairs(roots) do
      local data = rawget(catalog, full)
      assert(type(data) == 'table', 'replayed root missing from catalog: ' .. tostring(full))
      local m = data.materials
      if m then
         local mo = rawget(mats, m)
         assert(type(mo) == 'table' and type(rawget(mo, 'material_subsets')) == 'table', 'material not cached: ' .. tostring(m))
         local n = rec.n + 1
         rec.n = n
         rec.aliases[n] = full
         rec.iconics[n] = data.iconic_uri or false
         rec.subsets[n] = rawget(mo, 'material_subsets')
      end
   end
   return rec
end

-- One entry exactly as the stock build leaves it: the same insertions in the same order.
function V098.build_entry(rec, mid)
   local subsets, aliases, iconics = rec.subsets, rec.aliases, rec.iconics
   local entry
   for i = 1, rec.n do
      if rawget(subsets[i], mid) ~= nil then
         entry = entry or {}
         local ic = iconics[i]
         if ic then entry[ic] = true end
         entry[aliases[i]] = true
      end
   end
   return entry
end

-- Builds the stock loop (catalog_service.lua:28-41) into `map` for the ids `want(mid)` accepts and `skip` lacks.
local function build_into(rec, map, want, skip)
   for i = 1, rec.n do
      local ic, a = rec.iconics[i], rec.aliases[i]
      for mid in pairs(rec.subsets[i]) do
         if (want == nil or want(mid)) and not (skip and skip[mid]) then
            local entry = rawget(map, mid)
            if not entry then
               entry = {}
               rawset(map, mid, entry)
            end
            if ic then entry[ic] = true end
            entry[a] = true
         end
      end
   end
   return map
end

function V098.build_all(rec)
   return build_into(rec, {})
end

local function same_sequence(a, b)
   local ka, va = next(a)
   local kb, vb = next(b)
   while ka ~= nil or kb ~= nil do
      if ka ~= kb or va ~= vb then return false end
      ka, va = next(a, ka)
      kb, vb = next(b, kb)
   end
   return true
end
V098.same_sequence = same_sequence

-- Full proof that the records rebuild the stock map: every stock entry equals the rebuilt one in keys, values and
-- pairs order, and no rebuilt id is missing from stock. Done in `parts` passes so only ~1/parts of a second map is
-- alive at a time. Returns ok, reason, ids, pairs.
function V098.verify(stock, rec, parts)
   parts = parts or V098.VERIFY_PARTS
   local function part(mid) return type(mid) == 'number' and (mid % parts) or 0 end
   local ids, pairs_n = 0, 0
   for p = 0, parts - 1 do
      local built = build_into(rec, {}, function(mid) return part(mid) == p end)
      local n_built = 0
      for _ in pairs(built) do n_built = n_built + 1 end
      local n_stock = 0
      for mid, e in pairs(stock) do
         if part(mid) == p then
            n_stock = n_stock + 1
            local b = rawget(built, mid)
            if type(e) ~= 'table' or b == nil then return false, 'stock id ' .. tostring(mid) .. ' not rebuilt' end
            if not same_sequence(e, b) then return false, 'entry ' .. tostring(mid) .. ' differs (keys/values/order)' end
            for _ in pairs(e) do pairs_n = pairs_n + 1 end
         end
      end
      if n_stock ~= n_built then return false, 'rebuilt ids not in stock (part ' .. p .. ')' end
      ids = ids + n_stock
   end
   return true, nil, ids, pairs_n
end

-- Witnesses that the replay saw the stock callback sequence: the entity aliases equal _all_entity_uris and
-- _likeable_items (appended in callback order) is an ordered subsequence of the roots.
function V098.witness(svc, roots, entity)
   local all = rawget(svc, '_all_entity_uris')
   assert(type(all) == 'table', '_all_entity_uris shape')
   local set, n = {}, 0
   for _, a in ipairs(entity) do
      if not set[a] then set[a] = true; n = n + 1 end
      assert(all[a] == a, 'replayed entity not in _all_entity_uris: ' .. tostring(a))
   end
   local m = 0
   for _ in pairs(all) do m = m + 1 end
   assert(m == n, '_all_entity_uris has entities the replay did not see')
   local like = rawget(svc, '_likeable_items')
   assert(type(like) == 'table', '_likeable_items shape')
   local pos = {}
   for i, r in ipairs(roots) do pos[r] = i end
   local last = 0
   for _, u in ipairs(like) do
      local p = pos[u]
      assert(p and p > last, 'likeable order is not the replayed order at ' .. tostring(u))
      last = p
   end
end

-- Completes an owned proxy in place: every missing entry built in stock order, built entries untouched (identity
-- and mutations kept), metatable removed. Idempotent.
-- Two phases (G-1070): every missing entry is first built whole in a scratch map, recording the order the stock loop
-- first touches each id; only then are whole entries published into the live map in that order. A fault while
-- building publishes nothing, and a fault while publishing leaves only whole entries, so every key in the live map
-- always holds a complete entry and a retry's prebuilt set never contains a fragment.
function V098.complete(st)
   if st.completed then return true end
   if V098._fault_complete then error('injected complete fault') end
   local t = st.proxy
   local prebuilt = {}
   for mid in next, t do prebuilt[mid] = true end
   local rec, scratch, order, n = st.rec, {}, {}, 0
   local fault_build = V098._fault_build_after
   for i = 1, rec.n do
      local ic, a = rec.iconics[i], rec.aliases[i]
      for mid in pairs(rec.subsets[i]) do
         if not prebuilt[mid] then
            local entry = scratch[mid]
            if not entry then
               entry = {}
               scratch[mid] = entry
               n = n + 1
               order[n] = mid
            end
            if ic then entry[ic] = true end
            entry[a] = true
            if fault_build and n > fault_build then error('injected build fault') end
         end
      end
   end
   local fault_publish = V098._fault_publish_after
   for k = 1, n do
      if fault_publish and k > fault_publish then error('injected publish fault') end
      local mid = order[k]
      rawset(t, mid, scratch[mid])
   end
   setmetatable(t, nil)
   st.completed = true
   st.rec, st.absent = nil, nil
   _c.completed = _c.completed + 1
   return true
end

-- The owned proxy. opts: latched (fn), on_build (fn, may throw), absent_cap.
function V098.make_lazy(rec, opts)
   opts = opts or {}
   local st = { rec = rec, absent = {}, absent_n = 0, absent_cap = opts.absent_cap or V098.ABSENT_CAP,
                latched = opts.latched, on_build = opts.on_build, completed = false, complete_failed = false }
   local proxy = {}
   st.proxy = proxy
   setmetatable(proxy, { __index = function(t, mid)
      if mid == nil or mid ~= mid then return nil end
      if st.latched and not st.complete_failed and st.latched() then
         local ok = pcall(V098.complete, st)
         if ok then return rawget(t, mid) end
         st.complete_failed = true
         _c.complete_err = _c.complete_err + 1
      end
      if st.absent and st.absent[mid] then return nil end
      local entry = V098.build_entry(st.rec, mid)
      if entry then
         rawset(t, mid, entry)
         if st.on_build and not pcall(st.on_build, mid, entry) then _c.receipt_err = _c.receipt_err + 1 end
      elseif type(mid) == 'number' and st.absent_n < st.absent_cap then
         st.absent[mid] = true
         st.absent_n = st.absent_n + 1
         _c.absent = _c.absent + 1
      end
      return entry
   end })
   return proxy, st
end

local _gen = 0
local _owned = nil   -- the committed generation's state

local function _size(t)
   local s = 0
   for _ in pairs(t) do s = s + 1 end
   return s
end

-- Admission (G-1089/G-1092): the proxy is not transparent to whole-map walks, so it installs only when every loaded
-- mod is one whose Lua was audited for readers of the map (research/V098_MOD_AUDIT.json: the only readers are
-- stonehearth's craft_order/catalog_service and ACE's four, all in the supported per-id form) AND its manifest as the
-- game loaded it still has the audited fingerprint. aoc is admitted by name (its readers are in this repository).
-- A mod that is absent here, or still 'pending' (fingerprint not yet taken from a census boot), keeps the stock map.
-- The fingerprint binds the manifest (version, init script, aliases/components/controllers, mixinto/override keys),
-- not every Lua byte: an update that changes only Lua bodies is not detected.
V098.ADMITTED = {
   aoc = true,
   radiant = 'pending', stonehearth = 'pending', stonehearth_ace = 'pending', debugtools = 'pending',
   northern_alliance = 'pending', rayyas_children = 'pending', extra_map_options = 'pending',
   archipelago_biome = 'pending', microworld = 'pending', autotest_framework = 'pending',
   stonehearth_autotest = 'pending', stonehearth_tests = 'pending',
}

local function _fp_value(v)
   if type(v) == 'string' then return v end
   return type(v)
end

-- djb2 over s, continuing from h; eight bytes per call into locals
local function _fp_feed(h, s)
   local n = #s
   local n8 = n - n % 8
   for i = 1, n8, 8 do
      local b1, b2, b3, b4, b5, b6, b7, b8 = s:byte(i, i + 7)
      h = (h * 33 + b1) % 4294967296; h = (h * 33 + b2) % 4294967296
      h = (h * 33 + b3) % 4294967296; h = (h * 33 + b4) % 4294967296
      h = (h * 33 + b5) % 4294967296; h = (h * 33 + b6) % 4294967296
      h = (h * 33 + b7) % 4294967296; h = (h * 33 + b8) % 4294967296
   end
   for i = n8 + 1, n do h = (h * 33 + s:byte(i)) % 4294967296 end
   return h
end

-- The hash and length of the manifest's parts joined by '\n' ('v=<version>', 'si=<script>', then per section
-- '<section>#<count>' and its sorted keys, '<key>=<value>' where values count). V-1389: fed piece by piece in that
-- order, so neither the joined text (1.35 MB for stonehearth's aliases) nor a string per part is built.
function V098.manifest_fp(m)
   if type(m) ~= 'table' then return nil end
   local v = _fp_value(type(m.info) == 'table' and m.info.version or nil)
   local si = _fp_value(m.server_init_script)
   local h = _fp_feed(_fp_feed(5381, 'v='), v)
   h = _fp_feed(_fp_feed((h * 33 + 10) % 4294967296, 'si='), si)
   local len = 2 + #v + 1 + 3 + #si
   for _, sect in ipairs({ 'aliases', 'components', 'controllers', 'mixintos', 'overrides' }) do
      local t = m[sect]
      local keys = {}
      if type(t) == 'table' then for k in pairs(t) do keys[#keys + 1] = tostring(k) end end
      table.sort(keys)
      local count = tostring(#keys)
      h = _fp_feed(_fp_feed(_fp_feed((h * 33 + 10) % 4294967296, sect), '#'), count)
      len = len + 1 + #sect + 1 + #count
      local with_value = sect ~= 'mixintos' and sect ~= 'overrides'
      for _, k in ipairs(keys) do
         h = _fp_feed((h * 33 + 10) % 4294967296, k)
         len = len + 1 + #k
         if with_value then
            local fv = _fp_value(t[k])
            h = _fp_feed((h * 33 + 61) % 4294967296, fv)   -- 61 = '='
            len = len + 1 + #fv
         end
      end
   end
   return string.format('%08x:%d', h, len)
end

-- Pilot (G-1111, default off): with mods.aoc.v098_pilot=true the admission also accepts the exact frozen harness
-- composition -- every loaded mod except aoc, by name and census manifest fingerprint, in load order (V098MODFP rows
-- of cells_fix_20261011_001413) -- whose files the pilot cell byte-checks against the admission scan before launch.
-- Any other composition keeps the stock map. Not a general admission: a player's composition never matches by name.
-- 2026-11-27, ACE 0.9.6.22: the composition's fingerprint moved with ACE's manifest (cells_fix_20261127_055941 read
-- 5cbbadf0:715); the scan was repeated on the new ACE: the same four readers of the materials map, all four pins hold.
-- 2026-11-28, ACE 0.9.6.22b: the fingerprint moved with ACE's manifest again (cells_fix_20261128_221537 read d975e242:715);
-- none of the 14 changed ACE files reads the materials map and the four readers' files are byte-identical, so both
-- compositions are admitted (0.9.6.22 kept for the archived ACE)
V098.PILOT_COMPOSITION = 'd975e242:715'
V098.PILOT_COMPOSITION_PREV = '5cbbadf0:715'

-- Product admission of the reviewed consumer scope (G-1117 option b). The frozen composition's admission scan
-- (FEA01117) found exactly these readers of the materials map outside the catalog itself and AOC; each only iterates
-- an entry with pairs and never writes (C-1029). The single writer is the pinned CatalogService.initialize above. A
-- normal start has no external byte gate, so the live bodies the game loaded are pinned here: any other body, a missing
-- owner or a drifted span refuses the swap and the stock map stays. Pins from the reference files that are byte-identical
-- to the installed stonehearth_ace.smod entries (AD25933F / C80B179B / 7BCF30F1). AOC's own readers (v133_cachegate,
-- v350_fix, v643_feasibility) are reviewed with this module.
V098.CONSUMER_PINS = {
   { 'CO', '_has_material_ingredients_for_item', { 'stonehearth_ace/monkey_patches/ace_craft_order.lua' }, 429, 463, 'f990aaae:1319' },
   { 'CO', '_has_multiple_qualities_material_ingredient', { 'stonehearth_ace/monkey_patches/ace_craft_order.lua' }, 366, 388, 'b71520b2:1197' },
   { 'FS', 'get_fertilizer_quality_range', { 'stonehearth_ace/monkey_patches/ace_farming_service.lua' }, 218, 255, '6658ceca:1351' },
   { 'FQ', 'start_thinking', { 'stonehearth_ace/ai/actions/find_field_to_fertilize_with_quality_fertilizer.lua' }, 18, 52, 'e6de12f3:1410' },
}

-- The consumer owners exactly as the game resolves them: the live CraftOrder and FarmingService classes (ACE's monkey
-- patches copy their functions in) and the base class of ACE's compound fertilize action.
function V098.consumer_owners()
   local o = {}
   pcall(function() o.CO = radiant.mods.require('stonehearth.components.workshop.craft_order') end)
   pcall(function() o.FS = radiant.mods.require('stonehearth.services.server.farming.farming_service') end)
   pcall(function()
      local comp = radiant.mods.require('stonehearth_ace.ai.actions.find_field_to_fertilize_with_quality_fertilizer')
      o.FQ = type(comp) == 'table' and rawget(comp, '_base_action') or nil
   end)
   return o
end

function V098.check_consumers(o)
   for _, pin in ipairs(V098.CONSUMER_PINS) do
      local owner = o and o[pin[1]]
      assert(type(owner) == 'table', 'consumer owner ' .. pin[1] .. ' missing; stock map kept')
      local fn = rawget(owner, pin[2])
      if pin[1] == 'CO' and pin[2] == '_has_multiple_qualities_material_ingredient' then fn = V098.v894_original(owner, fn) end
      local okm, why = V098.matches(fn, pin)
      assert(okm, string.format('consumer %s.%s is not the reviewed body (%s); stock map kept', pin[1], pin[2], tostring(why)))
   end
   _c.consumers_bound = #V098.CONSUMER_PINS
   return #V098.CONSUMER_PINS
end

function V098.composition_fp(mods, load_manifest)
   local parts = {}
   for _, name in ipairs(mods) do
      if name ~= 'aoc' then parts[#parts + 1] = name .. '=' .. tostring(V098.manifest_fp(load_manifest(name))) end
   end
   local s = table.concat(parts, '\n')
   local h = 5381
   for i = 1, #s do h = (h * 33 + s:byte(i)) % 4294967296 end
   return string.format('%08x:%d', h, #s)
end

-- Open admission (2026-12-01, CR-711; kill switch mods.aoc.v098_open=false brings back the pilot and the audited list):
-- the per-mod audit asked every loaded mod to be a reviewed one, so the lazy map reached no player (off on 111 of 115
-- installs). Any composition is now admitted and the reader gate (V098.reader_gate, after the cutover) stands in for
-- the audit: the reviewed readers get the lazy map, and the first caller of the getter from anywhere else completes it
-- in place first, so that caller and every later one read the game's full map. A scan of 62 installed mods (2 770 Lua
-- and JS files) found no reader of the map outside ACE and AOC. Not covered: a mod that reads the service field
-- directly and walks the whole map (none found).
function V098.admit(mods, load_manifest, pilot, open)
   assert(type(mods) == 'table', 'mod list missing')
   if open then
      _c.open = 1
      return #mods
   end
   if pilot then
      local got = V098.composition_fp(mods, load_manifest)
      assert(got == V098.PILOT_COMPOSITION or got == V098.PILOT_COMPOSITION_PREV,
         string.format('pilot composition %s ~= frozen %s; stock map kept', got, V098.PILOT_COMPOSITION))
      _c.pilot = 1
      return #mods
   end
   for _, name in ipairs(mods) do
      local want = V098.ADMITTED[name]
      assert(want ~= nil, 'unadmitted mod ' .. tostring(name) .. ' (its Lua was not audited for whole-map readers; stock map kept)')
      if want ~= true then
         assert(want ~= 'pending', 'mod ' .. tostring(name) .. ' has no census fingerprint yet; stock map kept')
         local got = V098.manifest_fp(load_manifest(name))
         assert(got == want, string.format('mod %s manifest fingerprint %s ~= audited %s; stock map kept', tostring(name), tostring(got), tostring(want)))
      end
   end
   return #mods
end

-- Everything except the write: guards, replay, witnesses, full verify, proxy. deps = { svc, CatalogService,
-- catalog_lib, resources, util, Material, native_res, native_ok?, latched?, clock_ms, parts? }.
function V098.prepare(deps)
   local svc = deps.svc
   assert(type(svc) == 'table', 'catalog service missing')
   V098.guard({ CS = deps.CatalogService, CL = deps.catalog_lib, RES = deps.resources, UTIL = deps.util,
                MAT = deps.Material }, deps)
   _c.admitted_mods = V098.admit(deps.resources.get_mod_list(), deps.resources.load_manifest, deps.pilot, deps.open)
   if deps.consumer_owners then V098.check_consumers(deps.consumer_owners) end
   assert(rawget(svc, 'get_materials_to_matching_uris') == nil and rawget(svc, 'get_material_object') == nil,
      'instance overrides a pinned getter')
   assert(svc.get_materials_to_matching_uris == deps.CatalogService.get_materials_to_matching_uris, 'live getter is not the pinned one')
   local stock = rawget(svc, '_materials_to_matching_uris')
   assert(type(stock) == 'table' and getmetatable(stock) == nil and next(stock) ~= nil, 'stock map shape')
   local t0 = deps.clock_ms()
   local roots, entity
   local seen_order = V098.session_order(deps, svc)
   if seen_order then
      roots, entity = seen_order.roots, seen_order.entity
      _c.order_from_build = 1
   else
      roots, entity = V098.replay_roots({ catalog_lib = deps.catalog_lib, get_mod_list = deps.resources.get_mod_list,
         load_manifest = deps.resources.load_manifest, merge_into_table = deps.util.merge_into_table })
   end
   V098.witness(svc, roots, entity)
   local rec = V098.records(svc, roots)
   local ok, why, ids, pairs_n = V098.verify(stock, rec, deps.parts)
   assert(ok, 'verify: ' .. tostring(why))
   _gen = _gen + 1
   local gen = _gen
   local _, st = V098.make_lazy(rec, { latched = deps.latched, on_build = function(mid, entry)
      _c.built = _c.built + 1
      local s = _size(entry)
      _c.built_uris = _c.built_uris + s
      if _c.delivered == 0 then
         _c.delivered = 1
         log:always('V098 DELIVERED #1 materials entry %s built on demand (%d uris); stock map of %d ids / %d pairs released at install',
            tostring(mid), s, _c.stock_ids, _c.stock_pairs)
      end
   end })
   st.gen, st.svc, st.stock = gen, svc, stock
   _c.records, _c.stock_ids, _c.stock_pairs = rec.n, ids, pairs_n
   _c.verify_ms = deps.clock_ms() - t0
   return st
end

-- The single field write: only while the field still holds the verified stock map.
function V098.commit(st)
   assert(not st.committed, 'already committed')
   assert(rawget(st.svc, '_materials_to_matching_uris') == st.stock, 'field changed since verify')
   rawset(st.svc, '_materials_to_matching_uris', st.proxy)
   st.stock = nil
   st.committed = true
   _owned = st
   return st.proxy
end

-- The readers the lazy map was reviewed for (single-key reads; the consumer pins hold their bodies): file suffixes of
-- the calling function's source.
V098.KNOWN_READERS = {
   'stonehearth_ace/monkey_patches/ace_craft_order.lua',
   'stonehearth_ace/monkey_patches/ace_farming_service.lua',
   'stonehearth_ace/ai/actions/find_field_to_fertilize_with_quality_fertilizer.lua',
   'stonehearth/components/workshop/craft_order.lua',
   'aoc/patches/v133_cachegate.lua',
   'aoc/patches/v350_fix.lua',
   'aoc/patches/v643_feasibility.lua',
   'aoc/patches/v894_qualitycheck.lua',
}
function V098.known_reader(source)
   local s = tostring(source or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   for _, suffix in ipairs(V098.KNOWN_READERS) do
      if s:sub(-#suffix) == suffix then return true end
   end
   return false
end

-- The getter on the catalog instance once the lazy map is live (open admission only): a caller that is not a reviewed
-- reader completes the map in place first (the multiplayer latch's path), then the game's getter answers. A tail call
-- hides its caller and also counts as unknown: the safe side.
function V098.reader_gate(gen, getter)
   return function(self, ...)
      local st = _owned
      if st and st.gen == gen and not st.completed and not st.complete_failed then
         local d = debug.getinfo(2, 'S')
         local src = d and d.source or '?'
         if not V098.known_reader(src) then
            _c.foreign_readers = (_c.foreign_readers or 0) + 1
            local ok, why = V098.restore(gen)
            log:always('V098 FOREIGN READER %s: the materials map was completed to the game\'s own for this session (%s, %s)',
               tostring(src):gsub('^[@=]', ''):gsub('\\', '/'):sub(-90), ok and 'done' or 'failed', tostring(why))
         end
      end
      return getter(self, ...)
   end
end

-- open admission: the reader gate goes on the catalog instance after the field write
local function _gate_after_commit(st, deps)
   if not deps.open then return end
   local getter = deps.CatalogService.get_materials_to_matching_uris
   rawset(st.svc, 'get_materials_to_matching_uris', V098.reader_gate(st.gen, getter))
   _c.reader_gate = 1
end
V098._gate_after_commit = _gate_after_commit

-- MP latch: complete the owned generation's proxy in place. Never writes the service field.
function V098.restore(gen)
   local st = _owned
   if not st or st.gen ~= gen then
      _c.restore_stale = _c.restore_stale + 1
      return false, 'stale'
   end
   local ok, err = pcall(V098.complete, st)
   if not ok then
      st.complete_failed = true
      _c.complete_err = _c.complete_err + 1
      return false, err
   end
   return true, (rawget(st.svc, '_materials_to_matching_uris') == st.proxy) and 'owned' or 'foreign'
end

function V098.owned() return _owned end

-- Transactional install: prepare (no writes) -> subscribe -> commit; any failure leaves the stock map.
function V098.install_with(deps, MPGate)
   if MPGate.latched() then return false, 'multiplayer latched' end
   local st
   local ok, err = pcall(function()
      st = V098.prepare(deps)
      local gen = st.gen
      MPGate.subscribe('v098_lazy_matmap', function()
         local r, why = V098.restore(gen)
         log:always('PATCH v098_lazy_matmap RESTORE %s (%s)', r and 'DONE' or 'FAILED', tostring(why))
      end)
      assert(not MPGate.latched(), 'multiplayer latched during install')
      V098.commit(st)
      _gate_after_commit(st, deps)
   end)
   if not ok and st then st.stock = nil end
   return ok, err
end

-- Tick-distributed certification (G-1111 DESIGN/BUILD-GO, default OFF): the same guards, admission, replay, witness,
-- records and full verify as prepare(), run as a resumable state machine inside a per-tick time budget while the stock
-- map stays the live service field. The stock map is only written by CatalogService:initialize (pinned), so it is
-- immutable after the catalog build; a changed field, a new catalog, an MP latch, an error or teardown ABORTS (stock
-- kept, nothing written, no proxy). Only after full parity is the proxy built and the field written, in one step.
-- No coroutines (a yield must never cross a pcall). Work ms, ticks, the largest tick and wall time are reported as
-- cost moved off the install, not removed.
V098.TICK_BUDGET_MS = 3
V098.TICK_CHECK_EVERY = 32       -- clock reads per step batch
local _cert = nil
local _clock_us = nil   -- V-1391: the clock module, bound at the first read (radiant's require per read was ~50 000 lookups a load)

local function _cert_abort(c, why)
   if c.done then return end
   c.done, c.aborted = true, tostring(why)
   if c.handle then pcall(function() c.handle:destroy() end); c.handle = nil end
   c.stock, c.rec, c.built = nil, nil, nil
   _c.cert_aborts = (_c.cert_aborts or 0) + 1
   log:always('V098 CERT ABORTED (%s); stock map kept, nothing written (%d ticks, %.1f ms work)', c.aborted, c.ticks, c.work_ms)
end

-- One bounded unit of work; returns true when the phase advanced or work remains, false when certified.
local function _cert_step(c)
   local d = c.deps
   if c.phase == 'replay' then
      -- per mod: the manifest, then util.merge_into_table (pinned: a plain pairs copy) one key per step into the same
      -- fresh table in the same insertion order, then the merged aliases one per step in their pairs order -- the
      -- table and its iteration order are exactly the ones replay_roots / load_catalog build
      if c.rstage == nil then
         c.mod_i = c.mod_i + 1
         local mod = c.mods[c.mod_i]
         if mod == nil then c.phase = 'witness'; return true end
         local manifest = d.resources.load_manifest(mod)
         c.mod, c.merged, c.srcs, c.src_i, c.src_key, c.rstage = mod, {}, {}, 1, nil, 'merge'
         if manifest.aliases then c.srcs[#c.srcs + 1] = manifest.aliases end
         if manifest.deprecated_aliases then c.srcs[#c.srcs + 1] = manifest.deprecated_aliases end
         return true
      end
      if c.rstage == 'merge' then
         local src = c.srcs[c.src_i]
         if src == nil then c.rstage, c.akey = 'aliases', nil; return true end
         local k, v = next(src, c.src_key)
         if k == nil then c.src_i, c.src_key = c.src_i + 1, nil; return true end
         c.merged[k] = v
         c.src_key = k
         return true
      end
      local alias, value = next(c.merged, c.akey)
      if alias == nil then c.rstage, c.merged, c.srcs = nil, nil, nil; return true end
      c.akey = alias
      -- catalog_lib._load_json returns nil for every canonical path that does not end in .json; a manifest value naming
      -- a file with another extension (sounds, scripts, cursors, models, images) never resolves to one, so its native
      -- path resolution is skipped. Folder forms and alias-to-alias values still resolve; compare certifies the result.
      local ext = type(value) == 'string' and value:match('%.(%w+)%)?%s*$')
      if ext and ext ~= 'json' then c.nonjson = (c.nonjson or 0) + 1; return true end
      local full = string.format('%s:%s', c.mod, alias)
      local json = d.catalog_lib._load_json(full)
      if json and json.type == 'entity' then
         c.entity[#c.entity + 1] = full
         if not c.seen[full] then
            c.add(full, json)
            c.roots[#c.roots + 1] = full
         end
      end
      return true
   elseif c.phase == 'witness' then
      -- V098.witness and V098.records split into O(1) steps (one entity / key / root per step)
      c.all = rawget(c.svc, '_all_entity_uris')
      assert(type(c.all) == 'table', '_all_entity_uris shape')
      c.like = rawget(c.svc, '_likeable_items')
      assert(type(c.like) == 'table', '_likeable_items shape')
      c.wset, c.wn, c.wi, c.phase = {}, 0, 0, 'w_entity'
      return true
   elseif c.phase == 'w_entity' then
      c.wi = c.wi + 1
      local a = c.entity[c.wi]
      if a == nil then c.phase, c.wkey, c.wm = 'w_all', nil, 0; return true end
      if not c.wset[a] then c.wset[a] = true; c.wn = c.wn + 1 end
      assert(c.all[a] == a, 'replayed entity not in _all_entity_uris: ' .. tostring(a))
      return true
   elseif c.phase == 'w_all' then
      local k = next(c.all, c.wkey)
      if k == nil then
         assert(c.wm == c.wn, '_all_entity_uris has entities the replay did not see')
         c.phase, c.pos, c.wi = 'w_pos', {}, 0
         return true
      end
      c.wkey, c.wm = k, c.wm + 1
      return true
   elseif c.phase == 'w_pos' then
      c.wi = c.wi + 1
      local r = c.roots[c.wi]
      if r == nil then c.phase, c.wi, c.wlast = 'w_like', 0, 0; return true end
      c.pos[r] = c.wi
      return true
   elseif c.phase == 'w_like' then
      c.wi = c.wi + 1
      local u = c.like[c.wi]
      if u == nil then
         c.wset, c.pos, c.all, c.like = nil, nil, nil, nil
         local catalog, mats = rawget(c.svc, '_catalog'), rawget(c.svc, '_materials')
         assert(type(catalog) == 'table' and type(mats) == 'table', 'catalog shape')
         c.catalog, c.mats, c.rec, c.wi, c.phase = catalog, mats, { n = 0, aliases = {}, iconics = {}, subsets = {} }, 0, 'records'
         return true
      end
      local p = c.pos[u]
      assert(p and p > c.wlast, 'likeable order is not the replayed order at ' .. tostring(u))
      c.wlast = p
      return true
   elseif c.phase == 'records' then
      c.wi = c.wi + 1
      local full = c.roots[c.wi]
      if full == nil then
         c.roots, c.entity, c.seen, c.catalog, c.mats = nil, nil, nil, nil, nil
         c.phase, c.part, c.rec_i, c.built, c.n_built = 'build', 0, 0, {}, 0
         return true
      end
      local data = rawget(c.catalog, full)
      assert(type(data) == 'table', 'replayed root missing from catalog: ' .. tostring(full))
      local m = data.materials
      if m then
         local mo = rawget(c.mats, m)
         assert(type(mo) == 'table' and type(rawget(mo, 'material_subsets')) == 'table', 'material not cached: ' .. tostring(m))
         local rec = c.rec
         local n = rec.n + 1
         rec.n = n
         rec.aliases[n] = full
         rec.iconics[n] = data.iconic_uri or false
         rec.subsets[n] = rawget(mo, 'material_subsets')
      end
      return true
   elseif c.phase == 'build' then
      -- the current part's rebuild in the stock order (catalog_service.lua:28-41): one subset id per step, the
      -- record's (immutable) subset table walked with next
      local rec = c.rec
      if c.cur == nil then
         c.rec_i = c.rec_i + 1
         if c.rec_i > rec.n then c.phase, c.stock_key, c.n_stock, c.cmp = 'compare', nil, 0, nil; return true end
         c.cur, c.sub_key = rec.subsets[c.rec_i], nil
         return true
      end
      local mid = next(c.cur, c.sub_key)
      if mid == nil then c.cur = nil; return true end
      c.sub_key = mid
      if ((type(mid) == 'number' and (mid % c.parts)) or 0) == c.part then
         local i = c.rec_i
         local ic, a = rec.iconics[i], rec.aliases[i]
         local entry = rawget(c.built, mid)
         if not entry then entry = {}; rawset(c.built, mid, entry); c.n_built = c.n_built + 1 end
         if ic then entry[ic] = true end
         entry[a] = true
      end
      return true
   elseif c.phase == 'compare' then
      -- V098.same_sequence one pair per step: both entries walked with next in lockstep (keys, values, order).
      -- One cursor table is reused for every entry so the walk allocates nothing per entry.
      local q = c.cmp
      if q and q.mid ~= nil then
         local ka, va = next(q.e, q.ka)
         local kb, vb = next(q.b, q.kb)
         -- the message is built only on a mismatch (CR-793, Codex G-1419: built on every pair it cost ~1 million
         -- strings per load); error(msg) at level 1 raises the same form assert does (this file and line, then the text)
         if not (ka == kb and va == vb) then error('entry ' .. tostring(q.mid) .. ' differs (keys/values/order)') end
         if ka == nil then q.mid, q.e, q.b, q.ka, q.kb = nil, nil, nil, nil, nil; return true end
         q.ka, q.kb = ka, kb
         c.pairs_n = c.pairs_n + 1
         return true
      end
      local mid, e = next(c.stock, c.stock_key)
      if mid == nil then
         assert(c.n_built == c.n_stock, 'rebuilt ids not in stock (part ' .. c.part .. ')')
         c.ids = c.ids + c.n_stock
         c.part = c.part + 1
         if c.part >= c.parts then c.phase = 'cutover'; c.built = nil; return true end
         c.phase, c.rec_i, c.built, c.n_built = 'build', 0, {}, 0
         return true
      end
      c.stock_key = mid
      if ((type(mid) == 'number' and (mid % c.parts)) or 0) == c.part then
         c.n_stock = c.n_stock + 1
         local b = rawget(c.built, mid)
         if not (type(e) == 'table' and b ~= nil) then error('stock id ' .. tostring(mid) .. ' not rebuilt') end
         q = c.cmp or {}
         c.cmp = q
         q.mid, q.e, q.b, q.ka, q.kb = mid, e, b, nil, nil
      end
      return true
   end
   return false
end

-- The single write, at a tick boundary, only while every abort condition is still clear.
local function _cert_cutover(c, MPGate)
   assert(not MPGate.latched(), 'multiplayer latched before cutover')
   assert(rawget(c.svc, '_materials_to_matching_uris') == c.stock, 'field changed since certification began')
   _gen = _gen + 1
   local gen = _gen
   local _, st = V098.make_lazy(c.rec, { latched = c.deps.latched, on_build = c.on_build })
   st.gen, st.svc, st.stock = gen, c.svc, c.stock
   _c.records, _c.stock_ids, _c.stock_pairs = c.rec.n, c.ids, c.pairs_n
   MPGate.subscribe('v098_lazy_matmap', function()
      local r, why = V098.restore(gen)
      log:always('PATCH v098_lazy_matmap RESTORE %s (%s)', r and 'DONE' or 'FAILED', tostring(why))
   end)
   -- the subscription may latch or re-enter (as install_with checks): never commit after it
   assert(not MPGate.latched(), 'multiplayer latched during cutover')
   assert(rawget(c.svc, '_materials_to_matching_uris') == c.stock, 'field changed during cutover')
   V098.commit(st)
   _gate_after_commit(st, c.deps)
   c.done, c.certified = true, true
   c.stock, c.rec = nil, nil
end

-- deps as for install_with, plus clock_ms and on_game_loop(fn) -> handle.
function V098.cert_start(deps, MPGate)
   assert(_cert == nil or _cert.done, 'a certification is already running')
   if MPGate.latched() then return nil, 'multiplayer latched' end
   local svc = deps.svc
   assert(type(svc) == 'table', 'catalog service missing')
   V098.guard({ CS = deps.CatalogService, CL = deps.catalog_lib, RES = deps.resources, UTIL = deps.util, MAT = deps.Material }, deps)
   _c.admitted_mods = V098.admit(deps.resources.get_mod_list(), deps.resources.load_manifest, deps.pilot, deps.open)
   if deps.consumer_owners then V098.check_consumers(deps.consumer_owners) end
   assert(rawget(svc, 'get_materials_to_matching_uris') == nil and rawget(svc, 'get_material_object') == nil, 'instance overrides a pinned getter')
   assert(svc.get_materials_to_matching_uris == deps.CatalogService.get_materials_to_matching_uris, 'live getter is not the pinned one')
   local stock = rawget(svc, '_materials_to_matching_uris')
   assert(type(stock) == 'table' and getmetatable(stock) == nil and next(stock) ~= nil, 'stock map shape')
   local c = { deps = deps, svc = svc, stock = stock, phase = 'replay', mods = deps.resources.get_mod_list(), mod_i = 0,
               seen = {}, roots = {}, entity = {}, parts = deps.parts or V098.VERIFY_PARTS, ids = 0, pairs_n = 0,
               ticks = 0, work_ms = 0, max_tick_ms = 0, started_ms = deps.clock_ms(), done = false }
   local seen_order = V098.session_order(deps, svc)
   if seen_order then
      -- the build's own calls stand in for the replay phase; every later phase runs unchanged
      c.roots, c.entity, c.phase = seen_order.roots, seen_order.entity, 'witness'
      _c.order_from_build = 1
   end
   local cl = deps.catalog_lib
   c.add = function(key, json)   -- replay_roots's add (iconic/ghost forms)
      c.seen[key] = true
      local comps = json.components
      local forms = comps and comps['stonehearth:entity_forms']
      if forms then
         local iconic = forms.iconic_form
         if iconic then local j = cl._load_json(iconic); if j and not c.seen[iconic] then c.add(iconic, j) end end
         local ghost = forms.ghost_form
         if ghost then local j = cl._load_json(ghost); if j and not c.seen[ghost] then c.add(ghost, j) end end
      end
   end
   c.on_build = function(mid, entry)
      _c.built = _c.built + 1
      local s = _size(entry)
      _c.built_uris = _c.built_uris + s
      if _c.delivered == 0 then
         _c.delivered = 1
         log:always('V098 DELIVERED #1 materials entry %s built on demand (%d uris); stock map of %d ids / %d pairs released at cutover',
            tostring(mid), s, _c.stock_ids, _c.stock_pairs)
      end
   end
   _cert = c
   c.handle = deps.on_game_loop(function()
      if c.done then return end
      if MPGate.latched() then return _cert_abort(c, 'multiplayer latched') end
      if rawget(svc, '_materials_to_matching_uris') ~= c.stock then return _cert_abort(c, 'field changed') end
      local t0 = deps.clock_ms()
      local phase0, kb0 = c.phase, collectgarbage('count')
      local ok, err = pcall(function()
         local budget = V098.TICK_BUDGET_MS
         local n = 0
         while true do
            -- every step is O(1) Lua except the replay's native resource calls: only those are timed one by one
            -- (diagnostic of the longest single step); the budget is read every TICK_CHECK_EVERY steps
            local timed = c.phase == 'replay'
            local s0 = timed and deps.clock_ms()
            local rstage0 = c.rstage
            if not _cert_step(c) then break end
            n = n + 1
            if timed then
               local s1 = deps.clock_ms()
               local sd = s1 - s0
               if sd > (c.max_step_ms or 0) then
                  -- labelled AFTER the step: an alias step advances c.akey to the alias it just processed
                  local what = rstage0 == nil and ('manifest ' .. tostring(c.mod))
                     or rstage0 == 'merge' and ('merge ' .. tostring(c.mod) .. ':' .. tostring(c.src_key))
                     or ('alias ' .. tostring(c.mod) .. ':' .. tostring(c.akey))
                  c.max_step_ms, c.max_step = sd, what
               end
               if s1 - t0 >= budget then break end
            end
            if c.phase == 'cutover' then break end
            if n % V098.TICK_CHECK_EVERY == 0 and deps.clock_ms() - t0 >= budget then break end
         end
      end)
      local dt = deps.clock_ms() - t0
      c.ticks = c.ticks + 1
      c.work_ms = c.work_ms + dt
      if dt > c.max_tick_ms then c.max_tick_ms = dt end
      -- the three longest ticks with their phases and the Lua heap before/after: a heap that shrank inside the tick
      -- means a collector cycle finished there (cost of the VM's GC, not of the step)
      local long = c.long
      if not long then long = {}; c.long = long end
      if #long < 3 or dt > long[#long].dt then
         long[#long + 1] = { dt = dt, from = phase0, to = c.phase, kb0 = kb0, kb1 = collectgarbage('count') }
         table.sort(long, function(x, y) return x.dt > y.dt end)
         if #long > 3 then long[4] = nil end
      end
      if not ok then return _cert_abort(c, err) end
      if c.phase == 'cutover' then
         local okC, errC = pcall(_cert_cutover, c, MPGate)
         if not okC then return _cert_abort(c, errC) end
         if c.handle then pcall(function() c.handle:destroy() end); c.handle = nil end
         _c.verify_ms = c.work_ms
         _c.cert_ticks, _c.cert_max_tick_ms, _c.cert_wall_ms = c.ticks, c.max_tick_ms, deps.clock_ms() - c.started_ms
         log:always('V098 CUTOVER certified %d records, %d stock ids / %d pairs in %d ticks: work %.0f ms (moved, not removed), largest tick %.1f ms, wall %.0f ms',
            _c.records, _c.stock_ids, _c.stock_pairs, c.ticks, c.work_ms, c.max_tick_ms, _c.cert_wall_ms)
         local parts = {}
         for _, x in ipairs(c.long or {}) do
            parts[#parts + 1] = string.format('%.1fms %s->%s heap %.0f->%.0fkB%s', x.dt, x.from, x.to, x.kb0, x.kb1, x.kb1 < x.kb0 and ' (heap shrank: GC)' or '')
         end
         log:always('V098 CERT longest ticks: %s | longest single step %.1fms at %s | non-json aliases skipped %d', table.concat(parts, ' | '), c.max_step_ms or -1, tostring(c.max_step), c.nonjson or 0)
      end
   end)
   return c
end

function V098.cert_state() return _cert end

function V098.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   -- read-only diagnostic, independent of the gates below; arms nothing
   if radiant.util.get_config('v098_pin_census', false) == true then
      local okC, errC = pcall(function()
         local n = V098.pin_census(V098.live_owners(), function(row) log:always('%s', row) end)
         log:always('V098PIN DONE rows=%d', n)
         -- Manifest fingerprints as the game loaded them: the source for V098.ADMITTED (never read from the archives).
         local res = V098.live_owners().RES
         for _, mod in ipairs(res.get_mod_list()) do
            local okF, fp = pcall(function() return V098.manifest_fp(res.load_manifest(mod)) end)
            log:always('V098MODFP mod=%s fp=%s admitted=%s', tostring(mod), okF and tostring(fp) or ('err ' .. tostring(fp)), tostring(V098.ADMITTED[mod]))
         end
      end)
      if not okC then log:always('V098PIN FAILED err=%s', tostring(errC)) end
   end
   if radiant.util.get_config('patches_enabled', true) ~= true then
      log:always('PATCH v098_lazy_matmap SKIPPED (patches_enabled off)')
      return
   end
   if radiant.util.get_config('v098_lazy_matmap', true) == false then
      log:always('PATCH v098_lazy_matmap SKIPPED (kill switch mods.aoc.v098_lazy_matmap=false)')
      return
   end
   local MPGate = require 'lib.mp_gate'
   -- 'tick' (default): certification over game-loop ticks, stock live until the cutover; 'sync': the old install
   local mode = radiant.util.get_config('v098_cert_mode', 'tick')
   local ok, err = pcall(function()
      local host = rawget(_G, '_host')
      local o = V098.live_owners()
      local deps = {
         svc = stonehearth.catalog,
         CatalogService = o.CS,
         catalog_lib = o.CL,
         Material = o.MAT,
         resources = o.RES,
         util = o.UTIL,
         native_res = o.NATIVE,
         latched = MPGate.latched,
         clock_ms = function() _clock_us = _clock_us or require('lib.clock_us'); return _clock_us.now_us() / 1000 end,   -- V-1197
         on_game_loop = function(fn) return radiant.on_game_loop('v098 certification', fn) end,
         pilot = radiant.util.get_config('v098_pilot', true) ~= false,
         open = radiant.util.get_config('v098_open', true) ~= false,
         consumer_owners = V098.consumer_owners(),
         order = function(catalog)
            local m = require 'patches.v1124_catalogrecord'   -- not a tail call: env.lua resolves the requiring module from this frame
            return m.order(catalog)
         end,
      }
      if mode == 'sync' then
         local r, why = V098.install_with(deps, MPGate)
         assert(r, why)
      else
         local c, why = V098.cert_start(deps, MPGate)
         assert(c, why)
      end
   end)
   if mode == 'sync' then
      log:always('PATCH v098_lazy_matmap %s', ok and string.format(
         'INSTALLED (materials map built on demand: %d records, %d stock ids / %d pairs fully verified incl. pairs order, %.0f ms)',
         _c.records, _c.stock_ids, _c.stock_pairs, _c.verify_ms) or ('SKIPPED err=' .. tostring(err)))
   else
      log:always('PATCH v098_lazy_matmap %s', ok and string.format(
         'INSTALLED (certifying over game-loop ticks, budget %d ms; the stock map stays live until the cutover)', V098.TICK_BUDGET_MS)
         or ('SKIPPED err=' .. tostring(err)))
   end
   if ok then
      pcall(function() require('lib.perf_counters').register('v098', _c) end)
   end
end

-- The owners exactly as install resolves them in the game.
function V098.live_owners()
   return {
      CS = radiant.mods.require('stonehearth.services.server.catalog.catalog_service'),
      CL = radiant.mods.require('stonehearth.lib.catalog.catalog_lib'),
      MAT = radiant.mods.require('stonehearth.components.material.material'),
      RES = radiant.resources,
      UTIL = radiant.util,
      NATIVE = rawget(_G, '_radiant') and _radiant.res,
      HOST = rawget(_G, '_host'),
   }
end

-- Read-only pin census (gate v098_pin_census): one row per function the module pins or calls during replay/verify,
-- plus the class-system dispatch around the pinned classes and the native entry points. emit(row) per row; returns
-- the row count. Nothing is written or wrapped.
function V098.pin_census(o, emit)
   local rows = 0
   local function row(name, fn, status)
      local src, a, b, h, what = '-', -1, -1, 'n/a', type(fn)
      if type(fn) == 'function' then
         local okI, d = pcall(debug.getinfo, fn, 'S')
         if okI and d then
            -- one token per field: spaces in a source path are written as %20
            src = tostring(d.source or '?'):gsub('^@', ''):gsub('\\', '/'):gsub(' ', '%%20')
            a, b, what = d.linedefined or -1, d.lastlinedefined or -1, tostring(d.what)
         end
         h = V098.body_hash(fn) or 'n/a'
      end
      rows = rows + 1
      emit(string.format('V098PIN name=%s src=%s lines=%s-%s hash=%s what=%s pin=%s', name, src, tostring(a), tostring(b),
         h, what, status or 'none'))
   end
   local function get(t, k, raw)
      if type(t) ~= 'table' and type(t) ~= 'userdata' then return nil end
      local ok, v = pcall(function()
         if raw then return rawget(t, k) end
         return t[k]
      end)
      return ok and v or nil
   end
   for _, pin in ipairs(V098.PINS) do
      local fn = get(o[pin[1]], pin[2], true)
      -- as the guard: the original behind V-785's / V-529's registered replacement
      if pin[1] == 'CL' and pin[2] == '_load_json' then fn = V098.v785_original(o.CL, fn) end
      if pin[1] == 'MAT' and pin[2] == '__user_init' then fn = V098.v529_original(o.MAT, fn) end
      row(pin[1] .. '.' .. pin[2], fn, V098.matches(fn, pin) and 'match' or 'drift')
   end
   local co = V098.consumer_owners()
   for _, pin in ipairs(V098.CONSUMER_PINS) do
      local fn = get(co[pin[1]], pin[2], true)
      if pin[1] == 'CO' and pin[2] == '_has_multiple_qualities_material_ingredient' then fn = V098.v894_original(co[pin[1]], fn) end
      row('consumer:' .. pin[1] .. '.' .. pin[2], fn, V098.matches(fn, pin) and 'match' or 'drift')
   end
   local variant = V098.res_variant(o.RES)
   for _, fname in ipairs(V098.RES_FNS) do
      local fn = get(o.RES, fname, true)
      local st = 'drift'
      for vname, v in pairs(V098.RES_VARIANTS) do
         local p = v[fname]
         if V098.matches(fn, { 'RES', fname, v.files, p[1], p[2], p[3] }) then st = 'match:' .. vname end
      end
      row('RES.' .. fname, fn, st .. (variant and '' or '(no-variant)'))
   end
   -- class-system dispatch (unclasslib class_mt via each class's metatable)
   for _, owner in ipairs({ 'CS', 'MAT' }) do
      local cls = o[owner]
      local mt = type(cls) == 'table' and getmetatable(cls) or nil
      row(owner .. '.__init(class)', get(cls, '__init'), 'none')
      local raw = get(cls, '__user_init', true)
      row(owner .. '.__user_init(raw)', raw, 'none')
      if owner == 'MAT' and V098.v529_original(cls, raw) ~= raw then
         row(owner .. '.__user_init(v529_original)', V098.v529_original(cls, raw), 'none')
      end
      row(owner .. '.mt.__call', get(mt, '__call', true), 'none')
      row(owner .. '.mt.__newindex', get(mt, '__newindex', true), 'none')
   end
   for _, fname in ipairs({ 'load_json', 'convert_to_canonical_path', 'load_manifest' }) do
      local fn = get(o.NATIVE, fname)
      row('NATIVE.' .. fname, fn, V098.native_ok(fn) and 'native_ok' or 'foreign')
   end
   row('HOST.get_mod_list', get(o.HOST, 'get_mod_list'), 'none')
   return rows
end

-- Test seam: forget the committed generation (a fresh install in the same VM).
function V098._reset_for_test()
   _owned, _installed, _cert = nil, false, nil
   _c.delivered = 0
end

return V098
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 1828e865
