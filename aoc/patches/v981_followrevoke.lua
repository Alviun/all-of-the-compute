--[[
   V-981 A released pasture animal's pending follow plan is withdrawn (gate v981_fix, default on since its fix/control
   cells c318/c319 2026-11-11; kill switch mods.aoc.v981_fix=false; server, MPGate first; with and without ACE).

   Stock SelectShepherd (ai/actions/pasture_animal/select_shepherd_action.lua:12-33) publishes the shepherd as its think
   output when the animal's follow status turns true and ignores the false event that LeaveAnimalInPasture sends
   (leave_animal_in_pasture_action.lua:18-22 -> shepherded_animal_component.lua:172-179). The output stays published, so
   FollowShepherd's FollowEntity child (follow_entity_action.lua:20-63) keeps waiting for the former shepherd to move
   three blocks away and then publishes a destination: a released animal can still set off after the shepherd.

   Fix: while the selector thinks, a false follow event withdraws the output it published (clear_think_output), so the
   compound becomes unready again exactly as before it was ever selected. A later true event publishes as stock does.
   The flag that remembers a published output is reset on start_thinking and stop_thinking (AI action instances are
   reused). Follow distances, the shepherd choice and every other path are stock.
]]

local MPGate = require 'lib.mp_gate'

local V981 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v981'))
local _installed = false
local _c = { published = 0, released = 0, withdrawn = 0, mp = 0, faults = 0, delivered = 0 }
V981.counters = _c
V981._cell_active = false

local CLASS = 'stonehearth.ai.actions.pasture_animal.select_shepherd_action'
local SRC = 'stonehearth/ai/actions/pasture_animal/select_shepherd_action.lua'
local PINS = {
   start_thinking = { SRC, 12, 25, 'b2431eb4:924' },
   _on_follow_changed = { SRC, 27, 33, '49b6fcaf:238' },
   stop_thinking = { SRC, 35, 40, 'bf9f047c:228' },
}

local function _matches(fn, pin)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or d.short_src or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   local h = require('patches.thought_icon_guard').body_hash(fn)
   if src:sub(-#pin[1]) == pin[1] and d.linedefined == pin[2] and d.lastlinedefined == pin[3] and h == pin[4] then return true end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(h)
end

function V981._install(S)
   assert(type(S) == 'table' and S.does == 'stonehearth:select_shepherd', 'SelectShepherd missing')
   assert(rawget(S, '_aoc_v981') == nil, 'already patched')
   for name, pin in pairs(PINS) do
      local ok, why = _matches(rawget(S, name), pin)
      assert(ok, name .. ' is not the pinned stock body: ' .. tostring(why))
   end
   local start, changed, stop = rawget(S, 'start_thinking'), rawget(S, '_on_follow_changed'), rawget(S, 'stop_thinking')
   S._aoc_v981 = true
   S.start_thinking = function(self, ...)
      self._aoc_v981_out = nil
      return start(self, ...)
   end
   S._on_follow_changed = function(self, args, ...)
      local r = { changed(self, args, ...) }
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return unpack(r)
      end
      local ok = pcall(function()
         if args and args.should_follow then
            self._aoc_v981_out = true
            _c.published = _c.published + 1
         else
            _c.released = _c.released + 1
            if self._aoc_v981_out then
               self._aoc_v981_out = nil
               self._ai:clear_think_output()
               _c.withdrawn = _c.withdrawn + 1
               if not V981._cell_active and _c.delivered == 0 then
                  _c.delivered = 1
                  pcall(function() log:always('V981 DELIVERED #1 a released pasture animal dropped its pending follow plan') end)
               end
            end
         end
      end)
      if not ok then _c.faults = _c.faults + 1 end
      return unpack(r)
   end
   S.stop_thinking = function(self, ...)
      self._aoc_v981_out = nil
      return stop(self, ...)
   end
end

function V981.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v981_fix', true) == false then
      log:always('PATCH v981_fix SKIPPED (kill switch mods.aoc.v981_fix=false)')
      return
   end
   local ok, err = pcall(function() V981._install(radiant.mods.require(CLASS)) end)
   if ok then pcall(function() require('lib.perf_counters').register('v981', _c) end) end
   log:always('PATCH v981_fix %s', ok and 'INSTALLED (a released pasture animal drops its pending follow plan)'
      or ('SKIPPED err=' .. tostring(err)))
end

return V981
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 4bc38c81
