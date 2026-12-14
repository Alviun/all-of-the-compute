--[[
   V-1487 A combat healer lets go of a patient that needs no more healing (gate v1487_fix, default on; kill switch
   mods.aoc.v1487_fix=false; server, ACE; MPGate first).

   ACE's FindHealableTargetObserver:_heal_target (monkey_patches/ace_find_healable_target_observer.lua:43-101) keeps a
   combat patient over a peaceful one: with a task running for a patient in combat, a new target that is not in combat
   returns early (:57-60). When the patient is healed, _find_target answers nil, and nil is "not in combat" too, so the
   early return also keeps the stale heal task, the stale patient and a friendly primary target (Codex G-1394/G-1401,
   research/open_evidence_20261201_combat_view.lua; stock's own nil path clears them).

   Fix: only that case, a nil target while a task runs for a patient in combat, takes the body's own nil path past the
   guard: a friendly primary target is cleared (a hostile one belongs to the other target observer and stays), the task
   is destroyed and the patient forgotten. A real peaceful patient is still kept waiting behind the combat patient, and
   every other call is ACE's. Pinned on ACE's body; any other body keeps ACE's.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1487'))
local _installed = false
local _c = { released = 0, passed = 0, mp = 0, delivered = 0 }
V.counters = _c
V._cell_active = false

V.PIN = { 'stonehearth_ace/monkey_patches/ace_find_healable_target_observer.lua', 43, 101, '0d51e352:2260' }   -- ACE 0.9.6.22b/22c

local function _matches(fn, p)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or d.short_src or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   local h = require('patches.thought_icon_guard').body_hash(fn)
   if src:sub(-#p[1]) == p[1] and d.linedefined == p[2] and d.lastlinedefined == p[3] and h == p[4] then return true end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(h)
end

-- ACE's body for a nil target after its guard (:61-77): the friendly primary target, the task and the patient
local function _release(self)
   self._log:info('setting target to %s', tostring(nil))
   local current_target = stonehearth.combat:get_primary_target(self._entity)
   if current_target and current_target:is_valid() then
      -- a primary target that is not friendly was set by the other target observer and stays
      if stonehearth.player:are_entities_friendly(current_target, self._entity) then
         stonehearth.combat:set_primary_target(self._entity, nil)
      end
   end
   self:_destroy_task()
   self._current_target = nil
end

function V._install(Obs)
   assert(type(Obs) == 'table', 'FindHealableTargetObserver missing')
   assert(rawget(Obs, '_aoc_v1487_installed') == nil, 'already patched')
   local ok, why = _matches(Obs._heal_target, V.PIN)
   assert(ok, '_heal_target is not ACE\'s pinned body: ' .. tostring(why))
   local orig = Obs._heal_target
   V._original = orig
   rawset(Obs, '_aoc_v1487_installed', true)
   Obs._heal_target = function(self, target)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return orig(self, target)
      end
      local cur = self._current_target
      if target ~= nil or not self._task or not (cur and cur:is_valid() and stonehearth.combat:is_in_combat(cur)) then
         _c.passed = _c.passed + 1
         return orig(self, target)
      end
      _c.released = _c.released + 1
      if _c.delivered == 0 and not V._cell_active then
         _c.delivered = 1
         pcall(function() log:always('V1487 DELIVERED #1 a healer let go of a combat patient that needs no more healing (%s)', tostring(cur)) end)
      end
      return _release(self)
   end
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1487_fix', true) == false then
      log:always('PATCH v1487_fix SKIPPED (kill switch mods.aoc.v1487_fix=false)')
      return
   end
   local ok, err = pcall(function()
      V._install(radiant.mods.require('stonehearth.ai.observers.find_healable_target_observer'))
   end)
   if ok then pcall(function() require('lib.perf_counters').register('v1487', _c) end) end
   log:always('PATCH v1487_fix %s', ok and 'INSTALLED (a combat healer lets go of a patient that needs no more healing)'
      or ('SKIPPED err=' .. tostring(err)))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 67467d96
