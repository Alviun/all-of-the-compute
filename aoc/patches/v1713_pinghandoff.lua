--[[
   V-1713 A new mark on the map keeps its arrow when the one before it runs out (gate v1713_fix, default on; kill switch
   mods.aoc.v1713_fix=false; client only, no save data).

   A new mark (Alt-click, multiplayer) waits until the frame in which its helper entity can be drawn
   (services/client/signal/signal_service.lua:105-164). When the last visible mark's five seconds end in that gap, its
   clean-up finds no mark being shown and takes away the colour and the follower of the arrow at the screen's edge
   (:146-155). Both belong to the new mark by then: it is heard and drawn, but no arrow says where it is.

   Fix (found and designed by Codex): the new mark's colour is kept until it is drawn, and when the clean-up came first
   the colour is put back and the follower started again, as the game starts it. Pinned to the game's two bodies; V-110's
   wrapper on the first is known.
]]

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1713'))
local _installed = false
local _c = { marks = 0, restored = 0, delivered = 0 }
V.counters = _c
V._cell_active = false
V.FILE = 'services/client/signal/signal_service.lua'
V.PIN_ADD, V.PIN_RENDER = { 105, 125 }, { 127, 164 }

local function _stock(fn, pin)
   if type(fn) ~= 'function' then return false end
   local d = debug.getinfo(fn, 'S')
   return tostring(d.source):gsub('\\', '/'):find(V.FILE, 1, true) ~= nil and d.linedefined == pin[1] and d.lastlinedefined == pin[2]
end

function V._install(C)
   assert(type(C) == 'table' and rawget(C, '_aoc_v1713') == nil, 'SignalService missing or already patched')
   local add, render = C._add_signal_to_pending_rendering, C._render_pending_effects
   assert(_stock(render, V.PIN_RENDER), '_render_pending_effects is not the game\'s body')
   assert(_stock(add, V.PIN_ADD) or (type(add) == 'function' and tostring(debug.getinfo(add, 'S').source):gsub('\\', '/'):find('v110_client.lua', 1, true)
      and _stock(rawget(C, '_sperf_old__add_signal_to_pending_rendering'), V.PIN_ADD)), '_add_signal_to_pending_rendering is not the game\'s body')
   C._aoc_v1713 = true
   C._add_signal_to_pending_rendering = function(self, signal, ...)
      add(self, signal, ...)
      _c.marks = _c.marks + 1
      self._aoc_v1713_color = self._sv.current_signal_color
   end
   C._render_pending_effects = function(self, ...)
      local color = self._aoc_v1713_color
      local lost = color and self._frame_trace and not self._screen_location_update_frame_trace and not self._sv.current_signal_color
         and self._current_signal_world_location and next(self._signals_pending_render)
      render(self, ...)
      if not next(self._signals_pending_render) then self._aoc_v1713_color = nil end
      if not lost or not self._chat_service or not next(self._cubemitters) then return end
      self._sv.current_signal_color = color
      self._screen_location_update_frame_trace = _radiant.client.trace_render_frame()
         :on_frame_start('update signal screen location', function()
            self._sv.current_signal_screen_location = _radiant.renderer.get_camera():world_to_screen(self._current_signal_world_location)
            self.__saved_variables:mark_changed()
         end)
      _c.restored = _c.restored + 1
      if _c.delivered == 0 and not V._cell_active then
         _c.delivered = 1
         pcall(function() log:always('V1713 DELIVERED #1 a new mark on the map got its arrow back') end)
      end
   end
end

function V.install(ctx)
   if _installed or ctx ~= 'client' then return end
   _installed = true
   if radiant.util.get_config('v1713_fix', true) == false then
      log:always('PATCH v1713_fix SKIPPED (kill switch mods.aoc.v1713_fix=false)')
      return
   end
   local ok, err = pcall(function() V._install(radiant.mods.require('stonehearth.services.client.signal.signal_service')) end)
   log:always('PATCH v1713_fix %s', ok and 'INSTALLED (a new mark on the map keeps its arrow when the one before it runs out; client only)' or ('SKIPPED err=' .. tostring(err)))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 18707bb5
