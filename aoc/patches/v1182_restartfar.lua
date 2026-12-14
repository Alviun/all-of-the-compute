--[[
   V-1182 (gate v1182_restart_fix, default OFF; true turns it on): a running path search is not thrown away after
   two tiles of walking. Measured 2026-11-17 on Cyber's 105-citizen save (cells_fix_20261117_093952, four windows of
   136 s each way, alternating): a third fewer A* jobs (2 104 against 3 165 a minute) but A* steps only 7 % lower
   (3.43 against 3.69 million a minute, inside a window-to-window spread of 2 to 19 million) and the server's core
   tick unchanged (22.0 against 21.4 %): the restarts were stopped early and cheap; the steps are in searches that
   finish. No gain shown, so it stays off.

   A search toward an entity that starts "from here" (not thinking ahead) puts a grid trace on the walker; the base
   game's _on_position_changed (find_path_to_entity.lua:144-168) restarts the whole A* from the new spot as soon as
   the walker is more than two tiles from where the search began. A walker on an errand moves those two tiles in well
   under a second, so in a large town a far search is started over and over and seldom finishes while the walk goes
   on: the search census of 2026-11-16 (two-player Serene Cyberguard copy) booked 75 % of all A* steps to searches run
   again toward a target the same searcher already had a path to, 68.5 % of the steps in this action.
   A path that starts a few tiles behind the walker is something the base game already follows: FollowPath's
   _get_full_path (follow_path.lua:358-398) walks to the nearest point of the path (a direct path, or a short sync
   search) and goes on from there, which is what happens today whenever a search finishes while the walker keeps
   walking. Here the restart waits until the walker is more than `v1182_restart_tiles` (default 8) tiles from the
   search's start, on the same level; beyond that, or on another level, the base game's body restarts as before. Guard
   outside the pinned body; multiplayer latch first. A runtime switch (drive v1182r_set) serves the A/B measurement.
   V-1210: after a load, thousands of searches run at once and each takes long, so the two-tile restart throws away a
   third of the A* steps (census cells_fix_20261117_172450); that is the case this guard is measured for.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1182r'))

local _installed = false
local _c = { calls = 0, kept = 0, passed = 0, level = 0, delivered = 0 }
V.counters = _c
V._cell_active = false
V.on = true          -- the runtime switch (drive v1182r_set); the kill switch decides whether anything is installed
V.tiles = 8

V.PIN = { 'stonehearth/ai/actions/find_path_to_entity.lua', 144, 168, 'a8aa602e:1098' }

V._deps = {
   body_hash = function(fn) return require('patches.thought_icon_guard').body_hash(fn) end,
   location = function(e) return radiant.entities.get_world_grid_location(e) end,
}

local function _pinned(fn, pin)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   local h = V._deps.body_hash(fn)
   if src:sub(-#pin[1]) == pin[1] and d.linedefined == pin[2] and d.lastlinedefined == pin[3] and h == pin[4] then return true end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(h)
end

-- true when the walker is still within `V.tiles` of the running search's start and on its level (the restart is left
-- out); on another level FollowPath would not join the path (follow_path.lua:369-374 unsticks and gives it up)
function V._keep(self)
   local dst = self._destination
   if not dst or not dst:is_valid() or not self._location or not self._entity then return false end
   local cur = V._deps.location(self._entity)
   if not cur then return false end
   if cur.y ~= self._location.y then
      _c.level = _c.level + 1
      return false
   end
   return cur:distance_to(self._location) <= V.tiles
end

function V.wrap(orig)
   return function(self, ai)
      if V.on and not MPGate.latched() then
         _c.calls = _c.calls + 1
         local ok, keep = pcall(V._keep, self)
         if ok and keep then
            _c.kept = _c.kept + 1
            if not V._cell_active and _c.delivered == 0 then
               _c.delivered = 1
               pcall(function() log:always('V1182R DELIVERED #1 a running path search went on while its walker moved a few tiles, instead of starting over') end)
            end
            return
         end
         _c.passed = _c.passed + 1
      end
      return orig(self, ai)
   end
end

function V.install_on(F)
   assert(type(F) == 'table' and rawget(F, '_aoc_v1182r') == nil, 'class missing or already patched')
   local orig = F._on_position_changed
   local ok, why = _pinned(orig, V.PIN)
   assert(ok, '_on_position_changed is not the pinned base game body: ' .. tostring(why))
   rawset(F, '_aoc_v1182r', true)
   F._on_position_changed = V.wrap(orig)
end

function V.state()
   local s = { on = V.on and 1 or 0, tiles = V.tiles }
   for k, v in pairs(_c) do s[k] = v end
   return s
end

function V._reset()
   _installed = false
   for k in pairs(_c) do _c[k] = 0 end
   V.on, V.tiles = true, 8
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v1182_restart_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v1182_restart_fix', false) ~= true then
      log:always('PATCH v1182_restart_fix SKIPPED (default off; mods.aoc.v1182_restart_fix=true turns it on)')
      return
   end
   local tiles = tonumber(radiant.util.get_config('v1182_restart_tiles', 8)) or 8
   V.tiles = math.max(3, math.min(32, math.floor(tiles)))
   local ok, err = pcall(function()
      V.install_on(radiant.mods.require('stonehearth.ai.actions.find_path_to_entity'))
   end)
   if ok then
      log:always('PATCH v1182_restart_fix INSTALLED (a running path search restarts only after its walker is more than %d tiles from its start, not 2)', V.tiles)
   else
      log:always('PATCH v1182_restart_fix SKIPPED err=%s', tostring(err))
   end
   pcall(function() require('lib.perf_counters').register('v1182r', _c) end)
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 07c8ea8b
