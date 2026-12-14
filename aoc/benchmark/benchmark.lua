--[[
   Server benchmark orchestration for the deterministic hauling world.
   Warmup and measurement markers delimit one work-normalized result window.
   All hooks are config-gated so normal saves remain untouched.
]]

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('bench'))

local Point3 = _radiant.csg.Point3

local Benchmark = {}

local _armed = false
local _started = false
local _nonce = 'none'
local _t0 = 0

-- Closed-loop economy: replace stored logs in deterministic ID order so
-- stockpiles do not saturate and hauling remains active.
local TREADMILL_INTERVAL_MS = 45000
local TREADMILL_BASE_BATCH = 48    -- 8 x 6 grid per speed unit
local TREADMILL_ITEM_CAP = 900
local TREADMILL_URI = 'stonehearth:resources:wood:oak_log'

-- Scale real-time inflow with game speed for constant pressure per game-hour.
local _batch = TREADMILL_BASE_BATCH
-- Spawn pads stay outside the walls and clear of every benchmark zone.
local TREADMILL_PADS = {
   { x = -52, z = 20 },
   { x = -50, z = -42 },
   { x = 44, z = -34 },
   { x = 52, z = 2 },
}
local _treadmill_timer = nil
local _pad_index = 1
local _total_spawned = 0

-- Work counters are reported as deltas over the measurement window. Hauled
-- items are counted here; the remaining totals come from lib/work_counters.lua.
local _measuring = false
local _work = { hauled = 0 }
local _cycles = 0
local _work0 = nil       -- WorkCounters snapshot at window start
local _ai0 = nil         -- probe ai-counter SUMS at window start
local _ai0_t = nil       -- receive time of the initial AI snapshot
local _ai0_fresh = false -- whether the snapshot arrived after the window opened

-- The engine AI counters are windowed per publish, not monotonic. The client
-- accumulates each publication in payload.ai_sums; benchmark deltas must use
-- those sums instead of subtracting the raw counters.
local function _read_ai_sums()
   local sp = rawget(_G, 'aoc')
   local state = sp and sp.probe_state
   local sums = state and state.ai_sums
   if type(sums) ~= 'table' or type(sums.thinks) ~= 'number' or type(sums.runs) ~= 'number' then
      return nil   -- Missing probe data is -1 rather than a false zero.
   end
   -- Edge snapshots require at least one new engine publication.
   return { thinks = sums.thinks, runs = sums.runs, publishes = sums.publishes or -1 }
end

local function _count_items()
   local ok, count = pcall(function()
      local inventory = stonehearth.inventory:get_inventory('player_1')
      if not inventory then
         return nil
      end
      local n = 0
      for _ in pairs(inventory:get_all_items()) do
         n = n + 1
      end
      return n
   end)
   if ok then
      return count
   end
   return nil
end

local function _safe_exists(entity)
   return entity ~= nil and type(entity.is_valid) == 'function' and entity:is_valid()
end

