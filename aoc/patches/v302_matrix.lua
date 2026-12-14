--[[
   V302MATRIX (gate v302_matrix, default OFF) -- the V-302 automatic
   verdict, in one VM: for every adopted transactional installer
   (lib/txn_registry.lua) and every declared fault point, run the body
   with that fault injected, require FULL stock state after the
   failure, then run the body clean and require a fully live install.
   GO per the Verified contract: full stock after every fail and
   exactly one normal installation after retry.

   IMPORTANT: run this with the adopted modules' own gates OFF, so the
   matrix owns every installation in the boot. The matrix leaves each
   patch INSTALLED after its clean retry (last step), matching the
   normal gated end state.
]]

local V302M = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v302m'))

local _installed = false

local function _run(vm)
   local TXN = require 'lib.txn_install'
   local REG = require 'lib.txn_registry'
   local entries = REG.entries()
   local total_faults, total_pass = 0, 0
   local fails = {}

   -- Interleaving unit arm (V-302 Pool-B blocker): a rollback must
   -- refuse to restore a slot a LATER wrapper has taken over, keep
   -- the newer owner in place, still restore slots the transaction
   -- owns, and surface the refusal in the combined error.
   do
      total_faults = total_faults + 1
      local scratch = { a = 'stock_a', b = 'stock_b' }
      local foreign = function() return 'foreign' end
      local ok, err = TXN.run('v302_interleave_arm', function(t)
         t:mut(scratch, 'a', 'ours_a')
         t:mut(scratch, 'b', 'ours_b')
         scratch.a = foreign          -- a later owner stacks on 'a'
         error('forced rollback', 0)
      end)
      if ok then
         fails[#fails + 1] = 'interleave: body lyckades trots forcerat fel'
      elseif scratch.a ~= foreign then
         fails[#fails + 1] = 'interleave: den nyare agaren KLAMPADES (' .. tostring(scratch.a) .. ')'
      elseif scratch.b ~= 'stock_b' then
         fails[#fails + 1] = 'interleave: agd slot b aterstalldes inte (' .. tostring(scratch.b) .. ')'
      elseif not tostring(err):find('interleaved slot', 1, true) then
         fails[#fails + 1] = 'interleave: vagran saknas i felet: ' .. tostring(err)
      else
         total_pass = total_pass + 1
      end
   end

   local live_skipped = {}
   for _, e in ipairs(entries) do
      if not e.is_stock() then
         -- Three-way classification (2026-08-24): an entry already
         -- INSTALLED BY US (default-on product fix) is not foreign
         -- state -- its fault arms run in a dedicated boot where that
         -- gate is explicitly off. Loud, never silent, never a fail.
         if e.is_installed() then
            live_skipped[#live_skipped + 1] = e.name
         else
            fails[#fails + 1] = e.name .. ': frammande icke-stock-state fore matrisen'
         end
      else
         for _, label in ipairs(e.faults) do
            total_faults = total_faults + 1
            local arm = e.name .. ':' .. label
            local ok, err = TXN.run(e.name, e.body, arm)
            if ok then
               fails[#fails + 1] = arm .. ': injektionen traffade aldrig (ok=true)'
            elseif not tostring(err):find('V302 FAULT INJECTION', 1, true) then
               fails[#fails + 1] = arm .. ': fel fel: ' .. tostring(err)
            elseif not e.is_stock() then
               fails[#fails + 1] = arm .. ': INTE stock efter rollback'
            else
               total_pass = total_pass + 1
            end
         end
         -- Clean retry in the same VM must fully install.
         local okC, errC = TXN.run(e.name, e.body)
         if not okC then
            fails[#fails + 1] = e.name .. ': ren install foll: ' .. tostring(errC)
         elseif not e.is_installed() then
            fails[#fails + 1] = e.name .. ': inte live efter ren install'
         elseif type(e.mutant) == 'function' then
            -- G-640 p3 stacked mutant: leftover outer wrapper with the
            -- entry's own sentinel cleared must read FOREIGN.
            total_faults = total_faults + 1
            local okM, errM = e.mutant()
            if okM then
               total_pass = total_pass + 1
            else
               fails[#fails + 1] = e.name .. ': ' .. tostring(errM)
            end
         end
      end
   end

   log:always('V302MATRIX %s vm=%s installers=%d faults=%d pass=%d live_skipped=[%s]%s',
      #fails == 0 and 'PASS' or 'FAIL', tostring(vm or 'server'),
      #entries, total_faults, total_pass,
      table.concat(live_skipped, ','),
      #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
end

function V302M.install(ctx)
   -- Both VMs are legal: module locals (and the registry) are per-VM,
   -- so the server matrix sees server entries and the client matrix
   -- sees client entries (v137). The row carries the VM name.
   if _installed or (ctx ~= 'server' and ctx ~= 'client') then
      return
   end
   _installed = true
   if radiant.util.get_config('v302_matrix', false) ~= true then
      return
   end
   radiant.set_realtime_timer('sperf v302 matrix', 35000, function()
      local ok, err = pcall(_run, ctx)
      if not ok then
         log:always('V302MATRIX FAIL vm=%s err=%s', tostring(ctx), tostring(err))
      end
   end)
end

return V302M
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 3cd661ba
