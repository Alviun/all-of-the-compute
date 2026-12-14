--[[
   V-1591 A building listens to the client's render dispatch only while it waits for a render entity (gate v1591_fix,
   default on; kill switch mods.aoc.v1591_fix=false; client; stock and ACE).

   Stock ClientBuilding:client_activate (components/building2/client_building.lua:21-65) listens for
   radiant:client:render_entities_created for as long as the building lives (:64). The engine triggers that event after
   every frame's render queue, empty or not, so every building's _on_render_entities_created (:206-221) runs every
   frame, although it has work only while _pending_render_entities holds a widget whose render entity did not exist
   yet. That table is filled in one place, _set_widget_visible (:118-137), and emptied in the handler. In a town with
   many buildings the dispatch was 0.16-1.6 % of the client thread (Codex G-1445: Ottoman 0.13 ms a frame).

   Fix: the same listener, owned only while there is work. After client_activate, and after every handler call, a
   building with nothing pending destroys its listener and clears the field; after _set_widget_visible a building with
   something pending and no listener listens again, calling the same method (through a fresh closure, so a listener it
   destroyed earlier in the frame never shares its key). A building that never resolves its pending widget keeps listening, as in stock; the
   handler's order, retries and errors are the stock body's. Teardown stays stock destroy's (:93-96): it destroys the
   field when set, and no listener is armed on a building whose traces destroy already cleared (_trace nil). The slots
   wrapped are client_activate, _set_widget_visible and _on_render_entities_created; V-469 owns _wait_for_terrain and
   destroy. Client-local: no MPGate.
]]

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1591'))
local _installed = false
local _c = { activated = 0, dropped = 0, armed = 0, handled = 0, kept = 0, faults = 0, delivered = 0 }
V.counters = _c
V._cell_active = false
V.CLASS = 'stonehearth.components.building2.client_building'
V.EVENT = 'radiant:client:render_entities_created'
local SRC = 'stonehearth/components/building2/client_building.lua'
V.PINS = {
   client_activate = { SRC, 21, 65, 'c24c1ce5:3214' },
   _set_widget_visible = { SRC, 118, 137, '5991908d:661' },
   _on_render_entities_created = { SRC, 206, 221, 'a9491129:900' },
}

local function _receipt()
   if V._cell_active or _c.delivered ~= 0 then return end
   _c.delivered = 1
   pcall(function() log:always('V1591 DELIVERED #1 a building with no render entity to wait for stopped listening to every frame\'s render dispatch') end)
end

-- a building with nothing pending gives up its listener
local function _drop_if_idle(self)
   local h = rawget(self, '_on_re_creation_listener')
   if h == nil then return end
   local pending = rawget(self, '_pending_render_entities')
   if type(pending) ~= 'table' or next(pending) ~= nil then
      _c.kept = _c.kept + 1
      return
   end
   self._on_re_creation_listener = nil
   local ok = pcall(function() h:destroy() end)
   if ok then
      _c.dropped = _c.dropped + 1
      _receipt()
   else
      -- not released: keep it where stock destroy finds it
      self._on_re_creation_listener = h
      _c.faults = _c.faults + 1
   end
end

-- a live building with something pending and no listener listens again, as client_activate does
local function _arm_if_pending(self)
   if rawget(self, '_on_re_creation_listener') ~= nil or rawget(self, '_trace') == nil then return end
   local pending = rawget(self, '_pending_render_entities')
   if type(pending) ~= 'table' or next(pending) == nil then return end
   -- a fresh closure per arm: the engine's event manager keys a listener by instance and function, and the one this
   -- building just destroyed may not be reaped yet
   self._on_re_creation_listener = radiant.events.listen(radiant, V.EVENT, function(...)
      return self:_on_render_entities_created(...)
   end)
   _c.armed = _c.armed + 1
end

function V._wrap_activate(old)
   return function(self, ...)
      old(self, ...)
      _c.activated = _c.activated + 1
      _drop_if_idle(self)
   end
end

function V._wrap_set_visible(old)
   return function(self, ...)
      old(self, ...)
      _arm_if_pending(self)
   end
end

function V._wrap_handler(old)
   return function(self, ...)
      _c.handled = _c.handled + 1
      old(self, ...)
      _drop_if_idle(self)
   end
end

-- exposed for the offline test
function V._install(C)
   assert(type(C) == 'table', 'the ClientBuilding class is missing')
   assert(rawget(C, '_aoc_v1591') == nil, 'already patched')
   local TIG = require('patches.thought_icon_guard')
   for name, pin in pairs(V.PINS) do
      local ok, why = TIG._matches(C[name], pin)
      assert(ok, name .. ' is not the stock body: ' .. tostring(why))
   end
   C._aoc_v1591 = true
   C.client_activate = V._wrap_activate(C.client_activate)
   C._set_widget_visible = V._wrap_set_visible(C._set_widget_visible)
   C._on_render_entities_created = V._wrap_handler(C._on_render_entities_created)
end

function V.state()
   return { activated = _c.activated, dropped = _c.dropped, armed = _c.armed, handled = _c.handled, kept = _c.kept,
            faults = _c.faults, delivered = _c.delivered }
end

function V.install(ctx)
   if _installed or ctx ~= 'client' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v1591_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v1591_fix', true) == false then
      log:always('PATCH v1591_fix SKIPPED (kill switch mods.aoc.v1591_fix=false)')
      return
   end
   local ok, err = pcall(function() V._install(radiant.mods.require(V.CLASS)) end)
   if ok then pcall(function() require('lib.perf_counters').register('v1591', _c) end) end
   log:always('PATCH v1591_fix %s', ok and 'INSTALLED (a building listens to the render dispatch only while it waits for a render entity)'
      or ('SKIPPED err=' .. tostring(err)))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 01a6411e
