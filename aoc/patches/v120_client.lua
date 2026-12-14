--[[
   Client render gates for zones and transient effects.

   Geometry or shader updates are skipped only when all visible inputs are
   identical. Node identity remains part of caches that outlive render nodes.
]]

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v120c'))

local V120Client = {}

local _installed = false
local ACE_VERSION_LOCK = '0.9.6.22/0.9.6.22b'   -- lib/ace_version.lua decides

local _aoc_pin_name; local function _fix(name, fn)   -- _aoc_pin_name: the fix being installed, for its code pins (lib/ace_pins.lua)
   _aoc_pin_name = name; local ok, err = pcall(fn); _aoc_pin_name = nil; require('lib.ace_pins').finish(name)
   if ok then
      log:always('PATCH %s INSTALLED', name)
   elseif type(err) == 'string' and err:find('!= locked', 1, true) then
      log:always('PATCH %s SKIPPED (VERSION_LOCK) err=%s', name, tostring(err))
   else
      log:always('PATCH %s SKIPPED err=%s', name, tostring(err))
   end
end

local function _assert_ace_version()
   assert(rawget(_G, 'stonehearth_ace'), 'ACE not present (vanilla mode)')
   local info = radiant.resources.load_json('/stonehearth_ace/version.json')
   local version = info and tostring(info.version)
   assert(require('lib.ace_version').known(version, _aoc_pin_name),
      string.format('ACE %s != locked %s', tostring(version), ACE_VERSION_LOCK))
end

-- =========================================================================
-- Gate ZoneRenderer rebuilds on value changes (zone_renderer.lua:88-107).
-- V-1207 (addendum CR-889 under this gate; diagnosis bit mods.aoc.v1207_publish_after=false keeps the old order): the
-- remembered size or colors are cleared before the game's call and written only after it returned, so a call that
-- raised (a node gone mid-draw) is not remembered as drawn and the same values are drawn again on the next call.
-- =========================================================================
V120Client.publish_after = true
V120Client.c1207 = { retried = 0 }
local function _fps2_zone_renderer_value_gates()
   local ZoneRenderer = radiant.mods.require('stonehearth.renderers.zone_renderer')
   assert(type(ZoneRenderer.set_size) == 'function', 'set_size missing')
   assert(type(ZoneRenderer.set_designation_colors) == 'function', 'set_designation_colors missing')
   assert(type(ZoneRenderer._regenerate_designation_node) == 'function', '_regenerate_designation_node missing')
   assert(rawget(ZoneRenderer, '_sperf_old_set_size') == nil, 'already patched')

   ZoneRenderer._sperf_old_set_size = ZoneRenderer.set_size
   ZoneRenderer.set_size = function(self, size)
      -- Compare Lua scalars; a nil cache preserves the initial build.
      local last_x = rawget(self, '_sperf_last_size_x')
      local last_y = rawget(self, '_sperf_last_size_y')
      if last_x == size.x and last_y == size.y then
         return self   -- The existing nodes already match this size.
      end
      if V120Client.publish_after then
         if rawget(self, '_aoc_v1207_failed_size') then V120Client.c1207.retried = V120Client.c1207.retried + 1 end
         rawset(self, '_sperf_last_size_x', nil)
         rawset(self, '_sperf_last_size_y', nil)
         rawset(self, '_aoc_v1207_failed_size', true)
         local r = self:_sperf_old_set_size(size)
         rawset(self, '_aoc_v1207_failed_size', nil)
         rawset(self, '_sperf_last_size_x', size.x)
         rawset(self, '_sperf_last_size_y', size.y)
         return r
      end
      rawset(self, '_sperf_last_size_x', size.x)
      rawset(self, '_sperf_last_size_y', size.y)
      return self:_sperf_old_set_size(size)
   end

   ZoneRenderer._sperf_old_set_designation_colors = ZoneRenderer.set_designation_colors
   ZoneRenderer.set_designation_colors = function(self, interior_color, border_color)
      -- Compare components because ACE creates fresh Color4 values.
      local c = rawget(self, '_sperf_last_designation_colors')
      if c and interior_color and border_color
            and c[1] == interior_color.r and c[2] == interior_color.g
            and c[3] == interior_color.b and c[4] == interior_color.a
            and c[5] == border_color.r and c[6] == border_color.g
            and c[7] == border_color.b and c[8] == border_color.a then
         return self
      end
      local cache = nil
      if interior_color and border_color then
         cache = {
            interior_color.r, interior_color.g, interior_color.b, interior_color.a,
            border_color.r, border_color.g, border_color.b, border_color.a,
         }
      end
      if V120Client.publish_after then
         if rawget(self, '_aoc_v1207_failed_colors') then V120Client.c1207.retried = V120Client.c1207.retried + 1 end
         rawset(self, '_sperf_last_designation_colors', nil)
         rawset(self, '_aoc_v1207_failed_colors', true)
         local r = self:_sperf_old_set_designation_colors(interior_color, border_color)
         rawset(self, '_aoc_v1207_failed_colors', nil)
         rawset(self, '_sperf_last_designation_colors', cache)
         return r
      end
      rawset(self, '_sperf_last_designation_colors', cache)
      return self:_sperf_old_set_designation_colors(interior_color, border_color)
   end
