--[[
   CR-346 build-plan census (gate cr346b_census, default off; server; no product change). V-1022 needs the shape of real
   Build2 dependency graphs: for every _add_dependency call that reaches the cycle DFS (R-185's duplicate edge excluded),
   whether its two endpoints are in different weakly connected components of the job's graph (then no directed path can
   join them and a certificate could skip the DFS), and how many inverse edges the DFS walks. The outermost pass-through
   on BuildingPieceDependenciesJob._add_dependency (installed after R-185) keeps the original call, returns and errors;
   it never replaces _contains_cycle (R-185 compares that slot to stock). Components are tracked per inverse-dependency
   table with a union-find seeded from its existing edges; the DFS count replays the stock walk read-only.
   One CR346B row every 60 real seconds with totals.
]]

local CR346B = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('cr346b'))
local _installed = false
local _c = { calls = 0, dupes = 0, dfs = 0, cross = 0, same = 0, dfs_edges = 0, cross_edges = 0, same_edges = 0,
             accepted = 0, rejected = 0, graphs = 0, faults = 0 }
CR346B.counters = _c
local _uf = setmetatable({}, { __mode = 'k' })   -- inverse table -> { parent = {} }

local function _find(p, x)
   local r = x
   while p[r] ~= nil and p[r] ~= r do r = p[r] end
   while p[x] ~= nil and p[x] ~= r do local n = p[x]; p[x] = r; x = n end
   return r
end

local function _graph(inv)
   local g = _uf[inv]
   if g then return g end
   g = { parent = {} }
   _uf[inv] = g
   _c.graphs = _c.graphs + 1
   for a, deps in pairs(inv) do
      if g.parent[a] == nil then g.parent[a] = a end
      for b in pairs(deps) do
         if g.parent[b] == nil then g.parent[b] = b end
         local ra, rb = _find(g.parent, a), _find(g.parent, b)
         if ra ~= rb then g.parent[ra] = rb end
      end
   end
   return g
end

-- the stock DFS (building_piece_dependencies_job.lua 121-144) replayed read-only: inverse edges looked at
local function _dfs_edges(inv, piece_id, new_piece_id)
   local visited, n = {}, 0
   local function walk(id)
      local row = inv[id]
      if not row then return false end
      if row[new_piece_id] then return true end
      for nid in pairs(row) do
         n = n + 1
         if not visited[nid] then
            visited[nid] = true
            if walk(nid) then return true end
         end
      end
      return false
   end
   walk(piece_id)
   return n
end

local function _install()
   local BPD = radiant.mods.require('stonehearth.components.building2.plan.jobs.building_piece_dependencies_job')
   assert(type(BPD) == 'table' and type(BPD._add_dependency) == 'function', '_add_dependency missing')
   local inner = BPD._add_dependency
   BPD._add_dependency = function(self, deps, inv, dependency_id, dependency, piece_id, piece)
      local kind, edges
      pcall(function()
         _c.calls = _c.calls + 1
         local fwd = deps[piece_id]
         local row = inv[dependency_id]
         if type(fwd) == 'table' and fwd[dependency_id] == dependency and type(row) == 'table' and row[piece_id] == piece then
            kind = 'dupe'
            return
         end
         local g = _graph(inv)
         if g.parent[piece_id] == nil then g.parent[piece_id] = piece_id end
         if g.parent[dependency_id] == nil then g.parent[dependency_id] = dependency_id end
         kind = (_find(g.parent, piece_id) ~= _find(g.parent, dependency_id)) and 'cross' or 'same'
         edges = _dfs_edges(inv, piece_id, dependency_id)
      end)
      local r = { inner(self, deps, inv, dependency_id, dependency, piece_id, piece) }
      pcall(function()
         if kind == 'dupe' then
            _c.dupes = _c.dupes + 1
         elseif kind then
            _c.dfs = _c.dfs + 1
            _c[kind] = _c[kind] + 1
            _c.dfs_edges = _c.dfs_edges + edges
            _c[kind .. '_edges'] = _c[kind .. '_edges'] + edges
            if r[1] then
               _c.accepted = _c.accepted + 1
               local g = _graph(inv)
               local ra, rb = _find(g.parent, piece_id), _find(g.parent, dependency_id)
               if ra ~= rb then g.parent[ra] = rb end
            else
               _c.rejected = _c.rejected + 1
            end
         end
      end)
      return unpack(r)
   end
   radiant.set_realtime_interval('aoc cr346b census', 60000, function()
      pcall(function()
         log:always('CR346B calls=%d dupes=%d dfs=%d cross=%d same=%d dfs_edges=%d cross_edges=%d same_edges=%d accepted=%d rejected=%d graphs=%d',
            _c.calls, _c.dupes, _c.dfs, _c.cross, _c.same, _c.dfs_edges, _c.cross_edges, _c.same_edges, _c.accepted, _c.rejected, _c.graphs)
      end)
   end)
end

function CR346B.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('cr346b_census', false) ~= true then return end
   local ok, err = pcall(_install)
   log:always('PATCH cr346b_census %s', ok and 'INSTALLED (read-only: V-1022 build dependency edges by component)' or ('SKIPPED err=' .. tostring(err)))
end

return CR346B
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 6f7173ad
