--[[
   V-515 (gate v515_fix, default ON since 2026-09-23 after the real fix/control cells and the G-962 transaction; kill
   switch mods.aoc.v515_fix=false). road_data.lua's file-local _reflow_blocks (:33-68) re-parents the fixtures that land on
   a NEW road fragment after a split (add_hole :116-127 from HoleTool, extrude :155-189). Its loop (:51-54) shadows
   the old road `data` with the fixture and hands move_to the local origin -N + 2L instead of O + L - N (O = old
   road origin, L = the fixture's old local origin, N = the new fragment's origin): the fixture lands at world 2L
   instead of O + L.

   Form: wrappers on the two public entries of the live class, no body replica (the helper is an upvalue this VM
   cannot reach). Before the original runs the wrapper records O and every fixture's L; afterwards, for every
   fixture the original moved onto a new fragment (new_datum[bid].fixtures), it issues one more mutate_data with the
   original's own move_to form and the correct origin. BuildingService:mutate_data is keyed by bid
   (building_service.lua:207-221), so the corrected data replaces the pending wrong one inside the same command: at
   commit the result equals a corrected helper's (same bids, owner, sub-bid reset, direction, rotation), and the
   original's get_next_bid side effect stays. Server only: the original never re-parents on the client (:50).
   MPGate is the first branch. Pins: both bodies by file and line span; drift keeps stock. One bounded receipt at
   the first real split that moved a fixture. The corrections of one split are one transaction (G-957, G-962):
   computed first, written only through the known map commit (BuildingService:mutate_data, building_service.lua:
   207-221) and otherwise not at all, and on any fault the service's pending maps are put back exactly as stock left
   them; a failed split is counted, never delivered.
]]

local V515 = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v515fix'))
local _installed = false
local _c = { calls = 0, splits = 0, moved = 0, delegated_mp = 0, stock_fallback = 0, delivered = 0, cell_moved = 0, errors = 0,
   aborted = 0, unknown_commit = 0 }
V515.counters = _c
-- Provenance: the cell's disposable roads split through the live class; counted separately, never the receipt.
V515._in_cell = false

-- Server VM only: lib.mp_gate reads the session-server surface the client VM does not have.
local _mpg = nil

local function _pin(RD, name, lo, hi)
   local fn = rawget(RD, name)
   assert(type(fn) == 'function', name .. ' missing')
   local d = debug.getinfo(fn, 'S')
   assert(d.short_src:find('road_data', 1, true) and d.linedefined == lo and d.lastlinedefined == hi,
      name .. ' drifted: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   return fn
end

local function _p3(p)
   return _radiant.csg.Point3(p.x, p.y, p.z)
end

local function _receipt(n)
   if V515._in_cell then
      _c.cell_moved = _c.cell_moved + n
   elseif _c.delivered == 0 then
      _c.delivered = 1
      log:always('V515 DELIVERED #1 a road split re-parented %d fixture(s) onto a new fragment at their real world position (stock sent them to twice their local origin)', n)
   end
end

-- The corrections of one split are ONE transaction (G-957, G-962) owned by BuildingService's pending maps. They are
-- written only through the known map commit: mutate_data's shipped body (building_service.lua:207-221), one keyed
-- write into _removed, _added or _mutated. Any other mutate_data, or a pending map that is not a plain table, keeps
-- the stock result before the first correction write. The three maps are copied first; every write must land at its
-- own bid, and on any fault the maps are put back from the copies with plain table writes, which cannot fault. A
-- failed split is therefore committed exactly as stock left it, never partly corrected, and only a split whose every
-- correction landed counts as moved and can deliver the receipt.
local MAPS = { '_removed', '_added', '_mutated' }

local function _known_commit(BS)
   local fn = BS.mutate_data
   local d = type(fn) == 'function' and debug.getinfo(fn, 'S') or nil
   if not (d and tostring(d.short_src):find('building_service', 1, true) and d.linedefined == 207 and d.lastlinedefined == 221) then
      return nil, 'mutate_data is not the known map commit: ' .. (d and (tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined)) or type(fn))
   end
   local maps = {}
   for i, k in ipairs(MAPS) do
      local m = BS[k]
      if type(m) ~= 'table' or getmetatable(m) ~= nil then return nil, 'pending map ' .. k .. ' is not a plain table' end
      maps[i] = m
   end
   return maps
end

local function _copy(t)
   local r = {}
   for k, v in pairs(t) do r[k] = v end
   return r
end

local function _put_back(m, saved)
   for k in pairs(m) do
      if saved[k] == nil then m[k] = nil end
   end
   for k, v in pairs(saved) do m[k] = v end
