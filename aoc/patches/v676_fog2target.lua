--[[
   V-676 A weather transition blends the second height-fog vector toward the next sky's values (gate v676_fix, default
   off: it changes what a transition looks like, so it stays off until Alviun has seen it; v676_fix=true opts in;
   client-local).

   SkyRenderer:_update_height_fog (sky_renderer_service.lua:469-537) blends height fog, fog2 (noise scale X/Z and
   speed) and the fog colour from the current sky toward the target sky during a transition. For fog2 it stores the
   target into target_fog_values (:513), the first fog vector's variable, so target_fog2_values stays {0,0,0,0} and
   the noise scale and speed fade toward zero through the transition, then jump to the new sky's values when it ends.

   Fix: the same body with :513 storing into target_fog2_values. Every other statement, the order of the uniform
   writes and the reused vectors are stock.
]]

local V676 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v676'))
local _installed = false
local _c = { calls = 0, transitions = 0, delivered = 0 }
V676.counters = _c

local CLASS = 'stonehearth.services.client.sky_renderer.sky_renderer_service'
local SRC = 'stonehearth/services/client/sky_renderer/sky_renderer_service.lua'
local PINS = {
   _update_height_fog = { SRC, 469, 537, '9ab4d48a:2442' },
   _find_value = { SRC, 596, 619, '64420bc6:801' },
   _vec_interpolate = { SRC, 661, 668, 'ececb008:458' },
}

local function _matches(fn, pin)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or d.short_src or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   local h = require('patches.thought_icon_guard').body_hash(fn)
   if src:sub(-#pin[1]) == pin[1] and d.linedefined == pin[2] and d.lastlinedefined == pin[3] and h == pin[4] then return true end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(h)
end

-- sky_renderer_service.lua:469-537; only :513 differs
function V676.update_height_fog(self, seconds)
   _c.calls = _c.calls + 1
   local fog_values = self._height_fog_vec
   fog_values.x = 0.0 -- fog_height / height in world space
   fog_values.y = 0.0 -- fog_thickness_factor
   fog_values.z = 0.0 -- fog_noise_factor
   fog_values.w = 0.0 -- fog_distance_factor
   local fog2_values = self._height_fog2_vec
   fog2_values.x = 0.0 -- fogNoiseScaleX
   fog2_values.y = 0.0 -- fogNoiseScaleZ
   fog2_values.z = 0.0 -- fogNoiseSpeed
   fog2_values.w = 0.0 -- unused
   local height_fog_params = self.params.height_fog
   if height_fog_params then
      fog_values = self:_find_value(seconds, height_fog_params, self._height_fog_vec)
   end
   local height_fog2_params = self.params.height_fog2
   if height_fog2_params then
      fog2_values = self:_find_value(seconds, height_fog2_params, self._height_fog2_vec)
   end

   local fog_color = self._height_fog_color_vec
   fog_color.x = 0.0
   fog_color.y = 0.0
   fog_color.z = 0.0
   fog_color.w = 0.0
   local height_fog_color = self.params.height_fog_color_mult
   if height_fog_color then
      fog_color = self:_find_value(seconds, height_fog_color, self._height_fog_color_vec)
   end

   if self._transition then
      local target_sky = self._transition.target_sky
      local t = self._transition.t

      local target_fog_values = {x = 0, y = 0, z = 0, w = 0}
      height_fog_params = target_sky.params.height_fog
      if height_fog_params then
         target_fog_values = self:_find_value(seconds, height_fog_params, self._target_height_fog_vec)
      end
      fog_values = self:_vec_interpolate(fog_values, target_fog_values, t, self._height_fog_vec)

      local target_fog2_values = {x = 0, y = 0, z = 0, w = 0}
      height_fog2_params = target_sky.params.height_fog2
      if height_fog2_params then
         target_fog2_values = self:_find_value(seconds, height_fog2_params, self._target_height_fog2_vec)
         _c.transitions = _c.transitions + 1
         if _c.delivered == 0 then
            _c.delivered = 1
            log:always('V676 DELIVERED #1 a weather transition blended fog2 toward the next sky')
         end
      end
      fog2_values = self:_vec_interpolate(fog2_values, target_fog2_values, t, self._height_fog2_vec)

      local target_fog_color = {x = 0, y = 0, z = 0, w = 0}
      height_fog_color = target_sky.params.height_fog_color_mult
      if height_fog_color then
         target_fog_color = self:_find_value(seconds, height_fog_color, self._target_height_fog_color_vec)
      end
      fog_color = self:_vec_interpolate(fog_color, target_fog_color, t, self._height_fog_color_vec)
   end

   local fog_height           = fog_values.x
   local fog_thickness_factor = fog_values.y
   local fog_noise_factor     = fog_values.z
   local fog_distance_factor  = fog_values.w

   local fogNoiseScaleX       = fog2_values.x
   local fogNoiseScaleZ       = fog2_values.y
   local fogNoiseSpeed        = fog2_values.z

   _radiant.renderer.set_global_uniform_vec4('heightFogParams', fog_height, fog_thickness_factor, fog_noise_factor, 1.0 / fog_distance_factor)
   _radiant.renderer.set_global_uniform_vec4('heightFogParams2', fogNoiseScaleX, fogNoiseScaleZ, fogNoiseSpeed, 1.0)
   _radiant.renderer.set_global_uniform_vec4('heightFogColorMult', fog_color.x, fog_color.y, fog_color.z, fog_color.w)
end

function V676._install(S)
   assert(type(S) == 'table', 'SkyRenderer missing')
   assert(rawget(S, '_aoc_v676') == nil, 'already patched')
   for name, pin in pairs(PINS) do
      local ok, why = _matches(rawget(S, name), pin)
      assert(ok, name .. ' is not the pinned stock body: ' .. tostring(why))
   end
   S._aoc_v676 = true
   S._update_height_fog = V676.update_height_fog
end

function V676.install(ctx)
   if _installed or ctx ~= 'client' then return end
   _installed = true
   if radiant.util.get_config('v676_fix', false) ~= true then
      log:always('PATCH v676_fix SKIPPED (default off; v676_fix=true opts in)')
      return
   end
   local ok, err = pcall(function() V676._install(radiant.mods.require(CLASS)) end)
   log:always('PATCH v676_fix %s', ok and 'INSTALLED (a weather transition blends fog2 toward the next sky)'
      or ('SKIPPED err=' .. tostring(err)))
end

return V676
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file fbcc2803
