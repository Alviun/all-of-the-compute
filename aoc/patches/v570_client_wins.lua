-- Client-side render gates for sky shadows, trough feed and path previews.

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v570client'))

local V570Client = {}

local _installed = false
local _c = {
   v115_sets = 0,      -- native shadow-state writes
   v115_skips = 0,     -- updates with unchanged state
   v116_rebuilds = 0,
   v116_skipped = 0,
}

local _v115_telem = false

local function _v115()
   local Sky = require 'stonehearth.services.client.sky_renderer.sky_renderer_service'
   assert(type(Sky) == 'table', 'SkyRenderer is missing')
   for _, name in ipairs({ '_update', '_update_light', '_update_sky_transition',
                           '_find_value', '_vec_interpolate', 'apply_sky', 'add_celestial' }) do
      assert(type(Sky[name]) == 'function', name .. ' is missing')
   end
   assert(rawget(Sky, '_sperf_v115') == nil, 'already patched')
   assert(type(debug) == 'table' and type(debug.getinfo) == 'function',
      'debug.getinfo otillganglig -- bodyguard omojlig, patchen avstas')
   for _, g in ipairs({ { '_update', 347, 393 }, { '_update_light', 424, 467 },
                        { 'apply_sky', 177, 209 }, { 'add_celestial', 253, 273 } }) do
      local gi = debug.getinfo(Sky[g[1]], 'S')
      assert(string.find(tostring(gi.source), 'sky_renderer_service', 1, true) ~= nil
         and gi.linedefined == g[2] and gi.lastlinedefined == g[3],
         g[1] .. ' moved/wrapped: ' .. tostring(gi.source)
         .. '@' .. tostring(gi.linedefined) .. '-' .. tostring(gi.lastlinedefined))
   end
   Sky._sperf_v115 = true
   _v115_telem = radiant.util.get_config('v115_telemetry', false) == true

   local function _st(self)
      local t = self._sperf_v115_states
      if not t then
         t = setmetatable({}, { __mode = 'k' })
         self._sperf_v115_states = t
      end
      return t
   end
   local function _invalidate(self)
      self._sperf_v115_cache = nil
   end

   -- Invalidate on settings, sky changes, and new lights.
   local old_apply = Sky.apply_sky
   Sky.apply_sky = function(self, ...)
      local rets = { old_apply(self, ...) }
      _invalidate(self)
      return unpack(rets)
   end
   local old_addc = Sky.add_celestial
   Sky.add_celestial = function(self, ...)
      local rets = { old_addc(self, ...) }
      _invalidate(self)
      return unpack(rets)
   end

   Sky._sperf_old__update_light_v115 = Sky._update_light
   Sky._update_light = function(self, seconds, light)
      local color = self:_find_value(seconds, light.colors, self._light_color_vec)
      local ambient_color = self:_find_value(seconds, light.ambient_colors, self._ambient_color)
      local angles = self:_find_value(seconds, light.angles, self._angles)
      local depth_offset = self:_find_value(seconds, light.depth_offsets, self._depth_offset)

      if self._transition then
         local target_sky = self._transition.target_sky
         local celestials = target_sky.celestials

         if celestials[light.name] then
            local target_colors, target_angles, target_ambient_colors, target_depth_offset_values = unpack(celestials[light.name])

            local target_color = self:_find_value(seconds, target_colors, self._target_light_color_vec)
            local target_ambient_color = self:_find_value(seconds, target_ambient_colors, self._target_ambient_color)
            local target_angles = self:_find_value(seconds, target_angles, self._target_angles)
            local target_depth_offset = self:_find_value(seconds, target_depth_offset_values, self._target_depth_offset)

            local t = self._transition.t
            color = self:_vec_interpolate(color, target_color, t, self._light_color_vec)
            ambient_color = self:_vec_interpolate(ambient_color, target_ambient_color, t, self._ambient_color)
            angles = self:_vec_interpolate(angles, target_angles, t, self._angles)
            depth_offset = self:_vec_interpolate(depth_offset, target_depth_offset, t, self._depth_offset)
         end
      end

      self:_light_color(light, color.x, color.y, color.z)
      self:_light_ambient_color(light, ambient_color.x, ambient_color.y, ambient_color.z)
      self:_light_angles(light, angles.x, angles.y, angles.z)

      if color.x == 0 and color.y == 0 and color.z == 0 then
         light.node:set_active(false)
         light.importance = -1
      else
         light.node:set_active(true)
         light.importance = math.max(color.x, color.y, color.z)
      end

      light.node:set_shadow_map_bias(depth_offset.x)

      local states = _st(self)
      if self._sperf_v115_resync or states[light] == nil then
         -- V301-EXEMPT: Failures are reported through the owning result channel.
         local okS, errS = pcall(function()
            light.node:set_shadows_enabled(0)
         end)
         if not okS then
            _invalidate(self)
            error(errS, 0)
         end
         states[light] = 0
         if _v115_telem then _c.v115_sets = _c.v115_sets + 1 end
      elseif _v115_telem then
         _c.v115_skips = _c.v115_skips + 1
      end
   end

   Sky._sperf_old__update_v115 = Sky._update
   Sky._update = function(self, seconds)
      self:_update_sky_transition(seconds)

      if not self.sky_gradient then
         return
      end

      local cache = self._sperf_v115_cache
      -- Invalidate on transition start, end, or target change.
      if cache and not rawequal(cache.transition or false, self._transition or false) then
         cache = nil
         self._sperf_v115_cache = nil
      end
      if cache and cache.winner then
         local alive = false
         for _, o in pairs(self._celestials) do
            if rawequal(o, cache.winner) and rawequal(o.node, cache.node) then
               alive = true
               break
            end
         end
         if not alive then
            cache = nil
            self._sperf_v115_cache = nil
         end
      end
      self._sperf_v115_resync = (cache == nil)

      local most_important_light
      for _, o in pairs(self._celestials) do
         self:_update_light(seconds, o)

         if not most_important_light or o.importance > most_important_light.importance then
            most_important_light = o
         end

         local ambient_color = self:_find_value(seconds, most_important_light.ambient_colors, self._ambient_color)
         local ambient_value = math.max(ambient_color.x, ambient_color.y, ambient_color.z)
         _radiant.renderer.set_global_uniform('lowq_waterAmbientLightScale', ambient_value)
      end
      self._sperf_v115_resync = nil

      local states = _st(self)
      -- V301-EXEMPT: Failures are reported through the owning result channel.
      local okW, errW = pcall(function()
         if most_important_light then
            if cache and rawequal(cache.winner, most_important_light) then
               if _v115_telem then _c.v115_skips = _c.v115_skips + 1 end
            else
               if cache and cache.winner and states[cache.winner] == 1 then
                  cache.winner.node:set_shadows_enabled(0)
                  states[cache.winner] = 0
                  if _v115_telem then _c.v115_sets = _c.v115_sets + 1 end
               end
               most_important_light.node:set_shadows_enabled(1)
               states[most_important_light] = 1
               if _v115_telem then _c.v115_sets = _c.v115_sets + 1 end
            end
         elseif cache and cache.winner and states[cache.winner] == 1 then
            cache.winner.node:set_shadows_enabled(0)
            states[cache.winner] = 0
            if _v115_telem then _c.v115_sets = _c.v115_sets + 1 end
         end
      end)
      if not okW then
         self._sperf_v115_cache = nil
         error(errW, 0)
      end
      self._sperf_v115_cache = {
         winner = most_important_light or false,
         node = most_important_light and most_important_light.node or false,
         transition = self._transition or false,
      }

      if most_important_light then
         local most_important_light_node = most_important_light.node
         local position = most_important_light_node:get_position()
         local color = most_important_light_node:get_color()
         _radiant.renderer.set_global_uniform_vec4('celestialLightPos', position.x, position.y, position.z, 1.0)
         _radiant.renderer.set_global_uniform_vec4('celestialLightColor', color.x, color.y, color.z, 1.0)
      end

      self:_update_sky_colors(seconds)
      self:_update_height_fog(seconds)
      self:_update_scattering(seconds)
      self:_update_starfield_brightness(seconds)
   end
