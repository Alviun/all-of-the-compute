--[[
   V-353 merchant cycle driver v2 (gate v353_cycles, default OFF).
   G-496 driver review fixes:
   - spawn_merchant's RETURN is captured; nil logs SPAWNFAIL, a real
     entity logs its id. Only driver-owned ids are ever departed or
     judged; natural merchants are never touched.
   - depart uses the merchant component's public set_should_depart()
     (exactly what PlayerMercantile:_depart_merchant does), avoiding
     depart_active_merchants' calendar interval and its all-active
     sweep.
   - teardown is LATCHED, not timed: a 10 s poll logs TEARDOWN only
     when the owned id has left BOTH _sv.active_merchants and
     _sv._departing_merchant_ids; the active/departing counts are
     logged before spawn, after spawn, and at teardown.
   - PLATEAU marks 60 s after the last confirmed teardown.
   Disposable worlds only. Boot window >= 14 min.
]]

local V353CYC = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v353'))
local _installed = false
local _cycle = 0
local CYCLES = 6

local function _svc()
   return (rawget(_G, 'stonehearth_ace') and stonehearth_ace.mercantile)
      or stonehearth.mercantile
end

local function _controller()
   local svc = _svc()
   return svc and svc:get_player_controller('player_1')
end

local _ids = nil
local function _pick_merchant(cycle)
   if not _ids then
      _ids = {}
      local cats = _svc():get_category_merchants()
      for _, merchants in pairs(cats) do
         for id in pairs(merchants) do
            _ids[#_ids + 1] = id
         end
      end
      table.sort(_ids)
   end
   if #_ids == 0 then return nil end
   if cycle <= 3 then return _ids[1] end
   return _ids[math.min(cycle - 2, #_ids)]
end

-- G-498 v3: queue reads FAIL CLOSED -- a pcall fault or missing table
-- returns ok=false and can never masquerade as an empty queue.
local function _queue_counts(pm)
   local a, d = 0, 0
   local ok = pcall(function()
      assert(type(pm._sv.active_merchants) == 'table', 'active saknas')
      assert(type(pm._sv._departing_merchant_ids) == 'table', 'departing saknas')
      for _ in pairs(pm._sv.active_merchants) do a = a + 1 end
      for _ in pairs(pm._sv._departing_merchant_ids) do d = d + 1 end
   end)
   return ok, a, d
end

-- Returns ok, alive: ok=false means the queues could not be read
-- (fail closed -- treated as still alive, never as torn down).
local function _owned_alive(pm, eid)
   local alive = true
   local ok = pcall(function()
      assert(type(pm._sv.active_merchants) == 'table', 'active saknas')
      assert(type(pm._sv._departing_merchant_ids) == 'table', 'departing saknas')
      alive = pm._sv.active_merchants[eid] ~= nil
         or pm._sv._departing_merchant_ids[eid] ~= nil
   end)
   return ok, alive
end

local _teardowns_ok = 0
local _teardowns_probe = 0
local _teardowns_natural = 0
local _plateau_written = false

-- G-503 p3: identity/bytes snapshots ride the driver's own latches
-- when v353_ident is co-armed (safe no-op otherwise).
local function _snapshot(tag)
   pcall(function()
      local ID = require 'patches.v353_ident'
      if type(ID.snapshot) == 'function' then
         ID.snapshot(tag)
      end
   end)
end

-- cycle/eid/entity are captured locally per call (G-498/G-499: async
-- callbacks must never read globals, and teardown must receipt the
-- EXACT entity removal, not just queue absence).
-- cause is 'probe' (our set_should_depart ran) or 'natural' (the
-- merchant had already left the active queue on its own; G-517 allows
-- this as a separate valid removal terminal followed to the exact
-- entity removal -- it is never booked as probe-issued).
local function _finish_cycle(pm, eid, cycle, merchant, cause)
   local tries = 0
   local function poll()
      tries = tries + 1
      local okQ, alive = _owned_alive(pm, eid)
      -- Entity receipt: destroyed entity => is_valid() false. A read
      -- fault fails closed (counts as still valid).
      local ent_gone = false
      pcall(function() ent_gone = not merchant:is_valid() end)
      if not okQ then
         log:always('V353CYC cycle=%d QREAD FAIL eid=%d (poll %d, fail-close)',
            cycle, eid, tries)
      elseif not alive and not ent_gone then
         log:always('V353CYC cycle=%d QUEUE-EXIT men entity lever eid=%d (poll %d, vantar exakt removal)',
            cycle, eid, tries)
      elseif not alive and ent_gone then
         local okC, a, d = _queue_counts(pm)
         _teardowns_ok = _teardowns_ok + 1
         if cause == 'natural' then
            _teardowns_natural = _teardowns_natural + 1
         else
            _teardowns_probe = _teardowns_probe + 1
         end
         -- Plateau material (G-498): lua heap KB at each confirmed
         -- teardown -- a persistent per-visit leak shows as a heap
         -- floor that steps up per cycle and never returns.
         local heap_kb = math.floor(collectgarbage('count') + 0.5)
         log:always('V353CYC cycle=%d TEARDOWN cause=%s eid=%d wall_s=%d active=%s departing=%s ok_teardowns=%d (probe=%d natural=%d) heap_kb=%d',
            cycle, tostring(cause or 'probe'), eid, tries * 10,
            okC and a or '?', okC and d or '?',
            _teardowns_ok, _teardowns_probe, _teardowns_natural, heap_kb)
         _snapshot('teardown-' .. cycle)
         -- Exactly ONE plateau, only after all owned cycles tore down.
         if _teardowns_ok == CYCLES and not _plateau_written then
            _plateau_written = true
            radiant.set_realtime_timer('sperf v353 plateau', 60000, function()
               -- Full GC first so the plateau heap is a floor, not
               -- garbage noise (read-only leg; one collect at the
               -- marker is measurement hygiene, not gameplay).
               collectgarbage('collect')
               local heap_kb = math.floor(collectgarbage('count') + 0.5)
               log:always('V353CYC PLATEAU MARK ok_teardowns=%d heap_floor_kb=%d',
                  _teardowns_ok, heap_kb)
               _snapshot('plateau')
            end)
         end
         return
      end
      if tries >= 30 then
         log:always('V353CYC cycle=%d TEARDOWN TIMEOUT eid=%d (kvar/olasbar efter 300 s)',
            cycle, eid)
         return
      end
      radiant.set_realtime_timer('sperf v353 poll ' .. cycle .. '-' .. tries,
         10000, poll)
   end
   radiant.set_realtime_timer('sperf v353 poll0 ' .. cycle, 10000, poll)
end

local function _spawn_leg()
   _cycle = _cycle + 1
   local pm = _controller()
   if not pm then
      log:always('V353CYC cycle=%d SKIPPED (ingen controller)', _cycle)
      return
   end
   -- G-498: capture the cycle number locally; every async callback
   -- below closes over THIS value, never the global counter.
   local cycle = _cycle
   pcall(function() pm:reduce_merchant_cooldowns() end)
   local id = _pick_merchant(cycle)
   if not id then
      log:always('V353CYC cycle=%d SKIPPED (ingen merchant-id)', cycle)
      return
   end
   local okQ0, a0, d0 = _queue_counts(pm)
   local merchant = nil
   local ok, err = pcall(function()
      merchant = pm:spawn_merchant(id, false)
   end)
   if not ok or merchant == nil or not merchant:is_valid() then
      log:always('V353CYC cycle=%d SPAWNFAIL id=%s ok=%s err=%s',
         cycle, tostring(id), tostring(ok), tostring(err))
      return
   end
   local eid = merchant:get_id()
   local okQ1, a1, d1 = _queue_counts(pm)
   log:always('V353CYC cycle=%d SPAWN id=%s eid=%d active=%s->%s departing=%s->%s',
      cycle, tostring(id), eid, okQ0 and a0 or '?', okQ1 and a1 or '?',
      okQ0 and d0 or '?', okQ1 and d1 or '?')
   -- Depart ONLY the driver-owned merchant via the public component
   -- entry point after a 60 s work window. G-498: departure must be
   -- POSITIVE -- the component call must actually run; a missing/dead
   -- merchant logs DEPART MISS and the cycle never counts as torn.
   radiant.set_realtime_timer('sperf v353 depart ' .. cycle, 60000, function()
      local departed = false
      local ok2, err2 = pcall(function()
         assert(type(pm._sv.active_merchants) == 'table', 'active saknas')
         local live = pm._sv.active_merchants[eid]
         assert(live and live:is_valid(), 'agd merchant saknas/ogiltig i active')
         live:get_component('stonehearth_ace:merchant'):set_should_depart()
         departed = true
      end)
      if not departed then
         -- G-517: a merchant already gone from the active queue is a
         -- NATURAL departure candidate -- follow the same eid to its
         -- exact entity removal and book it separately, never as
         -- probe-issued. The assert error is kept in the row for
         -- provenance.
         log:always('V353CYC cycle=%d DEPART NATURAL eid=%d (probe-order not possible: %s) -- following to exact removal',
            cycle, eid, tostring(err2))
         _finish_cycle(pm, eid, cycle, merchant, 'natural')
         return
      end
      log:always('V353CYC cycle=%d DEPART eid=%d ok=%s%s', cycle, eid,
         tostring(ok2), ok2 and '' or (' err=' .. tostring(err2)))
      _finish_cycle(pm, eid, cycle, merchant, 'probe')
   end)
end

function V353CYC.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v353_cycles', false) ~= true then
      return
   end
   log:always('PATCH v353_cycles INSTALLED (v3: fail-closed latched cycles)')
   -- G-503 p3: PEACE baseline snapshot before the first owned spawn.
   radiant.set_realtime_timer('sperf v353 baseline', 50000, function()
      _snapshot('baseline')
   end)
   for i = 1, CYCLES do
      radiant.set_realtime_timer('sperf v353 spawn ' .. i,
         60000 + (i - 1) * 120000, _spawn_leg)
   end
end

return V353CYC
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 3e47a700
