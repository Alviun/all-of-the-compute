--[[
   V-921 A starved scaffolding teardown is found by its builders (gate v921_fix; kill switch mods.aoc.v921_fix=false;
   SP only via lib.mp_gate; needs v451_fix, whose replica of ACE's FabricateChunk:_start_item_finder is the only owner
   of that seam and calls in here).

   Defect (census CR-196): ACE's chunk search (fabricate_chunk_action.lua:37-100) hands builders the nearest chunk first.
   A building in ReduceScaffoldingNode waits for its teardown chunks (reduce_scaffolding_node.lua:63-116), which sit up
   on the house, while the other houses' build chunks are nearer: in a build-world leg with a 7 h teardown the
   teardown chunks got 188 offers against 1 122 for other chunks while one waited, and for 79 % of those hours a
   teardown chunk had no builder at all. The house that waits is often the last one to finish.

   Fix: teardown chunks are recorded when their node starts or restores (pass-through). While one of them has had no
   permit holder for STARVE_MIN calendar minutes, a builder of the same player whose search offers a BUILD chunk of a
   different building lets the search go on (found_cb false) for at most MAX_SKIPS offers, so the nearest reachable
   teardown chunk is taken if there is one; the K+1st offer is taken as stock. A search that runs dry after skipping
   is started again once without skipping (250 ms later, same finder generation only), so nobody idles on an
   unreachable teardown. Who builds what is otherwise stock; permits, leases and the chunks themselves are untouched.
]]

local MPGate = require 'lib.mp_gate'

local V921 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v921'))
local _installed = false
local _active = false
local _c = { starts = 0, searches = 0, skipped = 0, teardown_after_skip = 0, retries = 0, registered = 0, mp = 0, delivered = 0 }
V921.counters = _c
V921._cell_active = false
V921.STARVE_MIN = 30
V921.MAX_SKIPS = 24
V921.RETRY_MS = 250

local TEARDOWN = 2   -- Chunk.TEARDOWN_MODE (chunk.lua:37)
local _td = setmetatable({}, { __mode = 'k' })   -- teardown chunk entity -> { free_since = calendar ms | nil }

local function _now() return stonehearth.calendar:get_elapsed_time() * 1000 end

local function _mode(chunk)
   local cc = chunk and chunk:is_valid() and chunk:get_component('stonehearth:build2:chunk')
   local sv = cc and rawget(cc, '_sv')
   return sv and sv._mode, cc
end

local function _register(node)
   for _, ce in pairs(rawget(node, '_chunks') or {}) do
      if ce and ce:is_valid() and _td[ce] == nil then
         _td[ce] = {}
         _c.registered = _c.registered + 1
      end
   end
end
V921._register = _register

local function _is_valid(e) return e:is_valid() end

-- a teardown chunk of this player that has had no permit holder for STARVE_MIN minutes; its owning building
local function _starving(player_id)
   local now, starving_building = _now(), nil
   for ce, rec in pairs(_td) do
      -- Lua 5.1 keeps a finalized userdata KEY in a weak table until the next collection, and luabind's finalizer
      -- strips the wrapper's metatable, so such a key cannot even be asked is_valid (2026-11-01 c17 B1)
      local okv, valid = pcall(_is_valid, ce)
      if not (okv and valid) then
         _td[ce] = nil
      elseif radiant.entities.get_player_id(ce) == player_id then
         local _, cc = _mode(ce)
         local pm = cc and rawget(cc, '_permits')
         if pm and next(pm._workers or {}) == nil then
            rec.free_since = rec.free_since or now
            if now - rec.free_since >= V921.STARVE_MIN * 60000 and not starving_building then
               local ok, b = pcall(function() return cc:get_owning_building() end)
               starving_building = ok and b or true
            end
         else
            rec.free_since = nil
         end
      end
   end
   return starving_building
end

