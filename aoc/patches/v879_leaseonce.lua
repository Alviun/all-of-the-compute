--[[
   V-879 (gate v879_fix, default on; kill switch mods.aoc.v879_fix=false; SP only via lib.mp_gate; Codex G-1223 SP02-H2,
   Alviun 2026-10-30 "allt som går att göra ifrån codex"). ItemSearch's native found closure
   (components/item_finder/item_search.lua:120-145) asks can_acquire_ai_lease to decide whether a lease-release listener
   is needed, then _call_found_cbs -> _call_found_cb (:189-201) asks again for the first eligible consumer (and every
   later one): two questions for one consumer, three for two.

   Fix: _start_item_finder (:119-176, span and body hash pinned with _call_found_cbs and _call_found_cb) becomes a
   replica whose found closure keeps its lease answer and hands it to the first consumer that is still waiting; the
   listener registration between the two is no lease change. Every later consumer asks again (the first may have
   reserved the item), the release path (_on_leased_solution_ready), ignore_leases and the done check are stock. When
   _call_found_cbs or _call_found_cb is no longer the pinned stock function at call time, or the session latched
   multiplayer, the stock dispatch runs.

   The replica also tells V-1250 (lib.search_rest; nothing happens until that module installs) which closures a
   search started its finder with and when the finder reported exhausted.
]]

local MPGate = require 'lib.mp_gate'
local SR = require 'lib.search_rest'

local V879 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v879'))
local _installed = false
local _c = { found = 0, reused = 0, stock_dispatch = 0, mp = 0 }
V879.counters = _c

