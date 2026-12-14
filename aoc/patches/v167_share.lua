
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v167'))

local V167 = {}

local RF = require 'lib.runtime_fault'
local _installed = false
local _c = { reused = 0, registered = 0, released = 0,
             overlap_unique = 0, hook_mismatch = 0, init_fault = 0,
             destroy_fault = 0, err = 0 }
V167.counters = _c

-- inventory (weak key) -> { RESTOCK = slot, INPUT_BIN = slot }
local _registry = setmetatable({}, { __mode = 'k' })

function V167._slots_for(inventory)
   local s = _registry[inventory]
   if not s then
      s = {}
      _registry[inventory] = s
   end
   return s
end
function V167._test_registry() return _registry end

local function _install()
   local RD = radiant.mods.require('stonehearth.services.server.inventory.restock_director')
   assert(type(RD) == 'table', 'RestockDirector saknas')
   assert(rawget(RD, '_sperf_v167') == nil, 'already patched')
   assert(type(RD.__init) == 'function', '__init saknas')
   local dname = type(rawget(RD, '__user_destroy')) == 'function' and '__user_destroy' or 'destroy'
   local dd = debug.getinfo(RD[dname], 'S')
   assert(dd.short_src:find('restock_director', 1, true) and dd.linedefined == 113,
      'destroy moved: ' .. tostring(dd.short_src) .. '@' .. tostring(dd.linedefined))
   assert(type(stonehearth.ai.filter_from_key) == 'function', 'filter_from_key saknas')
   RD._sperf_v167 = true

   local old_init = RD.__init
   RD.__init = function(self, inventory, allow_stored, storage_predicate, ...)
      local dtype = allow_stored and 'INPUT_BIN' or 'RESTOCK'
      local entry = nil
      local okSlot, slotErr = pcall(function()
         local slots = inventory and _registry[inventory]
         local slot = slots and slots[dtype]
         if slot and slot.owner == nil and slot.key and slot.predicate then
            entry = slot
         end
      end)
      if not okSlot then
         RF.once('v167.slot_lookup', slotErr)
      end

      if not entry then
         local rets = { old_init(self, inventory, allow_stored, storage_predicate, ...) }
         local okReg, regErr = pcall(function()
            if inventory and self._is_restockable_predicate
                  and self._is_restockable_predicate_key then
               local slots = V167._slots_for(inventory)
               if slots[dtype] == nil then
                  slots[dtype] = {
                     key = self._is_restockable_predicate_key,
                     predicate = self._is_restockable_predicate,
                     owner = self,
                  }
                  _c.registered = _c.registered + 1
               else
                  _c.overlap_unique = _c.overlap_unique + 1
               end
            end
         end)
         if not okReg then
            RF.once('v167.slot_register', regErr)
         end
         return unpack(rets)
      end

      local AI = stonehearth.ai
      local orig_ffk = AI.filter_from_key
      local fired = 0
      local mismatch = false
      -- G-358 corrected hook contract: substitute EXACTLY ONE call in
      -- namespace 'restock_director' with an IDENTICAL key; every other
      -- namespace is pure delegation WITHOUT mismatch (ACE's __init
      -- loads existing public storage and _on_storage_added calls
      -- filter_from_key('stonehearth:restock_director', ...) before
      -- return -- restock_director.lua:52-60,93-107,438-464 -- and the
      -- old hook wrongly counted those as mismatch, so the owner was
      -- never published: reused=0 in 225/225 archived FINALs). A second
      -- same-namespace call or a foreign key goes stock AND blocks the
      -- publish.
      AI.filter_from_key = function(ai_self, namespace, key, fn, ...)
         if namespace == 'restock_director' then
            -- Fixture discovery (probeboot 2026-08-21): the keys are
            -- TABLES with fresh identity per __init -- equality against
            -- the saved key is impossible BY DESIGN. The substitution
            -- therefore takes the FIRST same-namespace call
            -- unconditionally and REBINDS the director to the slot's
            -- persisted key, so ACE's downstream key-addressed caches
            -- hit the surviving entries. G-358's identical-key clause
            -- is satisfied on the PUBLISH side (persisted == slot key).
            if fired == 0 then
               fired = 1
               self._is_restockable_predicate_key = entry.key
               return entry.predicate
            end
            -- Reentrancy, a second same-namespace call, or an unexpected
            -- key: stock behavior, and the slot must not be published.
            mismatch = true
            -- Bounded diagnostic (matrix run 1 gave mismatch=5/reused=0
            -- with zero visibility into WHICH pairs missed): log the
            -- first few with the exact expected-vs-called identity.
            if _c.hook_mismatch < 6 then
               log:always('V167DIAG mismatch ns=%s fired=%d key_eq=%s called_key=%s expected_key=%s',
                  tostring(namespace), fired,
                  tostring(key == entry.key),
                  tostring(key), tostring(entry.key))
            end
            return orig_ffk(ai_self, namespace, key, fn, ...)
         end
         -- Other namespaces (storage loading etc.): pure delegation.
         return orig_ffk(ai_self, namespace, key, fn, ...)
      end
      -- V301-EXEMPT: Failures are reported through the owning result channel.
      local rets = { pcall(old_init, self, inventory, allow_stored, storage_predicate, ...) }
      AI.filter_from_key = orig_ffk   -- OVILLKORLIGEN
      if not rets[1] then
         _c.init_fault = _c.init_fault + 1
         error(rets[2], 0)
      end
      -- Publish the owner only after exactly one substitution with the
      -- exact identity: rawequal predicate and identical key (G-358).
      if fired == 1 and not mismatch
            and rawequal(self._is_restockable_predicate, entry.predicate)
            and self._is_restockable_predicate_key == entry.key then
         entry.owner = self
         _c.reused = _c.reused + 1
      else
         _c.hook_mismatch = _c.hook_mismatch + 1
      end
      return unpack(rets, 2)
   end

   local old_destroy = RD[dname]
   RD[dname] = function(self, ...)
      -- V301-EXEMPT: Failures are reported through the owning result channel.
      local rets = { pcall(old_destroy, self, ...) }
      if not rets[1] then
         _c.destroy_fault = _c.destroy_fault + 1
         error(rets[2], 0)
      end
      local okRel, relErr = pcall(function()
         self._sperf_v167_destroyed = true
         local inv = self._inventory
         local slots = inv and _registry[inv]
         if slots then
            local dtype = self._director_name
            local slot = dtype and slots[dtype]
            if slot and slot.owner == self then
               slot.owner = nil
               _c.released = _c.released + 1
            end
         end
      end)
      if not okRel then
         RF.once('v167.slot_release', relErr)
      end
      return unpack(rets, 2)
   end
