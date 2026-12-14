--[[
   V-394 (gate v394_census, default OFF): every ConstructionRenderTracker
   creates its OWN camera listener in xray mode and every camera event
   walks mode/entity/wall/camera positions per tracker
   (construction_render_tracker.lua:190-221,242-279). The dossier's
   size gate is open -- no representative tracker population or frame
   wall exists yet, and a theoretical 60-FPS multiplication may not be
   used as a result. This census measures the REAL population:

     trackers_seen      distinct trackers that handled a mode change
     xray_listeners     camera listeners created (xray entries)
     listeners_freed    camera listeners destroyed (mode exits)
     camera_callbacks   _update_camera invocations (the per-event cost)

   Read-only +1 wrappers; stock bodies untouched. The xray/rpg mode
   flips themselves are driven by the U-driver in a live session; in a
   plain boot the normal-mode baseline documents the dormant cost.
]]

local V394 = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v394'))
local _installed = false
local _c = { trackers_seen = 0, mode_changes = 0, xray_listeners = 0,
             listeners_freed = 0, camera_callbacks = 0, err = 0 }
V394.counters = _c

local _seen = setmetatable({}, { __mode = 'k' })
-- G-477 extension: constructor/start counts plus caller-site class so
-- a zero in mode counters can never be misread while the population
-- itself is zero for environment/load reasons.
local _sites = { scaffolding = 0, fixture_fabricator = 0, fabricator = 0,
                 construction_data = 0, other = 0 }
V394.sites = _sites

local function _classify_site()
   local tb = ''
   pcall(function() tb = debug.traceback('', 3) end)
   if tb:find('scaffolding', 1, true) then
      _sites.scaffolding = _sites.scaffolding + 1
   elseif tb:find('fixture_fabricator', 1, true) then
      _sites.fixture_fabricator = _sites.fixture_fabricator + 1
   elseif tb:find('fabricator', 1, true) then
      _sites.fabricator = _sites.fabricator + 1
   elseif tb:find('construction_data', 1, true) then
      _sites.construction_data = _sites.construction_data + 1
   else
      _sites.other = _sites.other + 1
   end
end

local function _install()
   local CRT = radiant.mods.require('stonehearth.services.client.renderer.construction_render_tracker')
   assert(type(CRT) == 'table', 'ConstructionRenderTracker saknas')
   assert(rawget(CRT, '_sperf_v394') == nil, 'already censused')
   local mode_fn = CRT._on_building_visions_mode_changed
   local cam_fn = CRT._update_camera
   assert(type(mode_fn) == 'function' and type(cam_fn) == 'function',
      'trackerkroppar saknas')
   local d = debug.getinfo(mode_fn, 'S')
   assert(d.short_src:find('construction_render_tracker', 1, true),
      'mode-kroppen driftad: ' .. tostring(d.short_src))
   CRT._sperf_v394 = true

   -- G-477: count every construction and every start with caller-site
   -- classification (read-only +1 wrappers; stock bodies untouched).
   local init_fn = rawget(CRT, '__init') or CRT.__init
   if type(init_fn) == 'function' then
      CRT.__init = function(self, ...)
         pcall(function()
            _c.constructed = (_c.constructed or 0) + 1
            _classify_site()
         end)
         return init_fn(self, ...)
      end
   end
   local start_fn = rawget(CRT, 'start')
   if type(start_fn) == 'function' then
      CRT.start = function(self, ...)
         pcall(function() _c.started = (_c.started or 0) + 1 end)
         return start_fn(self, ...)
      end
   end

   CRT._on_building_visions_mode_changed = function(self, ...)
      pcall(function()
         _c.mode_changes = _c.mode_changes + 1
         if not _seen[self] then
            _seen[self] = true
            _c.trackers_seen = _c.trackers_seen + 1
         end
         local had = self._camera_listener ~= nil
         self._sperf_v394_had = had
      end)
      local r = mode_fn(self, ...)
      pcall(function()
         local has = self._camera_listener ~= nil
         if has and not self._sperf_v394_had then
            _c.xray_listeners = _c.xray_listeners + 1
         elseif self._sperf_v394_had and not has then
            _c.listeners_freed = _c.listeners_freed + 1
         end
      end)
      return r
   end

   CRT._update_camera = function(self, ...)
      _c.camera_callbacks = _c.camera_callbacks + 1
      return cam_fn(self, ...)
   end
end

function V394.install(ctx)
   if _installed or ctx ~= 'client' then
      return
   end
   _installed = true
   if radiant.util.get_config('v394_census', false) ~= true then
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v394_census %s%s',
      ok and 'INSTALLED (xray camera-listener census)' or 'SKIPPED',
      ok and '' or (' err=' .. tostring(err)))
   if not ok then
      return
   end
   radiant.set_realtime_interval('v394 census summary', 60000, function()
      log:always('V394COUNTERS SUMMARY trackers=%d mode_changes=%d xray_listeners=%d freed=%d cam_callbacks=%d constructed=%d started=%d sites=s:%d/ff:%d/f:%d/cd:%d/o:%d err=%d',
         _c.trackers_seen, _c.mode_changes, _c.xray_listeners,
         _c.listeners_freed, _c.camera_callbacks,
         _c.constructed or 0, _c.started or 0,
         _sites.scaffolding, _sites.fixture_fabricator, _sites.fabricator,
         _sites.construction_data, _sites.other, _c.err)
   end)
end

return V394
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file af8a544a
