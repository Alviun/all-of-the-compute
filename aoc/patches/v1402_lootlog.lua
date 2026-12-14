--[[
   V-1402 The loot and mining paths no longer turn tables into log text that nobody logs (gate v1402_fix, default on;
   kill switch mods.aoc.v1402_fix=false; server; ACE 0.9.6.22 only; MPGate first).

   ACE 0.9.6.22 added detail log lines whose arguments are radiant.util.table_tostring(...) calls: every loot roll
   (ace_loot_table.lua:356, two tables), the mining service's roll (ace_mining_service.lua:23, two) and a mined point
   (ace_mining_zone_component.lua:340, two; :336 for a landmark). An argument is built before the logger tests its
   level, so with detail logging off (the default) a mined block formats five or more tables into text that is thrown
   away (Codex: 2 in 0.9.6.21b, 7 in 0.9.6.22).

   Fix, around ACE's three functions (run unchanged; none of them waits, so nothing else runs in between): while the
   logger of a line is below detail, radiant.util.table_tostring answers '' when, and only when, it is called from
   exactly that line of that file. Every other caller, a logger that is on and every other line get the real function.
   It is put back when the outermost of the three returns, also after an error. Loot, spawns and random numbers are
   untouched: the text was the only output of these calls.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1402'))
local _installed = false
local _c = { scopes = 0, skipped = 0, passed = 0, mp = 0, delivered = 0 }
V.counters = _c

local LOOT_SRC = 'stonehearth_ace/monkey_patches/ace_loot_table.lua'
local MINING_SRC = 'stonehearth_ace/monkey_patches/ace_mining_service.lua'
local ZONE_SRC = 'stonehearth_ace/monkey_patches/ace_mining_zone_component.lua'
-- each target: the class it is mixed into, the method, its pin, and the log lines inside it
V.TARGETS = {
   { module = 'stonehearth.lib.loot_table.loot_table', method = 'roll_loot', pin = { LOOT_SRC, 232, 358, 'fcfe7b56:3920' } },
   { module = 'stonehearth.services.server.mining.mining_service', method = 'roll_loot', pin = { MINING_SRC, 11, 25, '1baa63d3:616' } },
   { module = 'stonehearth.components.mining_zone.mining_zone_component', method = 'mine_point', pin = { ZONE_SRC, 324, 384, 'ea00eec5:3470' } },
}
-- file -> { line -> logger category }; every line logs at detail
V.SITES = {
   [LOOT_SRC] = { [356] = 'stonehearth_ace.loot_table' },
   [MINING_SRC] = { [23] = 'stonehearth_ace.mining' },
   [ZONE_SRC] = { [336] = 'stonehearth_ace.mining', [340] = 'stonehearth_ace.mining' },
}

function V._pinned(fn, pin)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or d.short_src or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   local h = require('patches.thought_icon_guard').body_hash(fn)
   if src:sub(-#pin[1]) == pin[1] and d.linedefined == pin[2] and d.lastlinedefined == pin[3] and h == pin[4] then return true end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(h)
end

local function _norm(src) return tostring(src or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower() end

-- the scope: one function in place of table_tostring while the outermost wrapped call runs
local _depth, _real, _scoped = 0, nil, nil
local _quiet = {}   -- file -> { line -> true } for this scope

local function _site_of(src, line)
   for file, lines in pairs(_quiet) do
      if src:sub(-#file) == file and lines[line] then return true end
   end
   return false
end

local function _make_scoped(real)
   return function(...)
      local info = debug.getinfo(2, 'Sl')
      if info and _site_of(_norm(info.source), info.currentline) then
         _c.skipped = _c.skipped + 1
         return ''
      end
      _c.passed = _c.passed + 1
      return real(...)
   end
end

-- V.SITES by logger category, built once per SITES table: one level question per category, not per line (Codex
-- G-1391: four questions for two categories before)
local _by_cat, _by_cat_of = nil, nil
local function _categories()
   if _by_cat_of ~= V.SITES then
      _by_cat, _by_cat_of = {}, V.SITES
      for file, lines in pairs(V.SITES) do
         for line, category in pairs(lines) do
            local l = _by_cat[category]
            if not l then l = {}; _by_cat[category] = l end
            l[#l + 1] = { file, line }
         end
      end
   end
   return _by_cat
end

local function _enter()
   if _depth == 0 then
      local any = false
      _quiet = {}
      for category, sites in pairs(_categories()) do
         if not radiant.log.is_enabled(category, radiant.log.DETAIL) then
            for _, s in ipairs(sites) do
               local file = s[1]
               _quiet[file] = _quiet[file] or {}
               _quiet[file][s[2]] = true
            end
            any = true
         end
      end
      if any then
         _real = radiant.util.table_tostring
         _scoped = _make_scoped(_real)
         radiant.util.table_tostring = _scoped
         _c.scopes = _c.scopes + 1
      end
   end
   _depth = _depth + 1
end

local function _leave()
   _depth = _depth - 1
   if _depth == 0 and _scoped then
      if radiant.util.table_tostring == _scoped then radiant.util.table_tostring = _real end
      _scoped, _real = nil, nil
      if _c.delivered == 0 and _c.skipped > 0 then
         _c.delivered = 1
         pcall(function() log:always('V1402 DELIVERED #1 a loot or mining step left out %d log texts that its loggers would have thrown away', _c.skipped) end)
      end
   end
end

local function _pack(...) return { n = select('#', ...), ... } end

function V._wrap(old)
   return function(...)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return old(...)
      end
      _enter()
      local r = _pack(pcall(old, ...))
      _leave()
      if not r[1] then error(r[2], 0) end
      return unpack(r, 2, r.n)
   end
end

-- exposed for the offline test: classes = { [module] = class }
function V._install(classes)
   local todo = {}
   for _, t in ipairs(V.TARGETS) do
      local C = classes[t.module]
      assert(type(C) == 'table', t.module .. ' missing')
      assert(rawget(C, '_aoc_v1402_' .. t.method) == nil, t.module .. ' already patched')
      local ok, why = V._pinned(C[t.method], t.pin)
      if not ok and t.method == 'mine_point' and C[t.method] == rawget(C, '_aoc_v827_wrapper') then
         -- AOC's V-827 wrapper (v125_mining.lua) around ACE's body: the log lines run inside it
         ok, why = V._pinned(rawget(C, '_aoc_v827_inner'), t.pin)
      end
      assert(ok, t.module .. '.' .. t.method .. ' is not ACE 0.9.6.22\'s body: ' .. tostring(why))
      todo[#todo + 1] = { C = C, t = t }
   end
   assert(type(radiant.util.table_tostring) == 'function' and type(radiant.log.is_enabled) == 'function', 'radiant helpers missing')
   for _, x in ipairs(todo) do
      rawset(x.C, '_aoc_v1402_' .. x.t.method, true)
      x.C[x.t.method] = V._wrap(x.C[x.t.method])
   end
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1402_fix', true) == false then
      log:always('PATCH v1402_fix SKIPPED (kill switch mods.aoc.v1402_fix=false)')
      return
   end
   local ok, err = pcall(function()
      local classes = {}
      for _, t in ipairs(V.TARGETS) do classes[t.module] = radiant.mods.require(t.module) end
      V._install(classes)
   end)
   if ok then pcall(function() require('lib.perf_counters').register('v1402', _c) end) end
   log:always('PATCH v1402_fix %s', ok and 'INSTALLED (loot and mining steps build no log text for loggers that are off)'
      or ('SKIPPED err=' .. tostring(err)))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 8a71eccc
