--[[
   V-1421 A building destroys the ladder requests it lets go of (kill switch v1421_fix, default on; server; MPGate first).

   Building2's building (components/building2/building.lua) keeps every reachability ladder request it is handed
   (add_reachability_ladder :619-621) and lets the list go in three places: __user_destroy (:208-213), instabuild
   (:712-723) and _unveil_done (:956-967). Each destroys the ladder builders first and then replaces the list with a new
   table without destroying the requests (stonehearth:build:ladder_builder:destructor controllers), so their datastores
   stay in the engine's table and are written to every save (5 918 in Cyber's town, 4 133 in Ottoman; 12 332 with the
   client copies in the 2026-11-27 dump). Every other holder of such a request destroys it (scaffolding.lua:283-287,
   entity_forms_component.lua:437-446, ghost_form_component.lua:97-99); the plan's ReachabilityNode only drops its list.

   Fix: a thin wrapper around each of the three live methods (whatever ACE, V-100, V-176 and V-324 installed there):
   before the call the list is copied, after it every old request that is no longer in the list and is not destroyed
   yet is destroyed. The builders are gone by then, so LadderBuilderDestructor:destroy finds no release_handle (its own
   type check expects that) and only the datastore goes: no ladder, builder or plan changes. Requests that are not
   tables with a destroy method (a raw datastore after a broken load, V-324's forms) are left alone.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1421'))
local _installed = false
local _c = { calls = 0, destroyed = 0, kept = 0, skipped = 0, failed = 0, mp = 0, delivered = 0 }
V.counters = _c
V._cell_active = false
V.METHODS = { '__user_destroy', 'instabuild', '_unveil_done' }

local function _destroyable(h)
   if type(h) ~= 'table' then return false end
   if radiant.is_destroyed_controller and radiant.is_destroyed_controller(h) then return false end
   return type(h.destroy) == 'function'
end

local function _receipt(n, name)
   if V._cell_active or _c.delivered ~= 0 then return end
   _c.delivered = 1
   pcall(function() log:always('V1421 DELIVERED #1 a building let go of %d ladder requests in %s and destroyed them', n, name) end)
end

function V._wrap(name, old)
   return function(self, ...)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return old(self, ...)
      end
      local sv = rawget(self, '_sv')
      local before = type(sv) == 'table' and sv._reachability_ladder_handles or nil
      local snap
      if type(before) == 'table' then
         snap = {}
         for _, h in pairs(before) do snap[#snap + 1] = h end
      end
      local res = { old(self, ...) }
      if snap and #snap > 0 then
         _c.calls = _c.calls + 1
         local after = type(sv) == 'table' and sv._reachability_ladder_handles or nil
         local keep = {}
         if type(after) == 'table' then for _, h in pairs(after) do keep[h] = true end end
         local n = 0
         for _, h in ipairs(snap) do
            if keep[h] then
               _c.kept = _c.kept + 1
            elseif _destroyable(h) then
               local ok, err = pcall(h.destroy, h)
               if ok then
                  n = n + 1
                  _c.destroyed = _c.destroyed + 1
               else
                  _c.failed = _c.failed + 1
                  log:warning('a ladder request could not be destroyed: %s', tostring(err))
               end
            else
               _c.skipped = _c.skipped + 1
            end
         end
         if n > 0 then _receipt(n, name) end
      end
      return unpack(res, 1, table.maxn(res))
   end
end

-- exposed for the offline test
function V._install(B)
   assert(type(B) == 'table', 'Building class missing')
   assert(rawget(B, '_aoc_v1421_installed') == nil, 'already patched')
   for _, name in ipairs(V.METHODS) do
      assert(type(B[name]) == 'function', 'Building.' .. name .. ' missing')
   end
   rawset(B, '_aoc_v1421_installed', true)
   for _, name in ipairs(V.METHODS) do
      B[name] = V._wrap(name, B[name])
   end
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1421_fix', true) == false then
      log:always('PATCH v1421_fix SKIPPED (kill switch mods.aoc.v1421_fix=false)')
      return
   end
   local ok, err = pcall(function()
      V._install(radiant.mods.require('stonehearth.components.building2.building'))
   end)
   if ok then pcall(function() require('lib.perf_counters').register('v1421', _c) end) end
   log:always('PATCH v1421_fix %s', ok and 'INSTALLED (a building destroys the ladder requests it lets go of)'
      or ('SKIPPED err=' .. tostring(err)))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file f6398ddd
