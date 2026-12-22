--[[
   V-100 (gate v100_fix, default OFF until the fix/control cells pass; blue B):
   finished buildings keep their whole edit undo history (_sv._op_stack +
   _sv._current_op, building.lua:47-49) in the save graph and the Lua heap
   forever. Only mark_ready_for_destruction (:518-519) ever clears it; undo is
   rejected permanently once a plan exists (building_service undo path;
   in_progress :678-680). Ottoman: 148 buildings, 1 793 ops, 6.46 MB proxy.

   Fix: retire the stack at the three safe boundaries the canon names, and only
   there -- AFTER the stock/ACE body returned normally:
     1. _on_building_start (ACE ace_building.lua:316-321 -> stock :860-892) when
        the building is BUILDING with a live plan;
     2. instabuild (live slot: stock :686-765, ACE :371-375 or the V-176 / V-324
        owners) when the status is FINISHED;
     3. activate(loading) (ACE :34-54) when loading a FINISHED building.
   A failed plan (NONE, :832-858), editable blueprints and any thrown body keep
   the stack untouched: the post-step runs only on normal return and never
   touches the arguments or the return values. Retire = new {} and cursor 0
   with mark_changed (the exact shape of :518-519). MPGate.latched() is the
   first branch (stock in MP). Kill switch mods.aoc.v100_fix=false. One bounded
   `V100 DELIVERED #1` receipt on the first natural retirement of a non-empty
   stack; V100._cell_active routes fixture traffic to cell_* counters (G-849).
]]

local MPGate = require 'lib.mp_gate'

local V100 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v100'))
local _installed = false
local _c = { starts = 0, instabuilds = 0, restores = 0, cleared = 0, ops_dropped = 0,
             cell_cleared = 0, cell_ops_dropped = 0, delivered = 0, err = 0 }
V100.counters = _c
V100._cell_active = false
V100.sources = {}

local STOCK = 'stonehearth/components/building2/building.lua'
local ACE = 'stonehearth_ace/monkey_patches/ace_building.lua'
local OWNERS = { 'aoc/patches/v176_fix.lua', 'aoc/patches/v324_ladder_guard.lua' }

local function _src(fn)
   local d = debug.getinfo(fn, 'S')
   local s = tostring(d.source or d.short_src or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   return s, d.linedefined, d.lastlinedefined
end

local function _ends(src, suffix)
   local n = #suffix
   return src == suffix or (#src > n and src:sub(-n) == suffix and src:sub(-n - 1, -n - 1) == '/')
end

-- Accept exactly the stock span, the ACE span or a known AOC owner (V-176 / V-324
-- wrap instabuild in this tree), or a listed mod wrapper this fix may wrap from outside (lib/reseat.lua, outer:
-- Underground Building's activate; this fix only runs after the call returns); anything else is foreign and refuses.
local function _accept(fn, label, stock_span, ace_span)
   assert(type(fn) == 'function', label .. ' missing')
   local src, a, b = _src(fn)
   if _ends(src, STOCK) and a == stock_span[1] and b == stock_span[2] then return 'stock' end
   if ace_span and _ends(src, ACE) and a == ace_span[1] and b == ace_span[2] then return 'ace' end
   for _, o in ipairs(OWNERS) do
      if _ends(src, o) then return 'owner:' .. o end
   end
   local w = require('lib.reseat').known(fn)
   if w and w.outer then return 'over:' .. w.mod end
   error(label .. ' foreign/drifted: ' .. src .. ':' .. tostring(a) .. '-' .. tostring(b))
end

local function _retire(self, why)
   local sv = self._sv
   local ops = sv and sv._op_stack
   if type(ops) ~= 'table' then return end
   local n = #ops
   if n == 0 and (sv._current_op or 0) == 0 then return end
   sv._op_stack = {}
   sv._current_op = 0
   self.__saved_variables:mark_changed()
   if V100._cell_active then
      _c.cell_cleared = _c.cell_cleared + 1
      _c.cell_ops_dropped = _c.cell_ops_dropped + n
   else
      _c.cleared = _c.cleared + 1
      _c.ops_dropped = _c.ops_dropped + n
      if n > 0 and _c.delivered == 0 then
         _c.delivered = 1
         log:always('V100 DELIVERED #1 (%s: retired %d undo op(s) of building %s after its plan became permanent)', why, n, tostring(self._entity))
      end
   end
end

local function _post(self, why)
   local ok, err = pcall(_retire, self, why)
   if not ok then
      _c.err = _c.err + 1
      if _c.err == 1 then log:always('V100 retire failed (%s): %s', why, tostring(err)) end
   end
end

local function _install()
   local B = radiant.mods.require('stonehearth.components.building2.building')
   assert(type(B) == 'table', 'Building class missing')
   assert(rawget(B, '_aoc_v100') == nil, 'already patched')
   local BS = stonehearth.constants.building.building_status
   assert(BS and BS.BUILDING and BS.FINISHED, 'building_status constants missing')
   V100.sources.start = _accept(B._on_building_start, '_on_building_start', { 860, 892 }, { 316, 321 })
   V100.sources.instabuild = _accept(B.instabuild, 'instabuild', { 686, 765 }, { 371, 375 })
   V100.sources.activate = _accept(B.activate, 'activate', { 79, 106 }, { 34, 54 })
   B._aoc_v100 = true

   local old_start, old_insta, old_activate = B._on_building_start, B.instabuild, B.activate
   B._on_building_start = function(self, ...)
      if MPGate.latched() then return old_start(self, ...) end
      local r = { old_start(self, ...) }
      _c.starts = _c.starts + 1
      if self._sv and self._sv.building_status == BS.BUILDING and self._sv._plan then
         _post(self, 'building_start')
      end
      return unpack(r)
   end
   B.instabuild = function(self, ...)
      if MPGate.latched() then return old_insta(self, ...) end
      local r = { old_insta(self, ...) }
      _c.instabuilds = _c.instabuilds + 1
      if self._sv and self._sv.building_status == BS.FINISHED then
         _post(self, 'instabuild')
      end
      return unpack(r)
   end
   B.activate = function(self, loading, ...)
      if MPGate.latched() then return old_activate(self, loading, ...) end
      local r = { old_activate(self, loading, ...) }
      if loading and self._sv and self._sv.building_status == BS.FINISHED then
         _c.restores = _c.restores + 1
         _post(self, 'finished_restore')
      end
      return unpack(r)
   end
end

function V100.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   -- Default ON since 2026-09-11 (approved fix-closure path: fix and control cells green in
   -- batch121b/batch123a, natural DELIVERED row, 0 session errors); kill switch v100_fix=false.
   if radiant.util.get_config('v100_fix', true) ~= true then
      log:always('PATCH v100_fix SKIPPED (kill switch mods.aoc.v100_fix=false)')
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v100_fix %s', ok and ('INSTALLED (undo history retired after plan start / instabuild / finished restore; bodies start=' .. tostring(V100.sources.start) .. ' instabuild=' .. tostring(V100.sources.instabuild) .. ' activate=' .. tostring(V100.sources.activate) .. '; MP delegates to stock)') or ('SKIPPED err=' .. tostring(err)))
   if ok then
      pcall(function()
         local PC = require 'lib.perf_counters'
         PC.register('v100', _c)
      end)
   end
end

return V100
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 73047c9c
