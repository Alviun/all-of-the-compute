--[[
   World server work, batch 1 of 2026-11-25 (Codex G-1348). Two fixes, each with its own kill switch, INSTALLED/SKIPPED
   row, MPGate.latched_for first and one bounded receipt (never in a cell). Offline: tools/tests/v1331_world.test.lua
   runs both against the real bodies.
   V-1331 (v1331_fix) TeleportationComponent:update_enabled (teleportation_component.lua 39-56; ACE leaves it alone):
     the midnight alarm keeps its handle until the cooldown has passed, then ends exactly that alarm and recomputes
     enabled and on_cooldown through update_enabled. Stock dropped the handle at the first midnight while the calendar
     re-queued the alarm every day: one more daily alarm per use for the rest of the session, still firing after the
     component's destroy, and on_cooldown stayed true until the next update. The pinned destroy body (32-37) ends the
     kept handle.
   V-1332 (v1332_fix) HydrologyService:_process_water_queue (hydrology_service.lua 329-333): when the channel manager's
     forward and reverse link indexes are both empty at the pulse, the level sort and the per-body link search are
     skipped (with no link they transfer nothing). Every method on that path must still be the pinned one, every body
     must hold its water component with a readable level; anything else runs stock.
     Addendum CR-921 (Codex G-1467 #1; control bit mods.aoc.v1332_sparse=false): when some links exist (a save where
     only a few bodies are linked: West Reed, 2 of 18), the pulse runs stock's three steps with _process_links
     (hydrology_service.lua 335-383) replicated, and a body is skipped when, at its own turn, neither index has its
     key: stock would build two empty lists, move no water and call fill_links and remove_empty_waterfalls with empty
     lists (no-ops in the game's and ACE's bodies). The indexes are read per body, not at the pulse start, so a link
     made during the pulse is seen.
]]
local MPGate = require 'lib.mp_gate'
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1331'))

local V = {}
local _installed = false
local _c = { tp_updates = 0, tp_alarms = 0, tp_kept = 0, tp_ended = 0, tp_stale = 0,
             water_pulses = 0, water_skipped = 0, bodies_skipped = 0, water_linked = 0, water_other = 0,
             sparse_pulses = 0, sparse_bodies_skipped = 0, sparse_bodies_run = 0,
             delivered_v1331 = 0, delivered_v1332 = 0 }
V.counters = _c
V._cell_active = false
V.on = {}
V.orig = {}
V.sparse = false

local function _receipt(key, msg)
   if V._cell_active or _c['delivered_' .. key] ~= 0 then return end
   _c['delivered_' .. key] = 1
   pcall(function() log:always('%s DELIVERED #1 %s', key:upper(), msg) end)
end
local function _pin(fn, file, first, last)
   local info = type(fn) == 'function' and debug.getinfo(fn, 'S') or nil
   if not info then return false, 'not a function' end
   local src = tostring(info.short_src or ''):lower():gsub('\\', '/')
   if not src:find(file, 1, true) or info.linedefined ~= first or info.lastlinedefined ~= last then
      return false, src .. ':' .. tostring(info.linedefined) .. '-' .. tostring(info.lastlinedefined)
   end
   return true
end

-- V-1331: the kept alarm at midnight. A fire for an alarm that is no longer the component's handle ends that alarm.
-- Before the cooldown has passed nothing changes: enabled is already false (stock rewrote the same value).
local function _midnight(self, alarm)
   if self._reenable_alarm ~= alarm then
      _c.tp_stale = _c.tp_stale + 1
      alarm:destroy()
      return
   end
   if not self:_is_past_cooldown() then
      _c.tp_kept = _c.tp_kept + 1
      return
   end
   alarm:destroy()
   self._reenable_alarm = nil
   _c.tp_ended = _c.tp_ended + 1
   _receipt('v1331', 'a teleport cooldown alarm ended at the midnight its cooldown passed instead of re-queuing daily')
   self:update_enabled()
end

