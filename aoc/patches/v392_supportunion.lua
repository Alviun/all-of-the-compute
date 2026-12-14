--[[
   V-392 Build2 support union rebuild (gate v392_fix, default OFF
   until the Build2 matrix is judged; SP-only via lib.mp_gate). ACE's
   template path creates all blueprint entities and then runs
   update_data(deferred_build()) for each one (template_utils.lua:636-683,
   760-764); Blueprint:update_data always calls the building's
   update_support (blueprint.lua:46-52).

   Every support hit lands in _set_as_support (building.lua:1007-1011),
   which stores the region under its BID and then calls
   _regenerate_support_region (:997-1005) -- and that CLEARS the
   accumulated region and re-adds every region saved so far. For M
   support-bearing blueprints the union work is 1+2+...+M region
   additions even though the earlier BIDs' regions never changed.

   Contract form (VERIFIED V-392): keep both stock physics clips
   untouched. ONLY when the BID is new, the support region is
   non-empty and no previous region is being replaced may the new
   region be added incrementally to the union. A changed, removed or
   empty BID, an unknown code shape and every recovery case run
   stock's full rebuild exactly.

   G-873 publication order: the ledger entry is written FIRST, exactly
   as stock does at :1008, and the union is modified second, so any
   synchronous trace or save consumer sees the same ledger/union
   ordering as stock. A failed or partial incremental add is repaired
   by stock's own full rebuild (:997-1005), which clears the union and
   re-adds every ledgered region including this BID. Both server
   wrappers start with the MPGate branch.

   The invariant this rests on is stock's own: support_region is the
   union of _supported_regions after every set/remove, so adding a
   brand-new region to it preserves that union. Replacement cannot use
   the fast path, because the old region would have to be subtracted.
]]

local V392 = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v392'))
local _installed = false
local _c = { set_calls = 0, incremental = 0, full_replace = 0,
             full_empty = 0, full_unknown = 0, full_fault = 0, removes = 0, err = 0,
             cell_bypass = 0, cell_union_adds = 0 }
V392.counters = _c
-- Harness only (patches/v392_cell.lua): _cell_bypass sends every set through the shipped body for the interleaved
-- stock leg; _cell_active books the region additions each path performs (1 for the incremental add, the ledger size
-- for a full rebuild), counted only while a cell runs so the product path never walks the ledger.
V392._cell_bypass = false
V392._cell_active = false

local function _ledger_size(self)
   local n = 0
   for _ in pairs(self._sv._supported_regions) do n = n + 1 end
   return n
end

