
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v187'))

local V187 = {}

local RF = require 'lib.runtime_fault'
local _installed = false
local _c = { native_adds = 0, ordinary_joins = 0, solved_readds = 0,
             exhausted_readds = 0, err = 0 }
V187.counters = _c

local function _install()
   local AS = radiant.mods.require('stonehearth.components.pathfinder.astar_search')
   assert(type(AS) == 'table', 'AStarSearch saknas')
   assert(rawget(AS, '_sperf_v187') == nil, 'already patched')
   for name, line in pairs({ add_destination = 39, _on_solved = 120, _on_exhausted = 144 }) do
      local fn = AS[name]
      assert(type(fn) == 'function', name .. ' saknas')
      local d = debug.getinfo(fn, 'S')
      assert(d.short_src:find('astar_search', 1, true) and d.linedefined == line,
         name .. ' moved/wrapped: ' .. tostring(d.short_src) .. '@' .. tostring(d.linedefined))
   end
   AS._sperf_v187 = true

   -- V-326 (G-323, gate v326_fix default OFF): pass the raw destination
   -- and callback to the same %s slots. Log.format performs the exact
   -- same tostring conversion when info is active; when info is off the
   -- logger is a no-op and the two unconditional tostring calls per add
   -- are pure waste. Same format string, positions and order.
   local v326_raw = radiant.util.get_config('v326_fix', true) == true

   AS.add_destination = function(self, dst, solved_cb, exhausted_cb)
      if v326_raw then
         self._log:info("adding %s to search (solved_cb:%s)", dst, solved_cb)
      else
         self._log:info("adding %s to search (solved_cb:%s)", tostring(dst), tostring(solved_cb))
      end
      local id = dst:get_id()
      local dst_info = self._destinations[id]
      local is_new = (dst_info == nil)
      if not dst_info then
         dst_info = {
            solved_cbs = {},
            exhausted_cbs = {},
         }
         self._destinations[id] = dst_info
      end

      dst_info.solved_cbs[solved_cb] = true
      if exhausted_cb then
         dst_info.exhausted_cbs[exhausted_cb] = true
      end

      local from_solved = (self._sperf_dispatching_solved_id == id)
      local was_exhausted = (self._sperf_exhausted == true)
      if is_new or from_solved or was_exhausted
            or dst_info.pathfinder_dst_id == nil or self._pathfinder == nil then
         if from_solved then
            _c.solved_readds = _c.solved_readds + 1
         end
         if was_exhausted then
            _c.exhausted_readds = _c.exhausted_readds + 1
         end
         dst_info.pathfinder_dst_id = self:_start_pathfinder(dst)
         self._sperf_exhausted = false
         _c.native_adds = _c.native_adds + 1
      else
         _c.ordinary_joins = _c.ordinary_joins + 1
      end
   end

   local old_solved = AS._on_solved
   AS._on_solved = function(self, path, ...)
      local okId, id = pcall(function()
         return path:get_destination():get_id()
      end)
      if not okId then
         RF.once('v187.solved_id', id)
      end
      self._sperf_dispatching_solved_id = okId and id or nil
      -- V301-EXEMPT: Failures are reported through the owning result channel.
      local rets = { pcall(old_solved, self, path, ...) }
      self._sperf_dispatching_solved_id = nil
      if not rets[1] then
         error(rets[2], 0)
      end
      return unpack(rets, 2)
   end

   local old_exhausted = AS._on_exhausted
   AS._on_exhausted = function(self, ...)
      self._sperf_exhausted = true
      return old_exhausted(self, ...)
   end
end

function V187.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v187_fix', true) ~= true then
      log:always('PATCH v187_fix SKIPPED (kill switch mods.aoc.v187_fix=false)')
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v187_fix %s%s',
      ok and 'INSTALLED (ordinary same-destination join skips native add)' or 'SKIPPED',
      ok and '' or (' err=' .. tostring(err)))

   if not ok then
      return
   end
   local ticks = 0
   local done = false
   local interval = nil
   interval = require('lib.telemetry_gate').enabled() and radiant.set_realtime_interval('sperf v187 summary', 5000, function()
      if done then return end
      ticks = ticks + 1
      local sp = rawget(_G, 'aoc')
      local finished = sp and sp.benchmark_done == true
      if finished or ticks % 12 == 0 then
         log:always('V187 %s native=%d ordinary=%d solved_readds=%d exhausted_readds=%d err=%d',
            finished and 'FINAL' or 'SUMMARY',
            _c.native_adds, _c.ordinary_joins, _c.solved_readds,
            _c.exhausted_readds, _c.err)
      end
      if finished then
         done = true
         if interval then interval:destroy(); interval = nil end
      end
   end)
end

return V187
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 850bc6ef
