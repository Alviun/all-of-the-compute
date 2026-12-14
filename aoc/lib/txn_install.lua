--[[
   TXN_INSTALL -- transactional patch installation (V-302 mechanism).
   An installer that throws AFTER replacing methods or setting
   _sperf_* sentinels leaves patched code live behind a SKIPPED log
   line, and the sentinel blocks retry. This helper makes every
   adopted installer atomic:

     local TXN = require 'lib.txn_install'
     local t = TXN.begin('v032_fix')
     t:preflight(function() ...read-only asserts... end)
     t:mut(Class, 'stop', wrapper)        -- records old value, applies
     t:sentinel(Class, '_sperf_v032', true)
     t:fault('after_stop')                -- optional injection point
     t:commit()                           -- past here: durable

   Any error between begin and commit rolls every mutation back in
   REVERSE order (original values restored even when the original was
   nil) and rethrows; commit clears the undo list. A rollback failure
   is loud: it logs TXN ROLLBACK-FEL and rethrows a combined error --
   SKIPPED must never mean partially live.

   Fault injection (the V-302 automatic verdict): set config
   v302_fault = '<txn_name>:<fault_label>' and the matching t:fault()
   throws deliberately. The verdict cell then verifies full stock
   state and retries the installer in the same VM.
]]

local TXN = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('txn'))
-- G-640 p3: on every committed install the exact pre-install (base)
-- and written method references are reported to the registry, so
-- stacked-entry probes can compare against the reference that existed
-- IMMEDIATELY before that entry's install rather than trusting an
-- owner sentinel. Plain top-level require (never pcall(require, ...):
-- env.lua resolves module names at a fixed stack level).
local REG = require 'lib.txn_registry'

local Txn = {}
Txn.__index = Txn

function TXN.begin(name, fault_arm)
   -- fault_arm: explicit injection target ('<name>:<label>') for the
   -- in-VM V-302 matrix; falls back to the boot-static config.
   return setmetatable({
      name = tostring(name),
      undo = {},        -- reverse-ordered restore closures
      muts = {},        -- { tbl, key, base, written } per mutation
      committed = false,
      fault_arm = fault_arm or radiant.util.get_config('v302_fault', ''),
   }, Txn)
end

function Txn:preflight(fn)
   -- Read-only by contract: nothing recorded, so a throw here needs
   -- no rollback. Run it before the first mut/sentinel.
   assert(#self.undo == 0, self.name .. ': preflight efter mutation')
   fn()
end

function Txn:mut(tbl, key, value)
   local had = rawget(tbl, key)
   self.muts[#self.muts + 1] = { tbl = tbl, key = key, base = had, written = value }
   local n = #self.undo + 1
   local name = self.name
   self.undo[n] = function()
      -- V-302 interleaving rule (G-630-era closure of the Pool-B
      -- blocker): restore ONLY while the slot still holds the exact
      -- value this transaction wrote. If a later installer (own or
      -- foreign) has stacked on top, a blind restore would clobber
      -- it; refuse loudly instead and leave the newer owner in place.
      if rawget(tbl, key) == value then
         tbl[key] = had
      else
         log:always('TXN INTERLEAVE %s: slot "%s" was no longer owned by the transaction -- restore refused', name, tostring(key))
         error('interleaved slot ' .. tostring(key) .. ' (restore refused)', 0)
      end
   end
   tbl[key] = value
   return had
end

-- Sentinels are just muts with intent named; kept separate for
-- readability at callsites.
Txn.sentinel = Txn.mut

function Txn:fault(label)
   if self.fault_arm ~= '' and self.fault_arm == (self.name .. ':' .. tostring(label)) then
      error('V302 FAULT INJECTION ' .. self.fault_arm, 0)
   end
end

function Txn:rollback()
   local first_err = nil
   for i = #self.undo, 1, -1 do
      local ok, err = pcall(self.undo[i])
      if not ok and first_err == nil then
         first_err = err
      end
   end
   self.undo = {}
   if first_err ~= nil then
      log:always('TXN ROLLBACK-FEL %s: %s', self.name, tostring(first_err))
      error('rollback failed for ' .. self.name .. ': ' .. tostring(first_err), 0)
   end
end

function Txn:commit()
   self.committed = true
   self.undo = {}
end

-- Run an installer body transactionally. Returns ok, err like pcall;
-- on error the transaction has already been rolled back (or the
-- rollback failure has been raised loudly).
function TXN.run(name, body, fault_arm)
   local t = TXN.begin(name, fault_arm)
   local ok, err = pcall(body, t)
   if ok and not t.committed then
      t:commit()
   end
   if not ok then
      local okR, errR = pcall(function() t:rollback() end)
      if not okR then
         return false, tostring(err) .. ' | ' .. tostring(errR)
      end
   elseif type(REG.note_install) == 'function' then
      -- Committed: record the exact base/written references so the
      -- registry probes judge stacked entries against reality.
      pcall(REG.note_install, name, t.muts)
   end
   return ok, err
end

return TXN
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 4243ab46