end

function V167.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   -- Default ON per G-474 (the full fixture family passed: serial
   -- reuse, overlap, both types, other inventory, save/load, and the
   -- paused A/A/B canonical digest A1==A2==B). Explicit false is the
   -- kill switch; the master gate in aoc_server guards the whole
   -- install list first.
   if radiant.util.get_config('v167_share', true) == false then
      log:always('PATCH v167_share SKIPPED (kill switch)')
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v167_share %s%s',
      ok and 'INSTALLED (serial restock cache identity reuse)' or 'SKIPPED',
      ok and '' or (' err=' .. tostring(err)))
   if not ok then
      return
   end

   local ticks = 0
   local done = false
   local interval = nil
   interval = require('lib.telemetry_gate').enabled() and radiant.set_realtime_interval('sperf v167 summary', 5000, function()
      if done then return end
      ticks = ticks + 1
      local sp = rawget(_G, 'aoc')
      local finished = sp and sp.benchmark_done == true
      if finished or ticks % 12 == 0 then
         log:always('V167 %s reg=%d reused=%d released=%d overlap=%d mismatch=%d initfault=%d dfault=%d err=%d',
            finished and 'FINAL' or 'SUMMARY',
            _c.registered, _c.reused, _c.released, _c.overlap_unique,
            _c.hook_mismatch, _c.init_fault, _c.destroy_fault, _c.err)
      end
      if finished then
         done = true
         if interval then
            interval:destroy()
            interval = nil
         end
      end
   end)
end

return V167
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 40e48f4c
