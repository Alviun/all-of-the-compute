--[[
   V-1626 A wall move no longer reads a fixture the same move has already removed (gate v1626_fix, default on; kill
   switch mods.aoc.v1626_fix=false; server with MPGate first, and the client for the same preview).

   WallMap:apply_polygon (the game's lib/building/wall_map.lua:311-360; ACE keeps it) rebuilds a room's walls along a
   new perimeter. For each new segment the local _move_wall_data (:244-270) copies every overlapping old wall into one
   destination: when a tall wall A that holds a lamp F and a low wall B overlap the same segment, A first moves F onto
   the destination, then B's lower height (:248 -> PerimeterWallData:dangerous_set_height, perimeter_wall_data.lua:
   241-254) no longer fits F and removes its data, while A still lists F. A later segment that overlaps A again reads
   F through A:get_fixtures() (:254-256) and the server's get_data asserts 'no data for bid' (building_service.lua:
   144; field 9c565174, 0.98.0, Codex G-1543: 4 of 8 starting edges in the game's own WallMap). The edit stops half
   done. In the other starting orders the same move removes F without an error, and the client's preview removes it
   in all of them.

   Fix: while apply_polygon runs, a wall's get_fixtures hides the fixtures that have no data any more (the building
   service's own has_data is false: removed in this edit, or never there), so the move skips F exactly as the orders
   without an error end; nothing is written, and a fixture with data is never hidden. apply_polygon's last loop never
   reaches F (it was marked retained when A first moved it). Outside apply_polygon get_fixtures is the game's.
   Pinned to the game's two bodies (span and body hash).
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1626'))
local _installed = {}
local _c = { moves = 0, hidden = 0, cell_hidden = 0, mp = 0, delivered = 0 }
V.counters = _c
V._cell_active = false
local _depth = 0

V.PIN_GF = { 'lib/building/perimeter_wall_data.lua', 291, 293, '36e31d05:99' }
V.PIN_AP = { 'lib/building/wall_map.lua', 311, 360, 'ca9b97b5:2265' }

local function _pinned(fn, p)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or d.short_src or ''):gsub('\\', '/'):lower()
   local h = require('patches.thought_icon_guard').body_hash(fn)
   if src:sub(-#p[1]) == p[1] and d.linedefined == p[2] and d.lastlinedefined == p[3] and h == p[4] then return true end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(h)
end
V._pinned = _pinned

local function _receipt()
   if V._cell_active or _c.delivered ~= 0 then return end
   _c.delivered = 1
   pcall(function() log:always('V1626 DELIVERED #1 a wall move skipped a fixture the same edit had already removed') end)
end

local function _pack(...) return { n = select('#', ...), ... } end

function V._wrap_apply(old, server)
   return function(self, ...)
      if server and MPGate.latched() then
         _c.mp = _c.mp + 1
         return old(self, ...)
      end
      _c.moves = _c.moves + 1
      _depth = _depth + 1
      local r = _pack(pcall(old, self, ...))
      _depth = _depth - 1
      if not r[1] then error(r[2], 0) end
      return unpack(r, 2, r.n)
   end
end

function V._wrap_get_fixtures(old)
   return function(self, ...)
      local fx = old(self, ...)
      if _depth == 0 or type(fx) ~= 'table' then return fx end
      local svc = stonehearth.building
      if not svc then return fx end
      local view
      for id in pairs(fx) do
         if not svc:has_data(id) then
            if not view then
               view = {}
               for k, val in pairs(fx) do view[k] = val end
            end
            view[id] = nil
            if V._cell_active then _c.cell_hidden = _c.cell_hidden + 1 else _c.hidden = _c.hidden + 1; _receipt() end
         end
      end
      return view or fx
   end
end

-- exposed for the offline test
function V._install(PWD, WM, server)
   assert(type(PWD) == 'table' and type(WM) == 'table', 'wall classes missing')
   assert(rawget(PWD, '_aoc_v1626_installed') == nil and rawget(WM, '_aoc_v1626_installed') == nil, 'already patched')
   local ok1, why1 = _pinned(rawget(PWD, 'get_fixtures'), V.PIN_GF)
   assert(ok1, 'PerimeterWallData.get_fixtures is not the game\'s pinned body: ' .. tostring(why1))
   local ok2, why2 = _pinned(rawget(WM, 'apply_polygon'), V.PIN_AP)
   assert(ok2, 'WallMap.apply_polygon is not the game\'s pinned body: ' .. tostring(why2))
   rawset(PWD, '_aoc_v1626_installed', true)
   rawset(WM, '_aoc_v1626_installed', true)
   PWD.get_fixtures = V._wrap_get_fixtures(PWD.get_fixtures)
   WM.apply_polygon = V._wrap_apply(WM.apply_polygon, server)
end

function V.install(ctx)
   if _installed[ctx] or (ctx ~= 'server' and ctx ~= 'client') then return end
   _installed[ctx] = true
   if radiant.util.get_config('v1626_fix', true) == false then
      log:always('PATCH v1626_fix SKIPPED %s (kill switch mods.aoc.v1626_fix=false)', ctx)
      return
   end
   local ok, err = pcall(function()
      V._install(radiant.mods.require('stonehearth.lib.building.perimeter_wall_data'),
                 radiant.mods.require('stonehearth.lib.building.wall_map'), ctx == 'server')
   end)
   if ok then pcall(function() require('lib.perf_counters').register('v1626', _c) end) end
   log:always('PATCH v1626_fix %s %s', ok and 'INSTALLED' or 'SKIPPED', ok and (ctx .. ' (a wall move skips a fixture the same edit removed)')
      or (ctx .. ' err=' .. tostring(err)))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 89c0c2ab
