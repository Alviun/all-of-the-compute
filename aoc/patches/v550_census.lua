--[[
   Optional unlock census, disabled by default.

   It measures one-shot timer marks, restock-cache invalidation, dead resource
   listeners, and room-query activity without changing their behavior.
]]

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v550census'))

local V550Census = {}

local _installed = false
local _c = {
   k49_fires = 0,
   k49_oneshot = 0,
   k76_live = 0,
   k76_peak = 0,
   k76_total = 0,
   k43_add_room = 0,
   -- Restock rating-cache staleness shadow.
   k12_hits = 0,          -- cache hits that reuse a score
   k12_stale_owner = 0,   -- hits after owner state changed
   k12_stale_bucket = 0,  -- hits after the count bucket changed
}

local function _k49()
   local TimerController = require 'radiant.controllers.timer_controller'
   assert(type(TimerController) == 'table', 'TimerController is missing')
   assert(type(TimerController.fire) == 'function', 'fire is missing')
   assert(rawget(TimerController, '_sperf_k49') == nil, 'already probed')
   TimerController._sperf_k49 = true
   local old_fire = TimerController.fire
   TimerController.fire = function(self, ...)
      _c.k49_fires = _c.k49_fires + 1
      if self._sv and not self._sv._repeating then
         _c.k49_oneshot = _c.k49_oneshot + 1
      end
      return old_fire(self, ...)
   end
end

local function _k76()
   local RN = require 'stonehearth.components.resource_node.resource_node_component'
   assert(type(RN) == 'table', 'ResourceNode is missing')
   assert(type(RN.activate) == 'function', 'activate is missing')
   assert(rawget(RN, '_sperf_k76') == nil, 'already probed')
   RN._sperf_k76 = true
   local old_activate = RN.activate
   RN.activate = function(self, ...)
      _c.k76_live = _c.k76_live + 1
      _c.k76_total = _c.k76_total + 1
      if _c.k76_live > _c.k76_peak then
         _c.k76_peak = _c.k76_live
      end
      return old_activate(self, ...)
   end
   -- Support both public and unclasslib-mapped destroy names.
   local dname = 'destroy'
   if type(rawget(RN, 'destroy')) ~= 'function'
         and type(RN.__user_destroy) == 'function' then
      dname = '__user_destroy'
   end
   local old_destroy = RN[dname]
   assert(type(old_destroy) == 'function', 'destroy and __user_destroy are both missing')
   RN[dname] = function(self, ...)
      _c.k76_live = math.max(0, _c.k76_live - 1)
      return old_destroy(self, ...)
   end
end

local function _k43()
   local BS = require 'stonehearth.services.server.building.building_service'
   assert(type(BS) == 'table', 'BuildingService is missing')
   assert(type(BS.add_room_command) == 'function', 'add_room_command is missing')
   assert(rawget(BS, '_sperf_k43') == nil, 'already probed')
   BS._sperf_k43 = true
   local old_add = BS.add_room_command
   BS.add_room_command = function(self, ...)
      _c.k43_add_room = _c.k43_add_room + 1
      return old_add(self, ...)
   end
end

