--[[
   V-386 live wiring (gate v386_fix, default ON per the C-545 release
   decision, G-622-approved; explicit false is the kill switch; the binding
   reject-only + sticky-failed form from
   research/V386_REJECT_ONLY_STICKY_FAILURE_READBACK_2026-08-28.md).

   Worldgen is the process's one-shot transition: duplicate or stale
   start requests can mutate the same tiles, hit assertions, null the
   only job handle and produce multiple game-IDs/starts/completion
   events against already-consumed one-shot listeners. There is no
   legitimate product path for a queued second generation, and after
   the first mutating phase there is no rollback -- so the ONLY
   source-compatible policy is:

     - same owner while running/finalizing: no-op ack, no new task;
     - different owner, stale epoch, or any request after
       complete/failed: reject, never queue;
     - any fault after task creation: the owner is TERMINALLY failed,
       the first error is preserved and rethrown verbatim; recovery
       is a new process, never a new epoch in the damaged world.

   Seams (live classes, wrapped after ACE's merge; ACE wraps
   on_world_generation_complete and our wrap goes on top so the
   running->finalizing->complete bracket surrounds the full ACE+stock
   chain):
     GameCreationService.new_game_command        (epoch mint + reroll guard)
     GameCreationService.generate_start_location_command  (reject-only gate)
     WorldGenerationService._run_async           (task/body fault owning)
     GameCreationService.on_world_generation_complete     (exact-once)

   Microworld's direct on_world_generation_complete() and every other
   path with NO armed V-386 owner delegates pure stock/ACE untouched.

   Addendum 2026-12-11 (Extra Map Options, on at 289 of 353 installs): the
   mod mixes its own new_game_command into the class, the game's body plus
   an eighth argument it keeps in self._extra_map_options. With the mod's
   handler first the install met that copy and refused all four seams
   (124 installs); with AOC first the copy replaced the epoch wrapper and
   every start ran unarmed (106 installs). The copy is now a listed body
   (lib/reseat.lua RS.BODIES: file, line span and string.dump hash of
   version 25.1.8): the install accepts it in the slot and the epoch
   wrapper goes on top, also when the mod mixes it in afterwards (RS.over).
   The wrapper hands every argument on and stamps the returned map_info,
   which the mod's settlement screen sends back as the game's does. Any
   other body in the slot still refuses; mods.aoc.reseat_fix=false refuses
   the listed copy too.
]]

local V386L = {}

local RS = require 'lib.reseat'

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v386live'))
local _installed = false

-- Process-lifetime state machine: idle -> running -> finalizing ->
-- complete | failed (both terminal for this service process).
local S = {
   state = 'idle',
   epoch = 0,          -- minted per successful new_game_command
   armed_epoch = nil,  -- epoch the current generation belongs to
   owner = nil,        -- { epoch, cx, cy }
   first_error = nil,
}
V386L._state = S

local _c = { minted = 0, starts = 0, noop_acks = 0, rejects = 0,
             stale_rejects = 0, reroll_rejects = 0, completions = 0,
             blocked_completions = 0, faults = 0, err = 0,
             unarmed_passthrough = 0 }
V386L.counters = _c
local UNARMED_LOG_CAP = 3   -- bounded receipt rows for the unarmed path

local function _fail(where, err)
   S.state = 'failed'
   if S.first_error == nil then
      S.first_error = tostring(err)
   end
   _c.faults = _c.faults + 1
   log:always('V386LIVE FAILED terminal where=%s err=%s', where, tostring(err))
end

local function _same_owner(cx, cy, epoch)
   return S.owner ~= nil and S.owner.epoch == epoch
      and S.owner.cx == cx and S.owner.cy == cy
end

-- New-game wrapper (exposed for the offline cell and for lib/reseat.lua's
-- over()): old_new_game is the game's body or a listed copy of it.
function V386L._make_new_game(old_new_game)
   return function(self, session, response, ...)
      -- Reroll/new_game is legal ONLY while idle (a reroll while the
      -- tile task runs would replace seed/blueprint/RNG under it).
      -- R27 hygiene: a contract rejection answers through
      -- response:reject, never error() -- the binding error-block
      -- count must not carry intentional rejects as crash blocks.
      if S.state ~= 'idle' then
         _c.reroll_rejects = _c.reroll_rejects + 1
         log:always('V386LIVE REJECT new_game state=%s', S.state)
         response:reject({ error = 'v386_rejected_new_game_' .. S.state })
         return
      end
      local ret = old_new_game(self, session, response, ...)
      -- Mint the monotone transient epoch; the authoritative copy
      -- stays here, the client only echoes it back via map_info.
      S.epoch = S.epoch + 1
      S.armed_epoch = S.epoch
      _c.minted = _c.minted + 1
      if type(ret) == 'table' and type(ret.map_info) == 'table' then
         ret.map_info.aoc_v386_epoch = S.epoch
      end
      log:always('V386LIVE EPOCH minted=%d', S.epoch)
      return ret
   end