end

-- =========================================================================
-- fps5 (FPS5): tankbubble-shading-cache (thought_bubble_renderer.lua:97-103)
-- =========================================================================
-- V-992 (gate v992_fix, default on; kill switch mods.aoc.v992_fix=false): the bubbles of one client frame share one
-- native read of the sun's ambient color instead of one read each. The snapshot is bound to the sky service, the sun
-- celestial and its node, holds while radiant.get_realtime() is unchanged (one client tick), and is dropped before
-- every SkyRenderer:_light_ambient_color (sky_renderer_service.lua:674-676), the only writer of the sun's ambient color
-- in stock, ACE and AOC (portraits, the build editor and templates light their own nodes). A writer that bypasses that
-- method is seen on the next tick. Each bubble still compares node id and color before writing its material.
local _amb = { t = nil, sky = nil, cel = nil, node = nil, x = 0, y = 0, z = 0 }
local _v992 = { on = false, reads = 0, shared = 0, invalidated = 0 }
V120Client.v992 = _v992
local V992_PIN = { 'stonehearth/services/client/sky_renderer/sky_renderer_service.lua', 674, 676 }

local function _sun_ambient(sky)
   local cel = sky:get_celestial('sun')
   local sun = cel.node
   if _v992.on then
      local now = radiant.get_realtime()
      if _amb.t ~= nil and _amb.t == now and rawequal(_amb.sky, sky) and rawequal(_amb.cel, cel) and rawequal(_amb.node, sun) then
         _v992.shared = _v992.shared + 1
         return _amb.x, _amb.y, _amb.z
      end
      _amb.t = nil
      local color = sun:get_ambient_color()
      _amb.sky, _amb.cel, _amb.node, _amb.x, _amb.y, _amb.z = sky, cel, sun, color.x, color.y, color.z
      _amb.t = now
      _v992.reads = _v992.reads + 1
      return color.x, color.y, color.z
   end
   local color = sun:get_ambient_color()
   return color.x, color.y, color.z
end

