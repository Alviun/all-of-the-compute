--[[
   V-662 (gate v662_fix, default on, Alviun 2026-11-03 after the before/after pictures; kill switch
   mods.aoc.v662_fix=false; client only, no save data).
   The snow sky (stonehearth data/weather/snow/snow_sky_settings.json) and ACE's chilly rain sky
   (data/weather/rain_chilly/rain_chilly_sky_settings.json) give the sun's fifth light colour the time label
   sunset_start, before midday, and a second sunset_start later. SkyRenderer:_find_value (sky_renderer_service.lua:596-619)
   walks the points in order, so the afternoon keeps the day colour and drops to the evening colour in one step at
   20:00 (the pictures: flat until about 19:30, then a jump). The ambient and depth rows of the same files, and the stock
   sunny sky, use sunrise_end at that point.
   Fix (load_sky_settings_json :226-251 pinned): for exactly these two skies, when the sun's light colours have the known
   eleven labels and its fifth and sixth colours are equal, a copy is parsed whose fifth label is sunrise_end; every
   colour and every other row stays as authored, the cached JSON is not changed, and any other sky, shape or the live
   file-watcher mode runs the original. The separate 22:00/midnight step is not touched.
]]

local V662 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v662'))
local _installed = false
local _c = { fixed = 0, shape = 0, other = 0 }
V662.counters = _c
V662.PIN = { 'services/client/sky_renderer/sky_renderer_service.lua', 226, 251 }
V662.TARGETS = { ['stonehearth:sky_settings:snow'] = true, ['stonehearth_ace:sky_settings:rain:chilly'] = true }
V662.LABELS = { 'midnight', 'sunrise_start', 'sunrise_peak_start', 'sunrise_peak_end', 'sunset_start', 'midday',
   'sunset_start', 'sunset_peak_start', 'sunset_peak_end', 'sunset_end', 'midnight' }

local function _same(a, b)
   if type(a) ~= 'table' or type(b) ~= 'table' or #a ~= #b then return false end
   for i = 1, #a do if a[i] ~= b[i] then return false end end
   return true
end

local function _copy(t)
   local c = {}
   for k, v in pairs(t) do c[k] = v end
   return c
end

-- the corrected copy, or nil when the payload is not the known shape
function V662.fixed_copy(raw)
   local bodies = type(raw) == 'table' and raw.celestials
   local sun = type(bodies) == 'table' and bodies[1]
   local lc = type(sun) == 'table' and sun.light_colors
   if type(lc) ~= 'table' or #lc ~= #V662.LABELS then return nil end
   for i, label in ipairs(V662.LABELS) do
      if type(lc[i]) ~= 'table' or lc[i].time ~= label then return nil end
   end
   if not _same(lc[5].value, lc[6].value) then return nil end
   local out = _copy(raw)
   out.celestials = _copy(bodies)
   local body = _copy(sun)
   out.celestials[1] = body
   body.light_colors = _copy(lc)
   local p = _copy(lc[5])
   p.time = 'sunrise_end'
   body.light_colors[5] = p
   return out
end

function V662.wrap(old, live_watch)
   return function(self, json_path, ...)
      if V662.TARGETS[json_path] and not live_watch then
         local fixed = V662.fixed_copy(radiant.resources.load_json(json_path, true, true))
         if fixed then
            _c.fixed = _c.fixed + 1
            return self:parse_sky_settings(fixed)
         end
         _c.shape = _c.shape + 1
      else
         _c.other = _c.other + 1
      end
      return old(self, json_path, ...)
   end
end

function V662.install(ctx)
   if _installed or ctx ~= 'client' then return end
   _installed = true
   if radiant.util.get_config('v662_fix', true) == false then
      log:always('PATCH v662_fix SKIPPED (kill switch mods.aoc.v662_fix=false)')
      return
   end
   local ok, err = pcall(function()
      local SR = radiant.mods.require('stonehearth.services.client.sky_renderer.sky_renderer_service')
      assert(type(SR) == 'table' and type(SR.load_sky_settings_json) == 'function' and type(SR.parse_sky_settings) == 'function',
         'SkyRenderer missing')
      assert(rawget(SR, '_aoc_v662') == nil, 'already patched')
      local d = debug.getinfo(SR.load_sky_settings_json, 'S')
      local src = tostring(d.source):gsub('\\', '/')
      assert(src:find(V662.PIN[1], 1, true) and d.linedefined == V662.PIN[2] and d.lastlinedefined == V662.PIN[3],
         'load_sky_settings_json is not the stock body: ' .. src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
      SR._aoc_v662 = true
      SR.load_sky_settings_json = V662.wrap(SR.load_sky_settings_json,
         radiant.util.get_global_config('enable_renderer_file_watcher', false) and true or false)
   end)
   if not ok then
      log:always('PATCH v662_fix SKIPPED err=%s', tostring(err))
      return
   end
   log:always('PATCH v662_fix INSTALLED (the snow and chilly rain skies dim through the afternoon instead of jumping at 20:00)')
end

return V662
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 6d8c1937
