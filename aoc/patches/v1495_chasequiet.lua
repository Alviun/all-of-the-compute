--[[
   V-1495 A chase's successful path recalculation fetches the path's two end points only when its debug line is live
   (kill switch v1495_fix, default on; server; MPGate first; live switch). Codex G-1395 point 4.
   Stock ChaseEntity:_try_recalculate_path (chase_entity_action.lua:142-154) builds its debug line's arguments,
   path:get_start_point() and path:get_finish_point() (two native calls, two Point3 values), on every found path,
   also when the ai logger's debug function is radiant's disabled one and the line is dropped. The replica below is
   :142-154 line for line; the found-path debug line is skipped only when the logger's debug function is exactly
   radiant's disabled closure (log.lua set_log_level, `function () end`), recognised by its source and line and
   cached per function. A live, raised or foreign logger keeps the line and its two calls.
   Installed after V584Fix, which pins this body at its own install and calls it through the instance.
]]
local MPGate = require 'lib.mp_gate'
local LiveSwitch = require 'lib.live_switch'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1495'))
local _installed = false
local _c = { calls = 0, found = 0, quiet = 0, logged = 0, mp = 0, live_off = 0 }
V.counters = _c

local CLASS = 'stonehearth.ai.actions.chase_entity_action'
V.PIN = { 'stonehearth/ai/actions/chase_entity_action.lua', 142, 154, 'c91ef822:588' }   -- release-949

-- radiant's disabled log function: its source and first line, read from a probe logger set below every level
local _noop_src, _noop_line = nil, nil
local _quiet = setmetatable({}, { __mode = 'k' })

function V._learn_noop(create_logger)
   local probe = create_logger('v1495_probe')
   probe:set_log_level(-1)
   local d = debug.getinfo(probe.debug, 'S')
   assert(d and d.what == 'Lua' and d.linedefined > 0 and d.linedefined == d.lastlinedefined,
      'radiant logger has no one-line disabled function')
   _noop_src, _noop_line = d.source, d.linedefined
end

local function _is_quiet(fn)
   local q = _quiet[fn]
   if q == nil then
      q = false
      if type(fn) == 'function' and _noop_src then
         local d = debug.getinfo(fn, 'S')
         q = d.source == _noop_src and d.linedefined == _noop_line and d.lastlinedefined == _noop_line
      end
      _quiet[fn] = q
   end
   return q
end
V._is_quiet = _is_quiet

-- :142-154 with the found-path debug line behind the disabled-logger test
function V._replica(self)
   local unused_points = {}
   local path = self:_search_for_new_path(self._entity, self._target, unused_points)

   if path ~= nil then
      _c.found = _c.found + 1
      if _is_quiet(self._log.debug) then
         _c.quiet = _c.quiet + 1
      else
         _c.logged = _c.logged + 1
         self._log:debug('New path to target %s found %s -> %s', self._target, path:get_start_point(), path:get_finish_point())
      end
      self._target_location_history = unused_points
   else
      self._log:debug('No direct path to target %s at found.', self._target)
   end

   return path
end

function V._wrap(orig)
   return function(self, ...)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return orig(self, ...)
      end
      if not LiveSwitch.on('v1495_fix') then
         _c.live_off = _c.live_off + 1
         return orig(self, ...)
      end
      if type(self._log) ~= 'table' then
         return orig(self, ...)
      end
      _c.calls = _c.calls + 1
      return V._replica(self)
   end
end

-- exposed for the offline test
function V._install(C, pin, create_logger)
   pin = pin or V.PIN
   assert(type(C) == 'table', 'ChaseEntity missing')
   assert(rawget(C, '_aoc_v1495_installed') == nil, 'already patched')
   local orig = C._try_recalculate_path
   local ok, why = require('patches.thought_icon_guard')._matches(orig, pin)
   assert(ok, '_try_recalculate_path is not the pinned stock body: ' .. tostring(why))
   V._learn_noop(create_logger or radiant.log.create_logger)
   rawset(C, '_aoc_v1495_installed', true)
   C._try_recalculate_path = V._wrap(orig)
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1495_fix', true) == false then
      log:always('PATCH v1495_fix SKIPPED (kill switch mods.aoc.v1495_fix=false)')
      return
   end
   local ok, err = pcall(function() V._install(radiant.mods.require(CLASS)) end)
   if ok then
      pcall(function() require('lib.perf_counters').register('v1495', _c) end)
      LiveSwitch.register('v1495_fix', true)
   end
   log:always('PATCH v1495_fix %s', ok and 'INSTALLED (a found chase path fetches its end points only for a live debug line)'
      or ('SKIPPED err=' .. tostring(err)))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 9c5f0344