end

local _v116_telem = false

local function _v116()
   local PIR = radiant.mods.require('stonehearth_ace.renderers.pasture_item.pasture_item_renderer')
   assert(type(PIR) == 'table', 'PastureItemRenderer is missing')
   assert(rawget(PIR, '_sperf_v116') == nil, 'already patched')
   for _, g in ipairs({ { '_update_render', 41, 52 },
                        { '_create_trough_feed_node', 54, 63 } }) do
      local d = debug.getinfo(PIR[g[1]], 'S')
      assert(d.short_src:find('pasture_item_renderer', 1, true)
         and d.linedefined == g[2] and d.lastlinedefined == g[3],
         g[1] .. ' moved/wrapped: ' .. tostring(d.short_src)
         .. '@' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   end
   local ddname = type(rawget(PIR, '__user_destroy')) == 'function' and '__user_destroy' or 'destroy'
   local dd = debug.getinfo(PIR[ddname], 'S')
   assert(dd.short_src:find('pasture_item_renderer', 1, true)
      and dd.linedefined == 25 and dd.lastlinedefined == 32,
      'destroy moved/wrapped: ' .. tostring(dd.short_src)
      .. '@' .. tostring(dd.linedefined) .. '-' .. tostring(dd.lastlinedefined))
   PIR._sperf_v116 = true
   _v116_telem = radiant.util.get_config('v116_telemetry', false) == true

   -- Read the complete render input: URI, trough type, and resolved feed data.
   local function _inputs(self)
      local uri = self._datastore:get_data().trough_feed_uri
      local tt = self._component_data and self._component_data.feed_model_trough_type
      local data = tt and self._trough_feed_data and self._trough_feed_data[tt]
      local fd = uri and data and data.feed and data.feed[uri] or nil
      return uri, tt, fd
   end

   local function _capture(self)
      local uri, tt, fd = _inputs(self)
      local node = self._trough_feed_node
      if fd == nil then
         if node ~= nil then
            return nil
         end
         return { empty = true, uri = uri, tt = tt }
      end
      if node == nil then
         return nil
      end
      if getmetatable(fd) ~= nil or type(fd.model) ~= 'string'
            or type(fd.scale) ~= 'number' then
         return nil
      end
      -- V301-EXEMPT: Failures are reported through the owning result channel.
      local okO, o = pcall(function() return radiant.util.to_point3(fd.origin) end)
      if not okO or not o then
         return nil
      end
      return { empty = false, uri = uri, tt = tt, fd = fd, node = node,
               model = fd.model, scale = fd.scale, ox = o.x, oy = o.y, oz = o.z }
   end

   local function _matches(self, snap)
      local uri, tt, fd = _inputs(self)
      local node = self._trough_feed_node
      if snap.empty then
         return fd == nil and node == nil and uri == snap.uri and tt == snap.tt
      end
      if not (uri == snap.uri and tt == snap.tt
            and fd ~= nil and rawequal(fd, snap.fd)
            and node ~= nil and rawequal(node, snap.node)) then
         return false
      end
      if fd.model ~= snap.model or fd.scale ~= snap.scale then
         return false
      end
      -- V301-EXEMPT: Failures are reported through the owning result channel.
      local okO, o = pcall(function() return radiant.util.to_point3(fd.origin) end)
      if not okO or not o then
         return false
      end
      return o.x == snap.ox and o.y == snap.oy and o.z == snap.oz
   end

   local function _snap_equal(a, b)
      if a.empty ~= b.empty or a.uri ~= b.uri or a.tt ~= b.tt then
         return false
      end
      if a.empty then
         return true
      end
      return rawequal(a.fd, b.fd) and rawequal(a.node, b.node)
         and a.model == b.model and a.scale == b.scale
         and a.ox == b.ox and a.oy == b.oy and a.oz == b.oz
   end

   local old = PIR._update_render
   PIR._update_render = function(self, ...)
      local snap = self._sperf_v116_snap
      if snap then
         -- V301-EXEMPT: Failures are reported through the owning result channel.
         local okM, same = pcall(_matches, self, snap)
         if okM and same then
            if _v116_telem then _c.v116_skipped = _c.v116_skipped + 1 end
            return
         end
      end
      -- V301-EXEMPT: Failures are reported through the owning result channel.
      local ok0, u0, tt0, fd0 = pcall(_inputs, self)
      self._sperf_v116_snap = nil
      local r = old(self, ...)
      if _v116_telem then _c.v116_rebuilds = _c.v116_rebuilds + 1 end
      -- V301-EXEMPT: Failures are reported through the owning result channel.
      local ok1, s1 = pcall(_capture, self)
      if ok0 and ok1 and s1
            and s1.uri == u0 and s1.tt == tt0
            and rawequal(s1.fd or false, fd0 or false) then
         self._sperf_v116_snap = s1
      end
      return r
   end

   local old_destroy = PIR[ddname]
   PIR[ddname] = function(self, ...)
      self._sperf_v116_snap = nil
      return old_destroy(self, ...)
   end
end

function V570Client.install(ctx)
   if _installed or ctx ~= 'client' then
      return
   end
   _installed = true

   local any = false
   for name, fn in pairs({ v115_sky_shadow_reconcile = _v115, v116_trough_rebuild_skip = _v116 }) do
      local ok, err = pcall(fn)
      log:always('PATCH %s %s%s', name, ok and 'INSTALLED' or 'SKIPPED',
         ok and '' or (' err=' .. tostring(err)))
      any = any or ok
   end
   if not any then
      return
   end

   -- Publish the summary only during telemetry or benchmark sessions.
   if not require('lib.telemetry_gate').enabled() then
      return
   end
   local ticks = 0
   local done = false
   local interval = nil
   interval = radiant.set_realtime_interval('sperf v570client summary', 5000, function()
      if done then
         return
      end
      ticks = ticks + 1
      local sp = rawget(_G, 'aoc')
      local finished = sp and sp.benchmark_done == true
      if finished or ticks % 12 == 0 then
         log:always('V570CLIENT %s v115_sets=%d v115_skips=%d v116_rebuilds=%d v116_skipped=%d',
            finished and 'FINAL' or 'SUMMARY',
            _c.v115_sets, _c.v115_skips, _c.v116_rebuilds, _c.v116_skipped)
      end
      if finished then
         done = true
         if interval then
            interval:destroy()
            interval = nil
         end
      end
   end)
end

return V570Client
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 5e0e5316