local function _install()
   local B = radiant.mods.require('stonehearth.components.building2.building')
   assert(type(B) == 'table', 'Building missing')
   assert(rawget(B, '_sperf_v392') == nil, 'already patched')
   for name, span in pairs({
      _regenerate_support_region = { 997, 1005 },
      _set_as_support = { 1007, 1011 },
      _remove_as_support = { 1013, 1018 },
      update_support = { 1028, 1035 },
   }) do
      local fn = B[name]
      assert(type(fn) == 'function', name .. ' missing')
      local d = debug.getinfo(fn, 'S')
      -- G-743: exact normalized owner, not a 'building' substring. The live
      -- body must come from stock building2/building.lua (ACE ships no
      -- override of these four); any ACE or third-party owner fails closed.
      local src = tostring(d.source or ''):gsub('\\', '/')
      assert(src:find('stonehearth/components/building2/building.lua', 1, true)
         and not src:find('stonehearth_ace/', 1, true)
         and d.linedefined == span[1] and d.lastlinedefined == span[2],
         name .. ' drifted: ' .. src .. '@' .. tostring(d.linedefined) .. '-'
            .. tostring(d.lastlinedefined))
   end
   local old_set = B._set_as_support
   local old_remove = B._remove_as_support
   local MPG = require 'lib.mp_gate'
   B._sperf_v392 = true

   -- Line-locked replica of :1007-1011. The stored region, the ledger
   -- order and the resulting union are identical to stock; only the
   -- number of region additions differs, and only for a brand-new BID.
   B._set_as_support = function(self, data, world_shape)
      if MPG.latched() then return old_set(self, data, world_shape) end   -- SP-only
      if V392._cell_bypass then
         _c.cell_bypass = _c.cell_bypass + 1
         old_set(self, data, world_shape)
         if V392._cell_active then _c.cell_union_adds = _c.cell_union_adds + _ledger_size(self) end
         return
      end
      -- Read-only preflight: decide the path BEFORE any mutation.
      local bid, is_new, non_empty
      local okPre = pcall(function()
         bid = data:get_bid()
         is_new = self._sv._supported_regions[bid] == nil
         non_empty = not world_shape:empty()
      end)
      if not okPre or bid == nil then
         _c.full_unknown = _c.full_unknown + 1
         old_set(self, data, world_shape)
         if V392._cell_active then _c.cell_union_adds = _c.cell_union_adds + _ledger_size(self) end
         return
      end

      _c.set_calls = _c.set_calls + 1
      if not is_new then
         -- Replacing an existing BID: the old region would have to be
         -- removed from the union, so run stock's full rebuild.
         _c.full_replace = _c.full_replace + 1
         old_set(self, data, world_shape)
         if V392._cell_active then _c.cell_union_adds = _c.cell_union_adds + _ledger_size(self) end
         return
      end
      if not non_empty then
         -- Stock's update_support only calls this with a non-empty
         -- shape; anything else takes the stock path untouched.
         _c.full_empty = _c.full_empty + 1
         old_set(self, data, world_shape)
         if V392._cell_active then _c.cell_union_adds = _c.cell_union_adds + _ledger_size(self) end
         return
      end

      -- Stock order (:1008 then :1009): ledger first, union second.
      self._sv._supported_regions[bid] = world_shape
      local okM = pcall(function()
         self._sv.support_region:modify(function(cursor)
               cursor:add_region(world_shape)
            end)
      end)
      if not okM then
         -- A failed (possibly partial) add: stock's full rebuild clears the
         -- union and re-adds every ledgered region, this BID included.
         _c.err = _c.err + 1
         _c.full_fault = _c.full_fault + 1
         self:_regenerate_support_region()
         if V392._cell_active then _c.cell_union_adds = _c.cell_union_adds + _ledger_size(self) end
         return
      end
      _c.incremental = _c.incremental + 1
      if V392._cell_active then _c.cell_union_adds = _c.cell_union_adds + 1 end
   end

   -- Removal always rebuilds; only counted, never changed.
   B._remove_as_support = function(self, bid)
      if MPG.latched() then return old_remove(self, bid) end   -- SP-only
      local okC = pcall(function() _c.removes = _c.removes + 1 end)
      if not okC then _c.err = _c.err + 1 end
      local had = V392._cell_active and self._sv._supported_regions[bid] ~= nil
      old_remove(self, bid)
      if had then _c.cell_union_adds = _c.cell_union_adds + _ledger_size(self) end
   end

   log:always('PATCH v392_fix INSTALLED (new-BID support regions add incrementally in stock ledger order; replace/empty/unknown/fault run stock rebuild; MP delegates to stock)')
end