-- Destroy up to `limit` stored oak logs, oldest entity ID first.
local function _destroy_stored_logs(limit)
   local destroyed = 0
   local ok, err = pcall(function()
      local inventory = stonehearth.inventory:get_inventory('player_1')
      if not inventory then
         return
      end
      local candidates = {}
      for id, item in pairs(inventory:get_all_items()) do
         if _safe_exists(item)
               and item:get_uri() == TREADMILL_URI
               and inventory:container_for(item) ~= nil then
            candidates[#candidates + 1] = { id = id, item = item }
         end
      end
      table.sort(candidates, function(a, b)
         return a.id < b.id
      end)
      for i = 1, math.min(limit, #candidates) do
         radiant.entities.destroy_entity(candidates[i].item)
         destroyed = destroyed + 1
      end
   end)
   if not ok then
      log:warning('BENCH cycle destroy failed after %d: %s', destroyed, tostring(err))
   end
   return destroyed
end

local function _run_cycle()
   local items = _count_items()
   if not items then
      log:always('BENCH event=cycle_skipped (inventory count unavailable)')
      return   -- Do not spawn without a reliable population count.
   end

   local destroyed = _destroy_stored_logs(_batch)
   _cycles = _cycles + 1
   if _measuring then
      -- Stored items count as hauled work.
      _work.hauled = _work.hauled + destroyed
   end

   if items and items - destroyed >= TREADMILL_ITEM_CAP then
      log:always('BENCH event=cycle destroyed=%d spawned=0 items=%s (cap)', destroyed, tostring(items))
      return
   end

   local pad = TREADMILL_PADS[_pad_index]
   _pad_index = (_pad_index % #TREADMILL_PADS) + 1

   local spawned = 0
   local ok, err = pcall(function()
      local inventory = stonehearth.inventory:get_inventory('player_1')
      for n = 0, _batch - 1 do
         local i = n % 8
         local j = math.floor(n / 8)
         local entity = radiant.entities.create_entity(TREADMILL_URI, { owner = 'player_1' })
         radiant.terrain.place_entity(entity, Point3(pad.x + i, 1, pad.z + j))
         if inventory and not inventory:contains_item(entity) then
            inventory:add_item(entity)
         end
         spawned = spawned + 1
      end
   end)

   _total_spawned = _total_spawned + spawned
   if ok then
      log:always('BENCH event=cycle destroyed=%d spawned=%d total=%d items_before=%s pad=%d,%d',
         destroyed, spawned, _total_spawned, tostring(items), pad.x, pad.z)
   else
      log:warning('BENCH treadmill spawn failed after %d: %s', spawned, tostring(err))
   end
end

-- get_current_workshop is transient and may be nil between orders. Repair the
-- microworld's invalid initial reference once; never poll and replace benches.

function Benchmark.init()
   if not radiant.util.get_config('benchmark', false) then
      return
   end
   _armed = true

   local minutes = radiant.util.get_config('benchmark_minutes', 0)
   local speed = radiant.util.get_config('benchmark_speed', 1)
   -- V-020: per-attempt launch identity. Read ONCE; echoed in armed/start/
   -- RESULT so callers can refuse evidence from any other process.
   _nonce = tostring(radiant.util.get_config('benchmark_run_nonce', 'none'))

   log:always('BENCH event=armed minutes=%s speed=%s nonce=%s',
      tostring(minutes), tostring(speed), _nonce)
end

-- Called from the server init script's 'radiant:new_game' listener.
-- (Lifecycle events arrive on the MOD'S OWN root object, so the listener
-- has to live where that object is defined.)
function Benchmark.on_new_game()
   if not _armed or _started then
      return
   end
   _started = true

   local minutes = radiant.util.get_config('benchmark_minutes', 0)
   local speed = radiant.util.get_config('benchmark_speed', 1)

   local world_index = radiant.util.get_global_config('mods.microworld.data_driven_index', 'unknown')
   log:always('BENCH event=new_game world=%s', tostring(world_index))

   -- Deterministic world-ready hook (V-338 pair law): listeners run
   -- SYNCHRONOUSLY here, before any further sim tick, so a cell that
   -- reads world state sees the identical freshly created world in
   -- every leg. Same positive-control class as aoc:benchmark:complete.
   pcall(function()
      radiant.events.trigger(radiant, 'aoc:benchmark:world_ready', { nonce = _nonce })
   end)

   -- Scale the economy cycle to keep pressure constant per game hour.
   if type(speed) == 'number' and speed > 0 then
      _batch = math.floor(TREADMILL_BASE_BATCH * speed + 0.5)
   end

   -- Set game speed before warmup so measurement begins in a steady state.
   if type(speed) == 'number' and speed ~= 1 then
      local ok, err = pcall(function()
         stonehearth.game_speed:set_game_speed(speed, true)
      end)
      if ok then
         log:always('BENCH speed set to %s (from world creation)', tostring(speed))
      else
         log:warning('BENCH could not set game speed: %s', tostring(err))
      end
   end

   -- Create zones, water, orders, and buildings through their service APIs.
   --
   -- V-430: a loaded save must NEVER run micro-world setup. world_index
   -- above comes from a PERSISTENT global config, so it still reads
   -- 'village' long after the micro world is gone -- which let a
   -- save-pair load run Village setup on the departing world, creating
   -- zones, water, orders and buildings inside somebody's real town.
   -- Ownership of the setup generation is now DECLARED by the runner
   -- instead of inferred from a stale index.
   local may_setup = radiant.util.get_config('benchmark_world_setup', true) ~= false
   if not may_setup then
      log:always('BENCH setup_phase=skipped reason=benchmark_world_setup=false world=%s',
         tostring(world_index))
   elseif type(world_index) == 'string' and world_index:find('village') then
      local VillageSetup = require 'benchmark.village_setup'
      VillageSetup.run()
   elseif type(world_index) == 'string' and world_index:find('buildtest') then
      -- 2026-10-30: 512x512 flat world with the test chest of every building material
      local BuildtestSetup = require 'benchmark.buildtest_setup'
      BuildtestSetup.run()
   elseif type(world_index) == 'string' and world_index:find('stress') then
      -- SPEC v2: use the separate, larger stress baseline.
      local StressSetup = require 'benchmark.stress_setup'
      StressSetup.run()
   end

   -- Install work counters after setup creates the zones and houses.
   radiant.set_realtime_timer('aoc work counters', 20000, function()
      local ok, err = pcall(function()
         local WorkCounters = require 'lib.work_counters'
         WorkCounters.install('player_1')
      end)
      if not ok then
         log:warning('BENCH work counters install failed: %s', tostring(err))
      end
   end)

   -- village_setup repairs the microworld's workshop link once during setup.

   -- Allow world setup and initial AI task assignment to settle before sampling. Two minutes for every measured
   -- run; mods.aoc.benchmark_warmup_ms shortens it for a boot that measures nothing and only needs one complete
   -- BENCH chain in its log (the default delivery boot: every install row is written within seconds of the world).
   local warmup_ms = tonumber(radiant.util.get_config('benchmark_warmup_ms', 120000)) or 120000
   if warmup_ms < 5000 then warmup_ms = 5000 end
   if warmup_ms ~= 120000 then log:always('BENCH warmup shortened to %d ms (not a measured run)', warmup_ms) end
   radiant.set_realtime_timer('aoc bench start', warmup_ms, function()
      _t0 = radiant.get_realtime()
      _measuring = true
      -- Snapshot cumulative diagnostics at the measurement boundary.
      do
         local sp0 = rawget(_G, 'aoc')
         if sp0 then
            sp0.benchmark_window_t0 = _t0
         end
      end
      -- Wait for the first probe snapshot after window start.
      _ai0, _ai0_t, _ai0_fresh = nil, nil, false
      do
         local tries = 0
         local cap
         cap = radiant.set_realtime_interval('aoc bench ai0 capture', 1000, function()
            tries = tries + 1
            local spx = rawget(_G, 'aoc')
            local st = spx and spx.probe_state
            local fresh = st and type(st.t) == 'number' and st.t >= _t0
            local fault = radiant.util.get_config('v033_fault', '')
            if fault == 'stale' then
               fresh = false
               tries = 15
            end
            if fresh or tries >= 15 then
               _ai0 = _read_ai_sums()
               _ai0_t = st and st.t or nil
               _ai0_fresh = fresh and true or false
               cap:destroy()
            end
         end)
      end
      local ok_w0, w0 = pcall(function()
         return require('lib.work_counters').get()
      end)
      _work0 = ok_w0 and w0 or nil
      -- V-341 (G-352): carry realtime and gamestate ENDPOINTS on
      -- start/end so the official validator can derive
      -- speed_ratio = game-seconds / (real-seconds * speed) and fail
      -- closed on a paused or starved window (>=0.95 required).
      local gt0 = -1
      pcall(function() gt0 = radiant.gamestate.now() end)
      log:always('BENCH event=start t=0.0 rt=%.3f gt=%d nonce=%s',
         radiant.get_realtime(), gt0, _nonce)
      -- G-409: publish the window start so window-bounded censuses can
      -- reset their counters AT the window, not at install.
      aoc.benchmark_window_started = true
      -- G-410 v3: SYNCHRONOUS nonce-bound window callbacks. Registered
      -- censuses reset exactly here, not on a polling interval.
      aoc.benchmark_window_nonce = _nonce
      pcall(function()
         for _, cb in ipairs(aoc.benchmark_window_cbs or {}) do
            pcall(cb, 'start', _nonce)
         end
      end)

      if radiant.util.get_config('benchmark_treadmill', true) then
         _treadmill_timer = radiant.set_realtime_interval('aoc bench cycle',
            TREADMILL_INTERVAL_MS, _run_cycle)
         log:always('BENCH closed-loop cycle active: batch=%d cap=%d interval=%ds',
            _batch, TREADMILL_ITEM_CAP, TREADMILL_INTERVAL_MS / 1000)
      end

      if type(minutes) == 'number' and minutes > 0 then
         radiant.set_realtime_timer('aoc bench end', minutes * 60000, function()
            _measuring = false
            if _treadmill_timer then
               _treadmill_timer:destroy()
               _treadmill_timer = nil
            end
            local gt1 = -1
            pcall(function() gt1 = radiant.gamestate.now() end)
            log:always('BENCH event=end t=%.1f rt=%.3f gt=%d spawned_total=%d',
               radiant.get_realtime() - _t0, radiant.get_realtime(), gt1, _total_spawned)
            aoc.benchmark_window_ended = true
            -- G-410 v3: synchronous end/freeze for registered censuses.
            -- G-431: BEGIN/END per callback so a t=300 hang names its
            -- owner in the log tail.
            pcall(function()
               local cbs = aoc.benchmark_window_cbs or {}
               log:always('BENCH endcbs BEGIN n=%d', #cbs)
               for i, cb in ipairs(cbs) do
                  log:always('BENCH endcb %d BEGIN', i)
                  pcall(cb, 'end', _nonce)
                  log:always('BENCH endcb %d END', i)
               end
               log:always('BENCH endcbs END')
            end)

            -- Wait for a probe snapshot after window end before emitting RESULT.
            local t_end = radiant.get_realtime()
            local end_tries = 0
            local end_cap
            local _ai1_t = nil
            local _ai1_fresh = false

            local function _emit_result()
            -- Emit one self-contained result line for the harness.
            local ok, err = pcall(function()
               local ai1 = _read_ai_sums()
               local thinks, runs = -1, -1
               if _ai0 and ai1 then
                  thinks = ai1.thinks - _ai0.thinks
                  runs = ai1.runs - _ai0.runs
                  -- A probe reload resets sums; report invalid instead of negative work.
                  if thinks < 0 or runs < 0 then
                     thinks, runs = -1, -1
                  end
                  -- V-033: publish progression must be POSITIVE across the
                  -- window -- equal means no new publication and lower means
                  -- a probe reload; both invalidate the delta rather than
                  -- passing a stale/reset endpoint off as real work.
                  if ai1.publishes and _ai0.publishes
                        and ai1.publishes >= 0 and _ai0.publishes >= 0
                        and ai1.publishes <= _ai0.publishes then
                     thinks, runs = -1, -1
                  end
                  -- V-033: a stale edge snapshot (freshness handshake timed
                  -- out) may be up to a full report period old on either
                  -- side; the delta then measures an unknown window and is
                  -- invalid, never merely approximate.
                  if not (_ai0_fresh and _ai1_fresh) then
                     thinks, runs = -1, -1
                  end
               end

               local crafts, harvests, mined, built, houses = -1, -1, -1, -1, -1
               local ok_w1, w1 = pcall(function()
                  return require('lib.work_counters').get()
               end)
               if ok_w1 and w1 and _work0 then
                  crafts = w1.crafts - _work0.crafts
                  harvests = w1.harvests - _work0.harvests
                  mined = w1.mined - _work0.mined
                  built = w1.built - _work0.built
                  houses = w1.buildings_completed - _work0.buildings_completed
               end

               local sp = rawget(_G, 'aoc')
               local state = sp and sp.probe_state or nil
               local ui = state and state.ui_ok or -1
               local heals = state and state.heals or 0
               local patches = 'on'
               if radiant.util.get_config('patches_enabled', true) ~= true then
                  patches = 'off'
               end
               -- Attest the ACE version, branch, and world in every result.
               local ace_v = 'none'
               local ace_b = 'none'
               if sp and sp.ace_detected then
                  ace_v = tostring(sp.ace_version or '?')
                  ace_b = tostring(sp.ace_branch or '?')
               end
               local world = tostring(radiant.util.get_config('benchmark_world', 'village'))
               -- Counter health distinguishes incomplete installation from low work.
               local work_ok = 'unknown'
               pcall(function()
                  local WC = require 'lib.work_counters'
                  if type(WC.is_healthy) == 'function' then
                     work_ok = WC.is_healthy() and 'ok' or 'broken'
                  end
               end)
               -- Report the actual AI snapshot span and edge freshness.
               local ai_win_s = -1
               if type(_ai0_t) == 'number' and type(_ai1_t) == 'number' then
                  ai_win_s = math.floor(_ai1_t - _ai0_t + 0.5)
               end
               local ai_edges = (_ai0_fresh and _ai1_fresh) and 'fresh' or 'stale'
               -- Error-browser totals from the UI probe: the engine's own
               -- error record, cross-validating host-side log-regex counting.
               -- -1 = probe never attached the trace (field still present).
               local err_srv = state and state.err_server or -1
               local err_cli = state and state.err_client or -1
               -- World digest: cheap end-state fingerprint so pair halves can
               -- be checked for gross divergence (items in inventory + living
               -- citizens). -1 = the read failed, never a fake zero.
               local d_items = _count_items() or -1
               local d_cits = -1
               pcall(function()
                  local pop = stonehearth.population:get_population('player_1')
                  if pop then
                     d_cits = pop:get_citizen_count()
                  end
               end)
               -- V-021 (G-338): attest carries the runner's envelope hash
               -- ('dev' = explicitly non-judgeable, 'none' = legacy).
               local attest = tostring(radiant.util.get_config('attest', 'none'))
               log:always('BENCH RESULT spec=2 mod=%s patches=%s window_s=%d speed=%s'
                     .. ' ace=%s ace_branch=%s world=%s work=%s'
                     .. ' hauled=%d crafts=%d harvests=%d mined=%d built=%d houses=%d'
                     .. ' thinks=%d runs=%d ui=%s heals=%d cycles=%d'
                     .. ' ai_win_s=%d ai_edges=%s err_srv=%s err_cli=%s'
                     .. ' dig_items=%d dig_cits=%d attest=%s nonce=%s',
                  tostring(sp and sp.version or '?'), patches, minutes * 60, tostring(speed),
                  ace_v, ace_b, world, work_ok,
                  _work.hauled, crafts, harvests, mined, built, houses,
                  thinks, runs, tostring(ui), heals, _cycles,
                  ai_win_s, ai_edges, tostring(err_srv), tostring(err_cli),
                  d_items, d_cits, attest, _nonce)
            end)
            if not ok then
               log:always('BENCH RESULT spec=2 FAILED err=%s nonce=%s', tostring(err), _nonce)
            end

            -- End-of-run hook for fixtures. Nothing armed in the
            -- install phase survives to fire, and a timer armed at
            -- world-ready is discarded too, so a fixture that needs a
            -- LATE leg -- teardown, leak reconciliation, a second
            -- reading -- has no scheduler of its own. This event is the
            -- sanctioned ride-along. Guarded: a fixture must never be
            -- able to fail the benchmark it is riding.
            -- V301-EXEMPT: failures belong to the listening fixture.
            local okh, errh = pcall(function()
               radiant.events.trigger(radiant, 'aoc:benchmark:complete', { nonce = _nonce })
            end)
            if not okh then
               log:always('BENCH complete-hook err=%s', tostring(errh))
            end

            log:always('BENCH benchmark complete -- safe to quit the game')
            -- The UI probe exits after receiving bench_done=true.
            aoc.benchmark_done = true
            -- Transport-independent fallback exit (kill switch
            -- benchmark_autoexit=false): two of three 2026-08-23 boots
            -- had the V-360 dead long-poll, which also kills the UI
            -- probe's bridge-based quit and strands the process. The
            -- SERVER knows the bench is done, and radiant.exit
            -- (server.lua:27-28, _host:exit) is the same sanctioned
            -- API the autotest framework quits with. Grace period
            -- lets the probe's normal quit and final counter flushes
            -- go first; benchmark worlds are disposable by design.
            if radiant.util.get_config('benchmark_autoexit', true) ~= false then
               radiant.set_realtime_timer('aoc bench autoexit', 45000, function()
                  log:always('BENCH autoexit -- transport-independent server exit (the UI quit never arrived)')
                  radiant.exit(0)
               end)
            end
            end

            end_cap = radiant.set_realtime_interval('aoc bench ai1 capture', 1000, function()
               end_tries = end_tries + 1
               local spx = rawget(_G, 'aoc')
               local st = spx and spx.probe_state
               local fresh = st and type(st.t) == 'number' and st.t >= t_end
               if fresh or end_tries >= 15 then
                  _ai1_t = st and st.t or nil
                  _ai1_fresh = fresh and true or false
                  end_cap:destroy()
                  _emit_result()
               end
            end)
         end)
      end
   end)
end

function Benchmark.is_armed()
   return _armed
end

return Benchmark
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 28bd824d