-- V-1331: teleportation_component.lua 39-56, the alarm handle kept until the cooldown has passed
local function R1331(self)
   self._sv.enabled = self:_should_be_enabled()
   local is_past_cooldown = self:_is_past_cooldown()
   self._sv.on_cooldown = not is_past_cooldown
   self.__saved_variables:mark_changed()
   
   if self._sv.enabled then
      return
   end

   if not is_past_cooldown and not self._reenable_alarm then
      -- V-1331: the handle is kept until the cooldown has passed, then exactly this alarm ends (stock dropped the
      -- handle at the first midnight while the calendar re-queued the alarm every day)
      local alarm
      alarm = stonehearth.calendar:set_alarm('0:00', function()
            _midnight(self, alarm)
         end)
      self._reenable_alarm = alarm
      _c.tp_alarms = _c.tp_alarms + 1
   end
end

-- V-1332: the pinned functions on the pulse's path, captured at install; a pulse skips only while they are the live ones
local K = {}

-- every body as stock's sort reads it: the water component present (the sort's add_component would create a missing
-- one), the pinned level getter, a level that is a number and not NaN, a numeric id (the tie-break compares ids)
local function _bodies_ready(bodies)
   local n = 0
   for id, entity in pairs(bodies) do
      if type(id) ~= 'number' then return nil end
      local wc = entity:get_component('stonehearth:water')
      if not wc or wc.get_water_level ~= K.level then return nil end
      local s = wc._sv
      local y, h = wc._location_y, s and s.height
      if type(y) ~= 'number' or type(h) ~= 'number' then return nil end
      local level = y + h
      if level ~= level then return nil end
      n = n + 1
   end
   return n
end

-- the number of bodies a pulse may skip, or nil and why it runs stock
local function _skip1332(self)
   local sv = self._sv
   local cm = sv._channel_manager
   if self._get_water_bodies_descending ~= K.desc or self._process_links ~= K.links or self._transfer_water ~= K.transfer
      or self._get_links_to ~= K.links_to or self._get_links_from ~= K.links_from
      or self._get_total_link_volume ~= K.volume or self._get_total_link_capacity ~= K.capacity
      or cm.each_link_from ~= K.each_from or cm.each_link_to ~= K.each_to or cm._get_link_key ~= K.link_key
      or cm.fill_links ~= K.fill or cm.remove_empty_waterfalls ~= K.prune then
      return nil, 'other'
   end
   local fwd, rev = cm._sv._links, cm._reverse_links
   if type(fwd) ~= 'table' or type(rev) ~= 'table' or getmetatable(fwd) ~= nil or getmetatable(rev) ~= nil then
      return nil, 'other'
   end
   if next(fwd) ~= nil or next(rev) ~= nil then return nil, 'linked' end
   local bodies = sv._water_bodies
   if type(bodies) ~= 'table' or getmetatable(bodies) ~= nil then return nil, 'other' end
   local n = _bodies_ready(bodies)
   if not n then return nil, 'other' end
   return n
end

-- V-1332 addendum: hydrology_service.lua 335-383 with one difference, a body without a link key in either index at its
-- turn is skipped (stock builds two empty lists and moves nothing for it)
local function _process_links_sparse(self, water_bodies)
   local channel_manager = self._sv._channel_manager
   local water_to_add = {}

   for _, entity in ipairs(water_bodies) do
      local key = channel_manager:_get_link_key(entity)
      local fwd, rev = channel_manager._sv._links, channel_manager._reverse_links
      if fwd[key] == nil and rev[key] == nil then
         _c.sparse_bodies_skipped = _c.sparse_bodies_skipped + 1
      else
         _c.sparse_bodies_run = _c.sparse_bodies_run + 1
         local inbound_links = self:_get_links_to(entity)
         local outbound_links = self:_get_links_from(entity)
         local inbound_volume = self:_get_total_link_volume(inbound_links)
         local outbound_volume = self:_get_total_link_capacity(outbound_links)
         local water_component = entity:get_component('stonehearth:water')
         local outbound_utilization = 1.0 -- fraction of the outgoing capacity to utilize
         local net_volume = inbound_volume - outbound_volume

         if net_volume < 0 then
            local outbound_residual = water_component:remove_water(-net_volume, true)
            if outbound_volume > 0 then
               outbound_utilization = (outbound_volume - outbound_residual) / outbound_volume
            else
               outbound_utilization = 0
            end
         elseif net_volume > 0 then
            local add_location = channel_manager:get_add_location(entity, inbound_links)
            local entity_id = entity:get_id()

            water_to_add[entity_id] = {
               volume = net_volume,
               add_location = add_location
            }
         end

         if outbound_utilization > 0 then
            channel_manager:fill_links(outbound_links, outbound_utilization)
         end

         channel_manager:remove_empty_waterfalls(outbound_links)

         for _, link in pairs(inbound_links) do
            channel_manager:clear_link_volume(link)
         end
      end
   end

   return water_to_add