end

-- Start-command wrapper (exposed for the offline cell). G-735 / V-386
-- reopened: a third-party new-game body (Extra Map Options mixes its own
-- new_game_command in AFTER AOC's install) never passes the epoch mint, so
-- an idle+unarmed start is the stock flow, not a stale reroll: delegate
-- exactly once with no owner/state mutation and no pre-resolve/reject; the
-- original return value and any thrown error pass through unchanged. The
-- epoch equality check is kept whenever an epoch HAS been minted.
function V386L._make_start(old_start)
   return function(self, session, response, cx, cy, map_info, ...)
      local epoch = type(map_info) == 'table' and map_info.aoc_v386_epoch or nil
      if S.state == 'idle' and S.armed_epoch == nil then
         _c.unarmed_passthrough = _c.unarmed_passthrough + 1
         if _c.unarmed_passthrough <= UNARMED_LOG_CAP then
            log:always('V386LIVE UNARMED passthrough #%d (no epoch minted in this VM; cx=%s cy=%s epoch=%s) -> stock',
               _c.unarmed_passthrough, tostring(cx), tostring(cy), tostring(epoch))
         end
         return old_start(self, session, response, cx, cy, map_info, ...)
      end
      if S.state == 'running' or S.state == 'finalizing' then
         if _same_owner(cx, cy, epoch) then
            -- Same semantic request coalesces to a no-op ack.
            _c.noop_acks = _c.noop_acks + 1
            log:always('V386LIVE NOOP-ACK samma owner (epoch=%s cx=%s cy=%s)',
               tostring(epoch), tostring(cx), tostring(cy))
            response:resolve({})
            return
         end
         _c.rejects = _c.rejects + 1
         log:always('V386LIVE REJECT start under %s (annan owner)', S.state)
         response:reject({ error = 'v386_rejected_in_flight' })
         return
      end
      if S.state == 'complete' or S.state == 'failed' then
         _c.rejects = _c.rejects + 1
         log:always('V386LIVE REJECT start efter %s', S.state)
         response:reject({ error = 'v386_rejected_terminal' })
         return
      end
      -- idle with a minted epoch: the request must carry the CURRENT
      -- epoch; stale map_info is rejected before location/RNG/blueprint/
      -- task mutation.
      if epoch ~= S.armed_epoch then
         _c.stale_rejects = _c.stale_rejects + 1
         log:always('V386LIVE REJECT stale epoch=%s (current=%s)',
            tostring(epoch), tostring(S.armed_epoch))
         response:reject({ error = 'v386_stale_epoch' })
         return
      end
      -- Commit synchronously BEFORE generate_tiles/_run_async.
      S.owner = { epoch = epoch, cx = cx, cy = cy }
      S.state = 'running'
      _c.starts = _c.starts + 1
      log:always('V386LIVE RUNNING epoch=%d cx=%s cy=%s', epoch, tostring(cx), tostring(cy))
      local ok, err = pcall(old_start, self, session, response, cx, cy, map_info, ...)
      if not ok then
         -- Task creation faulted: terminally failed, error verbatim.
         _fail('start_command', err)
         error(err, 0)
      end
   end
end

-- Task wrapper (exposed for the offline cell): only an armed running owner
-- takes fault ownership; everything else is pure stock passthrough.
function V386L._make_run_async(old_run_async)
   return function(self, fn, ...)
      if S.state ~= 'running' then
         -- No armed owner: pure stock passthrough (microworld, EMO etc.).
         return old_run_async(self, fn, ...)
      end
      local wrapped = function(...)
         local ok, err = pcall(fn, ...)
         if not ok then
            -- Body fault after possible terrain mutation: terminal.
            _fail('task_body', err)
            error(err, 0)
         end
      end
      local ok, err = pcall(old_run_async, self, wrapped, ...)
      if not ok then
         _fail('task_create', err)
         error(err, 0)
      end
   end
end

-- Completion wrapper (exposed for the offline cell): unowned completions
-- delegate stock/ACE untouched; an owned generation completes exactly once.
function V386L._make_complete(old_complete)
   return function(self, ...)
      if S.owner == nil then
         -- Unowned path (microworld direct completion, EMO): pure stock.
         return old_complete(self, ...)
      end
      if S.state ~= 'running' then
         -- Second/late/foreign completion for an owned generation is
         -- NOT delegated: one game-ID, one start_game, one event.
         _c.blocked_completions = _c.blocked_completions + 1
         log:always('V386LIVE BLOCKED completion state=%s', S.state)
         return
      end
      S.state = 'finalizing'
      local ok, err = pcall(old_complete, self, ...)
      if not ok then
         -- Reached side effects must not be replayed; terminal.
         _fail('completion', err)
         error(err, 0)
      end
      S.state = 'complete'
      _c.completions = _c.completions + 1
      log:always('V386LIVE COMPLETE epoch=%d (exakt en completion)', S.owner.epoch)
   end
end

local function _install()
   local GC = radiant.mods.require('stonehearth.services.server.game_creation.game_creation_service')
   local WG = radiant.mods.require('stonehearth.services.server.world_generation.world_generation_service')
   assert(type(GC) == 'table' and type(WG) == 'table', 'services saknas')
   assert(rawget(GC, '_sperf_v386l') == nil, 'already wired')
   -- G-614: ATOMIC install with full normalized source guards over
   -- ALL FOUR seams BEFORE any wrap commits. Accepted owners are the
   -- exact stock/ACE forms; any unknown/3P body fails the whole
   -- install closed (clean SKIP, zero partial wrappers). The wrap
   -- assignments below are plain writes after every assert, so a
   -- passed preflight commits all-or-nothing.
   -- G-620: per-METHOD exact owner (suffix + line span) -- a shared
   -- owner set without spans was not exact. ACE overrides ONLY the
   -- completion method.
   local STOCK_GC = 'services/server/game_creation/game_creation_service.lua'
   local ACE_GC = 'monkey_patches/ace_game_creation_service.lua'
   local STOCK_WG = 'services/server/world_generation/world_generation_service.lua'
   local function _owner_ok(fn, owners)
      if type(fn) ~= 'function' then return false end
      local d = debug.getinfo(fn, 'S')
      local src = tostring(d.source):gsub('^@', ''):gsub('\\', '/'):lower()
      for _, o in ipairs(owners) do
         if src:sub(-#o.sfx) == o.sfx
               and d.linedefined == o.lo and d.lastlinedefined == o.hi then
            return true
         end
      end
      return false
   end
   -- new_game_command: the game's body, or a mod's copy of it that
   -- lib/reseat.lua lists by file, span and hash (Extra Map Options)
   local copy = RS.known_copy(GC.new_game_command)
   if copy ~= nil and copy.src:sub(-#STOCK_GC) ~= STOCK_GC then copy = nil end
   assert(copy ~= nil or _owner_ok(GC.new_game_command,
      { { sfx = STOCK_GC, lo = 162, hi = 182 } }), 'new_game_command foreign')
   assert(_owner_ok(GC.generate_start_location_command,
      { { sfx = STOCK_GC, lo = 525, hi = 539 } }),
      'generate_start_location_command foreign')
   assert(_owner_ok(GC.on_world_generation_complete,
      { { sfx = STOCK_GC, lo = 193, hi = 203 },
        { sfx = ACE_GC, lo = 41, hi = 45 } }),
      'on_world_generation_complete foreign')
   assert(_owner_ok(WG._run_async,
      { { sfx = STOCK_WG, lo = 477, hi = 483 } }), '_run_async foreign')
   GC._sperf_v386l = true

   GC.new_game_command = V386L._make_new_game(GC.new_game_command)
   -- a listed copy mixed in after this install gets the epoch wrapper
   -- again, once per copy (lib/late_mixin.lua calls after_mixin)
   RS.over('v386_fix', GC, 'new_game_command', V386L._make_new_game, GC.new_game_command,
      function(msg) log:always('%s', msg) end)

   local old_start = GC.generate_start_location_command
   GC.generate_start_location_command = V386L._make_start(old_start)

   local old_run_async = WG._run_async
   WG._run_async = V386L._make_run_async(old_run_async)

   local old_complete = GC.on_world_generation_complete
   GC.on_world_generation_complete = V386L._make_complete(old_complete)

   log:always('PATCH v386_fix INSTALLED (reject-only epoch on the real seams; sticky terminal failure; unarmed start -> stock%s)',
      copy and ('; new_game_command is the listed copy of ' .. copy.mod) or '')
   radiant.events.listen_once(radiant, 'aoc:benchmark:complete', function()
      log:always('V386LIVE FINAL state=%s minted=%d starts=%d noop_acks=%d rejects=%d stale_rejects=%d reroll_rejects=%d completions=%d blocked_completions=%d faults=%d unarmed_passthrough=%d err=%d',
         S.state, _c.minted, _c.starts, _c.noop_acks, _c.rejects,
         _c.stale_rejects, _c.reroll_rejects, _c.completions,
         _c.blocked_completions, _c.faults, _c.unarmed_passthrough, _c.err)
   end)
end

function V386L.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v386_fix', true) ~= true then
      log:always('PATCH v386_fix SKIPPED (gate off)')
      return
   end
   local ok, err = pcall(_install)
   if not ok then
      log:always('PATCH v386_fix SKIPPED err=' .. tostring(err))
   end
end

return V386L
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 7a9ec495
