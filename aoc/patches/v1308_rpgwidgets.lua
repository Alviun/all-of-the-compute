--[[
   V-1308 A hidden build widget waits for build mode instead of being rebuilt on every RPG switch (gate v1308_fix,
   default on; kill switch mods.aoc.v1308_fix=false; client; stock and ACE, which leaves the renderer alone).
   Stock WidgetRenderer:initialize (services/client/widget/widget_renderer.lua:27-63) gives every wall widget a
   listener on stonehearth:building_vision_mode_changed that runs _update_shape (two new voxel nodes and a building
   vision registration) whenever the vision mode goes into or out of 'rpg'. Outside build mode every widget is hidden
   (building_client_service.lua:215-226 hides them on stonehearth:ui_mode_changed), yet every switch of the building
   vision into or out of RPG rebuilt them (only those switches; normal <-> x-ray does nothing here): about 2 000 hidden
   widget shapes per switch and about 400 ms of Lua work in all in a 105-citizen town (cells_fix_20261124_111522).
   Fix: after the stock initialize, the widget's vision listener is replaced by the same four lines with one
   difference: while the UI mode is not 'build', the widget is marked instead of rebuilt. The marked widgets are
   rebuilt once, with the vision mode of that moment, when the UI mode becomes 'build' (the same event that shows them).
   Every other _update_shape (an edit through the datastore or region trace) clears the mark, and destroy drops it; a
   rebuild that fails keeps its mark for the next opening of build mode.
   The building vision registration uses the widget's entity, origin and normal, not its RPG-cut shape, so a deferred
   widget keeps a valid registration. The initialize body is pinned (span and body hash); any other body keeps stock.
]]
local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1308'))
local _installed = false
local _c = { deferred = 0, rebuilt_on_build = 0, immediate = 0, cleared = 0, failed = 0, listeners = 0, delivered = 0 }
V.counters = _c
V.CLASS = 'stonehearth.services.client.widget.widget_renderer'
V.PIN = { 'stonehearth/services/client/widget/widget_renderer.lua', 27, 63, '43dc8543:1940' }
local MARKED = setmetatable({}, { __mode = 'k' })
V._marked = MARKED
V._deps = {
   ui_mode = function() return stonehearth.renderer:get_ui_mode() end,
   listen = function(obj, ev, fn) return radiant.events.listen(obj, ev, fn) end,
}

function V._pinned(fn, pin)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or d.short_src or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   local h = require('patches.thought_icon_guard').body_hash(fn)
   if src:sub(-#pin[1]) == pin[1] and d.linedefined == pin[2] and d.lastlinedefined == pin[3] and h == pin[4] then return true end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(h)
end

local function _receipt()
   if _c.delivered ~= 0 then return end
   _c.delivered = 1
   pcall(function() log:always('V1308 DELIVERED #1 a hidden build widget waited for build mode instead of a rebuild on an RPG switch') end)
end

-- the stock listener (widget_renderer.lua:54-61) with the deferral
function V._listener(self)
   return function(mode)
      local last_mode = self._vision_mode
      self._vision_mode = mode
      if mode == 'rpg' or last_mode == 'rpg' then
         if V._deps.ui_mode() ~= 'build' then
            if not MARKED[self] then MARKED[self] = true; _c.deferred = _c.deferred + 1 end
            _receipt()
            return
         end
         _c.immediate = _c.immediate + 1
         self:_update_shape()
      end
   end
end

-- build mode: every marked widget is rebuilt once with the current vision mode
function V._on_ui_mode()
   if V._deps.ui_mode() ~= 'build' then return end
   local list, n = {}, 0
   for r in pairs(MARKED) do list[#list + 1] = r end
   for _, r in ipairs(list) do
      MARKED[r] = nil
      if r._entity and r._entity.is_valid and r._entity:is_valid() then
         local ok = pcall(r._update_shape, r)
         if ok then
            n = n + 1
         else
            -- a failed rebuild keeps its mark for the next opening of build mode (no retry loop; Codex G-1400)
            MARKED[r] = true
            _c.failed = _c.failed + 1
         end
      end
   end
   _c.rebuilt_on_build = _c.rebuilt_on_build + n
end

function V._install(WR)
   assert(type(WR) == 'table', 'the WidgetRenderer class is missing')
   assert(rawget(WR, '_aoc_v1308') == nil, 'already patched')
   local ok, why = V._pinned(WR.initialize, V.PIN)
   assert(ok, 'initialize is not the stock body: ' .. tostring(why))
   -- unclasslib keeps a class's own destroy as a raw __user_destroy behind a dispatcher on the base: the wrapper goes
   -- on that raw slot and calls the user body, never the dispatcher (which would call the wrapper again)
   local dslot = rawget(WR, '__user_destroy') and '__user_destroy' or 'destroy'
   local destroy = rawget(WR, dslot)
   assert(type(WR._update_shape) == 'function' and type(destroy) == 'function', '_update_shape or destroy missing')
   WR._aoc_v1308 = true
   local init, update = WR.initialize, WR._update_shape
   WR.initialize = function(self, ...)
      local r = init(self, ...)
      if self._vision_mode_listener then
         self._vision_mode_listener:destroy()
         self._vision_mode_listener = V._deps.listen(radiant, 'stonehearth:building_vision_mode_changed', V._listener(self))
         _c.listeners = _c.listeners + 1
      end
      return r
   end
   WR._update_shape = function(self, ...)
      if MARKED[self] then MARKED[self] = nil; _c.cleared = _c.cleared + 1 end
      return update(self, ...)
   end
   rawset(WR, dslot, function(self, ...)
      MARKED[self] = nil
      return destroy(self, ...)
   end)
end

function V.install(ctx)
   if _installed or ctx ~= 'client' then return end
   _installed = true
   if radiant.util.get_config('v1308_fix', true) == false then
      log:always('PATCH v1308_fix SKIPPED (kill switch mods.aoc.v1308_fix=false)')
      return
   end
   local ok, err = pcall(function()
      V._install(radiant.mods.require(V.CLASS))
      V._ui_listener = V._deps.listen(radiant, 'stonehearth:ui_mode_changed', function() V._on_ui_mode() end)
   end)
   if ok then pcall(function() require('lib.perf_counters').register('v1308', _c) end) end
   log:always('PATCH v1308_fix %s', ok and 'INSTALLED (a hidden build widget waits for build mode instead of a rebuild on an RPG switch)'
      or ('SKIPPED err=' .. tostring(err)))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 808c7f72
