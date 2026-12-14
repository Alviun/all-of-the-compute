--[[
   V-1365 LostEms' catalog skin scan from a record (gate v1365_fix, default on; kill switch mods.aoc.v1365_fix=false;
   census mods.aoc.v1365_verify; client only; only with LostEms 4.2.1, Workshop 1458462550).

   LostEms runs lostems._patch_catalog_client (lostems/lostems_client.lua:52-74) from its radiant:init in every client
   session. For every alias in the client catalog it calls radiant.entities.get_entity_data(alias, 'lostems:skin_info'),
   which loads the alias's whole JSON (client_entities.lua:70-84), and for an alias whose data has `skins` it writes a
   new catalog[alias].skin_changer = { default_skin, skins = { [k] = { icon, ordinal } } }. Measured 2026-11-25 on a
   town with 59 mods: 11 750 aliases, 5.3 s at the title screen and 14.5 s in the load (V-1124 serves the catalog from
   a record, so nothing else reads these files at that point).

   The scan's result is a function of the mods' files and of the catalog. The record is bound to V-1124's binding
   (every enabled mod's engine content hash, type and order, the VM and the shop's sale multiplier; AOC is one of the
   mods), to LostEms' own content hash (the engine reports a .smod's SHA-256; pinned below, so the function is the
   one read here) and to the number of catalog aliases.

   Recording (no valid record): LostEms' function runs unchanged while get_entity_data notes, for the skin key only,
   which aliases returned data with `skins` and the table returned. Afterwards default_skin and each skin's key, icon
   and ordinal are read from those same tables, in their own pairs order, and checked against what the function
   wrote; the record goes to AOC's saved_objects.
   Replaying: in the catalog's own pairs order, every recorded alias gets a new skin_changer built the way the
   function builds it (the same constructors and the same insertion order); other entries are not touched, as the
   function leaves an alias without skins alone. The function's two log rows are written as it writes them, and
   LostEms' own radiant:init handler goes on to its lostems:client:init event unchanged.
   What is not repeated: the JSON of the 11 750 aliases is not loaded during the scan; a later reader loads the file
   it needs itself.

   Seam: AOC's client script runs before LostEms' (the engine fires a mod's radiant:init right after that mod's own
   script). A pass-through on radiant.events.listen waits for LostEms to register its radiant:init handler (its
   script's last statements, after the function is defined), wraps the function in the LostEms table and takes
   itself down; radiant:required_loaded takes it down when that never happens. LostEms runs unchanged when it is
   not loaded, has another content hash, its function is not at the known lines, the catalog or the record does not
   fit, or the record cannot be written.
]]

local V1365 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1365'))

V1365.OBJECT = 'v1365_lostems_skins'
V1365.SCHEMA = 1
V1365.KEY = 'lostems:skin_info'
-- LostEms 4.2.1 as the Workshop serves it 2026-11-25 (references/third_party/lostems_20261125)
V1365.LOSTEMS_HASH = '978dbf83fb79c6da4a1d93bc71777090d54eecfe45fc83b67fa3384842a43ca1'
V1365.PIN = { 'lostems_client.lua', 52, 74 }

local LISTS = { 'a', 'dp', 'dv', 'c', 'k', 'ip', 'iv', 'op', 'ov' }
local _c = { armed = 0, adopted = 0, replays = 0, records = 0, stock = 0, record_failed = 0, verify_equal = 0,
             verify_diff = 0, delivered = 0, replay_us = 0, stock_us = 0, positives = 0, aliases = 0 }
V1365.counters = _c
local _armed = false
local _real_listen = nil

