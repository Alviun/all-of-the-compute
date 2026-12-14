--[[
   V-1109 A pasture animal that is not hungry does not list the pasture's fed troughs first (kill switch
   v1109_fix=false; server, MPGate first; ACE only). Census v1109_census (default off) counts the same decisions without
   the fix.

   ACE's EatTroughFeed:_rethink (ai/actions/pasture_animal/eat_from_trough_action.lua:43-71) runs for every collared
   pasture animal on a 10m+5m interval, on every calorie change and when its thinking starts. It asks the pasture for
   every trough with feed (ace_shepherd_pasture_component.lua:730-741: one new array, a component lookup and is_empty
   per trough) BEFORE it compares hunger with the threshold, and an animal that is not hungry marks itself unready
   whatever the list holds. The list is read for nothing in that case.

   Fix: a replica of _rethink that compares hunger first and asks for the fed troughs only when the animal is hungry.
   The refill event's one-trough payload, the debug text, ready/unready, the random trough draw (only when it becomes
   ready, as shipped) and the utility are unchanged; get_fed_troughs has no side effect, so skipping it changes nothing
   else. ACE's body is pinned by span and hash; any other body keeps ACE's.

   V-1459 (switch v1459_fix, default on, inside this replica): a hungry animal that is already ready keeps the trough
   it drew; ACE's _mark_ready (eat_from_trough_action.lua:73-82) does nothing then, so only whether any trough has feed
   decides ready against unready. Such an animal walks the pasture's troughs in get_fed_troughs' own order and stops at
   the first one with feed (32 checks -> 1 with 32 fed troughs, Codex G-1383) instead of building the whole list. Only
   when _mark_ready and the pasture's get_fed_troughs are ACE's pinned bodies; any other case builds the list as ACE.
]]

local MPGate = require 'lib.mp_gate'

local V1109 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1109'))
local ace_log = require('lib.quiet_log').wrap(radiant.log.create_logger('eat_from_trough_action'))   -- ACE's logger name
local _installed = false
local _c = { rethinks = 0, payload = 0, scans = 0, skipped = 0, hungry = 0, troughs_seen = 0, mp = 0, faults = 0, delivered = 0,
             exists = 0, delivered_1459 = 0 }
V1109.counters = _c
V1109._cell_active = false

local CLASS = 'stonehearth_ace.ai.actions.pasture_animal.eat_from_trough_action'
local PIN = { 'stonehearth_ace/ai/actions/pasture_animal/eat_from_trough_action.lua', 43, 71, 'c57ea90c:1246' }
V1109.PIN = PIN
-- V-1459: the bodies the existence check stands in for
local PIN_MARK = { 'stonehearth_ace/ai/actions/pasture_animal/eat_from_trough_action.lua', 73, 82, '7f7aa6a8:343' }
local PINS_FED = {
   { 'stonehearth_ace/monkey_patches/ace_shepherd_pasture_component.lua', 740, 751, '47beb547:633' },   -- ACE 0.9.6.22, 0.9.6.22b
   { 'stonehearth_ace/monkey_patches/ace_shepherd_pasture_component.lua', 730, 741, '88581551:633' },   -- ACE 0.9.6.21b
}
V1109.PIN_MARK, V1109.PINS_FED = PIN_MARK, PINS_FED
V1109._exists_on = false   -- set at install: v1459_fix and ACE's own _mark_ready
local _fed_ok = setmetatable({}, { __mode = 'k' })   -- get_fed_troughs functions already compared with the pins

