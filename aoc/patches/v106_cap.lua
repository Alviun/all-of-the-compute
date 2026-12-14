--[[
   The personality journal grows without bound because
   _init_day inserts yesterday at index 1 of _sv._log and nothing ever
   removes anything (personality_component.lua:162-171; Ottoman census:
   3 351 entries, max 99 buckets on one citizen). Cap: AFTER the stock
   _init_day has moved yesterday to index 1, keep the newest N=30 FULL
   buckets and remove only the tail. Do not modify
   todays_log/todays_events/entry order/substitution objects/RNG; no mass
   prune during activate. An old save prunes at its next natural day
   transition; no silent migration (a direct-migration mode would need
   its own flag + backup and is NOT built). ACE wraps _add_log_entry but
   not _init_day (ace_personality_component.lua), so the vanilla body is
   live. Gate v106_cap, default ON since 2026-10-09 (Alviun's beta
   decision; kill switch v106_cap=false). SP only: once MPGate latches,
   _init_day runs stock. One bounded DELIVERED row at the first real prune.
]]

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v106'))

local V106 = {}

local N_KEEP = 30
local RF = require 'lib.runtime_fault'
local MPGate = require 'lib.mp_gate'
local _installed = false
local _c = { init_days = 0, pruned_buckets = 0, max_seen = 0, err = 0, delegated_mp = 0, delivered = 0 }

local function _cap()
   local P = require 'stonehearth.components.personality.personality_component'
   assert(type(P) == 'table', 'Personality missing')
   assert(rawget(P, '_sperf_v106') == nil, 'already installed')
   assert(type(P._init_day) == 'function', '_init_day missing')
   local di = debug.getinfo(P._init_day, 'S')
   assert(di.short_src:find('personality_component', 1, true)
      and di.linedefined == 162,
      '_init_day moved: ' .. tostring(di.short_src) .. '@' .. tostring(di.linedefined))
   P._sperf_v106 = true

   local old_init = P._init_day
   P._init_day = function(self, ...)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return old_init(self, ...)
      end
      local rets = { old_init(self, ...) }
      local ok, cerr = pcall(function()
         _c.init_days = _c.init_days + 1
         local l = self._sv._log
         if type(l) == 'table' then
            local n = #l
            if n > _c.max_seen then
               _c.max_seen = n
            end
            -- Remove only the tail beyond the newest N full buckets.
            -- table.remove from the end keeps indices 1..N untouched.
            local pruned = 0
            while #l > N_KEEP do
               table.remove(l)
               pruned = pruned + 1
            end
            if pruned > 0 then
               _c.pruned_buckets = _c.pruned_buckets + pruned
               if _c.delivered == 0 then
                  _c.delivered = 1
                  log:always('V106 DELIVERED #1 personality journal capped at %d day buckets (%d older buckets dropped, %d before)',
                     N_KEEP, pruned, n)
               end
            end
         end
      end)
      if not ok then
         _c.err = _c.err + 1
         RF.once('v106.prune', cerr)
      end
      return unpack(rets)
   end
end

