--[[
   V165SAMPLER (gate v165_sampler, default OFF) -- the ranking profile
   the V-165 verdict demands before any fix form: per-helper call
   counts and wall inside ACE's RestockDirector, separating queue-drain
   from filter/capacity, priority, rating and reachability so the
   expensive part is identified in a big save instead of assumed.
   Read-only delegation; median/p95 are computed offline from the
   count/wall pairs across snapshots (FINAL row per bench window).
]]

local V165 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v165s'))
local _installed = false

local HELPERS = {
   { name = '_get_next_restockable_item', key = 'drain' },
   { name = '_eval_item_for_restocking', key = 'eval' },
   { name = '_is_storage_higher_priority_for_item', key = 'sprio' },
   { name = '_is_higher_priority_for_item', key = 'prio' },
   { name = '_rate_storage_for_item', key = 'rate' },
   { name = '_are_reachable', key = 'reach' },
}

local _c = { err = 0 }
for _, h in ipairs(HELPERS) do
   _c[h.key .. '_n'] = 0
   _c[h.key .. '_us'] = 0
end

local _clock = nil
pcall(function()
   local SP = require 'lib.sub_profiler'
   local now = SP.pick_clock()
   if now then _clock = function() return now() * 1000000 end end
end)

-- G-652 p4: an empty-wrapper calibration so the gross numbers can be
-- corrected for instrument overhead instead of being read as stock
-- cost. Measures the exact wrapper pattern (counter + two clock reads)
-- around a no-op, N=200k, and logs per-call overhead in ns.
local function _calibrate()
   if not _clock then
      log:always('V165CAL no clock')
      return
   end
   local noop = function(a, b) return a end
   local n = 200000
   local t0 = _clock()
   for i = 1, n do
      noop(i, i)
   end
   local bare = _clock() - t0
   local cnt = 0
   local wall = 0
   local wrapped = function(...)
      cnt = cnt + 1
      local w0 = _clock()
      local r = noop(...)
      wall = wall + (_clock() - w0)
      return r
   end
   local t1 = _clock()
   for i = 1, n do
      wrapped(i, i)
   end
   local full = _clock() - t1
   log:always('V165CAL n=%d bare_us=%d wrapped_us=%d overhead_ns_per_call=%.1f',
      n, bare, full, (full - bare) * 1000 / n)
end

local function _install()
   local R = radiant.mods.require('stonehearth.services.server.inventory.restock_director')
   assert(type(R) == 'table', 'RestockDirector saknas')
   assert(rawget(R, '_sperf_v165s') == nil, 'already wrapped')
   for _, h in ipairs(HELPERS) do
      assert(type(R[h.name]) == 'function', h.name .. ' saknas')
      local okD, d = pcall(debug.getinfo, R[h.name], 'S')
      -- Accept the ACE body OR a composed AOC-owned wrapper (v520's
      -- z40 counter owns _get_next_restockable_item; pure delegation).
      assert(okD and d and type(d.source) == 'string'
         and (d.source:find('restock_director', 1, true)
              or d.source:find('aoc/patches/', 1, true)),
         h.name .. ' okand agare (source=' .. tostring(okD and d and d.source) .. ')')
   end
   R._sperf_v165s = true
   for _, h in ipairs(HELPERS) do
      -- Outer-only mode (G-652 p4): clock ONLY the drain parent so its
      -- wall carries no child-wrapper overhead. (No goto: Lua 5.1.)
      if not (V165._outer_only and h.key ~= 'drain') then
         local old = R[h.name]
         local nk = h.key .. '_n'
         local uk = h.key .. '_us'
         R[h.name] = function(...)
            _c[nk] = _c[nk] + 1
            local t0 = _clock and _clock()
            local a, b, c2 = old(...)
            if t0 then _c[uk] = _c[uk] + (_clock() - t0) end
            return a, b, c2
         end
      end
   end
end

local function _row(tag)
   local parts = { 'V165SAMPLER ' .. tag }
   for _, h in ipairs(HELPERS) do
      parts[#parts + 1] = string.format('%s=%d/%dus',
         h.key, _c[h.key .. '_n'], _c[h.key .. '_us'])
   end
   parts[#parts + 1] = 'err=' .. _c.err
   log:always(table.concat(parts, ' '))
end

function V165.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   local full = radiant.util.get_config('v165_sampler', false) == true
   local outer = radiant.util.get_config('v165_outer', false) == true
   if not full and not outer then
      return
   end
   V165._outer_only = outer and not full
   pcall(_calibrate)
   local ok, err = pcall(_install)
   log:always('PATCH v165_sampler %s',
      ok and 'INSTALLED (per-helper wall pa RestockDirectors sex heta metoder)'
         or ('SKIPPED err=' .. tostring(err)))
   if not ok then
      return
   end
   _row('SUMMARY')
   if radiant.util.get_config('benchmark', false) == true then
      radiant.events.listen_once(radiant, 'aoc:benchmark:complete', function()
         pcall(function() _row('FINAL') end)
      end)
   end
end

return V165
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 3a4babbc
