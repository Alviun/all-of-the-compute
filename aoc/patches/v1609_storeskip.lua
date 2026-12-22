--[[
   V-1609 (CPU/AI; default on, kill switch mods.aoc.v1609_fix=false; server; ACE 0.9.6.23b only; MPGate first).

   The restock director's extra-item search (ACE's NearbyItemSearch) looks on the ground, then visits every public,
   non-empty storage within 16 blocks (_exhausted_ground_item_finder :43-80): process_storage runs the storage's
   eval_best_passing_item with the destination's filter and hands every passing item to _add_result (:101-120), whose
   last test is the director's restockable predicate. For the RESTOCK director (allow_stored false) that predicate
   (restock_director.lua :1247-1350) refuses every item that lies in a storage, other than an output crate, whose own
   filter passes it ("Already in a storage that accepts it"). Census cells_fix_20261217_103751 (Rhekholm, 191 s):
   12 688 storage visits took 4 items; 1 029 310 of 1 029 330 weighed items were refused; the visits were 2.9 % of the
   game loop (probe timing included).

   Fix: a wrapper on the class's _search touches only the storage stage of a RESTOCK director's search. A visit to a
   storage that is not an output crate and whose every item is in its own passed set returns false at once, which is
   what process_storage returns when no item was taken; the item finder goes on to the next storage as it would, and
   the search ends with the same results. Only the storage's per-filter cache and the AI service's fast-call cache are
   not filled for the skipped items (performance state). An INPUT_BIN search, an output crate, a storage holding one
   item its filter does not pass, an unknown director, a changed body or an MP latch go the stock way.
   The skip relies on the inventory's container map agreeing with the storage's own item list (the predicate asks the
   inventory which storage holds an item; ACE updates both on every add and remove).
   Diagnosis bit mods.aoc.v1609_verify (cells only): a skipped visit runs the predicate over each of its items and
   counts any it would have let through.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1609'))

local NIS_FILE = 'stonehearth_ace/services/server/inventory/nearby_item_search.lua'
local RD_FILE = 'stonehearth_ace/services/server/inventory/restock_director.lua'
V.PINS = {
   search = { NIS_FILE, 82, 99, 'ee86085a:1107' },
   exhausted = { NIS_FILE, 43, 80, '66819bbe:1764' },
   add_result = { NIS_FILE, 101, 120, 'e991f7d5:1040' },
   predicate = { RD_FILE, 1247, 1350, '1b67adf4:3214' },
}

local _installed, _on = false, false
local _kind = setmetatable({}, { __mode = 'k' })   -- restockable predicate -> true (RESTOCK) or false (another director)
local _c = { searches = 0, other = 0, skipped = 0, visited = 0, mp = 0, faults = 0, verified = 0, mismatch = 0, delivered = 0 }
V.counters = _c
V.verify = false
V._cell_active = false

function V._matches(fn, p)
   if type(fn) ~= 'function' then return false end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source):gsub('^@', ''):gsub('\\', '/'):lower()
   local cut = #src - #p[1]
   if src:sub(-#p[1]) ~= p[1] or (cut > 0 and src:sub(cut, cut) ~= '/') then return false end
   if d.linedefined ~= p[2] or d.lastlinedefined ~= p[3] then return false end
   return require('patches.v691_qualityoptout').body_hash(fn) == p[4]
end

-- whether a search belongs to the RESTOCK director (allow_stored false, restock_director.lua :56): its inclusion
-- predicate is that director's own. A predicate no director of the player owns is asked again next time.
function V._restock(search)
   local pred = rawget(search, '_inclusion_filter_fn')
   if type(pred) ~= 'function' then return false end
   local k = _kind[pred]
   if k ~= nil then return k end
   local inv = stonehearth.inventory:get_inventory(rawget(search, '_player_id'))
   local dirs = inv and rawget(inv, '_restock_directors')
   if type(dirs) ~= 'table' then return false end
   for _, rd in pairs(dirs) do
      if type(rd) == 'table' and rawequal(rawget(rd, '_is_restockable_predicate'), pred) then
         k = rawget(rd, '_director_name') == 'RESTOCK'
         _kind[pred] = k
         return k
      end
   end
   return false
end

-- whether a storage visit can take nothing for a RESTOCK search: not an output crate, and every item in it is in the
-- storage's own passed set (the predicate's test for a stored item)
function V._dead(storage_entity)
   if not (storage_entity and storage_entity:is_valid()) then return false end
   local sc = storage_entity:get_component('stonehearth:storage')
   if not sc or sc:get_type() == 'output_crate' then return false end
   local items, passed = sc:get_items(), sc:get_passed_items()
   if type(items) ~= 'table' or type(passed) ~= 'table' or next(items) == nil then return false end
   for id in pairs(items) do
      if not passed[id] then return false end
   end
   return true
