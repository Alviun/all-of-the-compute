--[[
   V-1600 The cursor's hover no longer classifies a terrain brick it never reads (gate v1600_fix, default on; kill switch
   mods.aoc.v1600_fix=false; client).

   The game's HilightService:_on_frame (services/client/hilight/hilight_service.lua:70-116), run at every frame start,
   walks the scene query under the cursor and for every result asks _is_terrain_entity (:229-232) to set a local
   terrain_brick (:73, :80-82) that nothing reads: the terrain coordinates use first_brick (:111-113). Codex G-1467: 1 680
   -> 0 classifications in 1 200 modelled frames; the whole callback is 0.29-0.35 % of the client's CPU.

   Addendum (1.4.0): nearly all of the callback is the scene query itself, a ray against the triangles under the cursor,
   asked again on every frame also when the mouse rests. While the mouse has not moved the last answer now stands for
   REST_US (one frame at 60 a second, the delay Alviun accepted for V-792); a moved mouse is answered on the same frame as before. The only reader of the
   answer besides the highlight is terrain_highlight_service.lua:111; a click asks the scene for itself. Control bit
   v1600_rest=false.

   Fix: the same body without that local and its assignment. The scene query, first_brick, the render-entity query
   flag test, the custom highlight hook, the hover request and cursor, and the coordinate update are the game's, in
   the same order. Installed only while _on_frame and _is_terrain_entity are the game's own bodies (a mod that
   overrides either keeps the game's walk).
]]

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1600'))
local _installed = false
local _c = { frames = 0, rested = 0, delivered = 0 }
V.counters = _c
V._cell_active = false

local REST_US = 17000
V._now = function() return require('lib.clock_us').now_us() end
V._rest = true

local SRC = 'stonehearth/services/client/hilight/hilight_service.lua'
local SPANS = { _on_frame = { 70, 116 }, _is_terrain_entity = { 229, 232 } }

local function stock(fn, name)
   if type(fn) ~= 'function' then return false end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source):gsub('\\', '/')
   return src:find(SRC, 1, true) ~= nil and d.linedefined == SPANS[name][1] and d.lastlinedefined == SPANS[name][2]
end

-- the game's _on_frame (:70-116) without the unread terrain_brick (:73, :80-82)
local function on_frame(self)
   _c.frames = _c.frames + 1
   if _c.delivered == 0 and not V._cell_active then
      _c.delivered = 1
      log:always('V1600 DELIVERED #1 the cursor hover ran without the unread terrain classification')
   end
   if V._rest then
      local now = V._now()
      local since = now - (self._aoc_asked_at or -REST_US)
      if self._mouse_x == self._aoc_asked_x and self._mouse_y == self._aoc_asked_y and since >= 0 and since < REST_US then
         _c.rested = _c.rested + 1
         return false
      end
      self._aoc_asked_at, self._aoc_asked_x, self._aoc_asked_y = now, self._mouse_x, self._mouse_y
   end

   local hilighted
   local results = _radiant.client.query_scene(self._mouse_x, self._mouse_y)
   local first_brick = nil

   for r in results:each_result() do
      if not first_brick then
         first_brick = r.brick
      end

      local re = _radiant.client.get_render_entity(r.entity)
      if re and not re:has_query_flag(_radiant.renderer.QueryFlags.UNSELECTABLE) then
         local custom_entity = self._custom_highlight_fn and self._custom_highlight_fn(r)
         hilighted = custom_entity or r.entity
         break
      end
   end

   if hilighted ~= self._hilighted then
      self._hilighted = hilighted

      local show_hover_cursor = false
      if self._hover_highlight_request then
         local old_hover_request = self._hover_highlight_request
         self._hover_highlight_request = nil
         old_hover_request:destroy()
      end

      if self._hilighted and self._hilighted:is_valid() then
         self._hover_highlight_request = self:hilight_entity(self._hilighted)
         show_hover_cursor = self._hover_highlight_request ~= nil
      end

      -- change whether hover cursor is shown on client
      _radiant.client.set_show_hover_cursor(show_hover_cursor)
   end

   if first_brick ~= self._last_terrain_brick then
      self:_update_terrain_coordinates(first_brick)
   end

   return false
end
V._on_frame = on_frame

function V._wrap(HS)
   if type(HS) ~= 'table' then error('HilightService missing', 0) end
   if rawget(HS, '_aoc_v1600') ~= nil then error('already patched', 0) end
   if not stock(rawget(HS, '_on_frame'), '_on_frame') then error('_on_frame is not the game\'s body', 0) end
   if not stock(rawget(HS, '_is_terrain_entity'), '_is_terrain_entity') then error('_is_terrain_entity is not the game\'s body', 0) end
   HS._aoc_v1600 = true
   V._old = HS._on_frame
   HS._on_frame = on_frame
end

function V.install(ctx)
   if _installed or ctx ~= 'client' then return end
   _installed = true
   if radiant.util.get_config('v1600_fix', true) == false then
      log:always('PATCH v1600_fix SKIPPED (kill switch mods.aoc.v1600_fix=false)')
      return
   end
   V._rest = radiant.util.get_config('v1600_rest', true) ~= false
   local ok, err = pcall(function()
      V._wrap(radiant.mods.require('stonehearth.services.client.hilight.hilight_service'))
   end)
   if ok then pcall(function() require('lib.perf_counters').register('v1600', _c) end) end
   log:always('PATCH v1600_fix %s', ok and 'INSTALLED (the cursor hover does not classify a terrain brick it never reads)'
      or ('SKIPPED (' .. tostring(err) .. ')'))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file a085979c
