--[[
   V-386 fault-injection cell (gate v386_faultcell, default OFF;
   DISPOSABLE WORLDS ONLY -- one boot per fault point, driven by the
   R27-class shell runner). G-602/G-605 closure matrix arms 4-6: a
   fault at task-create, in the tile body (first/mid), at water
   placement, or in a completion step must leave the wired epoch
   TERMINALLY failed with the ORIGINAL error rethrown, and every
   later start/new_game/completion must be rejected/blocked.

   Fault point via v386_fault_point:
     task_create  : _run_async wrapper throws before task creation
     tile_first   : _generate_tile_internal throws on call #1
     tile_mid     : ... on call #13 (mid 5x5 radius sweep)
     water        : _add_water_bodies throws
     foreign_seam : replaces new_game_command with a foreign closure
                    BEFORE v386_live -- the atomic install must SKIP
                    with zero partial wrappers (G-614 polarity)
     completion   : GameCreationService.on_world_generation_complete's
                    delegate throws (injected below v386_live's wrap)
   The injectors sit UNDER v386_live's wraps (installed before it in
   the entry) so the live module's fault owning is what gets proven.
]]

local V386F = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v386fault'))
local _installed = false

local function _sha()
   return tostring(radiant.util.get_config('v386_sha', 'nosha'))
end

local function _install()
   local point = tostring(radiant.util.get_config('v386_fault_point', 'tile_first'))
   local WG = radiant.mods.require('stonehearth.services.server.world_generation.world_generation_service')
   local GC = radiant.mods.require('stonehearth.services.server.game_creation.game_creation_service')
   assert(type(WG) == 'table' and type(GC) == 'table', 'services saknas')
   assert(rawget(WG, '_sperf_v386f') == nil, 'already injected')
   WG._sperf_v386f = true

   local function boom()
      error('V386FAULT:' .. point, 0)
   end

   if point == 'task_create' then
      local old = WG._run_async
      WG._run_async = function(self, fn, ...)
         -- Only the first owned create faults; the injector then
         -- disarms so a (forbidden) retry would be visible as a
         -- SECOND task rather than an eternal fault.
         WG._run_async = old
         boom()
      end
   elseif point == 'tile_first' or point == 'tile_mid' then
      local target = point == 'tile_first' and 1 or 13
      local n = 0
      local old = WG._generate_tile_internal
      WG._generate_tile_internal = function(self, ...)
         n = n + 1
         if n == target then
            boom()
         end
         return old(self, ...)
      end
   elseif point == 'water' then
      local old = WG._add_water_bodies
      assert(type(old) == 'function', '_add_water_bodies saknas')
      WG._add_water_bodies = function(self, ...)
         boom()
      end
   elseif point == 'foreign_seam' then
      -- G-614 polarity arm: a foreign body on ONE seam must make the
      -- ATOMIC install SKIP with zero partial wrappers (marker nil).
      local old = GC.new_game_command
      GC.new_game_command = function(self, session, response, ...)
         return old(self, session, response, ...)
      end
      radiant.set_realtime_timer('aoc v386 foreign assert', 20000, function()
         local okA, errA = pcall(function()
            assert(rawget(GC, '_sperf_v386l') == nil,
               'liven wrappade over foreign seam')
            local d = debug.getinfo(GC.generate_start_location_command, 'S')
            local src = tostring(d.source):gsub('^@', ''):gsub('\\', '/'):lower()
            assert(src:find('game_creation_service', 1, true) ~= nil,
               'partial wrapper pa startkommandot')
         end)
         if okA then
            log:always('V386FAULT FOREIGN-SKIP PASS (atomisk install vagrade; inga partiella wrappers)')
         else
            log:always('V386FAULT FOREIGN-SKIP FAIL err=%s', tostring(errA))
         end
      end)
   elseif point == 'completion' then
      -- Inject UNDER v386_live's completion wrap: v386_live installs
      -- AFTER this module, so wrapping here puts the fault inside
      -- the finalizing bracket exactly like a real ACE/stock throw.
      local old = GC.on_world_generation_complete
      GC.on_world_generation_complete = function(self, ...)
         boom()
      end
   else
      error('okand fault_point: ' .. point)
   end

   log:always('V386FAULT INSTALLED point=%s sha=%s (injektor UNDER v386_live)', point, _sha())
end

function V386F.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v386_faultcell', false) ~= true then
      return
   end
   local ok, err = pcall(_install)
   if not ok then
      log:always('V386FAULT SKIPPED err=' .. tostring(err))
   end
end

return V386F
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 6b874a4b