-- Count reused restock-rating entries that differ from a fresh score.
-- Detect owner or count-bucket drift after a rating is cached. This census
-- never changes the result. URI and bucket reads are gated because they cost
-- roughly as much as rating itself.
-- The rating cache now evicts on bucket drift in bugfixes.lua. This census
-- remains outside that wrapper and records detections rather than stale scores.
-- The outer census updates metadata only on misses, so detections can outlive
-- an inner cache eviction. Compare against the cache's own eviction counter.
local function _k12()
   local RD = radiant.mods.require('stonehearth.services.server.inventory.restock_director')
   assert(type(RD) == 'table', 'RestockDirector is missing')
   assert(type(RD._rate_item) == 'function', '_rate_item is missing')
   assert(rawget(RD, '_sperf_k12') == nil, 'already probed')
   RD._sperf_k12 = true

   local function _bucket_of(self, item)
      -- Mirror :1034-1051 and its configured count thresholds.
      -- MIN_COUNT_FOR_PLENTIFUL_ITEMS threshold.
      local tracker = rawget(self, '_restocked_item_tracker')
      if not tracker then
         return -1
      end
      local uri
      local ef = item:get_component('stonehearth:entity_forms')
      if ef then
         uri = item:get_uri()
      else
         local ic = item:get_component('stonehearth:iconic_form')
         if ic then
            uri = ic:get_root_entity():get_uri()
         else
            uri = item:get_uri()
         end
      end
      local td = tracker:get_tracking_data()
      local count = (td:contains(uri) and rawget(td:get(uri), 'count')) or 0
      if count <= 10 then
         return 0
      elseif count < 20 then
         return 1
      end
      return 2
   end

   local old_rate = RD._rate_item
   RD._rate_item = function(self, item, include_tracking_rating, is_first_time)
      local ok, res = pcall(function()
         local cache = rawget(self, '_item_rating_cache')
         if cache == nil then
            return nil
         end
         local id = item:get_id()
         if rawget(cache, id) == nil then
            return { store = true, id = id }
         end
         -- Mirror the cache wrapper's flag eviction. A changed
         -- include_tracking value is not a real cache hit.
         local flags = rawget(self, '_sperf_rating_flags')
         local want = include_tracking_rating and true or false
         if flags and flags[id] ~= want then
            return { store = true, id = id }
         end
         -- Compare live state with metadata from the would-be hit.
         local meta = rawget(self, '_sperf_k12_meta')
         if meta and meta.ref == cache and meta[id] then
            _c.k12_hits = _c.k12_hits + 1
            local owner_bit = item:get_player_id() ~= rawget(self, '_player_id')
            if meta[id].owner ~= owner_bit then
               _c.k12_stale_owner = _c.k12_stale_owner + 1
            end
            if include_tracking_rating and meta[id].bucket ~= _bucket_of(self, item) then
               _c.k12_stale_bucket = _c.k12_stale_bucket + 1
            end
         end
         return nil
      end)
      local plan = ok and res or nil
      local score = old_rate(self, item, include_tracking_rating, is_first_time)
      if plan and plan.store then
         pcall(function()
            local cache = rawget(self, '_item_rating_cache')
            local meta = rawget(self, '_sperf_k12_meta')
            if not meta or meta.ref ~= cache then
               meta = { ref = cache }
               rawset(self, '_sperf_k12_meta', meta)
            end
            meta[plan.id] = {
               owner = item:get_player_id() ~= rawget(self, '_player_id'),
               bucket = include_tracking_rating and _bucket_of(self, item) or -1,
            }
         end)
      end
      return score
   end
end

function V550Census.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   -- Never tail-call across get_config.
   local enabled = radiant.util.get_config('v550_census', false)
   if enabled ~= true then
      return
   end

   local any = false
   for name, fn in pairs({ k49_timer_census = _k49, k76_resourcenode_census = _k76, k43_roomfuse_census = _k43, k12_stale_shadow = _k12 }) do
      local ok, err = pcall(fn)
      log:always('PATCH %s %s%s', name, ok and 'INSTALLED' or 'SKIPPED',
         ok and '' or (' err=' .. tostring(err)))
      any = any or ok
   end
   if not any then
      return
   end

   local ticks = 0
   local done = false
   local interval = nil
   interval = radiant.set_realtime_interval('sperf v550census summary', 5000, function()
      if done then
         return
      end
      ticks = ticks + 1
      local sp = rawget(_G, 'aoc')
      local finished = sp and sp.benchmark_done == true
      if finished or ticks % 12 == 0 then
         log:always('V550CENSUS %s k49_fires=%d k49_oneshot=%d k76_live=%d k76_peak=%d k76_total=%d k43_add_room=%d k12_hits=%d k12_stale_owner=%d k12_stale_bucket=%d',
            finished and 'FINAL' or 'SUMMARY',
            _c.k49_fires, _c.k49_oneshot, _c.k76_live, _c.k76_peak, _c.k76_total, _c.k43_add_room,
            _c.k12_hits, _c.k12_stale_owner, _c.k12_stale_bucket)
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

return V550Census
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 847b3890
