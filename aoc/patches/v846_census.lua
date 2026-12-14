--[[
   Read-only censuses for the CR-101 investigate IDs (server only; no product change; each gate default OFF):
   - v846_census, V-846 idle AI (7.7 % of Ottoman's server thread): Idle.run (idle_action.lua:18) and
     IdleBreatheAction.run (idle_breathe_action.lua:8) entries per entity; an entity whose idle loop re-enters far more
     often than its breathe effect allows is spinning.
   - v848_census, V-848 restock errand generation (1.1 %): RestockDirector._generate_next_errand (ACE
     restock_director.lua:743, outermost at install, so AOC's own wrappers are inside the wall), its outcome (no
     storage, a search still active, at the errand limit, no restockable item, search started) and the items
     _eval_item_for_restocking examined per call.
   - v849_census, V-849 appeal resampling (0.9 %): AppealComponent._sample_environment wall and how often a sample
     returns exactly the previous sample's aggregate and item set for that entity.
   Walls come from lib.host_clock and are only taken around synchronous calls (the two idle entries are counted, not
   timed: they run inside AI coroutines). Each wrapper calls the original first-class with the same arguments and
   returns its results; a raise passes through. One V846SUM / V848SUM / V849SUM row per 60 real seconds. MP: counted
   nothing, originals called.
]]

local Clock = require 'lib.host_clock'
local MPGate = require 'lib.mp_gate'

local M = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v846'))
local _installed = false
M.INTERVAL_MS = 60000

local _idle = { runs = 0, breathes = 0, per = {}, uri = {} }
local _rs = { calls = 0, us = 0, evals = 0, outcome = {}, outcome_us = {}, players = {} }
local _ap = { calls = 0, us = 0, same = 0, per = {} }
M.idle, M.restock, M.appeal = _idle, _rs, _ap

local function _span(t0)
   local t1 = Clock.now_us()
   return (t0 and t1) and (t1 - t0) or 0
end

-- ---------------------------------------------------------------- V-846 idle
function M._idle_wrap(orig, breathe)
   return function(self, ai, entity, ...)
      if not MPGate.latched() and entity then
         local ok, id = pcall(entity.get_id, entity)
         if ok and id then
            if breathe then
               _idle.breathes = _idle.breathes + 1
            else
               _idle.runs = _idle.runs + 1
               _idle.per[id] = (_idle.per[id] or 0) + 1
               if not _idle.uri[id] then
                  local oku, u = pcall(entity.get_uri, entity)
                  _idle.uri[id] = oku and tostring(u) or '?'
               end
            end
         end
      end
      return orig(self, ai, entity, ...)
   end
end

-- ---------------------------------------------------------------- V-848 restock
local _in_gen = 0
function M._gen_wrap(orig)
   return function(self, ...)
      if MPGate.latched() then return orig(self, ...) end
      local kind
      local ok = pcall(function()
         if not next(self._storages_by_filter) then kind = 'no_storage'
         elseif self._active_nearby_item_search then kind = 'search_active'
         else
            local n, max = 0, self:_get_max_errands()
            for _ in pairs(self._errands) do n = n + 1 end
            if n >= max then kind = 'at_limit' end
         end
      end)
      if not ok then kind = 'unknown' end
      _in_gen = _in_gen + 1
      local t0 = Clock.now_us()
      local res = { orig(self, ...) }
      local dt = _span(t0)
      _in_gen = _in_gen - 1
      if not kind then kind = self._active_nearby_item_search and 'search_started' or 'no_item' end
      _rs.calls = _rs.calls + 1
      _rs.us = _rs.us + dt
      _rs.outcome[kind] = (_rs.outcome[kind] or 0) + 1
      _rs.outcome_us[kind] = (_rs.outcome_us[kind] or 0) + dt
      -- per owning player: an NPC faction's director has nobody to run its errands
      local pid = tostring(rawget(self, '_player_id'))
      local p = _rs.players[pid]
      if not p then p = { calls = 0, us = 0, started = 0 }; _rs.players[pid] = p end
      p.calls, p.us = p.calls + 1, p.us + dt
      if kind == 'search_started' then p.started = p.started + 1 end
      return unpack(res)
   end
end

function M._eval_wrap(orig)
   return function(self, ...)
      if _in_gen > 0 then _rs.evals = _rs.evals + 1 end
      return orig(self, ...)
   end
end

-- ---------------------------------------------------------------- V-849 appeal
local function _sig(items)
   local n, sum, x = 0, 0, 0
   if type(items) == 'table' then
      for _, it in ipairs(items) do
         local ok, id = pcall(it.get_id, it)
         if ok and id then n, sum, x = n + 1, sum + id, (x * 31 + id) % 2147483647 end
      end
   end
   return n .. ':' .. sum .. ':' .. x
end

function M._sample_wrap(orig, get_local)
   return function(self, ...)
      if MPGate.latched() then return orig(self, ...) end
      local items_seen
      local saved = rawget(self, 'get_local_appeal')
      rawset(self, 'get_local_appeal', function(s, ...)
         local a, items = get_local(s, ...)
         items_seen = items
         return a, items
      end)
      local t0 = Clock.now_us()
      local ok, r1, r2 = pcall(orig, self, ...)
      local dt = _span(t0)
      rawset(self, 'get_local_appeal', saved)
      if not ok then error(r1, 0) end
      _ap.calls = _ap.calls + 1
      _ap.us = _ap.us + dt
      local pok, key = pcall(function() return self._entity:get_id() end)
      if pok and key then
         local sv = rawget(self, '_sv')
         local sig = tostring(sv and sv.last_sample) .. '|' .. _sig(items_seen)
         if _ap.per[key] == sig then _ap.same = _ap.same + 1 end
         _ap.per[key] = sig
      end
      return r1, r2
   end
end

-- ---------------------------------------------------------------- V-845 swimming
-- calls to the live _is_swimming (after V-168's gate), their wall, and how often the same cell and mob height were
-- asked before within this interval (the hit rate a per-cell cache of the stock query's water entities could reach)
local _sw = { calls = 0, us = 0, repeats = 0, seen = {}, swimming = 0 }
M.swim = _sw
function M._swim_wrap(orig)
   return function(self, entity, location, ...)
      if MPGate.latched() then return orig(self, entity, location, ...) end
      local t0 = Clock.now_us()
      local r = orig(self, entity, location, ...)
      local dt = _span(t0)
      _sw.calls = _sw.calls + 1
      _sw.us = _sw.us + dt
      if r then _sw.swimming = _sw.swimming + 1 end
      local ok, key = pcall(function()
         local p = location or radiant.entities.get_world_grid_location(entity)
         local shape = self._cached_mob_shapes and self._cached_mob_shapes[entity:get_id()]
         return p and (p.x .. ',' .. p.y .. ',' .. p.z .. ',' .. tostring(shape and shape.max.y)) or nil
      end)
      if ok and key then
         if _sw.seen[key] then _sw.repeats = _sw.repeats + 1 else _sw.seen[key] = true end
      end
      return r
   end
end

-- ---------------------------------------------------------------- rows
local _last = { idle = 0, breathes = 0, rs = 0, rs_us = 0, ap = 0, ap_us = 0, ap_same = 0, t = nil, per = {} }
function M._dump()
   local now = Clock.now_us()
   local span = (now and _last.t) and (now - _last.t) or nil
   local function share(us) return (span and span > 0) and string.format('%.3f%%', 100 * us / span) or 'nil' end
   if M.on_idle then
      local ents, top = 0, {}
      for id, n in pairs(_idle.per) do
         local d = n - (_last.per[id] or 0)
         _last.per[id] = n
         if d > 0 then ents = ents + 1; top[#top + 1] = { id = id, d = d } end
      end
      table.sort(top, function(a, b) return a.d > b.d end)
      local t = {}
      for i = 1, math.min(5, #top) do t[i] = string.format('%s#%d=%d', (tostring(_idle.uri[top[i].id]):gsub('^.*/', '')), top[i].id, top[i].d) end
      local runs = _idle.runs - _last.idle
      log:always('V846SUM span_us=%s idle_runs=%d breathes=%d entities=%d runs_per_entity=%.1f top=%s', tostring(span), runs,
         _idle.breathes - _last.breathes, ents, ents > 0 and runs / ents or 0, table.concat(t, ','))
      _last.idle, _last.breathes = _idle.runs, _idle.breathes
   end
   if M.on_restock then
      local parts = {}
      for k, n in pairs(_rs.outcome) do parts[#parts + 1] = string.format('%s=%d/%dus', k, n, _rs.outcome_us[k] or 0) end
      table.sort(parts)
      log:always('V848SUM span_us=%s calls=%d wall_us=%d share=%s evals_total=%d outcomes_total=%s', tostring(span),
         _rs.calls - _last.rs, _rs.us - _last.rs_us, share(_rs.us - _last.rs_us), _rs.evals, table.concat(parts, ','))
      _last.rs, _last.rs_us = _rs.calls, _rs.us
      local pl = {}
      for pid, p in pairs(_rs.players) do pl[#pl + 1] = { pid = pid, p = p } end
      table.sort(pl, function(a, b) return a.p.us > b.p.us end)
      local t = {}
      for i = 1, math.min(8, #pl) do t[i] = string.format('%s=%d/%dus/%dstarted', pl[i].pid, pl[i].p.calls, pl[i].p.us, pl[i].p.started) end
      log:always('V848PLAYERS total %s', table.concat(t, ','))
   end
   if M.on_appeal then
      local calls = _ap.calls - _last.ap
      log:always('V849SUM span_us=%s samples=%d wall_us=%d share=%s same_as_previous=%d mean_us=%.1f', tostring(span), calls,
         _ap.us - _last.ap_us, share(_ap.us - _last.ap_us), _ap.same - _last.ap_same, calls > 0 and (_ap.us - _last.ap_us) / calls or 0)
      _last.ap, _last.ap_us, _last.ap_same = _ap.calls, _ap.us, _ap.same
      -- V-873's cumulative counters when it is loaded (the sample marks it kept and skipped)
      local V873
      local ok = pcall(function() V873 = require 'patches.v873_appealmark' end)
      local c = ok and type(V873) == 'table' and V873.counters
      if c then
         log:always('V873SUM samples_total=%d marks_total=%d skipped_total=%d mp_total=%d', c.samples, c.marks, c.skipped, c.mp)
      end
   end
   if M.on_swim then
      local cells = 0
      for _ in pairs(_sw.seen) do cells = cells + 1 end
      log:always('V845SUM span_us=%s calls=%d wall_us=%d share=%s swimming=%d distinct_cells=%d repeats=%d mean_us=%.1f',
         tostring(span), _sw.calls, _sw.us, share(_sw.us), _sw.swimming, cells, _sw.repeats, _sw.calls > 0 and _sw.us / _sw.calls or 0)
      _sw.calls, _sw.us, _sw.repeats, _sw.swimming, _sw.seen = 0, 0, 0, 0, {}
   end
   _last.t = now
end

local function _swap(C, name, make, tag)
   local orig = rawget(C, name)
   assert(type(orig) == 'function', name .. ' missing')
   assert(rawget(C, tag) == nil, name .. ' already wrapped')
   rawset(C, tag, true)
   rawset(C, name, make(orig))
end

function M.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   M.on_idle = radiant.util.get_config('v846_census', false) == true
   M.on_restock = radiant.util.get_config('v848_census', false) == true
   M.on_appeal = radiant.util.get_config('v849_census', false) == true
   M.on_swim = radiant.util.get_config('v845_census', false) == true
   if not (M.on_idle or M.on_restock or M.on_appeal or M.on_swim) then return end
   local res = {}
   local function try(name, fn)
      local ok, err = pcall(fn)
      res[#res + 1] = name .. '=' .. (ok and 'ok' or ('SKIPPED:' .. tostring(err)))
   end
   if not Clock.certify() then
      log:always('PATCH v846_census SKIPPED (host clock unavailable)')
      return
   end
   if M.on_idle then
      try('idle', function()
         local Idle = radiant.mods.require('stonehearth.ai.actions.idle_action')
         local Breathe = radiant.mods.require('stonehearth.ai.actions.idle_breathe_action')
         _swap(Idle, 'run', function(o) return M._idle_wrap(o, false) end, '_aoc_v846c')
         _swap(Breathe, 'run', function(o) return M._idle_wrap(o, true) end, '_aoc_v846c')
      end)
   end
   if M.on_restock then
      try('restock', function()
         local RD = radiant.mods.require('stonehearth.services.server.inventory.restock_director')
         _swap(RD, '_generate_next_errand', M._gen_wrap, '_aoc_v848_gen')
         _swap(RD, '_eval_item_for_restocking', M._eval_wrap, '_aoc_v848_eval')
      end)
   end
   if M.on_appeal then
      try('appeal', function()
         local AC = radiant.mods.require('stonehearth.components.appeal.appeal_component')
         local get_local = rawget(AC, 'get_local_appeal')
         assert(type(get_local) == 'function', 'get_local_appeal missing')
         _swap(AC, '_sample_environment', function(o) return M._sample_wrap(o, get_local) end, '_aoc_v849')
      end)
   end
   if M.on_swim then
      try('swim', function()
         local SS = rawget(_G, 'SwimmingService') or radiant.mods.require('stonehearth.services.server.swimming.swimming_service')
         assert(type(SS) == 'table', 'SwimmingService missing')
         _swap(SS, '_is_swimming', M._swim_wrap, '_aoc_v845c')
      end)
   end
   _last.t = Clock.now_us()
   radiant.set_realtime_interval('aoc v846 census dump', M.INTERVAL_MS, function() pcall(M._dump) end)
   log:always('PATCH v846_census INSTALLED (%s)', table.concat(res, ' '))
end

return M
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 5e6227d5
