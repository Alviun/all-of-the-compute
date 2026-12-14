--[[
   V-528 (CPU #58, C; client-local; gate mods.aoc.v528_fix, default ON; kill switch mods.aoc.v528_fix=false):
   ACE's XZRegionSelector:_resolve_endpoints (services/client/selection/xz_region_selector.lua:547-567, the ACE
   override of the stock file) evaluates tostring(q0), tostring(q1) for five log:spam calls (:548/551/554/557/560)
   on every changed-brick drag step. With spam off the logger's spam method is set_log_level's no-op closure
   (radiant/modules/log.lua:169-180), so the ten conversions are discarded.

   Which method the module's logger has: the logger is a file local of that module (:13) that no code outside the
   file can reach (the sandbox has no debug.getupvalue) and that the file never re-levels. create_logger set its
   methods once from Log.get_log_level(category) (log.lua:138,183), and that per-category cache is filled once
   and never changed (log.lua:40-47). The category is (__get_current_module_name(3) or 'c') .. '.xz_region_selector'
   (log.lua:129), and that name is read from the defining chunk's source (radiant/lib/env.lua:23-43), which every
   function of the chunk shares; it is derived here from the pinned function's own source. So the spam method is
   the writer exactly when get_log_level(category) >= Log.SPAM, for the whole session.

   Fix: a pinned replica on the live class (and on PatternXZRegionSelector's mixin copy when it is the same
   function). At entry the level is read through the captured, pinned Log.get_log_level; if spam is on for that
   category the captured original runs (exact text through the module's own logger). Otherwise each of the five
   sites skips the two conversions only when both values are nil, a boolean or a native Point3 (whose tostring
   cannot throw) and the global tostring is still the builtin; anything else is converted in stock order through
   the global tostring, so a foreign __tostring or tostring keeps its calls and its throw. Transforms, their
   order, the changed-brick gates and the return values are unchanged.

   Client-local: each client's own selection in its own VM, so there is no MPGate branch and no multiplayer
   parity claim (CLAUDE.md fix-closure rule 6). Nothing is saved.

   Receipt: one bounded `V528 DELIVERED #1` the first time a real (non-cell) call skipped at least one Point3
   conversion. Calls while V528._cell_active is set book cell_* counters and never consume it.
]]

local V528 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v528'))
local _installed = false
local _c = { fast = 0, skipped = 0, formatted_sites = 0, delegated_on = 0, delegated_foreign = 0,
             cell_fast = 0, cell_skipped = 0, delivered = 0 }
V528.counters = _c
V528._cell_active = false
V528.orig = nil
V528.category = nil

local CLASS = 'stonehearth.services.client.selection.xz_region_selector'
local PATTERN = 'stonehearth_ace.services.client.selection.pattern_xz_region_selector'
local SUB_CATEGORY = 'xz_region_selector'
local SPAM = 9
local SRC = 'services/client/selection/xz_region_selector.lua'
local PINS = {
   resolve_endpoints = { SRC, 547, 567, 'e74cc069:1159' },
   get_log_level = { 'radiant/modules/log.lua', 40, 47, 'eaa9e42e:245' },
   create_logger = { 'radiant/modules/log.lua', 124, 185, '684d3ee1:2650' },
}
V528.PINS = PINS

-- Bound at install.
local _orig = nil
local _cat = nil
local _get_level = nil
local _tostring = nil
local _p3mt = nil

function V528.body_hash(fn)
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

local function _pin(fn, name)
   local p = PINS[name]
   assert(type(fn) == 'function', name .. ' missing')
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source):gsub('^@', ''):gsub('\\', '/'):lower()
   assert(src:sub(-#p[1]) == p[1] and d.linedefined == p[2] and d.lastlinedefined == p[3],
      name .. ' drifted: ' .. src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   local h, why = V528.body_hash(fn)
   assert(h == p[4], name .. ' body differs: read ' .. tostring(h or why) .. ' pinned ' .. p[4])
end

-- radiant/lib/env.lua:31-42 applied to a chunk source; nil where __get_current_module_name returns nil.
function V528.module_name(source)
   if type(source) ~= 'string' or source:sub(1, 1) ~= '@' then
      return nil
   end
   local modname = source:match('@([^/\\]*)')
   if not modname then
      modname = source:match('@\\.[/\\]([^/\\]*)')
   end
   return modname
end

-- The values whose tostring has no side effect and cannot throw.
local function _plain(v)
   if v == nil or v == true or v == false then return 0 end
   if type(v) == 'userdata' and getmetatable(v) == _p3mt then return 1 end
   return nil
end

-- One log:spam site with spam off: returns the Point3 conversions skipped, or converts in stock order through the
-- global tostring, as the stock argument list does.
local function _site(a, b)
   local ka, kb = _plain(a), _plain(b)
   if ka and kb and rawequal(rawget(_G, 'tostring'), _tostring) then
      return ka + kb
   end
   _c.formatted_sites = _c.formatted_sites + 1
   tostring(a)
   tostring(b)
   return 0
end

local function _book(n)
   if V528._cell_active then
      _c.cell_fast = _c.cell_fast + 1
      _c.cell_skipped = _c.cell_skipped + n
      return
   end
   _c.fast = _c.fast + 1
   _c.skipped = _c.skipped + n
   if n > 0 and _c.delivered == 0 then
      _c.delivered = 1
      log:always('V528 DELIVERED #1 XZ endpoint resolution ran without %d disabled-spam coordinate conversions (logger %s, level %s < %d)',
         n, tostring(_cat), tostring(_get_level(_cat)), SPAM)
   end
end

-- xz_region_selector.lua:547-567; each log:spam line becomes _site (see the header). The level is read through the
-- captured pinned Log.get_log_level, so a later replacement of the module function cannot change the answer.
function V528.resolve_endpoints(self, q0, q1, stabbed_normal)
   local level = _get_level(_cat)
   if type(level) ~= 'number' or level >= SPAM then
      _c.delegated_on = _c.delegated_on + 1
      return _orig(self, q0, q1, stabbed_normal)
   end
   local n = _site(q0, q1)

   q0, q1 = self._get_proposed_points_fn(q0, q1, stabbed_normal)
   n = n + _site(q0, q1)

   q0, q1 = self:_find_valid_region(q0, q1)
   n = n + _site(q0, q1)

   q0, q1 = self:_limit_dimensions(q0, q1)
   n = n + _site(q0, q1)

   q0, q1 = self._get_resolved_points_fn(q0, q1, stabbed_normal)
   n = n + _site(q0, q1)
   _book(n)

   if not q0 or not q1 then
      return nil, nil
   end

   return q0, q1
end

local function _install()
   local XZ = radiant.mods.require(CLASS)
   assert(type(XZ) == 'table', 'XZRegionSelector class missing')
   assert(rawget(XZ, '_aoc_v528') == nil, 'already patched')
   local stock = rawget(XZ, '_resolve_endpoints')
   _pin(stock, 'resolve_endpoints')
   local L = radiant.log
   _pin(L.get_log_level, 'get_log_level')
   _pin(L.create_logger, 'create_logger')
   assert(L.SPAM == SPAM, 'Log.SPAM changed: ' .. tostring(L.SPAM))
   local modname = V528.module_name(debug.getinfo(stock, 'S').source)
   local cat = (modname or 'c') .. '.' .. SUB_CATEGORY
   local level = L.get_log_level(cat)
   assert(type(level) == 'number', 'log level for ' .. cat .. ' is ' .. type(level))
   local p = _radiant.csg.Point3(0, 0, 0)
   assert(type(p) == 'userdata', 'Point3 is not native: ' .. type(p))
   local mt = getmetatable(p)
   assert(mt ~= nil and getmetatable(_radiant.csg.Point3(1, 2, 3)) == mt, 'Point3 metatable not shared')
   local ts = rawget(_G, 'tostring')
   assert(type(ts) == 'function' and debug.getinfo(ts, 'S').what == 'C', 'tostring is not the builtin')
   local PXZ = nil
   pcall(function() PXZ = radiant.mods.require(PATTERN) end)
   local pattern_same = type(PXZ) == 'table' and rawequal(rawget(PXZ, '_resolve_endpoints'), stock)

   -- Nothing published until every guard held; the markers last.
   _orig = stock
   _cat = cat
   _get_level = L.get_log_level
   _tostring = ts
   _p3mt = mt
   V528.orig = stock
   V528.category = cat
   XZ._resolve_endpoints = V528.resolve_endpoints
   if pattern_same then
      PXZ._resolve_endpoints = V528.resolve_endpoints
      PXZ._aoc_v528 = true
   end
   XZ._aoc_v528 = true
   return cat, level, pattern_same
end

function V528.install(ctx)
   if _installed or ctx ~= 'client' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v528_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   -- Default ON (C-720): fix/control cells R52/R53 on these bytes and the inclusive ABBA pair; false is the kill switch.
   if radiant.util.get_config('v528_fix', true) == false then
      log:always('PATCH v528_fix SKIPPED (kill switch mods.aoc.v528_fix=false)')
      return
   end
   local ok, cat, level, pattern_same = pcall(_install)
   if ok then
      log:always('PATCH v528_fix INSTALLED (XZ endpoint resolution skips disabled-spam Point3 conversions; logger %s level %s; pattern copy %s; client-local)',
         tostring(cat), tostring(level), pattern_same and 'patched' or 'left stock')
      pcall(function() require('lib.perf_counters').register('v528', _c) end)
   else
      log:always('PATCH v528_fix SKIPPED err=%s', tostring(cat))
   end
end

return V528
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 4a4a6774
