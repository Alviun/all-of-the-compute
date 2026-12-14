--[[
   V-805 opt-in performance render options (client-local; Alviun 2026-10-24). Two settings in AOC's section of ACE's
   mod settings, both default off, applied at load and again each time settings are applied
   (stonehearth_ace:client_config_changed). In large towns the client frame is CPU-bound by draw submission, so both
   remove draw calls:
   - perf_shadows: sky lights render their shadow map with 2 PSSM splits at split lambda 0.995 instead of stock's 3
     splits at 0.95 (sky_renderer_service.lua:266-267). The camera hovers high above the ground, so a near split
     close to the camera holds almost no casters. Ottoman, paused, save camera: -2.0 ms per frame (2 splits at 0.95
     gave -0.55 ms with the same picture change); shadow edges get a little softer. add_celestial is wrapped because
     sky transitions recreate the lights.
   - perf_no_distance_fog: removed in 0.98.1 (Alviun 2026-11-25). It disabled the pipeline's "Fog" stage and saved
     0.4-0.9 ms only with a still camera; at night with the camera moving it cost 0.6 ms more per frame (nightcam
     cells_fix_20261125_172617/_173257), a player's camera lagged until he switched it off, and the players who had it
     on showed 29 % longer frame peaks. The setting is no longer read and 'max' no longer turns it on: the fog is
     always drawn, also for players whose saved settings still hold it.
   Turning a setting off restores stock (3 splits, Fog stage enabled). Kill switch for the whole module: v805_fix=false.
   perf_preset (a list above them, like the game's graphics presets; Alviun 2026-10-28): 'custom' (default) uses the two
   switches, 'max' turns every option in MAX_ON on and 'stock' turns every option off, whatever the switches say.
   Since 0.94 'max' leaves perf_offscreen_figures (V-858) to its own switch: on Ottoman it gave no frame-time gain at
   the save's camera and raised frames over 50 ms from 1.8 to 9.7 a minute (V-860).
]]

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v805'))

local V805 = {}

local STOCK_SPLITS = 3   -- sky_renderer_service.lua:266 (add_celestial)
local STOCK_LAMBDA = 0.95   -- sky_renderer_service.lua:267
local PERF_SPLITS = 2
local PERF_LAMBDA = 0.995
local FOG_STAGE = 'Fog'

local _installed = false
local _active = false   -- installed and applying (false with the kill switch)
local _applied = { splits = nil, fog = nil }   -- last values written to the engine; nil = never written (stock)
local _delivered = false
-- V-1256 while it owns the fog stages (it draws the fog in a stage of its own): called instead of the stage write,
-- true when it wrote the fog stages for the current wish
V805._fog_owner = nil

local MAX_ON = { perf_shadows = true }
V805.MAX_ON = MAX_ON

-- an option in MAX_ON is on when the preset is 'max', every option is off when it is 'stock', otherwise its own switch
-- decides
local function _option(key)
   local preset = radiant.util.get_global_config('mods.aoc.perf_preset', 'custom')
   if preset == 'max' and MAX_ON[key] then return true end
   if preset == 'stock' then return false end
   return radiant.util.get_global_config('mods.aoc.' .. key, false) == true
end
V805._option = _option

local function _wanted()
   return {
      splits = _option('perf_shadows') and PERF_SPLITS or STOCK_SPLITS,
      fog = true,   -- perf_no_distance_fog removed in 0.98.1 (see the header)
   }
end

-- false while "no distance fog" is on; true when this module is not applying
function V805.fog_wanted()
   if not _active then
      return true
   end
   return _wanted().fog
end

local function _set_splits(sky, splits)
   local lambda = splits == PERF_SPLITS and PERF_LAMBDA or STOCK_LAMBDA
   local n = 0
   for _, c in pairs(sky and sky._celestials or {}) do
      if c.node then
         c.node:set_shadow_map_count(splits)
         c.node:set_shadow_split_lambda(lambda)
         n = n + 1
      end
   end
   return n
end

-- Writes what differs from the engine state this module last set; `force` rewrites a non-stock value (the game view's
-- pipeline may be loaded after an earlier write). A setting that was never turned on is never written, so stock
-- sessions make no engine calls.
function V805.apply(reason, force)
   local want = _wanted()
   local was_splits = _applied.splits or STOCK_SPLITS
   if want.splits ~= was_splits or (force and want.splits ~= STOCK_SPLITS) then
      _set_splits(stonehearth.sky_renderer, want.splits)
      _applied.splits = want.splits
   end
   local was_fog = _applied.fog ~= false
   if want.fog ~= was_fog or (force and not want.fog) then
      -- V301-EXEMPT: a pipeline without the stage keeps rendering stock; the failure is logged once.
      local ok, err = pcall(function()
         local owner = V805._fog_owner
         if not (owner and owner()) then
            _radiant.renderer.set_pipeline_stage_enabled(FOG_STAGE, want.fog)
         end
      end)
      if ok then
         _applied.fog = want.fog
      elseif not V805._fog_err then
         V805._fog_err = true
         log:always('V805 fog stage write failed (%s): %s', tostring(reason), tostring(err))
      end
   end
   local splits, fog = _applied.splits or STOCK_SPLITS, _applied.fog ~= false
   if not _delivered and (splits ~= STOCK_SPLITS or not fog) then
      _delivered = true
      log:always('V805 DELIVERED splits=%d fog_stage=%s reason=%s', splits, tostring(fog), tostring(reason))
   end
end

local function _install()
   local Sky = radiant.mods.require('stonehearth.services.client.sky_renderer.sky_renderer_service')
   assert(type(Sky) == 'table' and type(Sky.add_celestial) == 'function', 'SkyRenderer.add_celestial missing')
   assert(rawget(Sky, '_aoc_v805') == nil, 'already patched')
   assert(type(_radiant.renderer.set_pipeline_stage_enabled) == 'function', 'set_pipeline_stage_enabled missing')
   Sky._aoc_v805 = true
   local inner = Sky.add_celestial
   Sky.add_celestial = function(self, ...)
      local rets = { inner(self, ...) }
      -- stock just set STOCK_SPLITS on the new light; keep every light on the applied count
      if _applied.splits and _applied.splits ~= STOCK_SPLITS then
         _set_splits(self, _applied.splits)
      end
      return unpack(rets)
   end
   radiant.events.listen(radiant, 'stonehearth_ace:client_config_changed', function()
      V805.apply('settings')
   end)
   -- the game view's pipeline replaces the loading screen's, so non-stock values are written again once joined (a
   -- direct-load boot can emit game_joined before this listener exists, hence also the timer from install)
   radiant.events.listen_once(radiant, 'radiant:client:game_joined', function()
      V805.apply('joined', true)
      radiant.set_realtime_timer('aoc v805 reapply', 10000, function()
         V805.apply('joined+10s', true)
      end)
   end)
   radiant.set_realtime_timer('aoc v805 reapply install', 30000, function()
      V805.apply('install+30s', true)
   end)
   _active = true
   V805.apply('load')
end

function V805.install(ctx)
   if _installed or ctx ~= 'client' then
      return
   end
   _installed = true
   if radiant.util.get_config('v805_fix', true) ~= true then
      log:always('PATCH v805_fix SKIPPED (kill switch v805_fix=false)')
      return
   end
   local ok, err = pcall(_install)
   if not ok then
      log:always('PATCH v805_fix SKIPPED err=%s', tostring(err))
      return
   end
   log:always('PATCH v805_fix INSTALLED (opt-in perf_shadows=%s; the distance fog is always drawn)',
      tostring(_applied.splits == PERF_SPLITS))
end

return V805
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file a6d43934