-- V392CELL (gate v392_cell): synthetic building recording every
-- cursor operation, proving the incremental path does exactly one
-- add with no clear, that replacement and empty shapes fall back to
-- stock's clear+re-add, and that the resulting union CONTENT matches
-- what stock would have produced.
local function _run_cell()
   local B = radiant.mods.require('stonehearth.components.building2.building')
   assert(rawget(B, '_sperf_v392') == true, 'cell requires the fix installed')
   local fails = {}
   local function check(cond, name) if not cond then fails[#fails + 1] = name end end

   local ops = {}
   local union = {}
   local cursor = {
      clear = function() ops[#ops + 1] = 'clear'; union = {} end,
      add_region = function(_, r) ops[#ops + 1] = 'add'; union[r] = true end,
   }
   -- The fallback path calls stock's own _regenerate_support_region,
   -- so the synthetic building carries the REAL stock methods; the
   -- cell exercises stock bodies, not stand-ins.
   local self_obj = {
      _sv = {
         _supported_regions = {},
         support_region = { modify = function(_, fn) fn(cursor) end },
      },
      _regenerate_support_region = B._regenerate_support_region,
      _remove_as_support = B._remove_as_support,
   }
   local function region(name, empty)
      return { name = name, empty = function() return empty == true end }
   end
   local function data(bid) return { get_bid = function() return bid end } end

   local ok, err = pcall(function()
      local r1, r2, r3 = region('r1'), region('r2'), region('r3')

      ops = {}
      B._set_as_support(self_obj, data(1), r1)
      check(#ops == 1 and ops[1] == 'add', 'new BID does exactly one add, no clear')
      check(union[r1] == true, 'new region is in the union')

      ops = {}
      B._set_as_support(self_obj, data(2), r2)
      check(#ops == 1 and ops[1] == 'add', 'second new BID also incremental')
      check(union[r1] and union[r2], 'union holds both regions')

      -- Replacement must fall back to stock: clear + re-add all.
      ops = {}
      local inc0 = _c.incremental
      B._set_as_support(self_obj, data(2), r3)
      check(_c.incremental == inc0, 'replacement does NOT take the fast path')
      check(ops[1] == 'clear', 'replacement rebuilds from a cleared cursor')
      check(#ops == 3, 'replacement re-adds every stored region')
      check(union[r1] and union[r3] and not union[r2],
         'replaced BID contributes its new region only')

      -- Empty shape falls back too.
      ops = {}
      local e0 = _c.full_empty
      B._set_as_support(self_obj, data(9), region('empty', true))
      check(_c.full_empty == e0 + 1, 'empty shape falls back to stock')

      -- Unknown shape (get_bid missing) falls back before mutating.
      local u0 = _c.full_unknown
      pcall(function() B._set_as_support(self_obj, {}, r1) end)
      check(_c.full_unknown == u0 + 1, 'unknown data shape falls back')

      -- G-873 order arm: the ledger entry is visible BEFORE the union add
      -- (stock :1008/:1009 order), observed from inside the cursor.
      local r5 = region('r5')
      local ledger_at_add = nil
      local real_add = cursor.add_region
      cursor.add_region = function(c, r)
         ledger_at_add = self_obj._sv._supported_regions[5]
         return real_add(c, r)
      end
      B._set_as_support(self_obj, data(5), r5)
      cursor.add_region = real_add
      check(ledger_at_add == r5, 'ledger is written before the union add (stock order)')

      -- G-726/G-873 fault arm: the native add throws once -> stock's full
      -- rebuild runs (clear + every ledgered region including this BID), the
      -- fast path is not counted, and the union content equals stock's.
      local r4 = region('r4')
      local throw_once = true
      cursor.add_region = function(c, r)
         if throw_once then throw_once = false; error('injected add_region failure') end
         return real_add(c, r)
      end
      ops = {}
      local f0 = _c.full_fault
      local inc1 = _c.incremental
      B._set_as_support(self_obj, data(4), r4)
      cursor.add_region = real_add
      check(_c.full_fault == f0 + 1 and _c.incremental == inc1, 'add failure takes the stock rebuild, not the fast path')
      check(ops[1] == 'clear' and union[r1] and union[r3] and union[r4] and union[r5] and not union[r2], 'union after the fault equals stock content')
      check(self_obj._sv._supported_regions[4] == r4, 'ledger holds the BID exactly once after the stock rebuild')
   end)
   if not ok then error(err) end

   log:always('V392CELL %s legs=14 set_calls=%d incremental=%d replace=%d empty=%d unknown=%d fault=%d%s',
      #fails == 0 and 'PASS' or 'FAIL', _c.set_calls, _c.incremental,
      _c.full_replace, _c.full_empty, _c.full_unknown, _c.full_fault,
      #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
end

function V392.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v392_fix', false) ~= true then
      log:always('PATCH v392_fix SKIPPED (gate off; awaiting Build2 matrix)')
      return
   end
   local ok, err = pcall(_install)
   if not ok then
      log:always('PATCH v392_fix SKIPPED err=' .. tostring(err))
      return
   end
   pcall(function()
      local PC = require 'lib.perf_counters'
      PC.register('v392', _c)
   end)
   local want_cell = radiant.util.get_config('v392_cell', false)
   if want_cell == true or want_cell == 'true' then
      -- Cells in this install phase run INLINE in the world-ready
      -- callback; anything scheduled before the world exists is
      -- discarded at world creation.
      local fired = false
      local function arm_cell()
         if fired then return end
         fired = true
         local okc, errc = pcall(_run_cell)
         if not okc then log:always('V392CELL FAIL err=%s', tostring(errc)) end
      end
      -- The benchmark's world-ready hook is the positively controlled route
      -- (an install-time radiant:new_game listener never fires, R291/R295);
      -- the two lifecycle events stay as belt and braces for loaded worlds.
      radiant.events.listen_once(radiant, 'aoc:benchmark:world_ready', arm_cell)
      radiant.events.listen_once(radiant, 'radiant:new_game', arm_cell)
      radiant.events.listen_once(radiant, 'radiant:game_loaded', arm_cell)
   end
end

return V392
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file e4faf610
