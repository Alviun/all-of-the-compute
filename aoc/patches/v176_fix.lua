--[[
   V-176: LadderBuilder:destroy (ladder_builder.lua:129-156) never touches
   _sv.ladder_handles, so every destructor controller created at :171 keeps
   its builder backref and the destroyed builder keeps the handle list: a
   saved cycle nobody owns. Big save: 1 428 destroyed builders / 3 809 live
   handles (5,8 % of all controller records).

   Owner-boundary form (replaces the 2026-08 central next-gameloop cleanup
   that nil'ed handle backrefs while Scaffolding still held the handles and
   then indexed nil at scaffolding.lua:60 -- the 2026-09-03 regression).

   The handles have exactly four owners that release them, and each owner
   releases at one boundary inside one stock body:
     Building.__user_destroy   building.lua:151-234  (:208-213, container = {})
     Building.instabuild       building.lua:686-765  (:712-723, container = {})
     Building._unveil_done     building.lua:950-973  (:956-967, container = {})
     Scaffolding.__user_destroy scaffolding.lua:43-91 (:59-62, map:clear())
   Every one of them destroys the BUILDER through the handle and then drops
   the handle from its own container, leaving the handle's backref alive.
   This patch wraps those four slots: snapshot the owner's container before
   the stock body, run the stock body exactly once (its error, if any,
   propagates unchanged and nothing is released), then destroy -- in the
   same call, after the owner has finished iterating -- exactly the handles
   the owner dropped whose builder is gone: nil'd by an earlier release,
   an unclasslib tombstone (__destroyed), or a builder without a valid
   ladder. A handle still present in the container after the body (a body
   that did not clear it) is never touched; a handle whose builder is live
   with a valid ladder is left as stock left it. Handle destroy is stock's
   own LadderBuilderDestructor:destroy (release_handle early-returns when
   the ladder is gone; the backref is nil'ed) -- the same path stock's
   Scaffolding:_clear_ladders (:93-98) and cancel_ladders (:262) use.
   Cross-owner safety: owners never share handle objects (every
   request_ladder_to creates its own destructor), so releasing this owner's
   handles cannot nil a builder another owner will index; the tombstone
   builder stays reachable from other owners' handles until they release.
   Each destroy runs in its own pcall exactly once and is never retried
   (unclasslib arms __destroyed before __user_destroy, so a retry would hit
   the class guard and mask the failure).

   Live slots may already be wrapped: ACE's ace_building.lua replaces
   __user_destroy/instabuild and delegates to the captured stock bodies;
   AOC's v324_ladder_guard prunes crash-capable entries before the same
   three Building bodies. Preflight accepts exactly stock (path suffix +
   pinned span), that ACE file and that AOC file; any other owner SKIPs
   the whole install (txn rollback, fail-open).

   Saves from before this fix keep their dead builders; tools/aoc_save_cleaner.ps1 cleans a copy outside
   the game (R-176). The in-game legacy phase was removed in 0.89.0 (CR-37).
]]

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v176'))
local TXN = require 'lib.txn_install'
local RF = require 'lib.runtime_fault'

local V176 = {}

local _installed = false
local _c = {
   boundaries = 0, released = 0, tomb = 0, gone = 0, already = 0, kept_live = 0,
   skipped = 0, destroyed = 0, failed = 0, err = 0,
}
V176.counters = _c

local function pack(...) return { n = select('#', ...), ... } end

-- ---------------------------------------------------------------- owners
local BUILDING_FILE = 'stonehearth/components/building2/building.lua'
local SCAFFOLDING_FILE = 'stonehearth/components/building2/scaffolding/scaffolding.lua'
local ACE_BUILDING = 'stonehearth_ace/monkey_patches/ace_building.lua'
local AOC_V324 = 'aoc/patches/v324_ladder_guard.lua'

local function snap_building(sv)
   local out, seen = {}, {}
   local arr = sv and sv._reachability_ladder_handles
   if type(arr) ~= 'table' then return out end
   for _, h in pairs(arr) do
      if h ~= nil and not seen[h] then seen[h] = true; out[#out + 1] = h end
   end
   return out
end
local function still_building(sv, h)
   local arr = sv and sv._reachability_ladder_handles
   if type(arr) ~= 'table' then return false end
   for _, x in pairs(arr) do if x == h then return true end end
   return false
end
local function snap_scaffolding(sv)
   local out, seen = {}, {}
   local map = sv and sv._ladders
   if type(map) ~= 'table' and type(map) ~= 'userdata' then return out end
   for _, h in map:each() do
      if h ~= nil and not seen[h] then seen[h] = true; out[#out + 1] = h end
   end
   return out
end
local function still_scaffolding(sv, h)
   local map = sv and sv._ladders
   if type(map) ~= 'table' and type(map) ~= 'userdata' then return false end
   for _, x in map:each() do if x == h then return true end end
   return false
end

local BOUNDARIES = {
   { cls = 'building', key = '__user_destroy', file = BUILDING_FILE, span = { 151, 234 },
     owners = { ACE_BUILDING, AOC_V324 }, snap = snap_building, still = still_building },
   { cls = 'building', key = 'instabuild', file = BUILDING_FILE, span = { 686, 765 },
     owners = { ACE_BUILDING, AOC_V324 }, snap = snap_building, still = still_building },
   { cls = 'building', key = '_unveil_done', file = BUILDING_FILE, span = { 950, 973 },
     owners = { AOC_V324 }, snap = snap_building, still = still_building },
   { cls = 'scaffolding', key = '__user_destroy', file = SCAFFOLDING_FILE, span = { 43, 91 },
     owners = {}, snap = snap_scaffolding, still = still_scaffolding },
}
V176.BOUNDARIES = BOUNDARIES

-- Normalized source ends with `suffix` on a '/' boundary (or equals it).
local function _ends_with_path(src, suffix)
   if src == suffix then return true end
   local n = #suffix
   return #src > n and src:sub(-n) == suffix and src:sub(-n - 1, -n - 1) == '/'
end

-- true,'stock'|'owner:<suffix>' or false,reason. Never throws.
function V176.owner_of(fn, b)
   if type(fn) ~= 'function' then return false, 'not a function (' .. type(fn) .. ')' end
   local ok, d = pcall(debug.getinfo, fn, 'S')
   if not ok or type(d) ~= 'table' then return false, 'getinfo failed' end
   local src = tostring(d.source or d.short_src or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   if _ends_with_path(src, b.file) and d.linedefined == b.span[1] and d.lastlinedefined == b.span[2] then
      return true, 'stock'
   end
   for _, o in ipairs(b.owners) do
      if _ends_with_path(src, o) then return true, 'owner:' .. o end
   end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined)
end

-- ---------------------------------------------------------------- release
-- Classifies one dropped handle: 'tomb' | 'gone' -> destroy it;
-- 'already' (backref nil), 'kept_live' (live builder, valid ladder) and
-- 'skipped' (crash-capable shape or throwing accessor; V-324's domain) are
-- left untouched. Never throws.
function V176.classify(h)
   if type(h) ~= 'table' then return 'skipped' end
   local okA, gb, ds = pcall(function() return h.get_builder, h.destroy end)
   if not okA or type(gb) ~= 'function' or type(ds) ~= 'function' then return 'skipped' end
   local okB, b = pcall(gb, h)
   if not okB then return 'skipped' end
   if b == nil then return 'already' end
   if type(b) ~= 'table' then return 'skipped' end
   if rawget(b, '__destroyed') == true then return 'tomb' end
   local gl = b.get_ladder
   if type(gl) ~= 'function' then return 'skipped' end
   local okL, l = pcall(gl, b)
   if not okL then return 'skipped' end
   if l == nil then return 'gone' end
   local okV, valid = pcall(function() return (not l.is_valid) or l:is_valid() end)
   if not okV then return 'skipped' end
   if not valid then return 'gone' end
   return 'kept_live'
end

local function _release(self, snap, b)
   _c.boundaries = _c.boundaries + 1
   local sv = self._sv
   for i = 1, #snap do
      local h = snap[i]
      if b.still(sv, h) then
         -- the owner kept it: not released at this boundary, not ours
      else
         _c.released = _c.released + 1
         local cls = V176.classify(h)
         _c[cls] = (_c[cls] or 0) + 1
         if cls == 'tomb' or cls == 'gone' then
            -- V301-EXEMPT: the failure is counted and reported in the V176 row; never retried.
            local okD, errD = pcall(h.destroy, h)
            if okD then
               _c.destroyed = _c.destroyed + 1
               -- One bounded receipt per VM at the first real delivery: stock
               -- left this handle and its builder as a saved cycle nobody owned.
               if _c.destroyed == 1 then
                  log:always('V176 DELIVERED #1 dropped ladder handle released at %s.%s (%s builder; stock kept the saved cycle)', b.cls, b.key, cls)
               end
            else
               _c.failed = _c.failed + 1
               log:always('V176 handle destroy FAILED (no retry) at %s.%s err=%s', b.cls, b.key, tostring(errD))
            end
         end
      end
   end
end

local function _wrap(old, b)
   local MPG = require 'lib.mp_gate'   -- SP-only: a latched MP session runs the stock body untouched
   return function(self, ...)
      if MPG.latched() then return old(self, ...) end
      local snap = nil
      local okS, errS = pcall(function() snap = b.snap(self._sv) end)
      if not okS then
         _c.err = _c.err + 1
         snap = nil
         RF.once('v176.snapshot', errS)
      end
      -- The stock body runs exactly once; its error propagates unchanged and
      -- releases nothing (the owner did not finish, the container is its own).
      local r = pack(old(self, ...))
      if snap and #snap > 0 then
         local okR, errR = pcall(_release, self, snap, b)
         if not okR then
            _c.err = _c.err + 1
            RF.once('v176.release', errR)
         end
      end
      return unpack(r, 1, r.n)
   end
end

-- ---------------------------------------------------------------- install
-- deps = { building = <class>, scaffolding = <class>, fault_arm = <str> }
-- Returns ok, err; on any error every slot is already rolled back to its
-- exact pre-install value (TXN.run), so a SKIP is never partially live.
function V176.arm(deps)
   local classes = { building = deps.building, scaffolding = deps.scaffolding }
   return TXN.run('v176_fix', function(t)
      t:preflight(function()
         for _, name in ipairs({ 'building', 'scaffolding' }) do
            local C = classes[name]
            assert(type(C) == 'table', name .. ' class missing')
            assert(rawget(C, '_sperf_v176') == nil, name .. ' already patched')
         end
         for _, b in ipairs(BOUNDARIES) do
            local fn = classes[b.cls][b.key]
            local ok, why = V176.owner_of(fn, b)
            assert(ok, b.cls .. '.' .. b.key .. ' foreign owner (fail-open): ' .. tostring(why))
         end
      end)
      for _, b in ipairs(BOUNDARIES) do
         local C = classes[b.cls]
         t:mut(C, b.key, _wrap(C[b.key], b))
         if b.cls == 'building' and b.key == '_unveil_done' then t:fault('after_building') end
      end
      t:sentinel(classes.building, '_sperf_v176', true)
      t:sentinel(classes.scaffolding, '_sperf_v176', true)
      t:commit()
   end, deps.fault_arm)
end

local function _phase1()
   local Building = radiant.mods.require('stonehearth.components.building2.building')
   local Scaffolding = radiant.mods.require('stonehearth.components.building2.scaffolding.scaffolding')
   local ok, err = V176.arm({ building = Building, scaffolding = Scaffolding })
   assert(ok, err)
   return true
end

function V176.row(tag)
   return string.format('V176 %s boundaries=%d released=%d tomb=%d gone=%d already=%d kept_live=%d skipped=%d destroyed=%d failed=%d err=%d',
      tag, _c.boundaries, _c.released, _c.tomb, _c.gone, _c.already, _c.kept_live, _c.skipped,
      _c.destroyed, _c.failed, _c.err)
end

function V176.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true

   -- Default ON since 2026-09-05 (G-805 phase 1: matched action pair, cleanup
   -- 53/53, clean loads). Explicit false is the kill switch.
   local enabled = radiant.util.get_config('v176_fix', true)
   if enabled == false then
      log:always('PATCH v176_fix SKIPPED (kill switch mods.aoc.v176_fix=false)')
   else
      local ok, err = pcall(_phase1)
      log:always('PATCH v176_fix %s%s',
         ok and 'INSTALLED (owner-boundary ladder handle release: 4 slots)' or 'SKIPPED',
         ok and '' or (' err=' .. tostring(err)))
   end

   local ticks = 0
   local done = false
   local interval = nil
   interval = require('lib.telemetry_gate').enabled() and radiant.set_realtime_interval('sperf v176 summary', 5000, function()
      if done then
         return
      end
      ticks = ticks + 1
      local sp = rawget(_G, 'aoc')
      local finished = sp and sp.benchmark_done == true
      if finished or ticks % 12 == 0 then
         log:always('%s', V176.row(finished and 'FINAL' or 'SUMMARY'))
      end
      if finished then
         done = true
         if interval then
            interval:destroy()
            interval = nil
         end
      end
   end)
   pcall(function()
      local PC = require 'lib.perf_counters'
      PC.register('v176', _c)
   end)
end

return V176
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 6e43ba75
