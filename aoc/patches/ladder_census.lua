--[[
   Ladder census (telemetry only, on with telemetry_enabled).

   v1: LadderBuilder:destroy calls and the handles still listed on the
   builder at that moment (orphan_events / handles_orphaned).

   v2 (V-176 producer attribution, G-780): every handle returned by
   LadderManager:request_ladder_to is tagged PER HANDLE with its exact
   producer = the first caller frame above the manager/BuildService
   forwarders, as normalized source:line (a fail-open debug.getinfo walk;
   requests are rare, so the walk is affordable). A player-id owner string
   is NOT a class: ReachabilityNode, the manual create_ladder_command and the
   legacy scaffolding all reach the manager with that shape. Tags live in a
   weak-key table handle -> producer (the builder's handle list keeps the
   handle alive until the destroy hook reads it). At builder destroy each
   orphaned handle is booked to its producer, to `unattributed` (tagged but
   the walk found no producer frame) or to `preexisting` (never seen by the
   request hook: created before the census armed or restored from a save),
   so per destroy sum(producers) + unattributed + preexisting =
   handles_orphaned and the totals equal the v1 counters.
   Both hooks are pure observers: exact returns, no state on game objects.
]]

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('ladders'))

local LadderCensus = {}

local _installed = false
local _c = {
   ladder_destroys = 0,        -- LadderBuilder:destroy calls.
   ladder_orphan_events = 0,   -- Destructions that left handles behind.
   ladder_handles_orphaned = 0,-- sum of handles left behind
   ladder_err = 0,
   ladder_requests = 0,        -- request_ladder_to calls (v2)
   ladder_unattributed = 0,    -- requests whose caller walk found no producer
   ladder_preexisting = 0,     -- orphaned handles never seen by the request hook
   ladder_recon_fail = 0,      -- destroys whose per-producer sum missed handles_orphaned
}
LadderCensus.counters = _c

local _producer_of = setmetatable({}, { __mode = 'k' })   -- handle -> producer key
local _requested = {}   -- producer -> requests
local _orphaned = {}    -- producer -> handles left at builder destroy
local UNATTRIBUTED, PREEXISTING = 'unattributed', 'preexisting'

-- Forwarders between the producer and the manager slot; skipped in the walk.
local FORWARDERS = {
   'services/server/build/ladder_manager.lua',
   'services/server/build/build_service.lua',
   'monkey_patches/ace_ladder_manager.lua',
   'monkey_patches/ace_build_service.lua',
   'aoc/patches/ladder_census.lua',
}

