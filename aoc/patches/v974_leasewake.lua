--[[
   V-974 A waiting medicine search notices when a medicine it passed over because another entity held it is released
   (gate v974_fix, default on since its fix/control cells c318/c319 2026-11-11; kill switch mods.aoc.v974_fix=false; server, MPGate first;
   ACE only; installs after V-517, which pins these bodies and wraps start_thinking and destroy).

   ACE's FindHealingItem (ai/actions/health/find_healing_item_action.lua) skips a medicine whose AI lease it cannot
   acquire (:72-74). A search that found nothing waits for the tracker's item_added and the healer's level_up (:28-31);
   V-517 adds item_removed. A lease release (LeaseComponent:release -> radiant.events.trigger_lease_released,
   events.lua:31-43) makes the skipped medicine usable but reaches none of those listeners, so the patient waits for an
   unrelated event although the medicine is free.

   Fix: while the search is not ready, a medicine that _check_healing_item turned away with its lease held elsewhere gets
   one owned listener on its own stonehearth:lease_released_entity_provider event (at most MAX_WATCH per search). A
   release schedules one check on the next game loop (a lease taken again in the same moment is not counted), which runs
   the unchanged _check_healing_item for the released medicines and one _check_ready; the shipped filter, level,
   conditions, lease test and rater decide. After arming, the watched medicines are tested once more, so a release
   between the rejection and the registration is not missed. Every listener and the pending loop are dropped when the
   search becomes ready, on start_thinking (reused instance), on destroy and when MP latches. No scan, no polling.
]]

local MPGate = require 'lib.mp_gate'

local V974 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v974'))
local _installed = false
local _c = { watched = 0, capped = 0, releases = 0, checks = 0, picked = 0, dropped = 0, mp = 0, faults = 0, delivered = 0 }
V974.counters = _c
V974._cell_active = false
V974.MAX_WATCH = 16

local CLASS = 'stonehearth_ace.ai.actions.health.find_healing_item_action'
local SRC = 'stonehearth_ace/ai/actions/health/find_healing_item_action.lua'
local PINS = {
   _check_healing_item = { SRC, 63, 78, 'aa99b2f3:720' },
   _check_ready = { SRC, 80, 99, 'dcd6bf26:783' },
   start_thinking = { SRC, 15, 33, 'ce5af810:1339' },
   destroy = { SRC, 105, 115, '15307bcb:253' },
}
local EVENT = 'stonehearth:lease_released_entity_provider'

