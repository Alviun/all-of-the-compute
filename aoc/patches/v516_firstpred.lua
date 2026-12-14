--[[
   V-516 (default on since its fix/control cells (C720); kill switch mods.aoc.v516_fix=false): WallMap:apply_mask
   (stonehearth/lib/building/wall_map.lua:161-189) asks get_connected (:559-612) for the full neighbour list of every
   wall and then uses only the first entry whose end is the wall's start (:172-181). get_connected scans four buckets;
   the last two are the same collinear bucket (wall_utils._get_key is symmetric in its endpoints, wall_utils.lua:65-71),
   so every wall also lists itself twice.

   Fix: a pinned replica of apply_mask whose only change is that lookup. The four buckets are scanned in stock order
   with stock's endpoint filter (:566-567) and the scan stops at the first wall whose get_end() equals the wall's
   get_start(). That is the wall stock selects, and the get_end()/get_start() calls made up to it are the calls
   stock's loop makes; what is dropped is the list itself, the filter tests after the match and the later bucket
   lookups. Clone, column mask, dangerous_set_mask, the bucket/list order of the returned map and the public
   get_connected (full list, second-map fallback) are unchanged. No cache, no re-sorting.

   Per call (any failure keeps the original): the map's get_connected must resolve to the pinned stock body; per
   wall, a clone whose get_start or a filter-passing wall whose get_end is not the pinned field getter takes the
   original get_connected + loop for that wall.

   Admission (fail-closed, original kept): apply_mask, get_connected, PerimeterWallData.get_start/get_end and
   wall_utils._get_key/_get_anti_key are the pinned stock bodies (source suffix, span, string.dump hash); the V-366
   census counter (a wrapper on the same slot, v366_census) is not installed. Installs in both VMs like V-365/V-521
   (client tool previews, server commands); MPGate is the first branch in the server VM.

   Receipt: one bounded `V516 DELIVERED #1` the first time, outside a cell, the replica placed a wall without a
   neighbour list. Calls while V516._in_cell is set book cell_* counters and never consume it.
]]

local TXN = require 'lib.txn_install'

local V516 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v516'))
local _installed = false
local _c = { calls = 0, walls = 0, found = 0, none = 0, wall_fallback = 0, call_fallback = 0, delegated_mp = 0,
             cell_calls = 0, cell_walls = 0, cell_found = 0, delivered = 0, receipt_err = 0 }
V516.counters = _c
V516._in_cell = false
V516.orig = nil

local WM_SRC = 'lib/building/wall_map.lua'
local PWD_SRC = 'lib/building/perimeter_wall_data.lua'
local WU_SRC = 'lib/building/wall_utils.lua'
local PINS = {
   apply_mask = { WM_SRC, 161, 189, 'fbc01cd3:1761' },
   get_connected = { WM_SRC, 559, 612, '5a338cc0:2405' },
   get_start = { PWD_SRC, 268, 270, '3eabd8b3:93' },
   get_end = { PWD_SRC, 272, 274, '56539308:93' },
   get_key = { WU_SRC, 65, 71, '2596f50a:520' },
   get_anti_key = { WU_SRC, 80, 85, 'eaed247f:512' },
}
V516.PINS = PINS

-- Bound at install (or by bind() for a cell that only reads).
local WallMap, wall_utils, Region3, Point3 = nil, nil, nil, nil
local _get_connected, _get_start, _get_end = nil, nil, nil
local _mpg = nil
local FALLBACK = {}
V516.FALLBACK = FALLBACK

function V516.body_hash(fn)
   if type(fn) ~= 'function' or type(string.dump) ~= 'function' then return nil, 'no dump' end
   local ok, d = pcall(require('lib.body_dump').dump, fn)
   if not ok or type(d) ~= 'string' or #d < 21 then return nil, 'dump failed' end
   local sizet = d:byte(9)
   if sizet ~= 4 and sizet ~= 8 then return nil, 'unexpected size_t ' .. tostring(sizet) end
   local len = 0
   for k = sizet, 1, -1 do len = len * 256 + d:byte(12 + k) end
   local body = d:sub(12 + sizet + len + 1)
   if #body == 0 then return nil, 'empty body' end
   local h = 5381
   for k = 1, #body do
      h = (h * 33 + body:byte(k)) % 4294967296
   end
   return string.format('%08x:%d', h, #body)
end

local function _ends_with_path(src, suffix)
   if src == suffix then return true end
   local n = #suffix
   return #src > n and src:sub(-n) == suffix and src:sub(-n - 1, -n - 1) == '/'
end

local function _matches(fn, p)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or d.short_src or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   if not (_ends_with_path(src, p[1]) and d.linedefined == p[2] and d.lastlinedefined == p[3]) then
      return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined)
   end
   local h, why = V516.body_hash(fn)
   if h ~= p[4] then return false, 'body ' .. tostring(h or why) .. ' pinned ' .. p[4] end
   return true
