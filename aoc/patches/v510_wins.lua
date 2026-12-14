--[[
   TrapBuff restore adoption.

   Restored trap entities are adopted before a new one can spawn. Listener
   rebinding preserves the original buff lifecycle, and missing legacy links
   fail open to stock behavior.

   The Z39 periodic-buff restore guard that used to live in this file was
   retired on 2026-09-12: patches/v094_buffrestore.lua owns the six timer
   scripts now (G-931 conditional BUILD/TEST-GO for the six-script contract);
   its old _sperf_* saved fields are left untouched and never imported.
]]

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v510'))

local V510 = {}

local _installed = false
local _c = {
   z38_links_saved = 0,        -- links written when a new trap is registered
   z38_adopted_destroys = 0,   -- previous-generation traps destroyed on restore
   z38_removal_clears = 0,     -- keys cleared during removal
   z38_err = 0,
}

-- V-302 adoption: transaction body per spec; rollback restores stock.
local TXN = require 'lib.txn_install'
local REG = require 'lib.txn_registry'

local function _z38_body(t)
   local TrapBuff = radiant.mods.require('stonehearth_ace.data.buffs.scripts.trap_buff')
   t:preflight(function()
      assert(type(TrapBuff) == 'table', 'TrapBuff class is missing')
      assert(type(TrapBuff.on_buff_added) == 'function', 'on_buff_added is missing')
      assert(type(TrapBuff.on_buff_removed) == 'function', 'on_buff_removed is missing')
      assert(rawget(TrapBuff, '_sperf_z38') == nil, 'already patched')
   end)
   t:mut(TrapBuff, '_sperf_z38', true)

   local old_added = TrapBuff.on_buff_added
   t:mut(TrapBuff, 'on_buff_added', function(self, entity, buff, ...)
      local ret = old_added(self, entity, buff, ...)
      -- V301-EXEMPT: Failures are reported through the owning result channel.
      local okA = pcall(function()
         if not buff or not buff._sv then
            return
         end
         local new_trap = self._trap   -- nil when trap_uri returns early at :14-16
         local old_ref = buff._sv._sperf_trap_entity
         if old_ref and old_ref.is_valid and old_ref:is_valid() then
            local same = new_trap and new_trap:is_valid() and
               old_ref:get_id() == new_trap:get_id()
            if not same then
               -- Destroy the saved owned entity without kill or loot effects.
               radiant.entities.destroy_entity(old_ref)
               _c.z38_adopted_destroys = _c.z38_adopted_destroys + 1
               log:always('Z38: destroyed the previous generation trap during adoption')
            end
         end
         if new_trap and new_trap:is_valid() then
            buff._sv._sperf_trap_entity = new_trap
            _c.z38_links_saved = _c.z38_links_saved + 1
         else
            buff._sv._sperf_trap_entity = nil
         end
         -- No mark_changed is needed because only private _sperf_* fields changed.
      end)
      if not okA then _c.z38_err = _c.z38_err + 1 end
      return ret
   end)

   local old_removed = TrapBuff.on_buff_removed
   t:mut(TrapBuff, 'on_buff_removed', function(self, entity, buff, ...)
      -- Clear ownership even when stock teardown throws, then rethrow unchanged.
      -- V301-EXEMPT: Failures are reported through the owning result channel.
      local okS, errS = pcall(old_removed, self, entity, buff, ...)
      local okC = pcall(function()
         if buff and buff._sv and buff._sv._sperf_trap_entity ~= nil then
            buff._sv._sperf_trap_entity = nil
            _c.z38_removal_clears = _c.z38_removal_clears + 1
            -- No mark_changed is needed because only private _sperf_* fields changed.
         end
      end)
      if not okC then _c.z38_err = _c.z38_err + 1 end
      if not okS then
         error(errS, 0)
      end
   end)
   t:fault('after_trapbuff')
end

-- G-637 point 4: full-slot probes (flag + every wrapped method).
local _z38_is_stock, _z38_is_installed = REG.slot_probes({
   { path = 'stonehearth_ace.data.buffs.scripts.trap_buff',
     sentinels = { '_sperf_z38' },
     methods = { 'on_buff_added', 'on_buff_removed' } },
}, 'v510_z38')
REG.add{
   name = 'v510_z38',
   body = _z38_body,
   faults = { 'after_trapbuff' },
   is_stock = _z38_is_stock,
   is_installed = _z38_is_installed,
}

function V510.install(ctx)
   if ctx ~= 'server' or _installed then
      return
   end
   _installed = true

   -- Master kill switch; matrix legs run with it OFF so the fault
   -- matrix owns every v510 installation in that boot.
   if radiant.util.get_config('v510_fix', true) ~= true then
      log:always('PATCH v510_fix SKIPPED (kill switch)')
      return
   end

   local ok38 = TXN.run('v510_z38', _z38_body)
   log:always('PATCH z38_trapbuff_adopt %s', ok38 and 'INSTALLED' or 'SKIPPED')

   pcall(function()
      local PC = require 'lib.perf_counters'
      PC.register('v510', _c)
   end)
end

return V510
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 0794c31b