local function _matches(fn, pin)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or d.short_src or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   local h = require('patches.thought_icon_guard').body_hash(fn)
   if src:sub(-#pin[1]) == pin[1] and d.linedefined == pin[2] and d.lastlinedefined == pin[3] and h == pin[4] then return true end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(h)
end

-- the per-search watch lives on the action instance (AI actions are never saved)
local function _drop(self)
   local w = rawget(self, '_aoc_v974')
   if not w then return end
   self._aoc_v974 = nil
   _c.dropped = _c.dropped + 1
   for _, t in pairs(w.traces) do pcall(function() t:destroy() end) end
   if w.loop then pcall(function() w.loop:destroy() end) end
end
V974._drop = _drop

local function _run(self, w)
   w.loop = nil
   if rawget(self, '_aoc_v974') ~= w then return end
   if MPGate.latched() then _c.mp = _c.mp + 1; _drop(self); return end
   if self._ready or not self._tracker then _drop(self); return end
   _c.checks = _c.checks + 1
   local list = w.pending
   w.pending = {}
   for id, item in pairs(list) do
      local t = w.traces[id]
      w.traces[id] = nil
      w.items[id] = nil
      w.n = w.n - 1
      if t then pcall(function() t:destroy() end) end
      if item and item:is_valid() then self:_check_healing_item(item) end
   end
   if self:_check_ready() then
      _c.picked = _c.picked + 1
      if not V974._cell_active and _c.delivered == 0 then
         _c.delivered = 1
         pcall(function() log:always('V974 DELIVERED #1 a waiting medicine search picked a medicine whose lease was released') end)
      end
   end
end

local function _schedule(self, w, id, item)
   w.pending[id] = item
   if w.loop then return end
   w.loop = radiant.on_game_loop_once('aoc v974 medicine lease released', function()
      local ok = pcall(_run, self, w)
      if not ok then _c.faults = _c.faults + 1; pcall(_drop, self) end
   end)
end

function V974._watch(self, item)
   local w = rawget(self, '_aoc_v974')
   if not w then
      w = { traces = {}, items = {}, pending = {}, n = 0 }
      self._aoc_v974 = w
   end
   local id = item:get_id()
   if w.traces[id] then return end
   if w.n >= V974.MAX_WATCH then _c.capped = _c.capped + 1; return end
   w.n = w.n + 1
   w.items[id] = item
   _c.watched = _c.watched + 1
   w.traces[id] = radiant.events.listen(item, EVENT, function()
      if rawget(self, '_aoc_v974') ~= w then return end
      _c.releases = _c.releases + 1
      _schedule(self, w, id, item)
   end)
   -- a release between the rejection and this registration
   if stonehearth.ai:can_acquire_ai_lease(item, self._entity) then _schedule(self, w, id, item) end
end

function V974._install(F)
   assert(type(F) == 'table' and F.does == 'stonehearth_ace:find_healing_item', 'FindHealingItem missing')
   assert(rawget(F, '_aoc_v974') == nil, 'already patched')
   for _, name in ipairs({ '_check_healing_item', '_check_ready' }) do
      local ok, why = _matches(rawget(F, name), PINS[name])
      assert(ok, name .. ' is not the pinned ACE body: ' .. tostring(why))
   end
   local v517 = rawget(F, '_aoc_v517') == true
   local okS, whyS = _matches(rawget(F, 'start_thinking'), PINS.start_thinking)
   assert(okS or v517, 'start_thinking is neither the pinned ACE body nor V-517\'s wrapper: ' .. tostring(whyS))
   -- radiant.class keeps destroy; unclasslib would move it to __user_destroy
   local slot = (type(rawget(F, 'destroy')) == 'function') and 'destroy' or '__user_destroy'
   local okD, whyD = _matches(rawget(F, slot), PINS.destroy)
   assert(okD or v517, 'destroy is neither the pinned ACE body nor V-517\'s wrapper: ' .. tostring(whyD))
   local check, ready, start, destroy = rawget(F, '_check_healing_item'), rawget(F, '_check_ready'), rawget(F, 'start_thinking'), rawget(F, slot)
   F._aoc_v974 = true
   F._check_healing_item = function(self, item, guts, health)
      local n0 = self._items and #self._items
      local r = { check(self, item, guts, health) }
      if MPGate.latched() then return unpack(r) end
      if not self._ready and self._tracker and n0 and #self._items == n0 and item and item:is_valid() then
         local ok = pcall(function()
            if not stonehearth.ai:can_acquire_ai_lease(item, self._entity) then V974._watch(self, item) end
         end)
         if not ok then _c.faults = _c.faults + 1 end
      end
      return unpack(r)
   end
   F._check_ready = function(self, ...)
      local r = { ready(self, ...) }
      if self._ready and rawget(self, '_aoc_v974') then _drop(self) end
      return unpack(r)
   end
   F.start_thinking = function(self, ...)
      _drop(self)
      return start(self, ...)
   end
   F[slot] = function(self, ...)
      _drop(self)
      return destroy(self, ...)
   end
end

function V974.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v974_fix', true) == false then
      log:always('PATCH v974_fix SKIPPED (kill switch mods.aoc.v974_fix=false)')
      return
   end
   local ok, err = pcall(function()
      assert(rawget(_G, 'stonehearth_ace'), 'ACE not present')
      V974._install(radiant.mods.require(CLASS))
   end)
   if ok then
      pcall(function() require('lib.perf_counters').register('v974', _c) end)
      -- a late MP latch: every search drops its watch at its next callback (checked there)
   end
   log:always('PATCH v974_fix %s', ok and 'INSTALLED (a waiting medicine search notices a released medicine)'
      or ('SKIPPED err=' .. tostring(err)))
end

return V974
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file ab9e116a