local function _v992_install()
   if radiant.util.get_config('v992_fix', true) == false then
      log:always('PATCH v992_fix SKIPPED (kill switch mods.aoc.v992_fix=false)')
      return
   end
   local ok, err = pcall(function()
      local SR = radiant.mods.require('stonehearth.services.client.sky_renderer.sky_renderer_service')
      local orig = rawget(SR, '_light_ambient_color')
      assert(type(orig) == 'function', '_light_ambient_color missing')
      assert(rawget(SR, '_aoc_v992') == nil, 'already patched')
      local d = debug.getinfo(orig, 'S')
      local src = tostring(d.source or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
      assert(src:sub(-#V992_PIN[1]) == V992_PIN[1] and d.linedefined == V992_PIN[2] and d.lastlinedefined == V992_PIN[3],
         '_light_ambient_color is not the pinned stock body: ' .. src .. ':' .. tostring(d.linedefined))
      rawset(SR, '_aoc_v992', true)
      -- dropped before the write, so a write that throws after mutating still forces a fresh read
      rawset(SR, '_light_ambient_color', function(self, ...)
         _amb.t = nil
         _v992.invalidated = _v992.invalidated + 1
         return orig(self, ...)
      end)
      _v992.on = true
   end)
   log:always('PATCH v992_fix %s', ok and 'INSTALLED (the bubbles of a frame share one read of the sun ambient color)'
      or ('SKIPPED err=' .. tostring(err)))
end

local function _fps5_thought_bubble_shading_cache()
   local TBR = radiant.mods.require('stonehearth.renderers.thought_bubble.thought_bubble_renderer')
   assert(type(TBR._update_shading) == 'function', '_update_shading missing')
   assert(type(TBR._get_bubble_node) == 'function', '_get_bubble_node missing')
   assert(rawget(TBR, '_sperf_old__update_shading') == nil, 'already patched')

   TBR._sperf_old__update_shading = TBR._update_shading
   -- Cache color per node ID. Native node userdata has no equality operator,
   -- and a replacement node still needs its first material update.
   TBR._update_shading = function(self)
      local node = self:_get_bubble_node()
      if node then
         local cx, cy, cz = _sun_ambient(stonehearth.sky_renderer)
         local node_id = self._current_bubble_node_id
         if rawget(self, '_sperf_shade_id') ~= node_id
               or rawget(self, '_sperf_shade_x') ~= cx
               or rawget(self, '_sperf_shade_y') ~= cy
               or rawget(self, '_sperf_shade_z') ~= cz then
            rawset(self, '_sperf_shade_id', node_id)
            rawset(self, '_sperf_shade_x', cx)
            rawset(self, '_sperf_shade_y', cy)
            rawset(self, '_sperf_shade_z', cz)
            node:as_billboard():get_material():set_vector_parameter('ambientLightColor', cx, cy, cz, 1)
         end
      end
   end
   _v992_install()
end

-- =========================================================================
-- implementation must preserve toggle and cycle listeners.

-- Memoize query_scene only within one _dispatch_input call.
local function _e11_query_scene_memo()
   local client = _radiant.client
   assert(type(client) == 'table', '_radiant.client is not a plain table')
   local old_query = client.query_scene
   assert(type(old_query) == 'function', 'query_scene missing')

   local InputService = radiant.mods.require('stonehearth.services.client.input.input_service')
   assert(type(InputService._dispatch_input) == 'function', '_dispatch_input missing')
   assert(rawget(InputService, '_sperf_old__dispatch_input') == nil, 'already patched')

   -- Keep a one-entry memo only for the current input dispatch.
   local depth = 0
   local m_x, m_y, m_results

   local function wrapped_query(x, y, ...)
      if depth == 0 or select('#', ...) > 0
            or type(x) ~= 'number' or type(y) ~= 'number' then
         return old_query(x, y, ...)
      end
      if m_results ~= nil and x == m_x and y == m_y then
         return m_results
      end
      local results = old_query(x, y)
      m_x, m_y, m_results = x, y, results
      return results
   end

   client.query_scene = wrapped_query
   -- Verify that the luabind table accepted the replacement.
   assert(client.query_scene == wrapped_query, 'query_scene assignment did not stick')

   InputService._sperf_old__dispatch_input = InputService._dispatch_input
   InputService._dispatch_input = function(self, e)
      depth = depth + 1
      m_x, m_y, m_results = nil, nil, nil
      -- Always disarm the memo, including when an input handler fails.
      -- V301-EXEMPT: Failures are reported through the owning result channel.
      -- CT.call keeps where a failing input handler raised its error (lib/carry_trace.lua)
      local r = require('lib.carry_trace').call(InputService._sperf_old__dispatch_input, self, e)
      depth = depth - 1
      m_x, m_y, m_results = nil, nil, nil
      if not r[1] then
         error(r[2], 0)
      end
      return r[2]
   end
end

V120Client._fps2 = _fps2_zone_renderer_value_gates   -- the offline test's seam (tools/tests/v1207_zonecache.test.lua)

function V120Client.install(ctx)
   if _installed or ctx ~= 'client' then
      return
   end
   _installed = true

   log:always('v0.12.0 client bundle installing (%s)', tostring(ctx))
   V120Client.publish_after = radiant.util.get_config('v1207_publish_after', true) ~= false
   _fix('fps2_zone_renderer_value_gates', _fps2_zone_renderer_value_gates)
   local fps2_on = false
   pcall(function() fps2_on = rawget(radiant.mods.require('stonehearth.renderers.zone_renderer'), '_sperf_old_set_size') ~= nil end)
   log:always('PATCH v1207_publish_after %s', not fps2_on and 'SKIPPED (the zone gate is not installed)'
      or V120Client.publish_after and 'INSTALLED (a zone draw that raised is not remembered as drawn)'
      or 'SKIPPED (diagnosis bit mods.aoc.v1207_publish_after=false: the cache is written before the draw)')
   _fix('fps5_thought_bubble_shading_cache', _fps5_thought_bubble_shading_cache)
   _fix('e11_query_scene_memo', _e11_query_scene_memo)
   -- The removed name-overlay stub remains intentionally absent.
end

return V120Client
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 226d7f53
