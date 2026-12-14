
local V115Cell = {}

local _installed = false

local function _mk_light(st, name, r)
   local node = {
      set_active = function() end,
      set_shadow_map_bias = function() end,
      set_shadows_enabled = function(_, v)
         if st.fault_on == name then
            error('v115 injected setter fault')
         end
         st.writes[#st.writes + 1] = name .. '=' .. tostring(v)
      end,
      get_position = function() return { x = 0, y = 1, z = 0 } end,
      get_color = function() return { x = 1, y = 1, z = 1 } end,
   }
   return { name = name, node = node,
            colors = { x = r, y = 0, z = 0 },
            ambient_colors = { x = r, y = 0, z = 0 },
            angles = { x = 0, y = 0, z = 0 },
            depth_offsets = { x = 0, y = 0, z = 0 } }
end

local function _mk_sky(Sky, st, lights)
   return setmetatable({
      sky_gradient = true,
      _celestials = lights,
      _transition = nil,
      _find_value = function(_, _, t) return t end,
      _vec_interpolate = function(_, a) return a end,
      _light_color = function() end,
      _light_ambient_color = function() end,
      _light_angles = function() end,
      _update_sky_transition = function() end,
      _update_sky_colors = function() end,
      _update_height_fog = function() end,
      _update_scattering = function() end,
      _update_starfield_brightness = function() end,
   }, { __index = Sky })
end

local function _run_cell(k)
   local Sky = require 'stonehearth.services.client.sky_renderer.sky_renderer_service'
   assert(rawget(Sky, '_sperf_v115') == true, 'v115 ej installerad')

   local st = { writes = {} }
   local sun = _mk_light(st, 'sun', 1.0)
   local moon = _mk_light(st, 'moon', 0.2)
   local s = _mk_sky(Sky, st, { sun, moon })
   Sky._update(s, 0)
   k.initial_full = (table.concat(st.writes, ',') == 'sun=0,moon=0,sun=1') and 1 or 0

   st.writes = {}
   Sky._update(s, 1)
   Sky._update(s, 2)
   k.unchanged = (#st.writes == 0) and 1 or 0

   sun.colors = { x = 0.1, y = 0, z = 0 }
   st.writes = {}
   Sky._update(s, 3)
   k.change_order = (table.concat(st.writes, ',') == 'sun=0,moon=1') and 1 or 0

   s._celestials = { moon, sun }
   sun.colors = { x = 1.0, y = 0, z = 0 }
   st.writes = {}
   Sky._update(s, 4)
   k.reverse_order = (table.concat(st.writes, ',') == 'moon=0,sun=1') and 1 or 0

   moon.colors = { x = 1.0, y = 0, z = 0 }
   st.writes = {}
   Sky._update(s, 5)
   local tie1 = table.concat(st.writes, ',')
   st.writes = {}
   Sky._update(s, 6)
   k.tie_strict = (tie1 == 'sun=0,moon=1' and #st.writes == 0) and 1 or 0

   local function _owned(fn)
      return fn ~= nil and tostring(debug.getinfo(fn, 'S').short_src)
         :find('v570_client_wins', 1, true) ~= nil
   end
   local apply_ok = _owned(Sky.apply_sky)
      or _owned(rawget(Sky, '_sperf_old_apply_sky'))
   k.wrappers = (apply_ok and _owned(Sky.add_celestial)) and 1 or 0
   if k.wrappers ~= 1 then
      require('lib.quiet_log').wrap(radiant.log.create_logger('v115cell')):always(
         'V115CELL DIAG apply_sky=%s add_celestial=%s',
         tostring(debug.getinfo(Sky.apply_sky, 'S').short_src),
         tostring(debug.getinfo(Sky.add_celestial, 'S').short_src))
   end

   local star = _mk_light(st, 'star', 0.5)
   table.insert(s._celestials, star)
   st.writes = {}
   Sky._update(s, 7)
   local first = table.concat(st.writes, ',')
   st.writes = {}
   Sky._update(s, 8)
   if not (first == 'star=0' and #st.writes == 0) then
      require('lib.quiet_log').wrap(radiant.log.create_logger('v115cell')):always(
         'V115CELL DIAG leg6b first=[%s] second=[%s]', first, table.concat(st.writes, ','))
   end
   k.new_light_off_once = (first == 'star=0' and #st.writes == 0) and 1 or 0

   -- LEG 7: replacing the winner's node forces a full resync.
   -- Disable all three, then enable the winner in order.
   moon.node = _mk_light(st, 'moon', 0).node
   moon.colors = { x = 1.0, y = 0, z = 0 }
   st.writes = {}
   Sky._update(s, 9)
   k.replaced_node = (table.concat(st.writes, ',') == 'moon=0,sun=0,star=0,moon=1') and 1 or 0

   -- LEG 8: changing transition state forces a full resync.
   s._transition = { t = 0, target_sky = { celestials = {} } }
   st.writes = {}
   Sky._update(s, 10)
   k.transition_inval = (table.concat(st.writes, ',') == 'moon=0,sun=0,star=0,moon=1') and 1 or 0

   -- LEG 9: propagate the new winner's setter error once, then resync.
   s._transition = { t = 0, target_sky = { celestials = {} } }
   Sky._update(s, 11)   -- Resynchronize and stabilize the state.
   sun.colors = { x = 2.0, y = 0, z = 0 }   -- Force the moon-to-sun transition.
   st.fault_on = 'sun'
   local okF = pcall(function() Sky._update(s, 12) end)
   st.fault_on = nil
   st.writes = {}
   Sky._update(s, 13)
   k.fault_resync = ((not okF)
      and table.concat(st.writes, ','):find('sun=1', 1, true) ~= nil
      and #st.writes >= 4) and 1 or 0

   local st2 = { writes = {} }
   local a = _mk_light(st2, 'a', 1.0)
   local b = _mk_light(st2, 'b', 0.2)
   local s2 = _mk_sky(Sky, st2, { a, b })
   Sky._update(s2, 0)
   a.colors = { x = 0, y = 0, z = 0 }
   b.colors = { x = 0, y = 0, z = 0 }
   st2.writes = {}
   Sky._update(s2, 1)
   Sky._update(s2, 2)
   k.black_stable = (#st2.writes == 0) and 1 or 0
end

function V115Cell.install(ctx)
   if _installed or ctx ~= 'client' then
      return
   end
   _installed = true
   local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v115cell'))
   if radiant.util.get_config('v115_cell', false) ~= true then
      return
   end
   local nonce = tostring(radiant.util.get_config('v115_nonce', 'none'))
   radiant.set_realtime_timer('v115 cell start', 25000, function()
      local k = { initial_full = -1, unchanged = -1, change_order = -1,
                  reverse_order = -1, tie_strict = -1, wrappers = -1, new_light_off_once = -1,
                  replaced_node = -1, transition_inval = -1, fault_resync = -1,
                  black_stable = -1, err = 0 }
      local okc, errc = pcall(_run_cell, k)
      if not okc then
         k.err = k.err + 1
         log:always('V115CELL korfel: %s', tostring(errc))
      end
      log:always('V115CELL RESULT nonce=%s schema=1 initial_full=%d unchanged=%d change_order=%d reverse_order=%d tie_strict=%d wrappers=%d new_light_off_once=%d replaced_node=%d transition_inval=%d fault_resync=%d black_stable=%d err=%d',
         nonce, k.initial_full, k.unchanged, k.change_order, k.reverse_order,
         k.tie_strict, k.wrappers, k.new_light_off_once, k.replaced_node,
         k.transition_inval, k.fault_resync, k.black_stable, k.err)
   end)
end

return V115Cell
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file d80659d3