-- per search (one _start_item_finder call): { skips, starving building, gen }
function V921.begin_search(action)
   if not _active or MPGate.latched() then
      if MPGate.latched() then _c.mp = _c.mp + 1 end
      return nil
   end
   _c.starts = _c.starts + 1
   if rawget(action, '_aoc_v921_noskip') then
      action._aoc_v921_noskip = nil
      return nil
   end
   local b = _starving(rawget(action, '_work_player_id'))
   if not b then return nil end
   _c.searches = _c.searches + 1
   return { skips = 0, building = b }
end

-- true: let the search go on past this chunk
function V921.skip(state, chunk)
   if not state then return false end
   local mode, cc = _mode(chunk)
   if mode == TEARDOWN then
      if state.skips > 0 then
         _c.teardown_after_skip = _c.teardown_after_skip + 1
         if _c.delivered == 0 and not V921._cell_active then
            _c.delivered = 1
            pcall(function() log:always('V921 DELIVERED #1 a builder passed nearer building work to take a waiting scaffolding teardown') end)
         end
      end
      return false
   end
   if state.skips >= V921.MAX_SKIPS then return false end
   local ok, b = pcall(function() return cc and cc:get_owning_building() end)
   if ok and b ~= nil and b == state.building then return false end
   state.skips = state.skips + 1
   _c.skipped = _c.skipped + 1
   return true
end

-- the search ran dry: when it skipped anything, start it again once without skipping
function V921.exhausted(state, action, restart)
   if not state or state.skips == 0 then return end
   local gen = {}
   action._aoc_v921_gen = gen
   action._aoc_v921_noskip = true
   _c.retries = _c.retries + 1
   radiant.set_realtime_timer('v921 search without skipping', V921.RETRY_MS, function()
      if rawget(action, '_aoc_v921_gen') ~= gen or rawget(action, '_chunk_if') == nil then return end
      action._aoc_v921_gen = nil
      restart()
   end)
end

local function _install()
   local R = radiant.mods.require('stonehearth.components.building2.plan.nodes.reduce_scaffolding_node')
   assert(type(R) == 'table', 'ReduceScaffoldingNode missing')
   assert(rawget(R, '_aoc_v921') == nil, 'already patched')
   local o_start, o_restore = R.start, R.restore
   assert(type(o_start) == 'function' and type(o_restore) == 'function', 'ReduceScaffoldingNode start/restore missing')
   local d = debug.getinfo(o_start, 'S')
   assert(tostring(d.source):gsub('\\', '/'):find('plan/nodes/reduce_scaffolding_node', 1, true) and d.linedefined == 63 and d.lastlinedefined == 116,
      'ReduceScaffoldingNode.start moved: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined))
   local F = require('patches.v451_fix')
   assert(F.v921_hook_ready == true, 'v451_fix replica not installed (V-921 lives in its found_cb)')
   rawset(R, '_aoc_v921', true)
   rawset(R, 'start', function(self, ...)
      local r = o_start(self, ...)
      pcall(_register, self)
      return r
   end)
   rawset(R, 'restore', function(self, running, ...)
      local r = o_restore(self, running, ...)
      pcall(_register, self)
      return r
   end)
end

function V921.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v921_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v921_fix', true) == false then
      log:always('PATCH v921_fix SKIPPED (kill switch mods.aoc.v921_fix=false)')
      return
   end
   local ok, err = pcall(_install)
   if ok then _active = true end
   log:always('PATCH v921_fix %s', ok and ('INSTALLED (a scaffolding teardown without a builder for %d min is found before up to %d nearer chunks of other buildings; MP keeps stock)'):format(V921.STARVE_MIN, V921.MAX_SKIPS)
      or ('SKIPPED err=' .. tostring(err)))
   if ok then pcall(function() require('lib.perf_counters').register('v921', _c) end) end
end

V921._set_active = function(on) _active = on == true end
V921._td = _td

return V921
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file c1d19ff5
