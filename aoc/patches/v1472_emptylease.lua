--[[
   V-1472 An empty lease component is removed after the load's own lease clean-up (kill switch v1472_fix, default on;
   server; MPGate first). Form (a), Alviun 2026-11-29.

   Every real reservation adds stonehearth:lease to its target (ai_service.lua:216-222 acquire_ai_lease, add_component)
   and release leaves the component behind with empty faction tables (lease_component.lua; ACE's ace_lease_component.lua
   changes get_owner and release only). At load each component's restore listens for radiant:game_loaded and
   _cleanup_loaded_leases (:33-50) drops the non-persistent leases, so most stand empty afterwards: 7 202 of 7 233 in a
   real town (Ottoman 1724499587466sp). Removing those (cells_fix_20261129_180003): server Lua -17.5 MB, save -2.2 MB.

   Fix: a wrapper around _cleanup_loaded_leases notes every component that holds no lease and no lease timer after the
   game's clean-up; on the next game loop (all clean-ups of the load have run in the same event) each one that is still
   its entity's lease component and still empty is removed. Every reader takes the component when it needs it
   (get_component: ai_service get_ai_lease_owner, replace_proxy_with_item, AOC v1115/v566/v570, nil = no lease;
   add_component: acquire/release/can_acquire_ai_lease, patrol, party, mount, ACE's firepit), so a removed one is made
   again by the next reservation exactly as for an item never leased. Persistent leases keep their component. MP and
   the kill switch keep every component.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1472'))
local _installed = false
local _c = { noted = 0, removed = 0, kept = 0, gone = 0, failed = 0, mp = 0, passes = 0, delivered = 0 }
V.counters = _c
V._cell_active = false

local _pending = nil   -- components noted by this load's clean-ups, removed on the next game loop

-- true when the component holds no lease and no lease timer
function V._empty(lc)
   local factions = rawget(lc, '_factions')
   if type(factions) ~= 'table' then return false end
   for _, leases in pairs(factions) do
      if type(leases) ~= 'table' or next(leases) ~= nil then return false end
   end
   local timers = rawget(lc, '_lease_timers')
   if timers ~= nil and (type(timers) ~= 'table' or next(timers) ~= nil) then return false end
   return true
end

function V._flush()
   local list = _pending
   _pending = nil
   if not list then return end
   _c.passes = _c.passes + 1
   local n = 0
   for _, lc in ipairs(list) do
      local e = lc._entity
      if not (e and e.is_valid and e:is_valid()) or e:get_component('stonehearth:lease') ~= lc then
         _c.gone = _c.gone + 1
      elseif not V._empty(lc) then
         _c.kept = _c.kept + 1
      else
         local ok, err = pcall(function() e:remove_component('stonehearth:lease') end)
         if ok then
            n = n + 1
            _c.removed = _c.removed + 1
         else
            _c.failed = _c.failed + 1
            log:warning('an empty lease component could not be removed: %s', tostring(err))
         end
      end
   end
   if n > 0 and _c.delivered == 0 and not V._cell_active then
      _c.delivered = 1
      pcall(function() log:always('V1472 DELIVERED #1 the load left %d lease components empty and they were removed', n) end)
   end
end

function V._wrap(old)
   return function(self, ...)
      local res = { old(self, ...) }
      if MPGate.latched() then
         _c.mp = _c.mp + 1
      elseif V._empty(self) then
         _c.noted = _c.noted + 1
         if not _pending then
            _pending = {}
            radiant.on_game_loop_once('aoc v1472 empty lease components', V._flush)
         end
         _pending[#_pending + 1] = self
      end
      return unpack(res, 1, table.maxn(res))
   end
end

-- exposed for the offline test
function V._install(LC)
   assert(type(LC) == 'table' and type(LC._cleanup_loaded_leases) == 'function', 'LeaseComponent._cleanup_loaded_leases missing')
   assert(rawget(LC, '_aoc_v1472_installed') == nil, 'already patched')
   rawset(LC, '_aoc_v1472_installed', true)
   LC._cleanup_loaded_leases = V._wrap(LC._cleanup_loaded_leases)
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1472_fix', true) == false then
      log:always('PATCH v1472_fix SKIPPED (kill switch mods.aoc.v1472_fix=false)')
      return
   end
   local ok, err = pcall(function()
      V._install(radiant.mods.require('stonehearth.components.lease.lease_component'))
   end)
   if ok then pcall(function() require('lib.perf_counters').register('v1472', _c) end) end
   log:always('PATCH v1472_fix %s', ok and 'INSTALLED (lease components left empty by the load\'s clean-up are removed)'
      or ('SKIPPED err=' .. tostring(err)))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file cf984b51
