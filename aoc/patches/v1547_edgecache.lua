--[[
   V-1547 (gate v1547_fix, default on; kill switch mods.aoc.v1547_fix=false; server; lib.mp_gate first: a session
   latched as multiplayer runs ACE's). A water body's edge region is not computed again while nothing it is made from
   has changed.

   Cost. WaterComponent:add_water (stonehearth/components/water/water_component.lua:177-275) asks _get_edge_region for
   the body's top layer once per raise of the level (:224) and once for the growth (:251). ACE's version
   (stonehearth_ace/monkey_patches/ace_water_component.lua:758-784) inflates the top layer in x and z, takes away the
   layer itself, the whole water-tight region of the hydrology service (subtract_from), the channels already made and
   what lies outside the world, and optimizes the result. The hydrology service and ACE's water sponges add water in
   every pass in which something flows, so a body that is only filling (a pool behind its walls) has the same region
   worked out again at every pass: about 40 calls a second of about 100 microseconds each in a town with water
   sponges and gates (2026-12-12, cells_fix_20261212_154053).

   What the result is made from: the region passed in (the top layer, in world coordinates), the channel region
   passed in (ChannelManager:get_channel_region builds a new one at every call), the terrain's bounds, the constant
   MAX_Y_OVERRIDE and the water-tight region. The two regions are compared with the engine's own Region3:equals
   against copies of what the kept result was made from: the same points (two native subtractions; read in the
   engine, FUN_18030ab20). Reading them cube by cube in Lua is exact to the cube but costs more than ACE's body (149
   against 99 microseconds, the first form of this fix). The bounds are compared number for number. The water-tight
   region has the engine's own delta trace (terrain_component:trace_water_tight_region_delta, the one the hydrology
   service follows, SYNC), and every delta ends every kept result; the region itself changes with its trace, not
   before it (seen in the cell: a block dug and put back inside one call changes neither until the call is over).
   A call whose inputs are all the same gets a duplicate of the kept region (the callers keep and shrink what they
   get); any other call runs ACE's body and its result is kept for the next. One result per water component, in a
   table with weak keys. No trace, a region that cannot be compared, or an argument the body does not have: ACE's
   body, nothing kept.

   What "the same" leaves open: equals compares points, not how a region is cut into cubes, and not the cubes' tags.
   The water code reads no tag. The cut can matter in one place: _grow_region takes the point of the edge nearest to
   where the water came in (get_closest_rectangular_point), and between two points equally near the cut decides. The
   kept region is ACE's own result for the same points, so the water goes where ACE could have sent it.

   The cell's parity mode (mods.aoc.v1547_parity, harness only) runs ACE's body beside every reuse, compares the two
   cube for cube with tags and counts any difference, with the time of both.
   One bounded `V1547 DELIVERED #1` outside a cell.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1547'))
local _installed = false
local _c = { calls = 0, hits = 0, misses = 0, kept = 0, deltas = 0, no_trace = 0, mp = 0, faults = 0, delivered = 0,
             parity = 0, parity_diff = 0, body_us = 0, reuse_us = 0 }
V.counters = _c
V._cell_active = false
V._parity = false

V.PIN = { 'stonehearth_ace/monkey_patches/ace_water_component.lua', 758, 784, 'c20af268:925' }
V.CLASS = 'stonehearth.components.water.water_component'

-- water component -> { epoch, bounds = {6}, top = Region3, chan = Region3 | false, edge = Region3 }
local _kept = setmetatable({}, { __mode = 'k' })
local _epoch = 0
local _trace = nil

V._deps = {
   body_hash = function(fn) return require('patches.thought_icon_guard').body_hash(fn) end,
   trace = function(fn)
      local terrain_component = radiant.terrain.get_terrain_component()
      return terrain_component:trace_water_tight_region_delta('aoc v1547 edge region', _radiant.dm.TraceCategories.SYNC_TRACE):on_changed(fn)
   end,
   now_us = function() return require('lib.clock_us').now_us() end,
}

local function _pinned(fn)
   if type(fn) ~= 'function' then return false, 'missing' end
   local pin = V.PIN
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   local h = V._deps.body_hash(fn)
   if src:sub(-#pin[1]) == pin[1] and d.linedefined == pin[2] and d.lastlinedefined == pin[3] and h == pin[4] then return true end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(h)
end
V._pinned = _pinned

-- a region as numbers: every cube's bounds and tag, in the region's own order (parity mode only)
local function _cubes(region)
   local t, n = {}, 0
   for cube in region:each_cube() do
      local mn, mx = cube.min, cube.max
      t[n + 1], t[n + 2], t[n + 3], t[n + 4], t[n + 5], t[n + 6], t[n + 7] = mn.x, mn.y, mn.z, mx.x, mx.y, mx.z, cube.tag
      n = n + 7
   end
   return t
end
V._cubes = _cubes

local function _same(a, b)
   local n = #a
   if n ~= #b then return false end
   for i = 1, n do
      if a[i] ~= b[i] then return false end
   end
   return true
end

-- the delta trace of the water-tight region, made at the first call (the terrain exists then); false when it cannot be made
local function _traced()
   if _trace == nil then
      local ok, t = pcall(V._deps.trace, function()
         _epoch = _epoch + 1
         _c.deltas = _c.deltas + 1
      end)
      _trace = ok and t or false
      if not _trace then _c.no_trace = _c.no_trace + 1 end
   end
   return _trace ~= false
end

local function _bounds(self)
   local b = self._terrain_component:get_bounds()
   local mn, mx = b.min, b.max
   return { mn.x, mn.y, mn.z, mx.x, mx.y, mx.z }
end

-- is the kept result made from this call's inputs?
local function _is(kept, bounds, region, channel_region)
   if kept.epoch ~= _epoch then return false end
   if (kept.chan == false) ~= (channel_region == nil) then return false end
   if not _same(kept.bounds, bounds) then return false end
   if not region:equals(kept.top) then return false end
   return channel_region == nil or channel_region:equals(kept.chan)
end

function V.wrap(orig)
   return function(self, region, channel_region, ...)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return orig(self, region, channel_region, ...)
      end
      _c.calls = _c.calls + 1
      if select('#', ...) > 0 or not _traced() then
         return orig(self, region, channel_region, ...)
      end
      local ta = V._parity and V._deps.now_us() or nil
      local epoch = _epoch
      local kept = _kept[self]
      local okb, bounds = pcall(_bounds, self)
      if not okb then
         _c.faults = _c.faults + 1
         return orig(self, region, channel_region)
      end
      if kept then
         local oki, edge = pcall(function()
            return _is(kept, bounds, region, channel_region) and kept.edge:duplicate() or nil
         end)
         if not oki then
            _c.faults = _c.faults + 1
            _kept[self] = nil
         elseif edge then
            _c.hits = _c.hits + 1
            if _c.delivered == 0 and not V._cell_active then
               _c.delivered = 1
               log:always('V1547 DELIVERED #1 a water body\'s edge region was reused: its top layer, channels, the world bounds and the water-tight region are as they were')
            end
            if V._parity then
               -- the cell: ACE's body beside the reuse, its result returned; the reuse's time is the whole of it
               -- (the bounds, the two comparisons, the duplicate)
               local t0 = V._deps.now_us()
               local real = orig(self, region, channel_region)
               local t1 = V._deps.now_us()
               _c.parity = _c.parity + 1
               _c.body_us = _c.body_us + (t1 - t0)
               _c.reuse_us = _c.reuse_us + (t0 - ta)
               if not _same(_cubes(real), _cubes(edge)) then _c.parity_diff = _c.parity_diff + 1 end
               return real
            end
            return edge
         end
      end
      _c.misses = _c.misses + 1
      local edge = orig(self, region, channel_region)
      -- the epoch the result belongs to is the one read before the body ran: a delta during the body ends it
      local oks = pcall(function()
         _kept[self] = { epoch = epoch, bounds = bounds, top = region:duplicate(),
                         chan = channel_region ~= nil and channel_region:duplicate() or false, edge = edge:duplicate() }
         _c.kept = _c.kept + 1
      end)
      if not oks then
         _kept[self] = nil
         _c.faults = _c.faults + 1
      end
      return edge
   end
end

function V._install(WC)
   assert(type(WC) == 'table' and rawget(WC, '_aoc_v1547') == nil, 'WaterComponent missing or already patched')
   local ok, why = _pinned(rawget(WC, '_get_edge_region'))
   assert(ok, '_get_edge_region is not the pinned body: ' .. tostring(why))
   rawset(WC, '_aoc_v1547', true)
   WC._get_edge_region = V.wrap(rawget(WC, '_get_edge_region'))
end

function V.state()
   return { calls = _c.calls, hits = _c.hits, misses = _c.misses, kept = _c.kept, deltas = _c.deltas, no_trace = _c.no_trace, mp = _c.mp,
            faults = _c.faults, delivered = _c.delivered, parity = _c.parity, parity_diff = _c.parity_diff, body_us = _c.body_us,
            reuse_us = _c.reuse_us, epoch = _epoch, traced = (_trace and 1) or 0 }
end

function V._reset()
   _installed = false
   _kept = setmetatable({}, { __mode = 'k' })
   _epoch, _trace = 0, nil
   V._parity = false
   for k in pairs(_c) do _c[k] = 0 end
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v1547_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v1547_fix', true) == false then
      log:always('PATCH v1547_fix SKIPPED (kill switch mods.aoc.v1547_fix=false)')
      return
   end
   if rawget(_G, 'stonehearth_ace') == nil then
      log:always('PATCH v1547_fix SKIPPED (ACE not present)')   -- the pinned body is ACE's
      return
   end
   local ok, err = pcall(function() V._install(radiant.mods.require(V.CLASS)) end)
   if not ok then
      log:always('PATCH v1547_fix SKIPPED err=%s', tostring(err))
      return
   end
   -- harness only: ACE's body beside every reuse (refused without the harness's drive gate)
   V._parity = radiant.util.get_config('v1547_parity', false) == true and radiant.util.get_config('drive_rpc', false) == true
   pcall(function() require('lib.perf_counters').register('v1547', _c) end)
   log:always('PATCH v1547_fix INSTALLED (a water body\'s edge region is reused while its top layer, channels, the world bounds and the water-tight region are unchanged; any change runs ACE\'s body%s)',
      V._parity and '; parity mode' or '')
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 4fe61a86