end
V._process_links_sparse = _process_links_sparse

local function W1332(orig)
   return function(self, ...)
      if MPGate.latched_for('v1332_fix') then return orig(self, ...) end
      _c.water_pulses = _c.water_pulses + 1
      local ok, n, why = pcall(_skip1332, self)
      if ok and n then
         -- no link: stock's sort and search find nothing to move and transfer nothing
         _c.water_skipped = _c.water_skipped + 1
         _c.bodies_skipped = _c.bodies_skipped + n
         if n > 0 then _receipt('v1332', 'a hydrology pulse with no channel links skipped the level sort and link search') end
         return
      end
      if ok and why == 'linked' then
         _c.water_linked = _c.water_linked + 1
         if V.sparse then
            -- hydrology_service.lua 329-333 with the sparse link step
            _c.sparse_pulses = _c.sparse_pulses + 1
            local water_bodies = self:_get_water_bodies_descending()
            local water_to_add = _process_links_sparse(self, water_bodies)
            self:_transfer_water(water_bodies, water_to_add)
            return
         end
      else
         _c.water_other = _c.water_other + 1
      end
      return orig(self, ...)
   end
end

local TC_PATH = 'stonehearth.components.teleportation.teleportation_component'
local HS_PATH = 'stonehearth.services.server.hydrology.hydrology_service'
local CM_PATH = 'stonehearth.services.server.hydrology.channel_manager'
local WC_PATH = 'stonehearth.components.water.water_component'
local TCF, HSF, CMF = 'teleportation/teleportation_component.lua', 'hydrology/hydrology_service.lua', 'hydrology/channel_manager.lua'
V.PINS = {
   v1331 = { TC_PATH, 'update_enabled', TCF, 39, 56 },
   v1331_destroy = { TC_PATH, 'destroy', TCF, 32, 37 },
   v1332 = { HS_PATH, '_process_water_queue', HSF, 329, 333 },
}
-- V-1332's path: key, class, method, accepted bodies (file, first, last)
V.PATH1332 = {
   { 'desc', HS_PATH, '_get_water_bodies_descending', { { HSF, 1042, 1065 } } },
   { 'links', HS_PATH, '_process_links', { { HSF, 335, 383 } } },
   { 'links_to', HS_PATH, '_get_links_to', { { HSF, 385, 393 } } },
   { 'links_from', HS_PATH, '_get_links_from', { { HSF, 395, 403 } } },
   { 'volume', HS_PATH, '_get_total_link_volume', { { HSF, 405, 415 } } },
   { 'capacity', HS_PATH, '_get_total_link_capacity', { { HSF, 417, 427 } } },
   { 'transfer', HS_PATH, '_transfer_water', { { HSF, 429, 487 } } },
   { 'each_from', CM_PATH, 'each_link_from', { { CMF, 760, 776 } } },
   { 'each_to', CM_PATH, 'each_link_to', { { CMF, 780, 796 } } },
   { 'link_key', CM_PATH, '_get_link_key', { { CMF, 664, 670 } } },
   { 'fill', CM_PATH, 'fill_links', { { CMF, 197, 211 }, { 'monkey_patches/ace_channel_manager.lua', 43, 63 } } },
   { 'prune', CM_PATH, 'remove_empty_waterfalls', { { CMF, 213, 221 } } },
   { 'level', WC_PATH, 'get_water_level', { { 'water/water_component.lua', 1066, 1069 } } },
}
local TEXT = {
   v1331_fix = 'a teleport cooldown alarm keeps its handle until the cooldown has passed, then ends and updates the cooldown flag',
   v1332_fix = 'a hydrology pulse with no channel links skips the level sort and link search; same water',
}

