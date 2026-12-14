--[[
   V-318 census (gate mods.aoc.v318_census, default OFF; harness only, read-only).
   Build2 chunks (components/building2/plan/chunk.lua, component stonehearth:build2:chunk) keep a destination whose
   adjacent region the chunk itself writes; it is cleared on purpose for paused chunks (set_paused :183-201), while a
   chunk waits for an update, and before start (set_data :136-138). The finding's open question is whether workers
   search such chunks and exhaust: only that is wasted work. Every 60 real seconds this census scans the loaded chunks
   and counts those with remaining work, and among them the ones whose destination adjacency is empty, paused,
   waiting for an update. It also asks V-784's path memo (lib/path_memo.lua, default on) how many player_1 citizens
   have a recorded exhausted search to a chunk with remaining work and how many to an empty-adjacency chunk.
   Nothing is changed.
]]

local V318 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v318census'))
local _installed = false
V318.counters = { scans = 0, err = 0 }

local function _empty(region_boxed)
   local ok, r = pcall(function() return region_boxed and region_boxed:get() end)
   if not ok or r == nil then return true end
   local ok2, e = pcall(function() return r:empty() end)
   return ok2 and e == true
end

local function _scan(tag)
   V318.counters.scans = V318.counters.scans + 1
   local chunks, working, empty_adj, paused, waiting = 0, 0, 0, 0, 0
   local work_ids, empty_ids = {}, {}
   for id, e in pairs(_radiant.sim.get_all_entities()) do
      if e and e:is_valid() then
         local c = e:get_component('stonehearth:build2:chunk')
         if c then
            chunks = chunks + 1
            local ok = pcall(function()
               local remaining = c._sv._remaining_l
               if remaining and not remaining:empty() then
                  working = working + 1
                  work_ids[e:get_id()] = true
                  local dst = c._dst
                  if dst and _empty(dst:get_adjacent()) then
                     empty_adj = empty_adj + 1
                     empty_ids[e:get_id()] = true
                  end
                  if c._sv._paused then paused = paused + 1 end
                  if c._sv._waiting_for_update then waiting = waiting + 1 end
               end
            end)
            if not ok then V318.counters.err = V318.counters.err + 1 end
         end
      end
   end
   -- exhausted searches recorded by V-784's memo, per player_1 citizen, to chunks with work / with empty adjacency
   local ex_work, ex_empty, pairs_work, pairs_empty = 0, 0, 0, 0
   pcall(function()
      local Memo = require 'lib.path_memo'   -- not a tail call: env.lua resolves the requiring module from this frame
      local pop = stonehearth.population:get_population('player_1')
      for _, cit in pop:get_citizens():each() do
         if cit and cit:is_valid() then
            local wid = cit:get_id()
            for cid in pairs(work_ids) do
               local k, top = Memo.pair_stats(wid, cid)
               if k > 0 then
                  pairs_work = pairs_work + 1
                  ex_work = ex_work + top
                  if empty_ids[cid] then pairs_empty = pairs_empty + 1; ex_empty = ex_empty + top end
               end
            end
         end
      end
   end)
   log:always('V318CENSUS %s chunks=%d working=%d empty_adjacency=%d paused=%d waiting_for_update=%d memo_pairs_working=%d memo_exhausted_working=%d memo_pairs_empty=%d memo_exhausted_empty=%d err=%d',
              tostring(tag), chunks, working, empty_adj, paused, waiting, pairs_work, ex_work, pairs_empty, ex_empty, V318.counters.err)
end
V318.scan = _scan

function V318.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   -- silent while off, like the other harness censuses (no install row for the expected-installs baseline)
   if radiant.util.get_config('v318_census', false) ~= true then return end
   local iv = radiant.set_realtime_interval('aoc v318 census', 60000, function() pcall(_scan, 'window') end)
   radiant.events.listen_once(radiant, 'aoc:benchmark:complete', function()
      pcall(_scan, 'FINAL')
      if iv then iv:destroy(); iv = nil end
   end)
   log:always('PATCH v318_census INSTALLED (Build2 chunk adjacency/exhaustion census)')
end

return V318
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 0a058f45
