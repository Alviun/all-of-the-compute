--[[
   V-628 (gate v628_fix, default ON since 2026-09-11 after the batch149-151 fix/control cells; kill switch
   mods.aoc.v628_fix=false; blue contract 2026-09-11; G-917 corrections 2026-09-11): ACE's Firstbloom
   EggHunt encounter script
   (services/server/game_master/controllers/encounters/firstbloom/egg_hunt_encounter.lua) creates
   its collection listener only in start_hunt (:64, `firstbloom:egg_hunt` on stonehearth.game_master
   -> _resolve_interaction :73-99). The class has no restore/activate/post_activate, while
   _sv.eggs/score/duration/_info/ctx are saved: a hunt in progress across a save/load keeps its
   eggs and deadline but never registers another collection, so the hunt can only end by its
   duration timer with the partial score.

   Fix (mixinto on the live script class): `restore` marks the instance as restoring (transient
   field); `post_activate` re-binds exactly one `firstbloom:egg_hunt` listener on
   stonehearth.game_master for a restored hunt that is still active -- ctx, _info.eggs, an eggs
   table and a score exist, not already_finished, not destroyed, no listener yet -- through a
   generation-guarded callback that runs the shipped _resolve_interaction only while its
   generation is the live one and the hunt is unfinished. The handle is committed before the
   restore-pending mark is cleared; a listen fault propagates and leaves the mark, so nothing is
   reported bound. A repeated post_activate never creates a second listener. The shipped
   __user_destroy (:231-254, the unclasslib slot of `destroy`) is wrapped: the generation is
   retired and the re-bound listener released before the shipped body runs, so a late callback
   after destroy stays inert even though the shipped body clears already_finished (:251-253).
   start/start_hunt, score, eggs, transformed forms, tiers, duration and _end_hunt (which sets
   already_finished before its teardown, :171) are untouched; a fresh hunt keeps the shipped
   listener and gets no second one.

   Ownership of the re-bound handle (G-917): the handle leaves the owner slot only after its
   destroy returned. A throwing release keeps the exact failed handle in the slot as visible debt
   (one error row, a counter, the reason on the instance) with no blind retry and no unowned
   timer; the shipped destroy body still runs exactly once. MPGate.latched() is the first branch
   of every added method and of the fenced callback: nothing is re-bound in multiplayer, a late
   latch retires every SP handle this module bound (eagerly through the gate's subscriber and,
   as a backstop, in the callback itself before the resolver) and the collection is left to the
   shipped script, which after a load has no listener (stock behavior). A fresh MP hunt keeps
   its shipped listener.

   One bounded `V628 DELIVERED #1` receipt the first time a re-bound listener resolves a real
   collection on a restored hunt; cell provenance goes to cell_resolved.
]]

local MPGate = require 'lib.mp_gate'

local V628 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v628'))
local _installed = false
local _c = { restores = 0, post_activates = 0, rebound = 0, skipped_inactive = 0, skipped_bound = 0, listen_err = 0, callbacks = 0, resolved = 0, cell_resolved = 0, stale_callbacks = 0, destroys = 0, retired = 0, release_failures = 0, delivered = 0, delegated_mp = 0 }
V628.counters = _c
V628._cell_active = false

local SRC = 'egg_hunt_encounter'
local EVENT = 'firstbloom:egg_hunt'

-- Hunts holding a re-bound handle (weak keys): the late-latch subscriber retires them all.
local _bound = setmetatable({}, { __mode = 'k' })

local function _basename(short_src)
   local s = tostring(short_src):gsub('\\', '/')
   return s:match('([^/]+)%.lua$') or s
end

