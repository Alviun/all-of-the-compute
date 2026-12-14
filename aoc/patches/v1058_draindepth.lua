--[[
   V-1058 A storage drains itself once, not once per item (kill switch v1058_fix=false; server, MPGate first).

   ACE's StorageComponent:drop_all (ace_storage_component.lua:518-564) lists the items, takes each out with
   remove_item and then hands the whole list to output_spawned_items. remove_item ends in _on_contents_changed (:693),
   which calls drop_all again while the storage is not empty and its entity is marked for restocking (:278-285, a
   crate with an undeploy order). The first removal therefore starts a second drain of the items that are left, whose
   first removal starts a third: N items give N nested drains, and on the way back every level outputs its own list,
   so N items are placed N(N+1)/2 times (32 -> 528, 128 -> 8 256; the same items again and again, none duplicated).
   Carrier: the undeploy order toggles should_restock without looking at the contents
   (place_item_call_handler.lua:241-257), so a crate that was filled between the client's "may be undeployed" query
   and the order, or a saved crate in that state, drains like this at its next change of contents.

   Fix: while one drain of a storage runs, a drain of the same storage started from inside it returns at once with
   nothing, as drop_all itself answers for an empty storage. The outer drain already holds every item in its list and
   removes and outputs each one once. The marker comes off on every exit, an error included, and the error goes on to
   the caller.
]]

local MPGate = require 'lib.mp_gate'

local V1058 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1058'))
local _installed = false
local _c = { drains = 0, reentries = 0, errors = 0, mp = 0, delivered = 0 }
V1058.counters = _c
V1058._cell_active = false

local CLASS = 'stonehearth.components.storage.storage_component'
-- the re-entry: ACE's _on_contents_changed calls drop_all on a non-empty storage marked for restocking
local PIN = { 'monkey_patches/ace_storage_component', 270, 299 }

function V1058._wrap(orig)
   return function(self, ...)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return orig(self, ...)
      end
      if rawget(self, '_aoc_v1058_draining') then
         _c.reentries = _c.reentries + 1
         if not V1058._cell_active and _c.delivered == 0 then
            _c.delivered = 1
            pcall(function() log:always('V1058 DELIVERED #1 a storage with an undeploy order drained once (ACE drains it again for every item)') end)
         end
         return {}
      end
      _c.drains = _c.drains + 1
      rawset(self, '_aoc_v1058_draining', true)
      local ok, res = pcall(orig, self, ...)
      rawset(self, '_aoc_v1058_draining', nil)
      if not ok then
         _c.errors = _c.errors + 1
         error(res, 0)
      end
      return res
   end
end

function V1058._install(C)
   assert(type(C) == 'table', 'StorageComponent missing')
   assert(rawget(C, '_aoc_v1058') == nil, 'already patched')
   local orig = rawget(C, 'drop_all')
   assert(type(orig) == 'function', 'drop_all missing')
   -- the shape this fix answers: ACE's contents handler, the one that starts the nested drain (drop_all itself may
   -- already carry AOC's V-334 census wrapper, so it is not pinned by source)
   local occ = rawget(C, '_on_contents_changed')
   assert(type(occ) == 'function', '_on_contents_changed missing')
   local d = debug.getinfo(occ, 'S')
   assert(tostring(d.source):gsub('\\', '/'):find(PIN[1], 1, true) and d.linedefined == PIN[2] and d.lastlinedefined == PIN[3],
      '_on_contents_changed is not the pinned ACE body: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   C._aoc_v1058 = true
   C.drop_all = V1058._wrap(orig)
end

function V1058.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1058_fix', true) == false then
      log:always('PATCH v1058_fix SKIPPED (kill switch mods.aoc.v1058_fix=false)')
      return
   end
   local ok, err = pcall(function() V1058._install(radiant.mods.require(CLASS)) end)
   if ok then pcall(function() require('lib.perf_counters').register('v1058', _c) end) end
   log:always('PATCH v1058_fix %s', ok and 'INSTALLED (a storage with an undeploy order drains once instead of once per item; MP keeps stock)'
      or ('SKIPPED err=' .. tostring(err)))
end

return V1058
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 53db5fa8
