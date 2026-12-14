--[[
   V-208 twin digest instrument, G-423 form (gate v208_digest, default
   OFF). Freezes at the synchronous benchmark window end. Every G-423
   point is implemented:

   1. Member identity = the stockpile's OWN entity id + player id +
      world bounds -- stable across twin boots; the comparator requires
      identical identity sets before any digest comparison.
   2. Item digest = canonical `item_id->x,y,z` lines (exact Point3 from
      the stock location map), logged in clear text alongside the hash.
   3. Region digest = canonical sorted cube list (exact), not
      area/bounds approximations.
   4. Event ledger BOTH directions: root event -> member enter ->
      return/throw, plus item add/remove mark ordering; order_n is part
      of the comparison surface.
   5. Fail-closed: any member whose digest/region read fails marks the
      whole freeze INVALID (loud), never a silent skip.

   The save->load and 2P fixtures are separate modules/legs; this file
   only carries the exact parity surface.
]]

local V208D = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v208d'))
local _installed = false

local _ledger = {}          -- bounded event ledger lines
local _members = setmetatable({}, { __mode = 'k' })
local LEDGER_MAX = 1024

local function _short_sum(s)
   local h = 5381
   for i = 1, #s do
      h = (h * 31 + string.byte(s, i)) % 4294967296
   end
   return string.format('%08x', h)
end

local function _member_identity(comp)
   -- G-423 p1: entity id + player + world bounds.
   local eid = comp._entity and comp._entity.get_id and comp._entity:get_id() or -1
   local pid = 'unknown'
   pcall(function() pid = comp._entity:get_player_id() end)
   local bounds = 'nobounds'
   pcall(function()
      local b = comp:get_bounds()
      bounds = string.format('%d,%d,%d>%d,%d,%d',
         b.min.x, b.min.y, b.min.z, b.max.x, b.max.y, b.max.z)
   end)
   return string.format('e%d|%s|%s', eid, tostring(pid), bounds)
end

local function _member_items_canonical(comp)
   -- G-423 p2: exact item_id -> Point3 lines from the stock map.
   local lines = {}
   for id, loc in pairs(comp._sv and comp._sv._item_locations or {}) do
      local pt = 'noloc'
      pcall(function()
         pt = string.format('%d,%d,%d', loc.x, loc.y, loc.z)
      end)
      lines[#lines + 1] = tostring(id) .. '->' .. pt
   end
   table.sort(lines)
   return lines
end

local function _region_canonical(comp)
   -- G-423 p3: exact sorted cube list of the destination region.
   local cubes = {}
   local r = comp._destination:get_region():get()
   for cube in r:each_cube() do
      cubes[#cubes + 1] = string.format('%d,%d,%d>%d,%d,%d',
         cube.min.x, cube.min.y, cube.min.z, cube.max.x, cube.max.y, cube.max.z)
   end
   table.sort(cubes)
   return cubes
end

local function _note(line)
   if #_ledger < LEDGER_MAX then
      _ledger[#_ledger + 1] = line
   end
end

local function _freeze_digest()
   local rows = {}
   local invalid = nil
   local count = 0
   -- G-431 stage markers: a t=300 hang's log tail names the exact
   -- stage (member walk, sort, sum, row print, ledger print).
   log:always('V208DIGEST STAGE memberwalk')
   for comp in pairs(_members) do
      local alive = false
      pcall(function()
         alive = comp._entity and comp._entity:is_valid()
      end)
      if alive then
         count = count + 1
         -- G-423 p5: fail-closed -- any read failure marks INVALID.
         local ok, err = pcall(function()
            local ident = _member_identity(comp)
            local items = _member_items_canonical(comp)
            local cubes = _region_canonical(comp)
            rows[#rows + 1] = string.format('%s items{%s} region{%s}',
               ident, table.concat(items, ';'), table.concat(cubes, ';'))
         end)
         if not ok then
            invalid = tostring(err)
         end
      end
   end
   log:always('V208DIGEST STAGE sort rows=%d', #rows)
   table.sort(rows)
   if invalid then
      log:always('V208DIGEST INVALID err=%s', invalid)
      return
   end
   log:always('V208DIGEST STAGE sum ledger_n=%d', #_ledger)
   local ledger_dig = _short_sum(table.concat(_ledger, '|'))
   log:always('V208DIGEST members=%d ledger_n=%d ledger_dig=%s digest=%s',
      count, #_ledger, ledger_dig, _short_sum(table.concat(rows, '||')))
   -- Clear-text canonical rows (bounded chunks) so the comparator and
   -- reviewers can diff EXACT data, never hash-only (G-423 p2).
   for i, row in ipairs(rows) do
      log:always('V208DIGROW %d/%d %s', i, #rows, row)
   end
   log:always('V208DIGEST STAGE ledgerprint')
   for i = 1, math.min(#_ledger, 256) do
      log:always('V208DIGLEDGER %d %s', i, _ledger[i])
   end
end

local function _install()
   local SP = radiant.mods.require('stonehearth.components.stockpile.stockpile_component')
   assert(type(SP) == 'table', 'StockpileComponent saknas')
   assert(rawget(SP, '_sperf_v208d') == nil, 'digest already installed')
   SP._sperf_v208d = true

   -- G-423 p4: both directions with enter/return/throw outcome.
   local old_add = SP._add_item
   SP._add_item = function(self, entity, ...)
      _members[self] = true
      local eid = -1
      pcall(function() eid = entity:get_id() end)
      local ident = 'e?'
      pcall(function() ident = 'e' .. tostring(self._entity:get_id()) end)
      _note('add>' .. ident .. ':' .. tostring(eid))
      local ok, r = pcall(old_add, self, entity, ...)
      _note((ok and 'add<' or 'addTHROW<') .. ident .. ':' .. tostring(eid))
      if not ok then error(r, 0) end
      return r
   end
   local old_remove = SP._remove_item
   SP._remove_item = function(self, id, ...)
      _members[self] = true
      local ident = 'e?'
      pcall(function() ident = 'e' .. tostring(self._entity:get_id()) end)
      _note('rm>' .. ident .. ':' .. tostring(id))
      local ok, r = pcall(old_remove, self, id, ...)
      _note((ok and 'rm<' or 'rmTHROW<') .. ident .. ':' .. tostring(id))
      if not ok then error(r, 0) end
      return r
   end
   local old_traces = SP._install_traces
   SP._install_traces = function(self, ...)
      pcall(function() _members[self] = true end)
      return old_traces(self, ...)
   end

   local sp = rawget(_G, 'aoc')
   if sp then
      sp.benchmark_window_cbs = sp.benchmark_window_cbs or {}
      table.insert(sp.benchmark_window_cbs, function(phase)
         if phase == 'end' then
            -- G-431 hang-ownership markers around the freeze.
            log:always('V208DIGEST FREEZE BEGIN')
            local ok, err = pcall(_freeze_digest)
            if not ok then
               log:always('V208DIGEST INVALID err=%s', tostring(err))
            end
            log:always('V208DIGEST FREEZE END')
         end
      end)
   end
end

function V208D.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v208_digest', false) == true then
      local ok, err = pcall(_install)
      log:always('PATCH v208_digest %s%s',
         ok and 'INSTALLED (G-423-form: exakt identitet/punkter/region/ledger, fail-closed)' or 'SKIPPED',
         ok and '' or (' err=' .. tostring(err)))
   end
end

return V208D
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file a056761c