-- Normalized source: path from the mod root ('stonehearth/...',
-- 'stonehearth_ace/...', 'aoc/...') when recognisable, else the whole path.
function LadderCensus.normalize_source(src)
   src = tostring(src or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   local i = src:find('/stonehearth_ace/', 1, true) or src:find('/stonehearth/', 1, true) or src:find('/aoc/', 1, true)
   if i then return src:sub(i + 1) end
   for _, root in ipairs({ 'stonehearth_ace/', 'stonehearth/', 'aoc/' }) do
      if src:sub(1, #root) == root then return src end
   end
   return src
end

-- This file's own source (wrapper and walk frames) is skipped by identity,
-- wherever it is loaded from.
local SELF_SRC = LadderCensus.normalize_source((debug.getinfo(1, 'S') or {}).source)

local function _is_forwarder(src)
   if src == SELF_SRC then return true end
   for _, f in ipairs(FORWARDERS) do
      if src:sub(-#f) == f then return true end
   end
   return false
end

-- Walks the stack outward from the caller and returns 'source:line' of the
-- first Lua frame that is neither this file nor a forwarder, or nil. Never
-- throws (pcall inside); `level` is an extra offset for tests.
function LadderCensus.producer_from_stack(level)
   local ok, key = pcall(function()
      for l = 1 + (level or 0), 20 + (level or 0) do
         local d = debug.getinfo(l, 'Sl')
         if not d then return nil end
         -- Lua 5.1 shows an erased tail-call frame as what='tail'; the
         -- producer that tail-called the manager is gone, so its caller is
         -- the closest attributable frame (all live producers call
         -- request_ladder_to non-tail; the forwarders are tail calls).
         if d.what ~= 'C' and d.what ~= 'tail' then
            local src = LadderCensus.normalize_source(d.source or d.short_src)
            if not _is_forwarder(src) then
               return src .. ':' .. tostring(d.currentline or 0)
            end
         end
      end
      return nil
   end)
   return ok and key or nil
end

local function _bump(t, k, n) t[k] = (t[k] or 0) + (n or 1) end

-- level: stack level of the producer walk relative to note_request's caller.
function LadderCensus.note_request(handle, producer)
   _c.ladder_requests = _c.ladder_requests + 1
   local key = producer or UNATTRIBUTED
   if key == UNATTRIBUTED then _c.ladder_unattributed = _c.ladder_unattributed + 1 end
   _bump(_requested, key)
   if handle ~= nil and (type(handle) == 'table' or type(handle) == 'userdata') then
      _producer_of[handle] = key
   end
   return key
end

function LadderCensus.note_destroy(handles)
   _c.ladder_destroys = _c.ladder_destroys + 1
   local n = (type(handles) == 'table') and #handles or 0
   if n > 0 then
      _c.ladder_orphan_events = _c.ladder_orphan_events + 1
      _c.ladder_handles_orphaned = _c.ladder_handles_orphaned + n
      local booked = 0
      for i = 1, n do
         local h = handles[i]
         local key = (h ~= nil and _producer_of[h]) or PREEXISTING
         if key == PREEXISTING then _c.ladder_preexisting = _c.ladder_preexisting + 1 end
         _bump(_orphaned, key)
         booked = booked + 1
      end
      if booked ~= n then _c.ladder_recon_fail = _c.ladder_recon_fail + 1 end
   end
end

-- Rows: one per producer (orphaned/requested), plus unattributed and
-- preexisting; the caller checks sum == handles_orphaned.
function LadderCensus.owner_rows(tag, cap)
   cap = cap or 24
   local keys = {}
   for k in pairs(_requested) do keys[#keys + 1] = k end
   for k in pairs(_orphaned) do if not _requested[k] then keys[#keys + 1] = k end end
   table.sort(keys, function(a, b)
      local oa, ob = _orphaned[a] or 0, _orphaned[b] or 0
      if oa ~= ob then return oa > ob end
      return a < b
   end)
   local parts, sum = {}, 0
   for i, k in ipairs(keys) do
      local o = _orphaned[k] or 0
      sum = sum + o
      if i <= cap then parts[#parts + 1] = string.format('%s=%d/%d', k, o, _requested[k] or 0) end
   end
   local lines = {}
   lines[#lines + 1] = string.format('LADDERCENSUS OWNERS %s producers=%d orphaned_sum=%d handles_orphaned=%d unattributed=%d preexisting=%d recon_fail=%d',
      tag, #keys, sum, _c.ladder_handles_orphaned, _c.ladder_unattributed, _c.ladder_preexisting, _c.ladder_recon_fail)
   lines[#lines + 1] = string.format('LADDERCENSUS PRODUCERS %s %s', tag, #parts > 0 and table.concat(parts, ' ') or 'none=0/0')
   if #keys > cap then lines[#lines + 1] = string.format('LADDERCENSUS PRODUCERS %s truncated=%d', tag, #keys - cap) end
   return lines
end

-- deps = { LB = LadderBuilder class, LM = LadderManager class } for the offline cell.
function LadderCensus.arm(deps)
   local LB = deps.LB
   assert(type(LB) == 'table', 'LadderBuilder is missing')
   local dname = '__user_destroy'
   if type(rawget(LB, '__user_destroy')) ~= 'function' then
      dname = 'destroy'
   end
   assert(type(LB[dname]) == 'function', 'destroy slot is missing')
   assert(rawget(LB, '_sperf_ladders') == nil, 'already probed')
   local LM = deps.LM
   assert(type(LM) == 'table' and type(LM.request_ladder_to) == 'function', 'LadderManager.request_ladder_to is missing')
   assert(rawget(LM, '_sperf_ladders') == nil, 'manager already probed')
   LB._sperf_ladders = true
   LM._sperf_ladders = true

   local old_destroy = LB[dname]
   LB[dname] = function(self, ...)
      local ok = pcall(function()
         LadderCensus.note_destroy(self._sv and self._sv.ladder_handles)
      end)
      if not ok then _c.ladder_err = _c.ladder_err + 1 end
      return old_destroy(self, ...)
   end
   local old_request = LM.request_ladder_to
   LM.request_ladder_to = function(self, ...)
      -- the walk skips this file's frames and the forwarders itself
      local producer = LadderCensus.producer_from_stack(0)
      local handle = old_request(self, ...)
      local ok = pcall(LadderCensus.note_request, handle, producer)
      if not ok then _c.ladder_err = _c.ladder_err + 1 end
      return handle
   end
   return true
end

local function _census()
   local LB = require 'stonehearth.services.server.build.ladder_builder'
   local LM = require 'stonehearth.services.server.build.ladder_manager'
   return LadderCensus.arm({ LB = LB, LM = LM })
end

function LadderCensus.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if not require('lib.telemetry_gate').enabled() then
      log:always('PATCH ladder_census SKIPPED (telemetry off)')
      return
   end
   local ok, err = pcall(_census)
   log:always('PATCH ladder_census %s%s', ok and 'INSTALLED (v2: per-handle producer attribution)' or 'SKIPPED',
      ok and '' or (' err=' .. tostring(err)))

   local ticks = 0
   radiant.set_realtime_interval('ladder census summary', 60000, function()
      ticks = ticks + 1
      local tag = (rawget(_G, 'aoc') and aoc.benchmark_done) and 'FINAL' or 'SUMMARY'
      log:always('LADDERCENSUS %s destroys=%d orphan_events=%d handles_orphaned=%d requests=%d err=%d',
         tag, _c.ladder_destroys, _c.ladder_orphan_events,
         _c.ladder_handles_orphaned, _c.ladder_requests, _c.ladder_err)
      for _, l in ipairs(LadderCensus.owner_rows(tag)) do log:always('%s', l) end
   end)

   pcall(function()
      local PC = require 'lib.perf_counters'
      PC.register('ladders', _c)
   end)
end

return LadderCensus
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file d7251d79
