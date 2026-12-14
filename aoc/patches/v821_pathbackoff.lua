--[[
   V-821 path backoff per destination (gate v821_fix, kill switch false; SP only via lib.mp_gate). A delegating wrapper
   on stock FindPathToEntity.start_thinking (find_path_to_entity.lua:24-57, owner pinned) runs lib.per_dst_backoff's
   swap on _search_exhausted_count before the stock body: the stock wait (:46-48) then uses the count of the destination
   about to be searched. The flag also switches V-784's FindPathToReachableEntity replica to the same per-destination
   count (v784_reachbackoff.lua). Nothing else changes: what is searched, the wait formula and its 30 s cap are stock.
   Receipt: one bounded `V821 DELIVERED #1` the first time a think starts with a lower count than the instance held.
]]
local MPGate = require 'lib.mp_gate'
local PerDst = require 'lib.per_dst_backoff'
local RF = require 'lib.runtime_fault'

local V821 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v821'))
local _installed = false
local _c = { fpe_thinks = 0, delegated_mp = 0, delivered = 0 }
V821.counters = _c
V821.per_dst = PerDst

local FPE_PATH = 'stonehearth.ai.actions.find_path_to_entity'
local FPE_FILE = 'ai/actions/find_path_to_entity.lua'

local function _owner_ok(fn)
   local d = type(fn) == 'function' and debug.getinfo(fn, 'S')
   if not d then return false end
   local src = tostring(d.source or ''):gsub('\\', '/')
   return src:find(FPE_FILE, 1, true) ~= nil and d.linedefined == 24
end

local function _install()
   local FPE = radiant.mods.require(FPE_PATH)
   assert(type(FPE) == 'table', 'FindPathToEntity missing')
   FPE = FPE._base_action or FPE
   assert(rawget(FPE, '_aoc_v821') == nil, 'already patched')
   local old = rawget(FPE, 'start_thinking')
   assert(_owner_ok(old), 'FindPathToEntity.start_thinking has an unknown owner')
   FPE.start_thinking = function(self, ai, entity, args)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return old(self, ai, entity, args)
      end
      _c.fpe_thinks = _c.fpe_thinks + 1
      local ok, load, before = pcall(PerDst.swap, self, '_search_exhausted_count', args and args.destination)
      if not ok then
         RF.once('v821.swap', load)
      elseif load < before and _c.delivered == 0 then
         _c.delivered = 1
         pcall(function()
            log:always('V821 DELIVERED #1 a path search started with its own destination backoff (%d) instead of the %d exhausted searches its action had collected', load, before)
         end)
      end
      return old(self, ai, entity, args)
   end
   rawset(FPE, '_aoc_v821', true)
end

function V821.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v821_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v821_fix', true) == false then
      log:always('PATCH v821_fix SKIPPED (kill switch mods.aoc.v821_fix=false)')
      return
   end
   local ok, err = pcall(_install)
   if ok then PerDst.set_on(true) end
   log:always('PATCH v821_fix %s', ok and 'INSTALLED (path backoff per destination: FindPathToEntity, V-784 FPRE replica; MP delegates to stock)'
      or ('SKIPPED err=' .. tostring(err)))
   if ok then
      pcall(function() require('lib.perf_counters').register('v821', _c) end)
      pcall(function() require('lib.perf_counters').register('v821dst', PerDst.counters) end)
   end
end

return V821
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 72d04578