V1365._deps = {
   get_mod_list = function() return radiant.resources.get_mod_list() end,
   all_mods = function()
      local r = nil
      _radiant.call('radiant:get_all_mods'):done(function(x) r = x end)
      return r
   end,
   binding = function() return require('patches.v1124_catalogrecord').binding_now() end,
   catalog = function()
      local cc = stonehearth.catalog_client
      return cc and cc._sv and cc._sv.catalog
   end,
   entities = function() return radiant.entities end,
   read = function(name)
      local obj = nil
      -- radiant.mods.read_object names the calling mod from a Lua frame of this file (V-790's note)
      local ok = pcall(function()
         obj = radiant.mods.read_object(name)
      end)
      return ok and obj or nil
   end,
   write = function(name, obj)
      radiant.mods.write_object(name, obj)
   end,
   write_log = function(text)
      radiant.log.write_('lostems', 0, text)
   end,
   now_us = function() return require('lib.clock_us').now_us() end,
   verify = function()
      local v = radiant.util.get_config('v1365_verify', false)
      return v == true
   end,
}

local function _span(t0)
   local t1 = V1365._deps.now_us()
   return (t0 and t1) and (t1 - t0) or 0
end

local function _scalar(v)
   local t = type(v)
   return v == nil or t == 'string' or t == 'number' or t == 'boolean'
end

local function _opt(present, value, v)
   if v == nil then
      present[#present + 1] = false
      value[#value + 1] = false
   else
      present[#present + 1] = true
      value[#value + 1] = v
   end
end

-- LostEms' function at its known lines in the pinned file
function V1365._shape(fn)
   if type(fn) ~= 'function' then return false, 'not a function' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   local p = V1365.PIN
   if src:sub(-#p[1]) == p[1] and d.linedefined == p[2] and d.lastlinedefined == p[3] then return true end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined)
end

-- LostEms' content hash as the engine reports it, when exactly one enabled copy is loaded
function V1365._lostems_hash()
   local r = V1365._deps.all_mods()
   if type(r) ~= 'table' then return nil end
   local h = nil
   for _, m in pairs(r) do
      if type(m) == 'table' and m.name == 'lostems' and m.userEnabled == true then
         if h ~= nil then return nil end
         h = m.hash
      end
   end
   return h
end

-- The binding this session's scan result must have been recorded under; nil and a reason without one.
function V1365._context()
   local cat = V1365._deps.catalog()
   if type(cat) ~= 'table' then return nil, 'no client catalog' end
   local n = 0
   for _, entry in pairs(cat) do
      if type(entry) ~= 'table' then return nil, 'a catalog entry that is not a table' end
      n = n + 1
   end
   local ok, binding, why = pcall(V1365._deps.binding)
   if not ok then return nil, 'binding: ' .. tostring(binding) end
   if type(binding) ~= 'string' then return nil, 'binding: ' .. tostring(why) end
   return { cat = cat, n = n, binding = binding }
end

-- The record's lists when it is this binding's record and every recorded alias is a catalog entry; nil otherwise.
function V1365._load(ctx)
   local obj = V1365._deps.read(V1365.OBJECT)
   if type(obj) ~= 'table' or obj.schema ~= V1365.SCHEMA or obj.binding ~= ctx.binding
      or obj.lostems ~= V1365.LOSTEMS_HASH or obj.entries ~= ctx.n or type(obj.count) ~= 'number' then
      return nil
   end
   local L = nil
   local ok = pcall(function()
      local reader = require('lib.scalar_pack').open(obj.pack)
      L = {}
      for _, name in ipairs(LISTS) do L[name] = reader.list(name) end
   end)
   if not ok or L == nil then return nil end
   local na = #L.a
   if na ~= obj.count or #L.dp ~= na or #L.dv ~= na or #L.c ~= na then return nil end
   local nk = 0
   for i = 1, na do
      local c = L.c[i]
      if type(L.a[i]) ~= 'string' or type(c) ~= 'number' or c < 0 or c ~= math.floor(c) then return nil end
      if type(ctx.cat[L.a[i]]) ~= 'table' then return nil end
      nk = nk + c
   end
   if #L.k ~= nk or #L.ip ~= nk or #L.iv ~= nk or #L.op ~= nk or #L.ov ~= nk then return nil end
   return L
end

-- What the record holds, per alias: { d = default_skin, keys = {...}, icon = {...}, ordinal = {...} }
local function _by_alias(L)
   local by, j = {}, 0
   for i = 1, #L.a do
      local e = { keys = {}, icon = {}, ordinal = {} }
      if L.dp[i] then e.d = L.dv[i] end
      for s = 1, L.c[i] do
         j = j + 1
         e.keys[s] = L.k[j]
         if L.ip[j] then e.icon[s] = L.iv[j] end
         if L.op[j] then e.ordinal[s] = L.ov[j] end
      end
      by[L.a[i]] = e
   end
   return by
end

-- The function's writes, from the record: the same constructors, the catalog's pairs order, each alias's skins in
-- their recorded order.
function V1365._apply(cat, by)
   local n = 0
   for alias, entry in pairs(cat) do
      local e = by[alias]
      if e ~= nil then
         entry.skin_changer = {
            default_skin = e.d,
            skins = {}
         }
         local skins = entry.skin_changer.skins
         for s = 1, #e.keys do
            skins[e.keys[s]] = {
               icon = e.icon[s],
               ordinal = e.ordinal[s]
            }
         end
         n = n + 1
      end
   end
   return n
end

-- The record from what the function was given: the aliases in the order it met them and the very tables it read.
-- Raises when a value cannot be stored or the catalog does not hold what the function wrote from them.
function V1365._capture(cat, seen)
   local L = {}
   for _, name in ipairs(LISTS) do L[name] = {} end
   for i = 1, #seen do
      local alias, sc = seen[i][1], seen[i][2]
      local d = sc.default_skin
      if not _scalar(d) then error('default_skin of ' .. alias .. ' is a ' .. type(d)) end
      local wrote = cat[alias] and cat[alias].skin_changer
      if type(wrote) ~= 'table' or wrote.default_skin ~= d or type(wrote.skins) ~= 'table' then
         error('the catalog does not hold the skins of ' .. alias)
      end
      L.a[#L.a + 1] = alias
      _opt(L.dp, L.dv, d)
      local c = 0
      for k, v in pairs(sc.skins) do
         local tk = type(k)
         if tk ~= 'string' and tk ~= 'number' then error('a skin key of type ' .. tk .. ' in ' .. alias) end
         local icon, ordinal = v.icon, v.ordinal
         if not _scalar(icon) or not _scalar(ordinal) then error('a skin value that is not a scalar in ' .. alias) end
         local w = wrote.skins[k]
         if type(w) ~= 'table' or w.icon ~= icon or w.ordinal ~= ordinal then error('skin ' .. tostring(k) .. ' of ' .. alias .. ' differs') end
         L.k[#L.k + 1] = k
         _opt(L.ip, L.iv, icon)
         _opt(L.op, L.ov, ordinal)
         c = c + 1
      end
      for k in pairs(wrote.skins) do
         if sc.skins[k] == nil then error('skin ' .. tostring(k) .. ' of ' .. alias .. ' was not in its data') end
      end
      L.c[#L.c + 1] = c
   end
   return L
end

-- LostEms' function, unchanged, with the skin lookups noted. Errors propagate as the function's own.
function V1365._observed(orig, ...)
   local E = V1365._deps.entities()
   local real = E.get_entity_data
   local seen = {}
   local key = V1365.KEY
   E.get_entity_data = function(arg0, k, throw_error)
      local r = real(arg0, k, throw_error)
      -- the function's own test (lostems_client.lua:57) for a table; a string has no `skins` there either
      if k == key and type(arg0) == 'string' and type(r) == 'table' and r.skins then seen[#seen + 1] = { arg0, r } end
      return r
   end
   local ok, err = pcall(orig, ...)
   if E.get_entity_data ~= real then E.get_entity_data = real end
   if not ok then error(err, 0) end
   return seen
end

-- Every alias's skin_changer as text (pairs order included); aliases without one are left out.
function V1365._projection(cat)
   local out = {}
   local function ser(v, depth)
      if type(v) ~= 'table' then return type(v) .. ':' .. tostring(v) end
      if depth > 4 then return 'deep' end
      local parts = {}
      for k, x in pairs(v) do parts[#parts + 1] = type(k) .. ':' .. tostring(k) .. '=' .. ser(x, depth + 1) end
      return '{' .. table.concat(parts, ',') .. '}'
   end
   for alias, entry in pairs(cat) do
      local sc = rawget(entry, 'skin_changer')
      if sc ~= nil then out[alias] = ser(sc, 0) end
   end
   return out
end

local function _same(a, b)
   local n, first = 0, nil
   for k, v in pairs(a) do
      if b[k] ~= v and first == nil then first = k end
      n = n + 1
   end
   for k in pairs(b) do
      if a[k] == nil and first == nil then first = k end
   end
   return first == nil, n, first
end

-- Census (v1365_verify): the replayed result against the function itself on the same catalog; the function's
-- result stays.
function V1365._verify(ctx, orig, by, replay_us, ...)
   local cat = ctx.cat
   local before = {}
   for alias, entry in pairs(cat) do before[alias] = { rawget(entry, 'skin_changer') } end
   V1365._apply(cat, by)
   local R = V1365._projection(cat)
   for alias, entry in pairs(cat) do rawset(entry, 'skin_changer', before[alias][1]) end
   local t0 = V1365._deps.now_us()
   orig(...)
   local stock_us = _span(t0)
   local S = V1365._projection(cat)
   local eq, n, first = _same(R, S)
   if eq then _c.verify_equal = _c.verify_equal + 1 else _c.verify_diff = _c.verify_diff + 1 end
   log:always('V1365VERIFY equal=%d with_skins=%d aliases=%d replay_ms=%.1f stock_ms=%.1f first_diff=%s', eq and 1 or 0,
              n, ctx.n, replay_us / 1000, stock_us / 1000, tostring(first))
end

-- The wrapped function: replay a valid record, otherwise run LostEms' function and record what it did.
function V1365._wrap(orig)
   return function(...)
      local ctx, why = V1365._context()
      if ctx == nil then
         _c.stock = _c.stock + 1
         log:always('V1365 STOCK (%s)', tostring(why))
         orig(...)
         return
      end
      local t0 = V1365._deps.now_us()
      local L = V1365._load(ctx)
      if L ~= nil then
         local by = _by_alias(L)
         local verify = V1365._deps.verify()
         if verify then
            V1365._verify(ctx, orig, by, _span(t0), ...)
            return
         end
         V1365._deps.write_log('LostEms: Client catalog patching started.')
         local n = V1365._apply(ctx.cat, by)
         V1365._deps.write_log('LostEms: Client catalog patching finished.')
         local us = _span(t0)
         _c.replays = _c.replays + 1
         _c.replay_us, _c.positives, _c.aliases = us, n, ctx.n
         if _c.delivered == 0 then
            _c.delivered = 1
            log:always('V1365 DELIVERED #1 LostEms skin scan from the record: %d aliases with skins of %d in %.1f ms; no alias file read (LostEms reads all %d)',
                       n, ctx.n, us / 1000, ctx.n)
         end
         return
      end
      local seen = V1365._observed(orig, ...)
      local stock_us = _span(t0)
      _c.stock_us = stock_us
      local ok, err = pcall(function()
         local R = V1365._capture(ctx.cat, seen)
         local obj = { schema = V1365.SCHEMA, binding = ctx.binding, lostems = V1365.LOSTEMS_HASH, entries = ctx.n,
                       count = #R.a, pack = require('lib.scalar_pack').pack(R) }
         V1365._deps.write(V1365.OBJECT, obj)
      end)
      if ok then
         _c.records = _c.records + 1
         log:always('V1365 RECORDED %d aliases with skins of %d (LostEms read every alias in %.1f s)', #seen, ctx.n, stock_us / 1e6)
      else
         _c.record_failed = _c.record_failed + 1
         log:always('V1365 RECORD FAILED (%s); LostEms ran unchanged', tostring(err))
      end
   end
end

function V1365._adopt(lostems)
   local ok, err = pcall(function()
      assert(rawget(lostems, '_aoc_v1365') == nil, 'already wrapped')
      local fn = rawget(lostems, '_patch_catalog_client')
      local shaped, where = V1365._shape(fn)
      assert(shaped, '_patch_catalog_client is not at its known lines: ' .. tostring(where))
      rawset(lostems, '_aoc_v1365', true)
      rawset(lostems, '_patch_catalog_client', V1365._wrap(fn))
   end)
   if ok then
      _c.adopted = _c.adopted + 1
      pcall(function() require('lib.perf_counters').register('v1365', _c) end)
   end
   log:always('PATCH v1365_fix %s', ok and 'INSTALLED (LostEms 4.2.1: its catalog skin scan comes from a record bound to the mods; LostEms runs unchanged when anything differs)'
      or ('SKIPPED err=' .. tostring(err)))
end

local function _disarm()
   if _real_listen ~= nil and radiant.events.listen == V1365._hook then radiant.events.listen = _real_listen end
   _armed = false
end

-- The pass-through on radiant.events.listen: every call goes on unchanged; LostEms' own radiant:init registration
-- wraps its function first.
function V1365._hook(object, event, ...)
   if _armed and event == 'radiant:init' and type(object) == 'table' and object == rawget(_G, 'lostems') then
      local instance, fn = ...
      if instance == object and fn == rawget(object, '_on_init') then
         _disarm()
         V1365._adopt(object)
      end
   end
   return _real_listen(object, event, ...)
end

function V1365._reset()
   _disarm()
   _real_listen = nil
   for k in pairs(_c) do _c[k] = 0 end
end

function V1365.install(ctx)
   if ctx ~= 'client' or _real_listen ~= nil then return end
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v1365_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v1365_fix', true) == false then
      log:always('PATCH v1365_fix SKIPPED (kill switch mods.aoc.v1365_fix=false)')
      return
   end
   local loaded = false
   for _, mod in ipairs(V1365._deps.get_mod_list() or {}) do
      if mod == 'lostems' then loaded = true end
   end
   if not loaded then
      log:always('PATCH v1365_fix SKIPPED (LostEms not loaded)')
      return
   end
   if rawget(_G, 'lostems') ~= nil then
      log:always('PATCH v1365_fix SKIPPED (LostEms started before AOC: its scan has run)')
      return
   end
   local h = V1365._lostems_hash()
   if h ~= V1365.LOSTEMS_HASH then
      log:always('PATCH v1365_fix SKIPPED (LostEms is not the known 4.2.1 file: %s)', tostring(h))
      return
   end
   _real_listen = radiant.events.listen
   _armed = true
   _c.armed = 1
   radiant.events.listen = V1365._hook
   _real_listen(radiant, 'radiant:required_loaded', function()
      if _armed then
         _disarm()
         log:always('PATCH v1365_fix SKIPPED (LostEms did not register its radiant:init after AOC)')
      end
   end)
end

return V1365
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file abcd0327