end
V516._matches = _matches

-- One get_connected bucket (:563-571, :574-582, :585-593, :596-604): stock's endpoint filter, then stock's consumer
-- test (:173) on each filter-passing wall in list order. Returns the first wall passing both, nil when the bucket has
-- none, FALLBACK when a filter-passing wall's get_end is not the pinned getter.
local function _scan(self, key, p1, p2, w)
   if self.lookup:contains(key) then
      local walls = self.lookup:get(key)
      for _, wall_data in ipairs(walls) do
         if wall_data.p1 == p1 or wall_data.p1 == p2 or
            wall_data.p2 == p1 or wall_data.p2 == p2 then
            if wall_data.get_end ~= _get_end then
               return FALLBACK
            end
            if wall_data:get_end() == w:get_start() then
               return wall_data
            end
         end
      end
   end
   return nil
end

-- The first predecessor of w in stock's list order: anti(p1,p2), anti(p2,p1), key(p1,p2), key(p2,p1).
local function _first_predecessor(self, p1, p2, w)
   local r = _scan(self, wall_utils._get_anti_key(p1, p2), p1, p2, w)
   if r ~= nil then return r end
   r = _scan(self, wall_utils._get_anti_key(p2, p1), p1, p2, w)
   if r ~= nil then return r end
   r = _scan(self, wall_utils._get_key(p1, p2), p1, p2, w)
   if r ~= nil then return r end
   return _scan(self, wall_utils._get_key(p2, p1), p1, p2, w)
end
V516.first_predecessor = _first_predecessor

-- Stock's selection for one wall (:169-182 minus the mask math): the full list, then the first wall ending at start.
function V516.stock_pick(self, w)
   local connected = self:get_connected(w:get_start(), w:get_end())
   for _, other_wall in ipairs(connected) do
      if other_wall:get_end() == w:get_start() then
         return other_wall, #connected
      end
   end
   return nil, #connected
end

local function _receipt(self, walls, found)
   log:always('V516 DELIVERED #1 WallMap:apply_mask placed %d walls (%d with a predecessor column) of room/roof %s without building their neighbour lists',
      walls, found, tostring(self.room_id))
end

local function _book(self, cell, walls, found, fallback)
   if cell then
      _c.cell_calls = _c.cell_calls + 1
      _c.cell_walls = _c.cell_walls + walls
      _c.cell_found = _c.cell_found + found
      return
   end
   _c.calls = _c.calls + 1
   _c.walls = _c.walls + walls
   _c.found = _c.found + found
   _c.none = _c.none + (walls - found)
   if _c.delivered == 0 and walls - fallback > 0 then
      _c.delivered = 1
      if not pcall(_receipt, self, walls, found) then _c.receipt_err = _c.receipt_err + 1 end
   end
end

-- wall_map.lua:161-189; the only change is the predecessor lookup at :169-182.
local function _apply_mask(self, mask)
   if _mpg ~= nil and _mpg.latched_for('v516_fix') then
      _c.delegated_mp = _c.delegated_mp + 1
      return V516.orig(self, mask)
   end
   if self.get_connected ~= _get_connected then
      _c.call_fallback = _c.call_fallback + 1
      return V516.orig(self, mask)
   end
   local cell = V516._in_cell
   local nwalls, nfound, nfallback = 0, 0, 0
   local c = WallMap(self.room_id, mask:duplicate())

   for k, walls in self.lookup:each() do
      local new_wall_list = {}
      for _, wall in ipairs(walls) do
         local w = wall:clone()
         local column_mask = Region3()
         local p1, p2 = w:get_start(), w:get_end()
         local other_wall = FALLBACK
         if w.get_start == _get_start then
            other_wall = _first_predecessor(self, p1, p2, w)
         end
         if other_wall == FALLBACK then
            nfallback = nfallback + 1
            _c.wall_fallback = _c.wall_fallback + 1
            other_wall = nil
            local connected = _get_connected(self, p1, p2)
            for _, candidate in ipairs(connected) do
               if candidate:get_end() == w:get_start() then
                  other_wall = candidate
                  break
               end
            end
         end

         -- Look for the wall whose wall's end is our start.
         if other_wall then
            local dx = other_wall:get_end().x - other_wall:get_start().x
            if dx > 0 then dx = 1 elseif dx < 0 then dx = -1 end
            local dz = other_wall:get_end().y - other_wall:get_start().y
            if dz > 0 then dz = 1 elseif dz < 0 then dz = -1 end

            column_mask = other_wall:get_shape() - other_wall:get_shape():translated(Point3(-dx, 0, -dz))
            nfound = nfound + 1
         end
         w:dangerous_set_mask(mask + column_mask)
         table.insert(new_wall_list, w)
         nwalls = nwalls + 1
      end
      c.lookup:add(k, new_wall_list)
   end
   _book(self, cell, nwalls, nfound, nfallback)
   return c