local function _matches(fn, pin)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or d.short_src or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   local h = require('patches.thought_icon_guard').body_hash(fn)
   if src:sub(-#pin[1]) == pin[1] and d.linedefined == pin[2] and d.lastlinedefined == pin[3] and h == pin[4] then return true end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(h)
end
V1109._matches = _matches

local function _receipt()
   if V1109._cell_active or _c.delivered ~= 0 then return end
   _c.delivered = 1
   pcall(function() log:always('V1109 DELIVERED #1 a pasture animal that was not hungry skipped listing the fed troughs') end)
end

-- V-1459: true when some trough of the pasture has feed, walked in get_fed_troughs' own order (pairs over _troughs)
-- with its own tests; nil when the pasture's get_fed_troughs is not ACE's pinned body (the caller builds the list)
function V1109._any_fed(pc)
   local fn = pc and pc.get_fed_troughs
   if type(fn) ~= 'function' then return nil end
   local ok = _fed_ok[fn]
   if ok == nil then
      ok = false
      for _, pin in ipairs(PINS_FED) do if _matches(fn, pin) then ok = true break end end
      _fed_ok[fn] = ok
   end
   local troughs = ok and rawget(pc, '_troughs')
   if type(troughs) ~= 'table' then return nil end
   for _, trough in pairs(troughs) do
      local trough_comp = trough and trough:is_valid() and trough:get_component('stonehearth_ace:pasture_item')
      if trough_comp and not trough_comp:is_empty() then
         return true
      end
   end
   return false
end

local function _receipt_1459()
   if V1109._cell_active or _c.delivered_1459 ~= 0 then return end
   _c.delivered_1459 = 1
   pcall(function() log:always('V1459 DELIVERED #1 a ready pasture animal checked for one fed trough instead of listing them all') end)
end
local ANY = { true }   -- a ready animal's _mark_ready reads nothing of the list but its length

-- eat_from_trough_action.lua:43-71 with the hunger comparison before the trough list
function V1109._rethink(self, trough)
   local consumption = self._entity:get_component('stonehearth:consumption')
   if not consumption then
      -- probably still an egg or something?
      return
   end

   local hunger_score = consumption:get_hunger_score()
   local min_hunger_to_eat = consumption:get_min_hunger_to_eat_now()
   local pasture = self._pasture

   if not pasture or not pasture:is_valid() then
      ace_log:warning('pasture destroyed')
      return
   end

   _c.rethinks = _c.rethinks + 1
   local hungry = hunger_score >= min_hunger_to_eat
   local troughs
   if trough and trough.trough then
      _c.payload = _c.payload + 1
      troughs = { trough.trough }
   elseif hungry then
      local pc = pasture:get_component('stonehearth:shepherd_pasture')
      local any = nil
      if V1109._exists_on and self._ready == true then any = V1109._any_fed(pc) end
      if any ~= nil then
         _c.exists = _c.exists + 1
         troughs = any and ANY or {}
         _receipt_1459()
      else
         _c.scans = _c.scans + 1
         troughs = pc:get_fed_troughs()
      end
   else
      _c.skipped = _c.skipped + 1
      _receipt()
   end

   self._ai:set_debug_progress(string.format('hunger = %s; min to eat now = %s', hunger_score, min_hunger_to_eat))
   if hungry and #troughs > 0 then
      _c.hungry = _c.hungry + 1
      self:_mark_ready(troughs)
   else
      self:_mark_unready()
   end

   self._ai:set_utility(hunger_score)
end

-- census only (fix off): counts what the fix would skip, then runs ACE's body unchanged
local function _count(self, trough)
   local consumption = self._entity:get_component('stonehearth:consumption')
   local pasture = self._pasture
   if not consumption or not pasture or not pasture:is_valid() then return end
   _c.rethinks = _c.rethinks + 1
   if trough and trough.trough then
      _c.payload = _c.payload + 1
   elseif consumption:get_hunger_score() >= consumption:get_min_hunger_to_eat_now() then
      _c.scans = _c.scans + 1
   else
      _c.skipped = _c.skipped + 1
      local pc = pasture:get_component('stonehearth:shepherd_pasture')
      local n = 0
      for _ in pairs(pc and rawget(pc, '_troughs') or {}) do n = n + 1 end
      _c.troughs_seen = _c.troughs_seen + n
   end
end

function V1109._install(C, fix)
   assert(type(C) == 'table', 'EatTroughFeed missing')
   assert(rawget(C, '_aoc_v1109') == nil, 'already patched')
   local orig = rawget(C, '_rethink')
   local ok, why = _matches(orig, PIN)
   assert(ok, '_rethink is not the pinned ACE body: ' .. tostring(why))
   C._aoc_v1109 = true
   V1109._exists_on = fix and V1109._exists_wanted ~= false and _matches(rawget(C, '_mark_ready'), PIN_MARK) == true
   if fix then
      C._rethink = function(self, trough)
         if MPGate.latched() then
            _c.mp = _c.mp + 1
            return orig(self, trough)
         end
         return V1109._rethink(self, trough)
      end
   else
      C._rethink = function(self, trough)
         if not pcall(_count, self, trough) then _c.faults = _c.faults + 1 end
         return orig(self, trough)
      end
   end
end

local function _report()
   log:always('V1109ROW rethinks=%d payload=%d scans=%d skipped=%d hungry_ready=%d troughs_in_skipped=%d mp=%d faults=%d',
      _c.rethinks, _c.payload, _c.scans, _c.skipped, _c.hungry, _c.troughs_seen, _c.mp, _c.faults)
end
V1109._report = _report

function V1109.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   local fix = radiant.util.get_config('v1109_fix', true) ~= false
   V1109._exists_wanted = radiant.util.get_config('v1459_fix', true) ~= false
   local census = radiant.util.get_config('v1109_census', false) == true
   if not fix then
      log:always('PATCH v1109_fix SKIPPED (kill switch mods.aoc.v1109_fix=false)')
      if not census then return end
   end
   local ok, err = pcall(function()
      local factory = radiant.mods.require(CLASS)
      local C = type(factory) == 'table' and (factory._base_action or factory)
      V1109._install(C, fix)
   end)
   if fix then
      log:always('PATCH v1109_fix %s', ok and 'INSTALLED (a pasture animal that is not hungry does not list the fed troughs first; MP keeps ACE)'
         or ('SKIPPED err=' .. tostring(err)))
      if ok then
         log:always('PATCH v1459_fix %s', V1109._exists_on and 'INSTALLED (a ready pasture animal checks for one fed trough)'
            or (V1109._exists_wanted == false and 'SKIPPED (kill switch mods.aoc.v1459_fix=false)' or 'SKIPPED (_mark_ready is not ACE\'s body)'))
      end
   end
   if census then
      log:always('PATCH v1109_census %s', ok and 'INSTALLED (read-only counts of trough rethinks)' or ('SKIPPED err=' .. tostring(err)))
      if ok then radiant.set_realtime_interval('aoc v1109 census', 60000, function() pcall(_report) end) end
   end
   if ok then pcall(function() require('lib.perf_counters').register('v1109', _c) end) end
end

return V1109
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file a3c24766
