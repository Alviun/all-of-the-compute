--[[
   V-464 (server; kill switch mods.aoc.v464_fix): a stopped hit stun lets go of its own effect's completion.

   HitStun (hit_stun_action.lua) starts the 'hit_stun' effect, or a 1 000 ms realtime timer for a figure without
   that effect, and its completion calls self._ai:resume() (:97-110). stop (:131-140) clears self._ai so a
   completion after the stop does nothing, but leaves the completion attached. The same action instance thinks again
   (start_thinking :8-18 writes the next generation's ai into self._ai), so when a hit stun is interrupted by a
   higher compelled behavior and the instance thinks again before the old effect or timer ends, the old completion
   resumes the NEW generation's ai while that generation is still thinking.

   Fix: before the game's stop, the completion of this run is detached (set_finished_cb(nil) on its effect, the
   no-effect timer destroyed). The effect itself keeps playing. A run that ended normally has already had its
   completion (the completion resumes run, run returns, then stop), so nothing changes there.
   Pinned bodies: stop and _start_new_effect (the fields read here). MPGate.latched_for first.
]]

local MPGate = require 'lib.mp_gate'
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v464'))

local V = {}
local _installed = false
local _c = { stops = 0, detached = 0, timers = 0, faults = 0 }
V.counters = _c
V.CLASS = 'stonehearth.ai.actions.combat.hit_stun_action'
V.PIN_STOP = { 'stonehearth/ai/actions/combat/hit_stun_action.lua', 131, 140, '08d73087:409' }
V.PIN_EFFECT = { 'stonehearth/ai/actions/combat/hit_stun_action.lua', 85, 112, '77431d02:1182' }
V._deps = { body_hash = function(fn) return require('patches.thought_icon_guard').body_hash(fn) end }

local function _pinned(fn, pin)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   local h = V._deps.body_hash(fn)
   if src:sub(-#pin[1]) == pin[1] and d.linedefined == pin[2] and d.lastlinedefined == pin[3] and h == pin[4] then return true end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(h)
end
V._pinned = _pinned

-- the completion of this run, let go before the game's stop
function V._detach(self)
   local e = rawget(self, '_hit_effect')
   if e ~= nil then
      local ok = pcall(function() e:set_finished_cb(nil) end)
      if ok then _c.detached = _c.detached + 1 else _c.faults = _c.faults + 1 end
   end
   local t = rawget(self, '_no_effect_timer')
   if t ~= nil then
      local ok = pcall(function() t:destroy() end)
      if ok then
         self._no_effect_timer = nil
         _c.timers = _c.timers + 1
      else
         _c.faults = _c.faults + 1
      end
   end
end

function V._wrap_stop(orig)
   return function(self, ai, entity, args)
      if not MPGate.latched_for('v464_fix') then
         _c.stops = _c.stops + 1
         V._detach(self)
      end
      return orig(self, ai, entity, args)
   end
end

function V._install(H)
   assert(type(H) == 'table' and rawget(H, '_aoc_v464_fix') == nil, 'HitStun missing or already patched')
   local ok, why = _pinned(rawget(H, 'stop'), V.PIN_STOP)
   assert(ok, 'stop is not the pinned body: ' .. tostring(why))
   ok, why = _pinned(rawget(H, '_start_new_effect'), V.PIN_EFFECT)
   assert(ok, '_start_new_effect is not the pinned body: ' .. tostring(why))
   H._aoc_v464_fix = true
   V.orig = rawget(H, 'stop')
   H.stop = V._wrap_stop(V.orig)
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v464_fix', true) == false then
      log:always('PATCH v464_fix SKIPPED (kill switch mods.aoc.v464_fix=false)')
      return
   end
   local ok, err = pcall(function() V._install(radiant.mods.require(V.CLASS)) end)
   log:always('PATCH v464_fix %s', ok and 'INSTALLED (a stopped hit stun lets go of its own effect completion)' or ('SKIPPED err=' .. tostring(err)))
   if ok then pcall(function() require('lib.perf_counters').register('v464', _c) end) end
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 173ed9de