end
V516.apply_mask = _apply_mask

-- Resolves and checks every pinned piece without publishing anything; returns the live classes.
local function _resolve()
   local WM = radiant.mods.require('stonehearth.lib.building.wall_map')
   assert(type(WM) == 'table', 'WallMap class missing')
   local PWD = radiant.mods.require('stonehearth.lib.building.perimeter_wall_data')
   assert(type(PWD) == 'table', 'PerimeterWallData class missing')
   local WU = radiant.mods.require('stonehearth.lib.building.wall_utils')
   assert(type(WU) == 'table', 'wall_utils missing')
   local checks = {
      { rawget(WM, 'apply_mask'), PINS.apply_mask, 'WallMap.apply_mask' },
      { rawget(WM, 'get_connected'), PINS.get_connected, 'WallMap.get_connected' },
      { rawget(PWD, 'get_start'), PINS.get_start, 'PerimeterWallData.get_start' },
      { rawget(PWD, 'get_end'), PINS.get_end, 'PerimeterWallData.get_end' },
      { rawget(WU, '_get_key'), PINS.get_key, 'wall_utils._get_key' },
      { rawget(WU, '_get_anti_key'), PINS.get_anti_key, 'wall_utils._get_anti_key' },
   }
   for _, ch in ipairs(checks) do
      local ok, why = _matches(ch[1], ch[2])
      assert(ok, ch[3] .. ' is not the pinned stock body: ' .. tostring(why))
   end
   local csg = _radiant and _radiant.csg
   assert(csg ~= nil and csg.Region3 ~= nil and csg.Point3 ~= nil, 'csg Region3/Point3 missing')
   return WM, PWD, WU, csg
end

-- For a cell in a leg where the fix is not installed: binds the pinned pieces so the read-only scan can run.
function V516.bind()
   local WM, PWD, WU, csg = _resolve()
   WallMap, wall_utils, Region3, Point3 = WM, WU, csg.Region3, csg.Point3
   _get_connected, _get_start, _get_end = rawget(WM, 'get_connected'), rawget(PWD, 'get_start'), rawget(PWD, 'get_end')
   if V516.orig == nil then V516.orig = rawget(WM, 'apply_mask') end   -- _resolve proved it is the pinned stock body
   return true
end

local function _install(ctx)
   return TXN.run('v516_fix', function(t)
      local WM, PWD, WU, csg
      t:preflight(function()
         WM, PWD, WU, csg = _resolve()
         assert(rawget(WM, '_aoc_v516') == nil, 'already patched')
         assert(rawget(WM, '_sperf_v366c') == nil, 'the V-366 census owns WallMap.apply_mask (v366_census=true); one owner per seam')
      end)
      WallMap, wall_utils, Region3, Point3 = WM, WU, csg.Region3, csg.Point3
      _get_connected, _get_start, _get_end = rawget(WM, 'get_connected'), rawget(PWD, 'get_start'), rawget(PWD, 'get_end')
      V516.orig = rawget(WM, 'apply_mask')
      if ctx == 'server' then _mpg = require 'lib.mp_gate' end
      t:mut(WM, 'apply_mask', _apply_mask)
      t:fault('after_apply_mask')
      t:sentinel(WM, '_aoc_v516', true)
      t:commit()
   end)
end

function V516.install(ctx)
   if _installed then return end
   if ctx ~= 'server' and ctx ~= 'client' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v516_fix SKIPPED (%s; patches disabled -- baseline mode)', ctx)
      return
   end
   local gate = radiant.util.get_config('v516_fix', 'unset')
   if gate == false then
      log:always('PATCH v516_fix SKIPPED (%s; kill switch mods.aoc.v516_fix=false)', ctx)
      return
   end
   -- default on since its fix/control cells (C720): only the explicit kill switch above skips
   local ok, err = _install(ctx)
   if not ok then
      log:always('PATCH v516_fix SKIPPED (%s) err=%s', ctx, tostring(err))
      return
   end
   log:always('PATCH v516_fix INSTALLED (%s; WallMap:apply_mask finds each wall\'s predecessor by a first-match scan in stock bucket order, no neighbour list%s)',
      ctx, ctx == 'server' and '; MP delegates to stock' or '')
   pcall(function() require('lib.perf_counters').register('v516', _c) end)
end

return V516
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 9664b64a
