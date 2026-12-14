--[[
   V-722 (gate v722_fix, default on; kill switch mods.aoc.v722_fix=false; SP only via lib.mp_gate). ACE RestockDirector
   covers every item of an errand (_covered_items[item_id] = errand_id, restock_director.lua:814/:849). finish_errand
   (:275-308) and _on_errand_failed (:919-948) uncover an item only while it still exists, so an item destroyed during
   the errand (consumed, decayed, merged into another stack) keeps its entry until the director is replaced.
   Fix: outermost pass-through on both. When the errand had an item that no longer exists, after the original has
   retired the errand, an entry that still names exactly this errand id and whose entity is gone is removed. A
   successor errand's entries, V-439's handoff marks and a living item's entry are never touched; the original runs
   unchanged and first. Receipt: one bounded `V722 DELIVERED #1` at the first real removal.
]]

local MPGate = require 'lib.mp_gate'
local RF = require 'lib.runtime_fault'

local V722 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v722'))
local _installed = false
local _c = { scans = 0, removed = 0, kept_alive = 0, mp = 0, faults = 0, delivered = 0, cell_removed = 0 }
V722.counters = _c
V722._cell_active = false

local function _gone(item)
   return item == nil or not radiant.entities.exists(item)
end

-- true when the errand holds an item that no longer exists (or a hole the sequential walk stops at)
function V722.needs_scan(errand)
   if type(errand) ~= 'table' then return false end
   if errand.main_item ~= nil and _gone(errand.main_item) then return true end
   local extras = errand.extra_items
   if type(extras) ~= 'table' then return false end
   local n = 0
   for _, item in ipairs(extras) do
      n = n + 1
      if _gone(item) then return true end
   end
   return n ~= radiant.size(extras)
end

function V722.sweep(self, errand_id)
   local covered = rawget(self, '_covered_items')
   if type(covered) ~= 'table' then return 0 end
   local dead = {}
   for id, eid in pairs(covered) do
      if eid == errand_id then
         local e = radiant.entities.get_entity(id)
         if e == nil or not e:is_valid() then
            dead[#dead + 1] = id
         else
            _c.kept_alive = _c.kept_alive + 1
         end
      end
   end
   for i = 1, #dead do covered[dead[i]] = nil end
   return #dead
end

local function _after(self, errand_id, errand)
   _c.scans = _c.scans + 1
   if self._errands[errand_id] ~= nil then return end   -- not retired by this call: nothing to clean
   local ok, n = pcall(V722.sweep, self, errand_id)
   if not ok then
      _c.faults = _c.faults + 1
      RF.once('v722.sweep', n)
      return
   end
   if n > 0 then
      if V722._cell_active then
         _c.cell_removed = _c.cell_removed + n
         return
      end
      _c.removed = _c.removed + n
      if _c.delivered == 0 then
         _c.delivered = 1
         log:always('V722 DELIVERED #1 restock errand %s ended with %d destroyed item(s) still covered; their entries were removed', tostring(errand_id), n)
      end
   end
end

local function _install()
   assert(rawget(_G, 'stonehearth_ace'), 'ACE not present')
   local RD = radiant.mods.require('stonehearth.services.server.inventory.restock_director')
   assert(type(RD) == 'table' and type(RD.finish_errand) == 'function' and type(RD._on_errand_failed) == 'function',
      'RestockDirector surface missing')
   assert(rawget(RD, '_aoc_v722') == nil, 'already patched')
   local o_finish, o_fail = RD.finish_errand, RD._on_errand_failed
   RD._aoc_v722 = true
   RD.finish_errand = function(self, entity, errand_id, ...)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return o_finish(self, entity, errand_id, ...)
      end
      local errands = rawget(self, '_errands')
      local errand = errands and errands[errand_id]
      local scan = errand ~= nil and V722.needs_scan(errand)
      local r = { o_finish(self, entity, errand_id, ...) }
      if scan then _after(self, errand_id, errand) end
      return unpack(r)
   end
   RD._on_errand_failed = function(self, errand_id, ...)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return o_fail(self, errand_id, ...)
      end
      local errands = rawget(self, '_errands')
      local errand = errands and errands[errand_id]
      local scan = errand ~= nil and V722.needs_scan(errand)
      local r = { o_fail(self, errand_id, ...) }
      if scan then _after(self, errand_id, errand) end
      return unpack(r)
   end
end

function V722.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v722_fix', true) == false then
      log:always('PATCH v722_fix SKIPPED (kill switch mods.aoc.v722_fix=false)')
      return
   end
   local ok, err = pcall(_install)
   if not ok then
      log:always('PATCH v722_fix SKIPPED err=%s', tostring(err))
      return
   end
   pcall(function() require('lib.perf_counters').register('v722', _c) end)
   log:always('PATCH v722_fix INSTALLED (a finished or failed restock errand uncovers its destroyed items too)')
end

return V722
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file f3aa4bf5