local CLASS = 'stonehearth.components.item_finder.item_search'
local SRC = 'components/item_finder/item_search.lua'
-- stonehearth release-949: span and string.dump body hash (V-630's body_hash form)
local PINS = {
   _start_item_finder = { 119, 176, 'f1f41bd1:3189' },
   _call_found_cbs = { 204, 228, '4e4f9e93:822' },
   _call_found_cb = { 189, 201, '1ba6b476:701' },
}
local STOCK = {}
local AI_RESERVATION_LEASE_NAME = nil   -- constants.ai.RESERVATION_LEASE_NAME, read at install (:7)

local function _pin(fn, name)
   local p = PINS[name]
   assert(type(fn) == 'function', name .. ' missing')
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source):gsub('\\', '/')
   assert(src:sub(-#SRC) == SRC and d.linedefined == p[1] and d.lastlinedefined == p[2],
      name .. ' drifted: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   local h, why = require('patches.v630_legacylist').body_hash(fn)
   assert(h == p[3], name .. ' body differs: read ' .. tostring(h or why) .. ' pinned ' .. p[3])
end

-- :189-201 with the lease answer given instead of asked
local function _call_found_cb_with(self, found_cb, item, flush, can)
   if item and not item:is_valid() then
      return false
   end

   if self._ignore_leases or can then
      self._log:detail('calling found cb with %s', item)
      return found_cb(item, flush)
   else
      self._log:detail('could not lease %s.  not calling solved cb', item)
      return false
   end
end

-- :204-228 where the first consumer still waiting gets the found closure's answer
local function _call_found_cbs_once(self, item, can)
   -- Copy the found cbs before calling them, since :add_found_cb() could get
   -- called re-entrantly.
   local found_cbs = radiant.shallow_copy(self._found_cbs)
   local first = can ~= nil

   for found_cb, _ in pairs(found_cbs) do
      if not self._already_found[found_cb] then
         local r
         if first then
            first = false
            _c.reused = _c.reused + 1
            r = _call_found_cb_with(self, found_cb, item, nil, can)
         else
            r = self:_call_found_cb(found_cb, item, nil)
         end
         if r ~= false then
            self._already_found[found_cb] = true
         end
      end
   end

   -- See if we're completely done.
   for found_cb, _ in pairs(self._found_cbs) do
      if not self._already_found[found_cb] then
         return false
      end
   end

   return true
end

-- the replica of :119-176
function V879._start_item_finder(self)
   if MPGate.latched_for('v879_fix') then
      _c.mp = _c.mp + 1
      return STOCK._start_item_finder(self)
   end
   local function found(item)
      local item_id = item:get_id()
      self._found_items[item_id] = true

      local can = nil
      if not self._ignore_leases then
         can = stonehearth.ai:can_acquire_ai_lease(item, self._entity, self._owner_player_id)
         if not can then
            if not self._lease_listeners[item_id] then  -- Can this happen?
               self._lease_listeners[item_id] = radiant.events.listen(item, 'stonehearth:lease_released_entity_provider', function(e)
                     if rawget(e, 'lease_name') == AI_RESERVATION_LEASE_NAME then
                        self._lease_listeners[item_id]:destroy()
                        self._lease_listeners[item_id] = nil
                        self._log:detail('got lease released on %s', item_id)
                        self:_on_leased_solution_ready(item)
                     end
                  end)
            end
         end
      end

      self._log:spam('found item %s!', item)
      _c.found = _c.found + 1
      if MPGate.latched_for('v879_fix') or self._call_found_cbs ~= STOCK._call_found_cbs or self._call_found_cb ~= STOCK._call_found_cb then
         _c.stock_dispatch = _c.stock_dispatch + 1
         return self:_call_found_cbs(item)
      end
      return _call_found_cbs_once(self, item, can)
   end

   self._found_items = {}
   self._already_found = {}
   self._lease_listeners = {}

   local function exhausted(item)
      assert(not self._has_exhausted)
      self._log:spam('exhausted')
      local exhausted_cbs = radiant.shallow_copy(self._exhausted_cbs)  -- Copied in case of re-entrancy
      for exhausted_cb, _ in pairs(exhausted_cbs) do
         exhausted_cb()
      end
      self._has_exhausted = true
      SR.exhausted(self)
   end

   local function reappraise(item)
      self._log:spam('reappraising item %s', item)
      local reappraise_cbs = radiant.shallow_copy(self._reappraise_cbs)  -- Copied in case of re-entrancy
      for reappraise_cb, _ in pairs(reappraise_cbs) do
         reappraise_cb(item)
      end
   end

   SR.started(self, found, reappraise)
   self._item_finder
         :set_found_cb(found)
         :set_exhausted_cb(exhausted)
         :set_reappraise_cb(reappraise)
         :start()
end

function V879._wrap(C)
   assert(type(C) == 'table', 'ItemSearch missing')
   assert(rawget(C, '_aoc_v879') == nil, 'already patched')
   for name in pairs(PINS) do
      local fn = rawget(C, name)
      _pin(fn, name)
      STOCK[name] = fn
   end
   -- the stock file's `require 'constants'` resolves inside stonehearth; from here the same table is stonehearth.constants
   AI_RESERVATION_LEASE_NAME = stonehearth.constants.ai.RESERVATION_LEASE_NAME
   assert(type(AI_RESERVATION_LEASE_NAME) == 'string', 'RESERVATION_LEASE_NAME missing')
   rawset(C, '_aoc_v879', true)
   rawset(C, '_start_item_finder', V879._start_item_finder)
end

function V879.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v879_fix', true) == false then
      log:always('PATCH v879_fix SKIPPED (kill switch mods.aoc.v879_fix=false)')
      return
   end
   local ok, err = pcall(function() V879._wrap(radiant.mods.require(CLASS)) end)
   if not ok then
      log:always('PATCH v879_fix SKIPPED (fault: %s)', tostring(err))
      return
   end
   pcall(function() require('lib.perf_counters').register('v879', _c) end)
   log:always('PATCH v879_fix INSTALLED (an item search reuses its first lease answer for its first waiting consumer; later consumers ask again; MP keeps stock)')
end

return V879
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file b5d0f717
