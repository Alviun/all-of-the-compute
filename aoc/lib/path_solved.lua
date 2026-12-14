--[[
   Solved-path memory (V-1137, used by patches/v784_reachbackoff.lua). Bookkeeping only: the engine calls it needs
   (the rest of a path from one of its points, a straight path between two points, two paths joined) are passed in.
   It reads fields of engine points and may throw on a bad one; its caller runs it under pcall.

   A searcher that has just found a path to a destination is asked for a path to the same destination again and
   again: when its action thinks again, and from every few cells while it walks, also when it walks somewhere else
   and the action is only one of the things it could do next. In a 34-citizen town 61-77 % of all A* steps were such
   searches (ASTARCENSUS SOLVEDREPEATS, 2026-11-14), most of them by builders toward the storage they fetch from.
   The answer is already known:
     - from the cell the remembered path starts at: the path itself ('start');
     - from a cell the remembered path passes: the rest of it ('on_path', the engine's create_path_subset, which stock
       FollowPath uses to join a path it is not standing on, follow_path.lua:395);
     - from a cell within NEAR blocks of one of the path's first cells, when a straight path leads there: that
       straight piece joined to the rest ('near'; stock FollowPath builds the same join at run time when the walker
       is not at the path's start, follow_path.lua:358-403).
   The engine's subset and join keep the destination and its point of interest of the path they were made from
   (engine 60ffd62e: create_path_subset 0xe9f3b0 -> 0xb8e260, combine_paths 0xb8d790).
   A path is remembered per searcher and destination for TTL_S real seconds after the search that found it, and only
   while the destination stands on the same cell. Answers never renew it, so every such time ends in a real search.
   A remembered path is never walked twice: when the searcher starts a walk that ends where a remembered path ends,
   that path is forgotten (walk_started). A path the world has since blocked can therefore abort one walk, as a
   freshly found one can in stock, and the next question is a real search.
   The point a path leads to must still be open at the destination (ops.open): a search ends at a point of the
   destination's region that nobody has reserved, and stock reserves exactly that point when the walker arrives
   (reserve_entity_destination.lua:46-71 aborts the action when the point has left the region or is reserved). A crop
   that was harvested or a block somebody reserved since the search is no place to walk to. A first form of this
   memory did not look: field harvests were 31 in its 3-minute leg against 37-59 in six legs without it (2026-11-14).
   What can differ from a fresh search: the path may be up to TTL_S seconds old (stock has the same gap between
   finding a path and walking it), and a 'near' path can be a few cells longer than the shortest one.
]]

local M = {}

M.TTL_S = 5           -- real seconds a solved path stays an answer
M.NEAR = 4            -- cells (Chebyshev) between the asking cell and the path
M.NEAR_SCAN = 48      -- path points from its start that are looked at for the nearest one
M.PER_ENTITY = 8      -- remembered paths per searcher
M.MAX_ENTITIES = 4096

local floor, abs, max, min = math.floor, math.abs, math.max, math.min

local function _zero()
   return { records = 0, from_start = 0, on_path = 0, near = 0, near_no_straight = 0, no_subset = 0, forgotten = 0, swept = 0, full = 0,
            walked = 0, walked_unknown_end = 0, poi_closed = 0 }
end
M.counters = _zero()

local _by, _n = {}, 0   -- searcher id -> array of entries, newest first

-- the cell a point lies in (the nearest whole coordinates, as a figure's grid location)
local function _cell(p)
   return floor(p.x + 0.5), floor(p.y + 0.5), floor(p.z + 0.5)
end
-- one number per cell: x and z within +-32768, y within +-2048 (far beyond any world), exact in a double
local function _key(p)
   if p == nil then return nil end
   local x, y, z = _cell(p)
   return ((x + 32768) * 65536 + (z + 32768)) * 4096 + (y + 2048)
end
M.cell = _key

-- a search by `eid` from `from` found `path` to destination `dst_id` standing on `to`
function M.record(eid, dst_id, from, to, path, now)
   if eid == nil or dst_id == nil or path == nil or type(now) ~= 'number' then return end
   local fk, tk = _key(from), _key(to)
   if fk == nil or tk == nil then return end
   local l = _by[eid]
   if not l then
      if _n >= M.MAX_ENTITIES then M.counters.full = M.counters.full + 1; return end
      l = {}
      _by[eid] = l
      _n = _n + 1
   end
   for i = #l, 1, -1 do
      if l[i].dst == dst_id then table.remove(l, i) end
   end
   table.insert(l, 1, { dst = dst_id, from = fk, to = tk, fin = _key(path:get_finish_point()),
                        poi = path:get_destination_point_of_interest(), path = path, t = now })
   while #l > M.PER_ENTITY do l[#l] = nil end
   M.counters.records = M.counters.records + 1
end

-- the points of a remembered path and where each of its cells first occurs (read once, the first time the path is
-- asked for from a cell other than its start)
local function _points(e)
   if e.pts ~= nil then return e.pts, e.idx end
   local got = e.path:get_points()
   local pts, idx = {}, {}
   for i = 1, #got do
      local p = got[i]
      pts[i] = p
      local k = _key(p)
      if idx[k] == nil then idx[k] = i end
   end
   e.pts, e.idx = pts, idx
   return pts, idx
end

-- the answer to a search by `eid` (the entity `who`) from `from` toward `dst_id` (the entity `dst`) standing on
-- `to`, or nil.
-- ops.open(dst, poi) -> the point the path leads to can still be reserved at the destination,
-- ops.subset(path, i, j), ops.straight(who, from, to) -> path or nil, ops.join({ a, b }) -> path
-- returns path, kind ('start' | 'on_path' | 'near'), age of the remembered path (s)
function M.lookup(eid, from, dst_id, to, now, ops, who, dst)
   local l = _by[eid]
   if not l or type(now) ~= 'number' then return nil end
   local fk, tk = _key(from), _key(to)
   if fk == nil or tk == nil then return nil end
   local e, at_i
   for i = 1, #l do
      local c = l[i]
      if c.dst == dst_id and c.to == tk and now - c.t <= M.TTL_S then e, at_i = c, i; break end
   end
   if not e then return nil end
   if type(ops) == 'table' and ops.open ~= nil and e.poi ~= nil and not ops.open(dst, e.poi) then
      -- the place the path leads to was taken since the search: the path is dropped and the search runs
      table.remove(l, at_i)
      if #l == 0 then _by[eid] = nil; _n = _n - 1 end
      M.counters.poi_closed = M.counters.poi_closed + 1
      return nil
   end
   local age = now - e.t
   if e.from == fk then
      M.counters.from_start = M.counters.from_start + 1
      return e.path, 'start', age
   end
   if type(ops) ~= 'table' then return nil end
   local pts, idx = _points(e)
   local count = #pts
   if count < 2 then return nil end
   local at = idx[fk]
   if at then
      -- the last cell is the end of the path: nothing left to walk from there
      if at >= count then return nil end
      local rest = ops.subset(e.path, at, count)
      if rest == nil then M.counters.no_subset = M.counters.no_subset + 1; return nil end
      M.counters.on_path = M.counters.on_path + 1
      return rest, 'on_path', age
   end
   -- the nearest of the path's first cells on the asker's own level (straight-line nearest; of equally near cells the
   -- one farther along the path)
   local fx, fy, fz = _cell(from)
   local best, best_d
   for i = 1, min(count - 1, M.NEAR_SCAN) do
      local x, y, z = _cell(pts[i])
      if y == fy and max(abs(x - fx), abs(z - fz)) <= M.NEAR then
         local d = (x - fx) * (x - fx) + (z - fz) * (z - fz)
         if best_d == nil or d <= best_d then best, best_d = i, d end
      end
   end
   if not best then return nil end
   local lead = ops.straight(who, from, pts[best])
   if lead == nil then M.counters.near_no_straight = M.counters.near_no_straight + 1; return nil end
   local rest = best == 1 and e.path or ops.subset(e.path, best, count)
   if rest == nil then M.counters.no_subset = M.counters.no_subset + 1; return nil end
   local joined = ops.join({ lead, rest })
   if joined == nil then M.counters.no_subset = M.counters.no_subset + 1; return nil end
   M.counters.near = M.counters.near + 1
   return joined, 'near', age
end

-- a search toward the destination really failed: what was remembered no longer holds
function M.forget(eid, dst_id)
   local l = _by[eid]
   if not l then return end
   for i = #l, 1, -1 do
      if l[i].dst == dst_id then
         table.remove(l, i)
         M.counters.forgotten = M.counters.forgotten + 1
      end
   end
   if #l == 0 then _by[eid] = nil; _n = _n - 1 end
end

-- the searcher starts a walk that ends on `finish`: a remembered path that ends there is the one being walked, or
-- is replaced by it, and is not handed out again. With an unknown end (nil) everything remembered for it goes.
function M.walk_started(eid, finish)
   local l = _by[eid]
   if not l then return end
   local fk = _key(finish)
   if fk == nil then M.counters.walked_unknown_end = M.counters.walked_unknown_end + 1 end
   for i = #l, 1, -1 do
      if fk == nil or l[i].fin == fk then
         table.remove(l, i)
         M.counters.walked = M.counters.walked + 1
      end
   end
   if #l == 0 then _by[eid] = nil; _n = _n - 1 end
end

function M.has(eid) return _by[eid] ~= nil end

function M.sweep(now)
   if type(now) ~= 'number' then return end
   for eid, l in pairs(_by) do
      for i = #l, 1, -1 do
         if now - l[i].t > M.TTL_S then
            table.remove(l, i)
            M.counters.swept = M.counters.swept + 1
         end
      end
      if #l == 0 then _by[eid] = nil; _n = _n - 1 end
   end
end

function M.size() return _n end
function M._reset() _by, _n = {}, 0; M.counters = _zero() end

return M
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 903139a6