-- unclasslib keeps a class()'s own destroy as __user_destroy
local function _destroy_name(C)
   return type(rawget(C, '__user_destroy')) == 'function' and '__user_destroy' or 'destroy'
end

local function _pinned(C, name, file, first, last)
   local f = rawget(C, name)
   local ok, got = _pin(f, file, first, last)
   assert(ok, name .. ' is not the pinned body ' .. file .. ':' .. first .. '-' .. last .. ' (read ' .. tostring(got) .. ')')
   return f
end

local function _install1331()
   local C = radiant.mods.require(TC_PATH)
   assert(type(C) == 'table', 'TeleportationComponent missing')
   local P, D = V.PINS.v1331, V.PINS.v1331_destroy
   local f = _pinned(C, P[2], P[3], P[4], P[5])
   _pinned(C, _destroy_name(C), D[3], D[4], D[5])
   V.orig.v1331 = f
   C.update_enabled = function(self, ...)
      if MPGate.latched_for('v1331_fix') then return f(self, ...) end
      _c.tp_updates = _c.tp_updates + 1
      return R1331(self, ...)
   end
end

local function _install1332()
   local classes = {}
   local function class(path)
      if not classes[path] then
         classes[path] = radiant.mods.require(path)
         assert(type(classes[path]) == 'table', path .. ' missing')
      end
      return classes[path]
   end
   local P = V.PINS.v1332
   local HS = class(P[1])
   local f = _pinned(HS, P[2], P[3], P[4], P[5])
   local got = {}
   for _, e in ipairs(V.PATH1332) do
      local fn, why = rawget(class(e[2]), e[3]), nil
      for _, b in ipairs(e[4]) do
         local ok, w = _pin(fn, b[1], b[2], b[3])
         if ok then got[e[1]] = fn; break end
         why = w
      end
      assert(got[e[1]], e[3] .. ' is not a pinned body (read ' .. tostring(why) .. ')')
   end
   for k, fn in pairs(got) do K[k] = fn end
   V.orig.v1332 = f
   HS._process_water_queue = W1332(f)
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   local keys = { 'v1331_fix', 'v1332_fix' }
   if radiant.util.get_config('patches_enabled', true) == false then
      for _, k in ipairs(keys) do log:always('PATCH %s SKIPPED (patches disabled -- baseline mode)', k) end
      return
   end
   local INSTALL = { v1331_fix = _install1331, v1332_fix = _install1332 }
   for _, k in ipairs(keys) do
      if radiant.util.get_config(k, true) == false then
         log:always('PATCH %s SKIPPED (kill switch mods.aoc.%s=false)', k, k)
      else
         local ok, err = pcall(INSTALL[k])
         if ok then
            V.on[k] = true
            log:always('PATCH %s INSTALLED (%s)', k, TEXT[k])
         else
            log:always('PATCH %s SKIPPED err=%s', k, tostring(err))
         end
      end
   end
   -- V-1332 addendum (CR-921): the sparse link step, a diagnosis bit under v1332_fix
   V.sparse = V.on.v1332_fix == true and radiant.util.get_config('v1332_sparse', true) ~= false
   if V.on.v1332_fix then
      log:always('PATCH v1332_sparse %s', V.sparse and 'INSTALLED (with some links, a body without a link at its turn is skipped)'
         or 'SKIPPED (control bit mods.aoc.v1332_sparse=false: a linked pulse runs stock)')
   end
   pcall(function() require('lib.perf_counters').register('v1331', _c) end)
end

function V.state()
   local o = {}
   for k, v in pairs(_c) do o[k] = v end
   for _, k in ipairs({ 'v1331_fix', 'v1332_fix' }) do o['on_' .. k] = V.on[k] and 1 or 0 end
   return o
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file b837b3e2
