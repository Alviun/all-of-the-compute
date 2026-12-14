
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v167cell'))

local V167Fixture = {}

local _installed = false

local function mk_inv(pid)
   return {
      _pid = pid,
      _blow = false,
      get_player_id = function(self) return self._pid end,
      get_item_tracker = function(self, name) return { name = name } end,
      get_all_public_storage = function(self)
         if self._blow then
            error('v167 injected storage fault')
         end
         return {}
      end,
   }
end

local function _run(k)
   local V167 = require 'patches.v167_share'
   local RD = radiant.mods.require('stonehearth.services.server.inventory.restock_director')
   assert(rawget(RD, '_sperf_v167') == true, 'v167_share ej installerad')
   local C = V167.counters
   local pred = function() return true end

   -- LEG A: sequential RESTOCK reuse.
   local invA = mk_inv('player_1')
   local d1 = RD(invA, false, pred)
   local k1 = d1._is_restockable_predicate_key
   local p1 = d1._is_restockable_predicate
   d1:destroy()
   local r0 = C.reused
   local d2 = RD(invA, false, pred)
   k.serial_restock = (d2._is_restockable_predicate_key == k1
      and d2._is_restockable_predicate == p1
      and C.reused == r0 + 1
      and d1._sperf_v167_destroyed == true) and 1 or 0

   -- LEG B: INPUT_BIN uses a separate slot.
   local b1 = RD(invA, true, pred)
   local kb = b1._is_restockable_predicate_key
   local okB1 = (kb ~= k1)
   b1:destroy()
   local b2 = RD(invA, true, pred)
   k.serial_inputbin = (okB1 and b2._is_restockable_predicate_key == kb) and 1 or 0

   local ou0 = C.overlap_unique
   local d3 = RD(invA, false, pred)
   local okC = (d3._is_restockable_predicate_key ~= k1 and C.overlap_unique == ou0 + 1)
   local rel0 = C.released
   d3:destroy()
   k.overlap_unique = (okC and C.released == rel0) and 1 or 0

   -- LEG D: a different inventory receives a separate identity.
   local invB = mk_inv('player_1')
   local e1 = RD(invB, false, pred)
   k.other_inventory = (e1._is_restockable_predicate_key ~= k1) and 1 or 0
   e1:destroy()

   local invC = mk_inv('player_1')
   invC._blow = true
   local okE = pcall(function() return RD(invC, false, pred) end)
   local slotsC = V167._test_registry()[invC]
   k.init_fault_first = ((not okE) and (slotsC == nil or slotsC.RESTOCK == nil)) and 1 or 0

   local invD = mk_inv('player_1')
   local f1 = RD(invD, false, pred)
   local kf = f1._is_restockable_predicate_key
   f1:destroy()
   local orig_ffk = stonehearth.ai.filter_from_key
   invD._blow = true
   local okF = pcall(function() return RD(invD, false, pred) end)
   local hookRestored = (stonehearth.ai.filter_from_key == orig_ffk)
   invD._blow = false
   local slotD = V167._test_registry()[invD].RESTOCK
   local freeAfterFault = (slotD.owner == nil)
   local f2 = RD(invD, false, pred)
   k.init_fault_reuse = ((not okF) and hookRestored and freeAfterFault) and 1 or 0
   k.refree_after_fault = (f2._is_restockable_predicate_key == kf) and 1 or 0

   local saveL = d2._storage_listeners
   d2._storage_listeners = nil
   local relG = C.released
   local okG = pcall(function() d2:destroy() end)
   local slotA = V167._test_registry()[invA].RESTOCK
   local heldG = ((not okG) and C.released == relG and slotA.owner == d2)
   -- Reparerad destroy frigor.
   d2._storage_listeners = saveL or {}
   pcall(function() d2:destroy() end)
   k.destroy_fault = (heldG and slotA.owner == nil) and 1 or 0

   -- Cleanup.
   pcall(function() b2:destroy() end)
   pcall(function() f2:destroy() end)
end

function V167Fixture.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v167_fixture', false) ~= true then
      log:always('PATCH v167_fixture SKIPPED (default off)')
      return
   end
   local nonce = tostring(radiant.util.get_config('v167_nonce', 'none'))
   radiant.set_realtime_timer('v167 cell start', 25000, function()
      local k = {
         serial_restock = -1, serial_inputbin = -1, overlap_unique = -1,
         other_inventory = -1, init_fault_first = -1, init_fault_reuse = -1,
         refree_after_fault = -1, destroy_fault = -1, err = 0,
      }
      local ok, err = pcall(_run, k)
      if not ok then
         k.err = k.err + 1
         log:always('V167CELL korfel: %s', tostring(err))
      end
      log:always('V167CELL RESULT nonce=%s schema=1 serial_restock=%d serial_inputbin=%d overlap_unique=%d other_inventory=%d init_fault_first=%d init_fault_reuse=%d refree_after_fault=%d destroy_fault=%d err=%d',
         nonce, k.serial_restock, k.serial_inputbin, k.overlap_unique,
         k.other_inventory, k.init_fault_first, k.init_fault_reuse,
         k.refree_after_fault, k.destroy_fault, k.err)
   end)
end

return V167Fixture
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 89fcb058
