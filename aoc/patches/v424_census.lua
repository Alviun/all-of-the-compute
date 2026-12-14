--[[
   V-424 census (gate mods.aoc.v424_census, default OFF; harness only, read-only).
   ACE's FoodAvailableObserver:_wakeup (ace_food_available_observer.lua:52-102)
   fires every 60 000 + rng[0, 20 000] real ms while a hungry entity still has
   no food and starts two native reachable-entity finders (ground + public
   non-stockpile storage); _set_failure (:36-50) shows the notification once
   both are exhausted. The finding asks for wakeups, finder starts and wall
   before anything else; this wrapper counts exactly that around the unchanged
   bodies on the LIVE observer class (ACE mixin applied), plus distinct
   entities and failure kinds. Nothing is changed.
]]

local V424 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v424census'))
local _installed = false
local _c = { wakeups = 0, finder_starts = 0, wall_us = 0, max_us = 0, failures_ground = 0, failures_storage = 0,
             entities = 0, err = 0 }
V424.counters = _c
local _seen = setmetatable({}, { __mode = 'k' })

local function _now_us()
   local host = rawget(_G, '_host')
   if host and type(host.get_realtime_us) == 'function' then return host:get_realtime_us() end
   return radiant.get_realtime() * 1000000
end

local function _install()
   local O = radiant.mods.require('stonehearth.ai.observers.food_available_observer')
   assert(type(O) == 'table' and type(O._wakeup) == 'function' and type(O._set_failure) == 'function', 'FoodAvailableObserver bodies missing')
   assert(rawget(O, '_aoc_v424') == nil, 'already censused')
   local dw = debug.getinfo(O._wakeup, 'S')
   assert(dw.short_src:find('ace_food_available_observer', 1, true) and dw.linedefined == 52 and dw.lastlinedefined == 102,
      '_wakeup drifted: ' .. tostring(dw.short_src) .. ':' .. tostring(dw.linedefined) .. '-' .. tostring(dw.lastlinedefined))
   local df = debug.getinfo(O._set_failure, 'S')
   assert(df.short_src:find('ace_food_available_observer', 1, true) and df.linedefined == 36 and df.lastlinedefined == 50,
      '_set_failure drifted: ' .. tostring(df.short_src) .. ':' .. tostring(df.linedefined) .. '-' .. tostring(df.lastlinedefined))
   O._aoc_v424 = true
   local old_wakeup, old_failure = O._wakeup, O._set_failure
   O._wakeup = function(self, ...)
      _c.wakeups = _c.wakeups + 1
      if self._entity and not _seen[self] then
         _seen[self] = true
         _c.entities = _c.entities + 1
      end
      local t0 = _now_us()
      local rets = { old_wakeup(self, ...) }
      local us = _now_us() - t0
      _c.wall_us = _c.wall_us + us
      if us > _c.max_us then _c.max_us = us end
      if self._ground_if then _c.finder_starts = _c.finder_starts + 1 end
      if self._storage_if then _c.finder_starts = _c.finder_starts + 1 end
      return unpack(rets)
   end
   O._set_failure = function(self, kind, ...)
      if kind == 1 then _c.failures_ground = _c.failures_ground + 1 elseif kind == 2 then _c.failures_storage = _c.failures_storage + 1 end
      return old_failure(self, kind, ...)
   end
end

local function _row(tag, t)
   log:always('V424CENSUS %s t=%d wakeups=%d finder_starts=%d wall_us=%d max_us=%d failures_ground=%d failures_storage=%d entities=%d err=%d',
      tag, t, _c.wakeups, _c.finder_starts, _c.wall_us, _c.max_us, _c.failures_ground, _c.failures_storage, _c.entities, _c.err)
end

function V424.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v424_census', false) ~= true then
      log:always('PATCH v424_census SKIPPED (default off)')
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v424_census %s', ok and 'INSTALLED (FoodAvailable wakeups/finder starts/wall around the unchanged ACE bodies)' or ('SKIPPED err=' .. tostring(err)))
   if not ok then return end
   local t0 = _now_us()
   local iv
   iv = radiant.set_realtime_interval('aoc v424 census summary', 60000, function()
      _row('SUMMARY', math.floor((_now_us() - t0) / 1000000))
   end)
   radiant.events.listen_once(radiant, 'aoc:benchmark:complete', function()
      _row('FINAL', math.floor((_now_us() - t0) / 1000000))
      if iv then iv:destroy(); iv = nil end
   end)
end

return V424
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 0e150ff7
