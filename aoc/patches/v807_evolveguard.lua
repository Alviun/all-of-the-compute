--[[
   V-807 part 2 (gate v807_fix, default ON; kill switch mods.aoc.v807_fix=false; ACE only; SP only via lib.mp_gate).

   ACE's EvolveComponent listens to radiant's 'stonehearth:growth_rate_may_have_changed' from initialize
   (ace_evolve_component.lua:79-81), but its destroy (:85-88) removes only the season listener, so every destroyed
   evolve component (a sapling that grew, a cut plant, a world being taken down) keeps a listener that calls
   _recalculate_duration (:183-202) on the dead object. With a live evolve timer that reaches radiant.bind(self, ...)
   on a destroyed controller and raises "expected controller or function name for first arg in radiant.bind".
   On an in-game load, once V-111's presence guard lets the old world's teardown continue, the growth-rate trigger of
   the teardown (V-369 retiring Day of Sprouting) hits those listeners: 3 such errors per load on Ottoman (batch 77).

   Fix. _recalculate_duration returns without work for a component that unclasslib has destroyed (__destroyed) or
   whose entity is gone; a live component runs ACE's body unchanged. Admission: the ACE body at its pinned span.
   The listener itself stays registered (retention is a separate finding); this only stops the dead call.
]]

local MPGate = require 'lib.mp_gate'

local V807 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v807'))
local _installed = false
local _c = { skipped_dead = 0, delegated_mp = 0 }
V807.counters = _c

local CLS = 'stonehearth.components.evolve.evolve_component'
local PIN = { src = 'ace_evolve_component', from = 183, to = 202 }
V807.PIN = PIN

local function _dead(self)
   if rawget(self, '__destroyed') then
      return true
   end
   local e = rawget(self, '_entity')
   return e == nil or not e:is_valid()
end
V807._dead = _dead

function V807._install()
   local Evolve = radiant.mods.require(CLS)
   assert(type(Evolve) == 'table', 'EvolveComponent missing')
   local orig = Evolve._recalculate_duration
   assert(type(orig) == 'function', '_recalculate_duration missing')
   assert(rawget(Evolve, '_aoc_v807') == nil, 'already patched')
   local d = debug.getinfo(orig, 'S')
   assert(d and tostring(d.source):find(PIN.src, 1, true) and d.linedefined == PIN.from and d.lastlinedefined == PIN.to,
      ('_recalculate_duration does not match the pinned ACE body: %s:%s-%s')
         :format(tostring(d and d.source), tostring(d and d.linedefined), tostring(d and d.lastlinedefined)))
   Evolve._aoc_v807 = true
   Evolve._recalculate_duration = function(self, ...)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return orig(self, ...)
      end
      if _dead(self) then
         _c.skipped_dead = _c.skipped_dead + 1
         return
      end
      return orig(self, ...)
   end
end

function V807.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v807_fix', true) ~= true then
      log:always('PATCH v807_fix SKIPPED (kill switch v807_fix=false)')
      return
   end
   if rawget(_G, 'stonehearth_ace') == nil then
      log:always('PATCH v807_fix SKIPPED (ACE absent)')
      return
   end
   local ok, err = pcall(V807._install)
   log:always('PATCH v807_fix %s%s',
      ok and 'INSTALLED (a destroyed evolve component skips the growth-rate recalculation its leftover listener calls)' or 'SKIPPED',
      ok and '' or (' err=' .. tostring(err)))
   if ok then
      pcall(function() require('lib.perf_counters').register('v807', _c) end)
   end
end

return V807
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 6f3a9e69
