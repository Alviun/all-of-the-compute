--[[
   V-439 deterministic handoff driver (gate v439_driver, default OFF;
   DISPOSABLE WORLDS ONLY). G-605: R30's natural run was a clean
   no-op -- no waiting/considering/started branch ever executed. This
   driver CREATES the three errand states deterministically right
   before a real replacement and requires the positive branches.

   Sequence (realtime-phased so bench restock traffic exists):
     P0  find the RESTOCK director; wait until it owns >= 3 errands
         (retrying a few times -- bench hauling generates them).
     P1  shape the states: leave one errand WAITING (untouched),
         take one to CONSIDERING (take_errand_to_consider with a real
         citizen), take+start one to STARTED (try_start_errand).
         Record whether any shaped errand carries extras (main+extra
         coverage is reported honestly either way).
     P2  snapshot v439_handoff counters, then run the REAL
         replacement: inventory:reset_for_tests_only() (the exact
         destroy->recreate seam the handoff owns).
     P3  (+4 s) require POSITIVE published/consumed/seeded_items
         deltas, released>=0 with no release_miss growth, err delta 0
         (zero swallowed faults; cross-generation duplicates land in
         err/release_miss by the handoff's own ledger). RESULT row.
]]

local V439D = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v439driver'))
local _installed = false

local function _sha()
   return tostring(radiant.util.get_config('v439_sha', 'nosha'))
end

local _pass, _fail = 0, 0
local function _arm(name, fn)
   local ok, err = pcall(fn)
   if ok then
      _pass = _pass + 1
      log:always('V439DRIVER ARM PASS %s', name)
   else
      _fail = _fail + 1
      log:always('V439DRIVER ARM FAIL %s err=%s', name, tostring(err))
   end
end

local S = { inv = nil, director = nil, citizens = {}, c0 = nil,
            extras_seen = false, shaped = 0 }

local function _counters()
   local H = require 'patches.v439_handoff'
   return H.counters
end

local function _snapshot(c)
   return { published = c.published, consumed = c.consumed,
            seeded_items = c.seeded_items, released = c.released,
            release_miss = c.release_miss, err = c.err }
end

local function _phase0(retries, on_ready)
   local inv = stonehearth.inventory:get_inventory('player_1')
   assert(inv, 'player_1-inventory saknas')
   S.inv = inv
   local rtype = stonehearth.constants.inventory.restock_director.types.RESTOCK
   S.director = inv._restock_directors[rtype]
   assert(S.director, 'RESTOCK-direktoren saknas')
   local n = 0
   for _ in pairs(S.director._errands) do n = n + 1 end
   if n >= 3 then
      on_ready()
      return
   end
   if retries <= 0 then
      error('bara ' .. n .. ' errands efter alla forsok -- benchtrafiken racker inte')
   end
   log:always('V439DRIVER vantar pa errands (%d/3, forsok kvar %d)', n, retries)
   radiant.set_realtime_timer('aoc v439 driver wait', 5000, function()
      local ok, err = pcall(_phase0, retries - 1, on_ready)
      if not ok then
         _fail = _fail + 1
         log:always('V439DRIVER FASFEL p0 err=%s', tostring(err))
         log:always('V439DRIVER RESULT sha=%s schema=1 pass=%d fail=%d (avbruten)', _sha(), _pass, _fail)
      end
   end)
end

local function _phase1()
   local pop = stonehearth.population:get_population('player_1')
   assert(pop, 'population saknas')
   for _, cit in pop:get_citizens():each() do
      if cit and cit:is_valid() then
         S.citizens[#S.citizens + 1] = cit
         if #S.citizens >= 2 then break end
      end
   end
   assert(#S.citizens >= 2, 'minst tva citizens kravs')

   -- Errand ids in creation order; classify extras coverage.
   local ids = {}
   for id, errand in pairs(S.director._errands) do
      ids[#ids + 1] = id
      if errand.extra_items and #errand.extra_items > 0 then
         S.extras_seen = true
      end
   end
   table.sort(ids)

   _arm('P1_considering', function()
      local eid = S.director:take_errand_to_consider(S.citizens[1])
      assert(eid ~= nil, 'take_errand_to_consider gav ingen errand')
      S.shaped = S.shaped + 1
   end)
   _arm('P1_started', function()
      local eid = S.director:take_errand_to_consider(S.citizens[2])
      assert(eid ~= nil, 'andra take gav ingen errand')
      local ok = S.director:try_start_errand(S.citizens[2], eid)
      assert(ok == true, 'try_start_errand misslyckades')
      S.shaped = S.shaped + 1
   end)
   _arm('P1_waiting_exists', function()
      local waiting = 0
      for _, errand in pairs(S.director._errands) do
         if errand.executor == nil then
            waiting = waiting + 1
         end
      end
      assert(waiting >= 1, 'ingen waiting-errand kvar fore replacement')
   end)
   log:always('V439DRIVER format: shaped=%d extras_seen=%s', S.shaped, tostring(S.extras_seen))
end

local function _phase2()
   _arm('P2_replacement', function()
      S.c0 = _snapshot(_counters())
      -- R33 negative: reset_for_tests_only is SUPPRESSED by the
      -- handoff by design (suppressed=2, zero transfer). The owned
      -- route is the WATCHDOG's: destroy the live director and
      -- construct the replacement exactly like inventory.lua:246-248.
      local RestockDirector = radiant.mods.require('stonehearth.services.server.inventory.restock_director')
      local rtype = stonehearth.constants.inventory.restock_director.types.RESTOCK
      local predicate = S.director._is_storage_predicate
      assert(type(predicate) == 'function', 'storage-predikatet saknas pa direktoren')
      S.director:destroy()
      local fresh = RestockDirector(S.inv, false, predicate)
      S.inv._restock_directors[rtype] = fresh
      S.director = fresh
   end)
end

local function _phase3()
   local c = _counters()
   _arm('P3_published_positive', function()
      assert(c.published > S.c0.published,
         'ingen publish (delta=' .. (c.published - S.c0.published) .. ')')
   end)
   _arm('P3_consumed_positive', function()
      assert(c.consumed > S.c0.consumed,
         'ingen consume (delta=' .. (c.consumed - S.c0.consumed) .. ')')
   end)
   _arm('P3_seeded_positive', function()
      assert(c.seeded_items > S.c0.seeded_items,
         'ingen seed (delta=' .. (c.seeded_items - S.c0.seeded_items) .. ')')
   end)
   _arm('P3_no_miss_no_err', function()
      assert(c.release_miss == S.c0.release_miss,
         'release_miss vaxte: ' .. (c.release_miss - S.c0.release_miss))
      assert(c.err == S.c0.err, 'err vaxte: ' .. (c.err - S.c0.err))
   end)
   log:always('V439DRIVER RESULT sha=%s schema=1 pass=%d fail=%d shaped=%d extras_seen=%s pub_d=%d con_d=%d seed_d=%d rel_d=%d',
      _sha(), _pass, _fail, S.shaped, tostring(S.extras_seen),
      c.published - S.c0.published, c.consumed - S.c0.consumed,
      c.seeded_items - S.c0.seeded_items, c.released - S.c0.released)
end

function V439D.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v439_driver', false) ~= true then
      return
   end
   -- Same carrier law as v442_driver: 150 s realtime timer.
   radiant.set_realtime_timer('aoc v439 driver start', 150000, function()
      local function step(name, fn, delay_ms, next_step)
         radiant.set_realtime_timer('aoc v439 driver ' .. name, delay_ms, function()
            local ok, err = pcall(fn)
            if not ok then
               _fail = _fail + 1
               log:always('V439DRIVER FASFEL %s err=%s', name, tostring(err))
               log:always('V439DRIVER RESULT sha=%s schema=1 pass=%d fail=%d (avbruten)',
                  _sha(), _pass, _fail)
               return
            end
            if next_step then next_step() end
         end)
      end
      _phase0(6, function()
         step('p1', _phase1, 500, function()
            step('p2', _phase2, 1500, function()
               step('p3', _phase3, 4000, nil)
            end)
         end)
      end)
   end)
end

return V439D
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 6326d779
