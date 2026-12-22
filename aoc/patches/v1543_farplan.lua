--[[
   V-1543 A building whose parts lie far outside the world fails its plan at once instead of stopping the server (gate
   v1543_fix, default on; kill switch mods.aoc.v1543_fix=false; server, with and without ACE; MPGate first).

   A player's save (Vaan1310, 2026-12-10) held six fence buildings, placed and never started, whose 100 fixture blueprints
   each lie at y = -999 999 919. Pressing Build plans them: stock BlueprintsToBuildingPiecesJob:clone_nav_grid
   (stonehearth/components/building2/plan/jobs/blueprints_to_building_pieces_job.lua:429-461; ACE does not replace it)
   grows the building's bounds to y -1000..1000 and clones the nav grid, reflows its topology and reads its regions
   over the whole span, about a billion blocks high here, in synchronous native calls. Measured in his save: the server
   stood still 34-53 s per press, with and without AOC, and every plan then failed (no root, no reachable piece), so the
   building went back to NONE with PLANNING_ERROR_GENERIC and no red boxes. A building with parts both in the world and
   down there spans the distance between them as well; his game froze for minutes and ran out of memory.

   Fix: a wrapper on the live class's clone_nav_grid. When any corner of the building's bounds lies more than FAR
   blocks from the origin on any axis (no world reaches that far, so no part there can be supported or reached), the
   job signals failure without a payload, as find_root_point (:420-422) does, and returns before the clone. The
   sequence (persistent_job_sequence.lua:36-41) fails with the child's empty payload and Building's _on_plan_job_failed
   does what it does after the stock failure: no red box, structures and fixtures destroyed, status NONE,
   PLANNING_ERROR_GENERIC. Every other building runs the stock body.
   Underground Building (lib/reseat.lua, outer) wraps clone_nav_grid and, for a building it counts as underground, runs
   its own copy of the stock body without calling the function it wrapped. This fix therefore sits outside that wrapper:
   at install when the mod patched first, and again at the first game loop when the mod patched after AOC (the
   wrapper then holds this fix inside, which stays and only checks the same bounds twice). reseat_fix=false: refused.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1543'))
local _installed = false
local _c = { calls = 0, failed_far = 0, mp = 0, faults = 0, delivered = 0 }
V.counters = _c
V._cell_active = false

V.FAR = 1000000
local CLASS = 'stonehearth.components.building2.plan.jobs.blueprints_to_building_pieces_job'
local FILE = 'stonehearth/components/building2/plan/jobs/blueprints_to_building_pieces_job.lua'
V.PIN = { FILE, 429, 461, '257a0a13:1935' }

local function _ends_with_path(src, suffix)
   if src == suffix then return true end
   local n = #suffix
   return #src > n and src:sub(-n) == suffix and src:sub(-n - 1, -n - 1) == '/'
end

function V.pin_ok(fn, p)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or d.short_src or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   if not (_ends_with_path(src, p[1]) and d.linedefined == p[2] and d.lastlinedefined == p[3]) then
      return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined)
   end
   local h, why = require('patches.v630_legacylist').body_hash(fn)
   if h ~= p[4] then return false, 'body ' .. tostring(h or why) .. ' pinned ' .. p[4] end
   return true
end

-- the farthest coordinate of the bounds from the origin, or nil when it cannot be read
function V.reach(bounds)
   local ok, r = pcall(function()
      local lo, hi = bounds.min, bounds.max
      return math.max(math.abs(lo.x), math.abs(lo.y), math.abs(lo.z), math.abs(hi.x), math.abs(hi.y), math.abs(hi.z))
   end)
   if ok and type(r) == 'number' then return r end
   return nil
end

function V._make(orig)
   return function(self, ...)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return orig(self, ...)
      end
      _c.calls = _c.calls + 1
      local sv = rawget(self, '_sv')
      local reach = sv and V.reach(sv._building_bounds)
      if reach == nil then
         _c.faults = _c.faults + 1
         return orig(self, ...)
      end
      if reach <= V.FAR then
         return orig(self, ...)
      end
      _c.failed_far = _c.failed_far + 1
      if not V._cell_active and _c.delivered == 0 then
         _c.delivered = 1
         pcall(function()
            log:always('V1543 DELIVERED #1 a building with parts %d blocks from the world origin failed its plan at once instead of copying the nav grid over them', reach)
         end)
      end
      -- At this stage the job holds no building piece and no nav grid yet; marked consumed, its destroy (:94-99) does
      -- not call destroy_nav_grid without a grid. The sequence then fails with an empty payload, as after :421.
      sv._consumed = true
      self:signal_failure()
   end
end

V._ours = setmetatable({}, { __mode = 'k' })
V.where = ''

-- the listed wrapper this fix may wrap from outside (Underground Building), or nil
local function _outer(fn)
   local w = require('lib.reseat').known(fn)
   return (w and w.outer) and w or nil
end

function V._install(C)
   assert(type(C) == 'table', 'BlueprintsToBuildingPiecesJob class missing')
   assert(rawget(C, '_aoc_v1543') == nil, 'already patched')
   local orig = rawget(C, 'clone_nav_grid')
   local ok, why = V.pin_ok(orig, V.PIN)
   local w = (not ok) and _outer(orig) or nil
   assert(ok or w, 'clone_nav_grid is not the pinned stock body: ' .. tostring(why))
   local f = V._make(orig)
   V._ours[f] = true
   V.where = w and ('; outside ' .. w.mod .. '\'s wrapper') or ''
   rawset(C, 'clone_nav_grid', f)
   rawset(C, '_aoc_v1543', true)
end

-- After every mod has patched: a listed wrapper put over this fix after AOC's install gets this fix outside it again,
-- once. Answers true when it wrapped.
function V._outer_again(C)
   local cur = rawget(C, 'clone_nav_grid')
   if V._ours[cur] then return false end
   local w = _outer(cur)
   if not w then return false end
   local f = V._make(cur)
   V._ours[f] = true
   rawset(C, 'clone_nav_grid', f)
   pcall(function() log:always('PATCH v1543_fix INSTALLED (again outside %s\'s wrapper, which patched after AOC)', w.mod) end)
   return true
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1543_fix', true) == false then
      log:always('PATCH v1543_fix SKIPPED (kill switch mods.aoc.v1543_fix=false)')
      return
   end
   local C = nil
   local ok, err = pcall(function() C = radiant.mods.require(CLASS); V._install(C) end)
   if ok then
      pcall(function() require('lib.perf_counters').register('v1543', _c) end)
      pcall(function() radiant.on_game_loop_once('aoc v1543 outside a later wrapper', function() pcall(V._outer_again, C) end) end)
   end
   log:always('PATCH v1543_fix %s', ok and ('INSTALLED (a building with parts more than ' .. V.FAR
      .. ' blocks from the world origin fails its plan before the nav grid copy; MP runs the stock body' .. V.where .. ')')
      or ('SKIPPED (' .. tostring(err) .. ')'))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 3b522b14