end

function V._verify(search, storage_entity)
   local pred = rawget(search, '_inclusion_filter_fn')
   for _, item in pairs(storage_entity:get_component('stonehearth:storage'):get_items()) do
      _c.verified = _c.verified + 1
      if stonehearth.ai:fast_call_filter_fn(pred, item) then _c.mismatch = _c.mismatch + 1 end
   end
end

local function _skip_cb(self, inner)
   return function(storage_entity)
      if not MPGate.latched() then
         local ok, dead = pcall(V._dead, storage_entity)
         if ok and dead then
            _c.skipped = _c.skipped + 1
            if V.verify then pcall(V._verify, self, storage_entity) end
            if _c.delivered == 0 and not V._cell_active then
               _c.delivered = 1
               pcall(function() log:always('V1609 DELIVERED #1 a restock search skipped a storage whose every item it would have refused') end)
            end
            return false
         end
         if not ok then _c.faults = _c.faults + 1 end
      end
      _c.visited = _c.visited + 1
      return inner(storage_entity)
   end
end

function V._wrap(orig)
   return function(self, src_entity, filter_fn, found_cb, exhausted_cb)
      if MPGate.latched() then
         if _on then _c.mp = _c.mp + 1 end
         return orig(self, src_entity, filter_fn, found_cb, exhausted_cb)
      end
      -- the storage stage: _exhausted_ground_item_finder's call (:77) with its storage predicate, not the search's filter
      if _on and type(found_cb) == 'function' and not rawequal(filter_fn, rawget(self, '_filter_fn')) then
         local ok, restock = pcall(V._restock, self)
         if ok and restock then
            _c.searches = _c.searches + 1
            found_cb = _skip_cb(self, found_cb)
         else
            if not ok then _c.faults = _c.faults + 1 end
            _c.other = _c.other + 1
         end
      end
      return orig(self, src_entity, filter_fn, found_cb, exhausted_cb)
   end
end

local function _install()
   local NIS = radiant.mods.require('stonehearth.services.server.inventory.nearby_item_search')
   local RD = radiant.mods.require('stonehearth.services.server.inventory.restock_director')
   assert(type(NIS) == 'table' and type(RD) == 'table', 'NearbyItemSearch or RestockDirector missing')
   local orig = rawget(NIS, '_search')
   assert(V._matches(orig, V.PINS.search), 'NearbyItemSearch._search drifted or wrapped')
   assert(V._matches(rawget(NIS, '_exhausted_ground_item_finder'), V.PINS.exhausted), '_exhausted_ground_item_finder drifted or wrapped')
   assert(V._matches(rawget(NIS, '_add_result'), V.PINS.add_result), '_add_result drifted or wrapped')
   assert(V._matches(rawget(RD, '_make_is_restockable_predicate'), V.PINS.predicate), 'the restockable predicate drifted or wrapped')
   assert(stonehearth.inventory and type(stonehearth.inventory.get_inventory) == 'function', 'inventory service missing')
   rawset(NIS, '_search', V._wrap(orig))
   V._orig, V._NIS = orig, NIS
   _on = true
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v1609_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v1609_fix', true) == false then
      log:always('PATCH v1609_fix SKIPPED (kill switch mods.aoc.v1609_fix=false)')
      return
   end
   local ok, err = pcall(_install)
   if not ok then
      _on = false
      log:always('PATCH v1609_fix SKIPPED err=%s', tostring(err))
      return
   end
   V.verify = radiant.util.get_config('v1609_verify', false) == true
   pcall(function() require('lib.perf_counters').register('v1609', _c) end)
   log:always('PATCH v1609_fix INSTALLED (a restock search skips a storage whose every item it would refuse: not an output crate and every item already accepted by the storage itself; MP keeps stock)')
end

function V.on() return _on end

function V._reset()
   _installed, _on = false, false
   _kind = setmetatable({}, { __mode = 'k' })
   for k in pairs(_c) do _c[k] = 0 end
   V.verify, V._cell_active = false, false
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 8e59587c
