--[[
   V-1016 (gate v1016_fix, default on; kill switch false; server): a chase counts its target history with the length
   operator instead of a pairs walk.

   The base game's ChaseEntity:_add_target_location_to_history (chase_entity_action.lua:82-87) runs on every grid
   move of the chased target and counts its history with radiant.size, a pairs walk, before each removal. The history
   is a dense array: the file's only writers are {}, table.insert, table.remove(t, 1), the dense unused_points suffix
   and nil, and the base game itself reads #history (:168). The replacement uses # with the same bound
   (MAX_HISTORY_SIZE, read by asking the pinned body on a probe table) and the same remove and insert calls. Offline on the
   real file: 200 chases of 100 events, identical history after every event (tools/tests/v1016_chasehistory.test.lua).
   Pinned body; multiplayer latch first. ACE does not replace this file.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1016'))

local _installed = false
local _c = { calls = 0 }
V.counters = _c

V.PIN = { 'stonehearth/ai/actions/chase_entity_action.lua', 82, 87, '1a8c0d12:380' }

V._deps = {
   body_hash = function(fn) return require('patches.thought_icon_guard').body_hash(fn) end,
}

local function _pinned(fn, pin)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   local h = V._deps.body_hash(fn)
   if src:sub(-#pin[1]) == pin[1] and d.linedefined == pin[2] and d.lastlinedefined == pin[3] and h == pin[4] then return true end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(h)
end

-- The game VM has no debug.getupvalue: the bound (MAX_HISTORY_SIZE) is read by asking the pinned body itself, which
-- trims a 64-entry probe history to the bound and appends one; it touches nothing but the probe table.
local PROBE = 64
function V.bound_of(orig)
   local h = {}
   for i = 1, PROBE do h[i] = i end
   orig({ _target_location_history = h }, PROBE + 1)
   local n = #h
   if n < 1 or n > PROBE or h[n] ~= PROBE + 1 then return nil end
   return n
end

function V.wrap(orig, max)
   local remove, insert = table.remove, table.insert
   return function(self, location)
      if MPGate.latched() then
         return orig(self, location)
      end
      _c.calls = _c.calls + 1
      while #self._target_location_history >= max do
         remove(self._target_location_history, 1)
      end
      insert(self._target_location_history, location)
   end
end

function V.install_on(C)
   assert(type(C) == 'table' and rawget(C, '_aoc_v1016') == nil, 'class missing or already patched')
   local orig = C._add_target_location_to_history
   local ok, why = _pinned(orig, V.PIN)
   assert(ok, '_add_target_location_to_history is not the pinned base body: ' .. tostring(why))
   local max = V.bound_of(orig)
   assert(type(max) == 'number', 'the pinned body gave no history bound')
   rawset(C, '_aoc_v1016', true)
   C._add_target_location_to_history = V.wrap(orig, max)
   return max
end

function V.state()
   local s = {}
   for k, v in pairs(_c) do s[k] = v end
   return s
end

function V._reset()
   _installed = false
   for k in pairs(_c) do _c[k] = 0 end
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v1016_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v1016_fix', true) == false then
      log:always('PATCH v1016_fix SKIPPED (kill switch mods.aoc.v1016_fix=false)')
      return
   end
   local ok, res = pcall(function()
      return V.install_on(radiant.mods.require('stonehearth.ai.actions.chase_entity_action'))
   end)
   if ok then
      log:always('PATCH v1016_fix INSTALLED (a chase counts its target history with # instead of a pairs walk; bound %s)', tostring(res))
   else
      log:always('PATCH v1016_fix SKIPPED err=%s', tostring(res))
   end
   pcall(function() require('lib.perf_counters').register('v1016', _c) end)
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file d662eec1