end

local function _apply_all(BS, writes)
   local maps, why = _known_commit(BS)
   if not maps then
      _c.unknown_commit = _c.unknown_commit + 1
      return false, 'nothing written, ' .. why
   end
   local saved = { _copy(maps[1]), _copy(maps[2]), _copy(maps[3]) }
   local ok, err = pcall(function()
      for _, w in ipairs(writes) do
         BS:mutate_data(w.new)
         if not (rawequal(maps[1][w.bid], w.new) or rawequal(maps[2][w.bid], w.new) or rawequal(maps[3][w.bid], w.new)) then
            error('the correction for bid ' .. tostring(w.bid) .. ' did not land at its bid', 0)
         end
      end
   end)
   if ok then return true end
   for i = 1, 3 do _put_back(maps[i], saved[i]) end
   return false, err
end

-- The corrected entry: record O and L, run stock, then re-issue the moved fixtures with O + L - N.
local function _corrected(old)
   return function(self, ...)
      if _mpg ~= nil and _mpg.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return old(self, ...)
      end
      local BS = rawget(_G, 'stonehearth') and stonehearth.building
      local O = self.origin
      local fixtures = self.fixtures
      if BS == nil or O == nil or type(fixtures) ~= 'table' then
         _c.stock_fallback = _c.stock_fallback + 1
         return old(self, ...)
      end
      _c.calls = _c.calls + 1
      local L = {}
      for id in pairs(fixtures) do
         local f = BS:get_data(id)
         local p = f and f.get_origin and f:get_origin()
         if p then L[id] = _p3(p) end
      end
      local O2 = _p3(O)
      local new_data, new_datum = old(self, ...)
      if type(new_datum) == 'table' then
         -- 1. every corrected datum, nothing written yet
         local writes = {}
         local okc, errc = pcall(function()
            for nbid, nd in pairs(new_datum) do
               local N = nd:get_origin()
               for id in pairs(nd.fixtures or {}) do
                  local l = L[id]
                  local f = BS:get_data(id)
                  if l and f then
                     -- the same move_to form as road_data.lua:53 (owner = the new fragment, sub-bid reset)
                     local moved = f:move_to(nbid, O2 + l - N, f:get_direction(), nil)
                     local bid = moved:get_bid()
                     assert(bid ~= nil and bid == f:get_bid(), 'the corrected datum changed its bid')
                     writes[#writes + 1] = { bid = bid, new = moved }
                  end
               end
            end
         end)
         if not okc then
            _c.errors = _c.errors + 1
            _c.aborted = _c.aborted + 1
            log:always('V515 correction aborted before any write, the split keeps the stock result: %s', tostring(errc))
            return new_data, new_datum
         end
         -- 2. all written through the known commit, or the pending maps exactly as stock left them
         local okw, errw = _apply_all(BS, writes)
         if not okw then
            _c.errors = _c.errors + 1
            _c.aborted = _c.aborted + 1
            log:always('V515 correction not applied, the split keeps the stock result: %s', tostring(errw))
            return new_data, new_datum
         end
         local n = #writes
         if n > 0 then
            _c.splits = _c.splits + 1
            _c.moved = _c.moved + n
            _receipt(n)
         end
      end
      return new_data, new_datum
   end
end

-- Wraps the live class; exposed for the offline suite.
function V515._wrap(RD)
   assert(type(RD) == 'table', 'RoadData missing')
   assert(rawget(RD, '_aoc_v515') == nil, 'already patched')
   local old_hole = _pin(RD, 'add_hole', 116, 127)
   local old_extrude = _pin(RD, 'extrude', 155, 189)
   RD._aoc_v515 = true
   RD._aoc_v515_old = { add_hole = old_hole, extrude = old_extrude }
   RD.add_hole = _corrected(old_hole)
   RD.extrude = _corrected(old_extrude)
end

local function _install()
   local RD = radiant.mods.require('stonehearth.lib.building.road_data')
   V515._wrap(RD)
end

function V515.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v515_fix', true) == false then
      log:always('PATCH v515_fix SKIPPED (kill switch v515_fix=false)')
      return
   end
   _mpg = require 'lib.mp_gate'
   local ok, err = pcall(_install)
   if not ok then
      log:always('PATCH v515_fix SKIPPED err=%s', tostring(err))
      return
   end
   log:always('PATCH v515_fix INSTALLED (road split re-parents fixtures onto new fragments at O + L - N; the shipped helper sends them to -N + 2L)')
   pcall(function()
      require('lib.perf_counters').register('v515', _c)
   end)
end

return V515
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file a773947d
