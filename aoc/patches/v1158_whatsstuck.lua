--[[
   V-1158 The mod What's Stuck keeps working after a town gets its hearth (gate v1158_fix, default on; kill switch
   mods.aoc.v1158_fix=false; server, MPGate first; only when What's Stuck is loaded).

   From the voluntary diagnostics (8 installations by 2026-11-16, also in 0.97.0): "whats_stuck_tracker.lua:113:
   attempt to index local 'citizen' (a boolean value)". What's Stuck (Workshop 1489421545, its tracker controller
   whats_stuck:whats_stuck, services/server/whats_stuck/whats_stuck_tracker.lua) checks a player's town every two game
   minutes once the player has opened its window. WhatsStuckTracker:_set_stuck_hearthlings (:80-122) puts the flag
   `no_hearth = true` into its list when the town has no hearth (:87-88), and at the next check walks the previous list
   expecting every entry to be a hearthling record (:112-117, `citizen.time`). When the town has a hearth by then (the
   camp was placed after the window was opened, or a town upgrade replaced the hearth between two checks), the flag is
   indexed and the check raises before it stores the new list (:119). The flag therefore stays, and every later check
   raises the same error for the rest of the session; the items, buildings and enemies parts after it in
   _update_data (:47-54) never run again.

   Fix: an outermost pass-through on the live tracker class's _set_stuck_hearthlings. When the previous list carries the
   flag and the town has a hearth now, the flag is taken out before the mod's body runs, and the check reports a change
   (the "no hearth" notice the window showed is gone), as the mod's own comment at :111 intends for an entry that
   disappeared. Every other call runs the mod's body unchanged. Nothing is saved: the tracker keeps its lists in memory.
   Not installed when What's Stuck is not loaded or its method is not at the known lines.
]]

local MPGate = require 'lib.mp_gate'

local V1158 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1158'))
local _installed = false
local _c = { calls = 0, cleared = 0, still_no_hearth = 0, mp = 0, delivered = 0, cell_cleared = 0 }
V1158.counters = _c
V1158._cell_active = false

V1158.MODULE = 'whats_stuck.services.server.whats_stuck.whats_stuck_tracker'
-- the mod's method at Workshop 1489421545 as downloaded 2026-11-16 (references/third_party/whats_stuck_20261116)
V1158.PIN = { 'whats_stuck_tracker.lua', 80, 122 }

-- whether the player's town has a hearth now (an unreadable town counts as none: the mod's body then runs as is)
local function _has_hearth(player_id)
   local ok, h = pcall(function()
      local town = stonehearth.town:get_town(player_id)
      return town and town:get_hearth()
   end)
   return ok and h ~= nil
end

function V1158._wrap(old)
   return function(self, ...)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return old(self, ...)
      end
      _c.calls = _c.calls + 1
      local cur = rawget(self, '_stuck_hearthlings')
      if type(cur) ~= 'table' or cur.no_hearth ~= true then
         return old(self, ...)
      end
      if not _has_hearth(rawget(self, '_player_id')) then
         _c.still_no_hearth = _c.still_no_hearth + 1
         return old(self, ...)
      end
      cur.no_hearth = nil
      old(self, ...)
      if V1158._cell_active then
         _c.cell_cleared = _c.cell_cleared + 1
      else
         _c.cleared = _c.cleared + 1
         if _c.delivered == 0 then
            _c.delivered = 1
            pcall(function()
               log:always('V1158 DELIVERED #1 What\'s Stuck tracker for %s: the town has a hearth now; the "no hearth" entry was taken out before the check (it raised "attempt to index local \'citizen\' (a boolean value)" at every check)', tostring(rawget(self, '_player_id')))
            end)
         end
      end
      -- the notice the window showed is gone: the list changed
      return true
   end
end

-- the method this guard may sit on: the mod's body at its known lines
function V1158._shape(fn)
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source):gsub('^@', ''):gsub('\\', '/'):lower()
   local p = V1158.PIN
   if src:sub(-#p[1]) == p[1] and d.linedefined == p[2] and d.lastlinedefined == p[3] then return true end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined)
end

function V1158._install_on(T)
   assert(type(T) == 'table', 'tracker class missing')
   assert(rawget(T, '_aoc_v1158') == nil, 'already patched')
   local old = rawget(T, '_set_stuck_hearthlings')
   assert(type(old) == 'function', '_set_stuck_hearthlings missing')
   assert(type(rawget(T, '_update_data')) == 'function' and type(rawget(T, '_get_hearthling_struct')) == 'function', 'tracker shape changed')
   local ok, where = V1158._shape(old)
   assert(ok, '_set_stuck_hearthlings is not at its known lines: ' .. tostring(where))
   rawset(T, '_aoc_v1158', true)
   rawset(T, '_set_stuck_hearthlings', V1158._wrap(old))
end

function V1158.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v1158_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v1158_fix', true) == false then
      log:always('PATCH v1158_fix SKIPPED (kill switch mods.aoc.v1158_fix=false)')
      return
   end
   if type(rawget(_G, 'whats_stuck')) ~= 'table' then
      log:always('PATCH v1158_fix SKIPPED (What\'s Stuck not loaded)')
      return
   end
   local ok, err = pcall(function() V1158._install_on(radiant.mods.require(V1158.MODULE)) end)
   if ok then pcall(function() require('lib.perf_counters').register('v1158', _c) end) end
   log:always('PATCH v1158_fix %s', ok and 'INSTALLED (What\'s Stuck: a town that got its hearth no longer raises "citizen (a boolean value)" at every check; MP keeps the mod)'
      or ('SKIPPED err=' .. tostring(err)))
end

return V1158
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file ec5f49c4