-- Reload-parity census (gate v106_census): per citizen, the journal
-- entry count, a CANONICAL field-for-field digest of the newest
-- N_KEEP buckets and the total serialized length (bytes/citizen
-- proxy). G-392: the digest covers type + key + value + table shape,
-- and preserves ORDER -- array parts in index order, string keys
-- sorted (pairs order differs across VMs; sorting the keys, not the
-- values, keeps identity without losing structure), booleans and nils
-- included, and the per-bucket digests are chained NON-commutatively
-- so bucket order is falsifiable.
local function _canon(t, out, depth)
   if depth > 8 then
      out[#out + 1] = '<djup>'
      return
   end
   local ty = type(t)
   if ty == 'table' then
      out[#out + 1] = '{'
      local n = #t
      for i = 1, n do
         out[#out + 1] = '[' .. i .. ']='
         _canon(t[i], out, depth + 1)
      end
      local keys = {}
      for k in pairs(t) do
         if not (type(k) == 'number' and k >= 1 and k <= n and k % 1 == 0) then
            keys[#keys + 1] = { key = k, sort = type(k) .. '\1' .. tostring(k) }
         end
      end
      table.sort(keys, function(a, b) return a.sort < b.sort end)
      for i = 1, #keys do
         local k = keys[i].key
         out[#out + 1] = type(k) .. ':' .. tostring(k) .. '='
         _canon(t[k], out, depth + 1)
      end
      out[#out + 1] = '}'
   elseif ty == 'string' then
      out[#out + 1] = 's:' .. t
   elseif ty == 'number' then
      out[#out + 1] = 'n:' .. tostring(t)
   elseif ty == 'boolean' then
      out[#out + 1] = 'b:' .. tostring(t)
   elseif ty == 'nil' then
      out[#out + 1] = 'x:nil'
   else
      out[#out + 1] = 'o:' .. ty
   end
end

local function _digest_bucket(b)
   local out = {}
   _canon(b, out, 1)
   local s = table.concat(out)
   local h = 5381
   for j = 1, #s do
      h = (h * 33 + s:byte(j)) % 2147483647
   end
   return h, #s
end

-- Returns a summary for the on-demand caller (patches/v106_cell.lua): citizens,
-- journal buckets total/max, newest-N digest length total, failed citizens.
local function _run_census(tag)
   local sum = { citizens = 0, buckets_total = 0, buckets_max = 0, len_total = 0, failed = 0 }
   local ok, err = pcall(function()
      local pop = stonehearth.population:get_population('player_1')
      if not pop then
         log:always('V106CENSUS %s FAIL pop saknas', tag)
         sum.failed = sum.failed + 1
         return
      end
      for id, citizen in pop:get_citizens():each() do
         local ok2 = pcall(function()
            if citizen and citizen:is_valid() then
               local pc = citizen:get_component('stonehearth:personality')
               local l = pc and pc._sv and pc._sv._log
               if type(l) == 'table' then
                  local n = math.min(#l, N_KEEP)
                  local h, len = 5381, 0
                  for i = 1, n do
                     local bh, blen = _digest_bucket(l[i])
                     -- Non-commutative chain (G-392): bucket ORDER is
                     -- part of the digest.
                     h = (h * 131 + bh) % 2147483647
                     len = len + blen
                  end
                  log:always('V106CENSUS %s cit=%s entries=%d newestN=%d digest=%d len=%d',
                     tag, tostring(id), #l, n, h, len)
                  sum.citizens = sum.citizens + 1
                  sum.buckets_total = sum.buckets_total + #l
                  if #l > sum.buckets_max then sum.buckets_max = #l end
                  sum.len_total = sum.len_total + len
               end
            end
         end)
         if not ok2 then
            sum.failed = sum.failed + 1
            log:always('V106CENSUS %s cit=%s FAIL', tag, tostring(id))
         end
      end
   end)
   if not ok then
      sum.failed = sum.failed + 1
      log:always('V106CENSUS %s FAIL err=%s', tag, tostring(err))
   end
   return sum
end
V106.run_census = _run_census
V106.counters = _c

function V106.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v106_census', false) == true then
      radiant.set_realtime_timer('sperf v106 census early', 70000, function()
         _run_census('EARLY')
      end)
      radiant.set_realtime_timer('sperf v106 census late', 840000, function()
         _run_census('LATE')
      end)
   end
   -- Default on (Alviun 2026-10-09: cap at 30 days for the beta); kill switch mods.aoc.v106_cap=false.
   if radiant.util.get_config('v106_cap', true) == false then
      log:always('PATCH v106_cap SKIPPED (kill switch mods.aoc.v106_cap=false)')
      return
   end

   local ok, err = pcall(_cap)
   log:always('PATCH v106_cap %s%s',
      ok and ('INSTALLED (journal tail cap N=' .. N_KEEP .. ' at day transition)') or 'SKIPPED',
      ok and '' or (' err=' .. tostring(err)))
   if not ok then
      return
   end

   -- G-392: the periodic reporter is telemetry/benchmark-only; normal
   -- play with the fix on stays completely quiet.
   if not require('lib.telemetry_gate').enabled() then
      return
   end
   local ticks = 0
   local done = false
   local interval = nil
   interval = radiant.set_realtime_interval('sperf v106 summary', 5000, function()
      if done then
         return
      end
      ticks = ticks + 1
      local sp = rawget(_G, 'aoc')
      local finished = sp and sp.benchmark_done == true
      if finished or ticks % 12 == 0 then
         log:always('V106CAP %s init_days=%d pruned=%d max_seen=%d err=%d',
            finished and 'FINAL' or 'SUMMARY',
            _c.init_days, _c.pruned_buckets, _c.max_seen, _c.err)
      end
      if finished then
         done = true
         if interval then
            interval:destroy()
            interval = nil
         end
      end
   end)
end

return V106
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 41fbd53c
