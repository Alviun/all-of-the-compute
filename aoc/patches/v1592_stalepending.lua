--[[
   V-1592 A removed building part leaves no waiting render or blueprint entry behind (gate v1592_fix, default on; kill
   switch mods.aoc.v1592_fix=false; client; stock and ACE).

   Stock ClientBuilding (components/building2/client_building.lua) keeps two waiting tables. _set_widget_visible
   (:118-137) puts a widget's entity in _pending_render_entities[bid] until its render entity exists, and
   _on_render_entities_created (:206-221) then gives it a visibility handle under that bid. Removing the widget
   (remove_widget :158-164, the walls of rooms and roofs; _on_remove_building_data :291-327; add_widget over the same
   bid) never takes its entry out, so the handler looks the removed entity up after every frame, and when the bid is in
   use again its late render entity overwrites the new part's handle (the new handle leaks, the old part's visibility is
   set). _on_new_building_data (:223-225) puts a blueprint in _pending_blueprints[bid] until _on_data_restored can
   register it; a part removed before that stays there and is retried at every data restore (Codex G-1445: 1 000/1 000
   lookups of the removed part, the overwrite and the leak, a pending blueprint 500/500 after its removal).

   Fix: before the handler, a waiting render entry whose bid has no widget, or a widget with another entity, is dropped
   (only that exact stale entity; the entry of the bid's current widget is kept). Before _on_remove_building_data, the
   blueprint waiting under that bid is dropped: the bid is no longer in the building's blueprints. Everything else is
   the stock bodies'. V-1591 wraps the same handler and is installed before this one (it pins the stock body; this one
   accepts the stock body or V-1591's wrapper, recognised by its source file). Client-local: no MPGate. One bounded `V1592 DELIVERED #1`.
]]

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1592'))
local _installed = false
local _c = { render_dropped = 0, blueprints_dropped = 0, handled = 0, removed = 0, faults = 0, delivered = 0 }
V.counters = _c
V._cell_active = false
V.CLASS = 'stonehearth.components.building2.client_building'
local SRC = 'stonehearth/components/building2/client_building.lua'
V.PINS = {
   _on_render_entities_created = { SRC, 206, 221, 'a9491129:900' },
   _on_remove_building_data = { SRC, 291, 327, '60bfbcef:1426' },
}

local function _receipt(what)
   if V._cell_active or _c.delivered ~= 0 then return end
   _c.delivered = 1
   pcall(function() log:always('V1592 DELIVERED #1 a removed building part\'s waiting %s entry was dropped', what) end)
end

-- the waiting render entries of parts that are no longer the bid's widget
function V._drop_stale(self)
   local pending = rawget(self, '_pending_render_entities')
   local widgets = rawget(self, '_widgets')
   if type(pending) ~= 'table' or next(pending) == nil or type(widgets) ~= 'table' then return end
   for bid, e in pairs(pending) do
      local w = widgets[bid]
      if not (type(w) == 'table' and rawequal(w._entity, e)) then
         pending[bid] = nil
         _c.render_dropped = _c.render_dropped + 1
         _receipt('render')
      end
   end
end

function V._wrap_handler(old)
   return function(self, ...)
      _c.handled = _c.handled + 1
      if not pcall(V._drop_stale, self) then _c.faults = _c.faults + 1 end
      return old(self, ...)
   end
end

function V._wrap_remove(old)
   return function(self, bid, ...)
      _c.removed = _c.removed + 1
      local pb = rawget(self, '_pending_blueprints')
      if type(pb) == 'table' and bid ~= nil and pb[bid] ~= nil then
         pb[bid] = nil
         _c.blueprints_dropped = _c.blueprints_dropped + 1
         _receipt('blueprint')
      end
      return old(self, bid, ...)
   end
end

-- the stock body, or V-1591's wrapper over it: V-1591 pinned the stock handler when it wrapped it (the game's sandbox has
-- no debug.getupvalue, so the wrapper is recognised by its source file)
local function _stock_or_v1591(C, fn, pin, TIG)
   if TIG._matches(fn, pin) then return true end
   local d = type(fn) == 'function' and debug.getinfo(fn, 'S') or nil
   local src = tostring(d and (d.source or d.short_src) or ''):gsub('\\', '/')
   if rawget(C, '_aoc_v1591') == true and src:find('patches/v1591_renderlistener.lua', 1, true) then return true end
   local _, why = TIG._matches(fn, pin)
   return false, why
end

-- exposed for the offline test
function V._install(C)
   assert(type(C) == 'table', 'the ClientBuilding class is missing')
   assert(rawget(C, '_aoc_v1592') == nil, 'already patched')
   local TIG = require('patches.thought_icon_guard')
   for name, pin in pairs(V.PINS) do
      local ok, why = _stock_or_v1591(C, C[name], pin, TIG)
      assert(ok, name .. ' is not the stock body: ' .. tostring(why))
   end
   C._aoc_v1592 = true
   C._on_render_entities_created = V._wrap_handler(C._on_render_entities_created)
   C._on_remove_building_data = V._wrap_remove(C._on_remove_building_data)
end

function V.state()
   return { render_dropped = _c.render_dropped, blueprints_dropped = _c.blueprints_dropped, handled = _c.handled,
            removed = _c.removed, faults = _c.faults, delivered = _c.delivered }
end

function V.install(ctx)
   if _installed or ctx ~= 'client' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v1592_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v1592_fix', true) == false then
      log:always('PATCH v1592_fix SKIPPED (kill switch mods.aoc.v1592_fix=false)')
      return
   end
   local ok, err = pcall(function() V._install(radiant.mods.require(V.CLASS)) end)
   if ok then pcall(function() require('lib.perf_counters').register('v1592', _c) end) end
   log:always('PATCH v1592_fix %s', ok and 'INSTALLED (a removed building part leaves no waiting render or blueprint entry)'
      or ('SKIPPED err=' .. tostring(err)))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 006486fb
