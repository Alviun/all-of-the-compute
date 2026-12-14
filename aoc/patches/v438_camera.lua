--[[
   V-438 camera-update skip, v2 (gate v438_fix, default ON since 0.95.0, kill switch v438_fix=false; G-580's
   corrected form). CLIENT service, installed at the NORMAL
   required_loaded point: the LIVE BuildingVision singleton already
   exists, and its two exact handle fields
   (_vision_mode_listener / _camera_listener) are the adoption seam --
   no pre-init, no event-table enumeration.

   Adoption is NEW-BEFORE-OLD and non-atomic-safe (G-580, CR-76): both
   dispatcher handles are registered BEFORE anything is changed -- a
   failed second registration takes the first back and leaves class,
   sentinel and handles untouched -- then the class methods, the sentinel
   and the published handles change together with nothing that can throw; each old handle
   destroy is then ledgered individually -- a destroy that throws
   keeps its record for retry at the next camera/vision delivery and
   is loud, so a half-adopted state can never silently drop a
   listener. The dispatchers do a fresh method lookup per delivery, so
   later wrapper composition is automatic.

   The fix itself:
     - dirty/failed live ON the service instance (exact service
       generation; a fresh client VM starts clean);
     - normal/RPG camera update sets instance-dirty and returns with
       no native get_position/floor_point3/camera_pos mutation;
     - the mandatory dirty->x-ray catch-up runs the captured stock
       camera body once while _mode is still normal/RPG; if IT throws
       the error RETHROWS verbatim (never a stock_vis continue on a
       stale camera_pos);
     - active x-ray runs the full stock path;
     - any later fault latches the instance failed and every camera
       event goes stock.
]]

local V438 = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v438'))
local _installed = false

local _c = { dirty_skips = 0, catchups = 0, xray_stock = 0,
             latched = 0, adopted = 0, old_destroy_retries = 0, err = 0 }
V438.counters = _c

function V438.install(ctx)
   if _installed or ctx ~= 'client' then
      return
   end
   _installed = true
   if radiant.util.get_config('v438_fix', true) == false then
      log:always('PATCH v438_fix SKIPPED (kill switch mods.aoc.v438_fix=false)')
      return
   end
   local ok, err = pcall(function()
      local svc = stonehearth.building_vision
      assert(svc ~= nil, 'building_vision-singletonen saknas')
      assert(rawget(svc, '_sperf_v438') == nil, 'already adopted')
      local BVS = require 'stonehearth.services.client.building_vision.building_vision_service'
      for name, span in pairs({
         _on_vision_changed = { 567, 584 },
         _on_camera_move = { 586, 613 },
      }) do
         local fn = BVS[name]
         assert(type(fn) == 'function', name .. ' saknas')
         local d = debug.getinfo(fn, 'S')
         assert(tostring(d.short_src):find('building_vision_service', 1, true)
            and d.linedefined == span[1] and d.lastlinedefined == span[2],
            name .. ' drifted: ' .. tostring(d.linedefined))
      end
      local old_vis_l = svc._vision_mode_listener
      local old_cam_l = svc._camera_listener
      assert(old_vis_l ~= nil and old_cam_l ~= nil,
         'singletonens handlefalt saknas')

      local stock_cam = BVS._on_camera_move
      local stock_vis = BVS._on_vision_changed

      -- Both dispatchers first (they look the methods up per delivery). A failed second registration takes the first
      -- back; nothing below has run, so class, sentinel and handles are untouched and stock stays (CR-76).
      local new_vis, new_cam
      local okv, ev = pcall(function()
         new_vis = radiant.events.listen(radiant, 'stonehearth:building_vision_mode_changed', function(new_mode)
            V438._retry_old_destroys(svc)
            return svc:_on_vision_changed(new_mode)
         end)
      end)
      assert(okv and new_vis ~= nil, 'vision listener could not be registered: ' .. tostring(ev))
      local okc, ec = pcall(function()
         new_cam = radiant.events.listen(stonehearth.camera, 'stonehearth:camera:update', function()
            V438._retry_old_destroys(svc)
            return svc:_on_camera_move()
         end)
      end)
      if not (okc and new_cam ~= nil) then
         local okd = pcall(function() new_vis:destroy() end)
         if not okd then log:always('PATCH v438_fix ROLLBACK the new vision listener did not release; it delegates to the stock method') end
         error('camera listener could not be registered: ' .. tostring(ec), 0)
      end

      svc._sperf_v438 = true
      -- Instance-generation state (G-580): flags die with the service.
      svc._sperf_v438_dirty = false
      svc._sperf_v438_failed = false

      BVS._on_camera_move = function(self)
         if self._sperf_v438_failed then
            return stock_cam(self)
         end
         if self._mode ~= 'xray' then
            self._sperf_v438_dirty = true
            _c.dirty_skips = _c.dirty_skips + 1
            -- One bounded receipt per VM at the first real delivery.
            if _c.dirty_skips == 1 then
               log:always('V438 DELIVERED #1 camera update skipped outside x-ray (dirty latched for catch-up)')
            end
            return
         end
         _c.xray_stock = _c.xray_stock + 1
         return stock_cam(self)
      end

      BVS._on_vision_changed = function(self, new_mode)
         if self._sperf_v438_failed then
            return stock_vis(self, new_mode)
         end
         if new_mode == 'xray' and self._sperf_v438_dirty then
            self._sperf_v438_dirty = false
            _c.catchups = _c.catchups + 1
            local okc, cerr = pcall(stock_cam, self)
            if not okc then
               -- G-580: never continue stock_vis on a stale
               -- camera_pos -- latch and rethrow verbatim.
               self._sperf_v438_failed = true
               _c.latched = _c.latched + 1
               error(cerr, 0)
            end
         end
         return stock_vis(self, new_mode)
      end

      -- NEW-BEFORE-OLD adoption on the live singleton: the new handles were registered before any change above.
      svc._vision_mode_listener = new_vis
      svc._camera_listener = new_cam
      _c.adopted = _c.adopted + 1

      -- Each old destroy is ledgered individually; a throw keeps the
      -- record for retry -- loud, never a silent drop.
      svc._sperf_v438_old = {}
      local function try_destroy(tag, handle)
         local okd = pcall(function() handle:destroy() end)
         if not okd then
            svc._sperf_v438_old[tag] = handle
            log:always('PATCH v438_fix OLD-DESTROY %s failed -- ledgered for retry', tag)
         end
      end
      try_destroy('vis', old_vis_l)
      try_destroy('cam', old_cam_l)

      log:always('PATCH v438_fix INSTALLED (v2: late adoption on the live singleton; new-before-old; instance-generation dirty skip)')
   end)
   if not ok then
      log:always('PATCH v438_fix SKIPPED err=' .. tostring(err))
   end
end

function V438._retry_old_destroys(svc)
   local ledger = svc._sperf_v438_old
   if ledger == nil then return end
   for tag, handle in pairs(ledger) do
      local okd = pcall(function() handle:destroy() end)
      if okd then
         ledger[tag] = nil
      else
         _c.old_destroy_retries = _c.old_destroy_retries + 1
      end
   end
   if next(ledger) == nil then
      svc._sperf_v438_old = nil
   end
end

return V438
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 8c4979b7