local function _pin(fn, name, lo, hi)
   assert(type(fn) == 'function', name .. ' missing')
   local d = debug.getinfo(fn, 'S')
   assert(_basename(d.short_src) == SRC and d.linedefined == lo and d.lastlinedefined == hi,
      name .. ' drifted: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   return fn
end

-- A restored hunt that still needs a collection listener: saved ctx/info/eggs/score present,
-- not finished, not destroyed, and no listener (shipped or ours) alive.
function V628._needs_rebind(self)
   local sv = self._sv
   if type(sv) ~= 'table' then return false, 'no sv' end
   if self.__destroyed then return false, 'destroyed' end
   if sv.already_finished then return false, 'finished' end
   if type(sv.ctx) ~= 'table' or type(sv._info) ~= 'table' or type(sv._info.eggs) ~= 'table' then return false, 'no ctx/info' end
   if type(sv.eggs) ~= 'table' or sv.score == nil then return false, 'no eggs/score' end
   if self._listener ~= nil or self._aoc_v628_listener ~= nil then return false, 'bound' end
   return true
end

-- Retires this hunt's generation and releases its re-bound handle the owned way. Returns true
-- when no handle is left in the slot. A throwing destroy keeps the exact failed handle as
-- visible debt: a later callback on it is inert because the generation is already retired.
function V628._retire(self, reason)
   self._aoc_v628_generation = (self._aoc_v628_generation or 0) + 1
   self._aoc_v628_restoring = nil
   _bound[self] = nil
   local h = self._aoc_v628_listener
   if h == nil then
      return true
   end
   local ok, err = pcall(function() h:destroy() end)
   if ok then
      self._aoc_v628_listener = nil
      _c.retired = _c.retired + 1
      return true
   end
   _c.release_failures = _c.release_failures + 1
   self._aoc_v628_release_failed = tostring(err)
   log:error('V628 listener release failed (%s): %s -- the handle stays owned by the hunt, no retry', tostring(reason), tostring(err))
   return false
end

local function _on_egg_hunt(self, generation, options)
   _c.callbacks = _c.callbacks + 1
   if MPGate.latched() then
      -- a late latch: the SP handle is ours to retire; the collection is left to the shipped
      -- script (no listener after a load), never resolved through this callback. A callback of a
      -- retired generation (a handle kept as release debt) is stale, not a delegation.
      if self._aoc_v628_generation == generation and self._aoc_v628_listener ~= nil then
         _c.delegated_mp = _c.delegated_mp + 1
         V628._retire(self, 'mp_latch')
      else
         _c.stale_callbacks = _c.stale_callbacks + 1
      end
      return
   end
   if self._aoc_v628_generation ~= generation or self.__destroyed or (self._sv and self._sv.already_finished) then
      _c.stale_callbacks = _c.stale_callbacks + 1
      return
   end
   local before = self._sv.score
   self:_resolve_interaction(options)
   if self._sv.score ~= before or (self._sv.eggs and options and options.transformed_form) then
      _c.resolved = _c.resolved + 1
      if V628._cell_active then
         _c.cell_resolved = _c.cell_resolved + 1
      elseif _c.delivered == 0 then
         _c.delivered = 1
         log:always('V628 DELIVERED #1 a collection on a restored egg hunt was resolved through the re-bound listener (score %s -> %s)', tostring(before), tostring(self._sv.score))
      end
   end
end

-- Re-binds the listener for a restored, still active hunt. Returns true when bound.
function V628._rebind(self)
   local ok, why = V628._needs_rebind(self)
   if not ok then
      if why == 'bound' then _c.skipped_bound = _c.skipped_bound + 1 else _c.skipped_inactive = _c.skipped_inactive + 1 end
      return false
   end
   local generation = (self._aoc_v628_generation or 0) + 1
   self._aoc_v628_generation = generation
   -- The handle is committed first; a throw here propagates and leaves the restore mark in place.
   local handle = radiant.events.listen(stonehearth.game_master, EVENT, function(options)
      _on_egg_hunt(self, generation, options)
   end)
   if handle == nil then
      _c.listen_err = _c.listen_err + 1
      error('V628 listen returned no handle')
   end
   self._aoc_v628_listener = handle
   self._aoc_v628_restoring = nil
   _bound[self] = true
   _c.rebound = _c.rebound + 1
   return true
end

-- The late-latch owner: every SP handle this module bound is retired at once.
local function _retire_all_sp(reason)
   local hunts = {}
   for self in pairs(_bound) do hunts[#hunts + 1] = self end
   for _, self in ipairs(hunts) do
      V628._retire(self, 'mp_latch:' .. tostring(reason))
   end
end

-- Adds restore/post_activate and wraps the unclasslib destroy slot on the live script class;
-- exposed for the offline test.
function V628._wrap(C)
   assert(type(C) == 'table', 'EggHunt missing')
   assert(rawget(C, '_aoc_v628') == nil, 'already patched')
   assert(rawget(C, 'restore') == nil and rawget(C, 'activate') == nil and rawget(C, 'post_activate') == nil, 'EggHunt gained lifecycle methods; shape unknown')
   _pin(C.start_hunt, 'start_hunt', 52, 71)
   _pin(C._resolve_interaction, '_resolve_interaction', 73, 99)
   _pin(C._end_hunt, '_end_hunt', 166, 188)
   local old_destroy = _pin(C.__user_destroy, '__user_destroy', 231, 254)
   C._aoc_v628 = true
   C.restore = function(self)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return
      end
      _c.restores = _c.restores + 1
      self._aoc_v628_restoring = true
   end
   C.post_activate = function(self)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return
      end
      _c.post_activates = _c.post_activates + 1
      if self._aoc_v628_restoring then
         V628._rebind(self)
      end
   end
   C.__user_destroy = function(self, ...)
      _c.destroys = _c.destroys + 1
      if MPGate.latched() then
         -- MP: an SP handle bound before a late latch is still ours to retire; the shipped body follows
         _c.delegated_mp = _c.delegated_mp + 1
         V628._retire(self, 'destroy_mp')
         return old_destroy(self, ...)
      end
      -- Retire before the shipped body: it clears already_finished (:251-253), so a late
      -- callback must already be inert. The shipped body runs once whether or not the release succeeded.
      V628._retire(self, 'destroy')
      return old_destroy(self, ...)
   end
   MPGate.subscribe('v628', _retire_all_sp)
end

local function _install()
   local C = radiant.mods.require('stonehearth_ace.services.server.game_master.controllers.encounters.firstbloom.egg_hunt_encounter')
   V628._wrap(C)
end

function V628.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v628_fix', true) ~= true then
      log:always('PATCH v628_fix SKIPPED (kill switch mods.aoc.v628_fix=false)')
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v628_fix %s', ok and 'INSTALLED (restored Firstbloom egg hunts re-bind their collection listener once; MP leaves the shipped script alone)' or ('SKIPPED err=' .. tostring(err)))
   if ok then
      pcall(function() require('lib.perf_counters').register('v628', _c) end)
   end
end

return V628
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file ccb00874
