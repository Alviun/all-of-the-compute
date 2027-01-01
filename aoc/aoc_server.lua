-- Server entry point. Stonehearth uses strict globals, so optional globals are
-- always read through rawget(_G, ...).

-- V-1369: the test modules below load through lib/test_modules (left out outside a test session).
require('lib.test_modules').begin()

-- Final-review lead L5 census (harness only, gate l5_weak_census, default off): weak tables made from here on are
-- recorded with their source (patches/l5_census.lua).
-- V301-EXEMPT: a census must never be able to stop the mod from loading.
pcall(function()
   if radiant.util.get_config('l5_weak_census', false) ~= true then return end
   local m = require('lib.test_modules').load('patches.l5_census')
   m.hook()
end)

-- V-429 require census (gate v429_census, default OFF). This entry runs 178
-- top-level requires before its first log line, and a later config SKIP does
-- not reclaim the parse and top-level work, so the cost is measured here
-- before anything else happens.
--
-- It wraps _host.require, NOT the global require. env.lua's require resolves
-- relative module names through __get_current_module_name(3) -- a debug stack
-- lookup hardcoded to level 3 (radiant/lib/env.lua:45-61). Wrapping the global
-- would insert a frame, make level 3 point at the wrapper instead of the
-- calling module, and resolve every relative path against the wrong mod. The
-- host call happens AFTER that lookup (:58 then :60), so this seam cannot
-- disturb it.
--
-- package.loaded short-circuits cache hits before the host is reached (:49-52),
-- so what is measured here is genuine parse/execute work. env.lua may also call
-- the host up to three times for one module (relative, full path, radiant.lib
-- fallback, :60/:65/:70), so host_calls counts resolution attempts and is
-- expected to exceed the module count.
-- V-446 config reserve (gate v446_config_fix, default ON since 2026-10-11 per Alviun + G-1106; kill switch =false): the first executable statement of this
-- server VM (C-966: read from outside ~4.6 s before `world detected`).
-- Voluntary diagnostics: the server VM's start, for the load time aoc:diag_world reports (read-only, no gate).
-- V301-EXEMPT: a clock read must never stop the mod from loading.
pcall(function() require('lib.diag_clock') end)
-- V301-EXEMPT: the module catches its own faults; a failure here must never stop the mod from loading.
pcall(function() require('patches.v446_config_reserve').install_early() end)
-- Fix status for Advanced Settings (kill switch fix_status=false): records the PATCH rows written from here on.
-- V301-EXEMPT: the module catches its own faults; a failure here must never stop the mod from loading.
pcall(function() require('lib.fix_status').install('server') end)

local _v429 = nil
do
   -- V301-EXEMPT: a census must never be able to stop the mod from loading.
   pcall(function()
      if radiant.util.get_config('v429_census', false) ~= true then return end
      -- Required BEFORE the wrap exists, so the census module's own load
      -- is deliberately not in its own numbers.
      local RC = require 'lib.require_census'
      if RC.start() then _v429 = RC end
   end)
end

-- V-785: the module ran inside the server catalog build (catalog_scripts mixinto), before this entry; this only logs
-- its bounded receipt (census/digest rows only under their harness gates).
pcall(function()
   local m = require 'patches.v785_catalog'
   m.report('server')
   local sh = rawget(_G, 'stonehearth')
   local svc = sh and rawget(sh, 'catalog')
   m.report_digest('server', svc and type(svc.get_catalog) == 'function' and svc:get_catalog())
end)
-- V-1124: the catalog this session built is written as a record, or the record it came from is reported
pcall(function()
   local m = require 'patches.v1124_catalogrecord'
   local sh = rawget(_G, 'stonehearth')
   local svc = sh and rawget(sh, 'catalog')
   m.finish('server', svc and type(svc.get_catalog) == 'function' and svc:get_catalog())
end)
pcall(function()
   local m = require 'patches.v529_matsubsets'
   m.report('server')
end)

local PerfMonitor = require 'monitor.perf_monitor'
local StateMonitor = require 'monitor.state_monitor'
local Benchmark = require 'benchmark.benchmark'
local GcTuning = require 'patches.gc_tuning'
local Bugfixes = require 'patches.bugfixes'
local LuaOptimizations = require 'patches.lua_optimizations'
local QuickWins = require 'patches.quick_wins'
local ChurnFixes = require 'patches.churn_fixes'
local InvisibleWins = require 'patches.invisible_wins'
local V080 = require 'patches.v080_wins'
local V090 = require 'patches.v090_wins'
local V100 = require 'patches.v100_wins'
local V110 = require 'patches.v110_wins'
local V120 = require 'patches.v120_wins'
local V130 = require 'patches.v130_wins'
local V140 = require 'patches.v140_wins'
local V150 = require 'patches.v150_wins'
local V160 = require 'patches.v160_wins'
local V170 = require 'patches.v170_wins'
local V180 = require 'patches.v180_wins'
local V200 = require 'patches.v200_wins'
local V220 = require 'patches.v220_wins'
local V260 = require 'patches.v260_wins'
local V290 = require 'patches.v290_wins'
local V300 = require 'patches.v300_wins'
local V310 = require 'patches.v310_wins'
local V320 = require 'patches.v320_wins'
local V330 = require 'patches.v330_wins'
local V340 = require 'patches.v340_wins'
local V350 = require 'patches.v350_wins'
local V370 = require 'patches.v370_wins'
local V410 = require 'patches.v410_wins'
local V430 = require 'patches.v430_wins'
local V460 = require 'patches.v460_wins'
local V500 = require 'patches.v500_wins'
local V510 = require 'patches.v510_wins'
local V520 = require 'patches.v520_wins'
local V530 = require 'patches.v530_wins'
local V064Root = require 'patches.v064_root'
local V064Fixture = require('lib.test_modules').load('patches.v064_fixture')
local V168Census = require('lib.test_modules').load('patches.v168_census')
local V172Fix = require 'patches.v172_fix'
local V049Cell = require('lib.test_modules').load('patches.v049_cell')
local V012Shadow = require 'patches.v012_shadow'
local LadderCensus = require('lib.test_modules').load('patches.ladder_census')
local V131Census = require 'patches.v131_census'
local V176Fix = require 'patches.v176_fix'
local V179Fixture = require('lib.test_modules').load('patches.v179_fixture')
local V012Cell = require('lib.test_modules').load('patches.v012_cell')
local LoadAllocProf = require('lib.test_modules').load('patches.loadalloc_prof')   -- research: Lua heap and engine memory profile at radiant:game_loaded (loadalloc_prof, default off)
local K6Fixture = require('lib.test_modules').load('patches.k6_fixture')
local V025Fixture = require('lib.test_modules').load('patches.v025_fixture')
local V126Fix = require 'patches.v126_fix'
local V073Fixture = require('lib.test_modules').load('patches.v073_fixture')
local V540Census = require('lib.test_modules').load('patches.v540_census')
local V550Census = require('lib.test_modules').load('patches.v550_census')
local V550 = require 'patches.v550_wins'
local V560Census = require('lib.test_modules').load('patches.v560_census')
local K29Shadow = require 'patches.k29_shadow'
local V066Probe = require('lib.test_modules').load('patches.v066_probe')
local V066Shadow = require 'patches.v066_shadow'
local V066Oracle = require 'patches.v066_oracle'
local V570 = require 'patches.v570_wins'
local V575Census = require('lib.test_modules').load('patches.v575_census')
local V580Census = require('lib.test_modules').load('patches.v580_census')
local V590LuaProf = require('lib.test_modules').load('patches.v590_luaprof')
local V128Slots = require 'patches.v128_slots'
local V128Fixture = require('lib.test_modules').load('patches.v128_fixture')
local V127Share = require 'patches.v127_share'
local V127Fixture = require('lib.test_modules').load('patches.v127_fixture')
local V128Cell = require 'patches.v128_cell'
local V18XBuild2 = require 'patches.v18x_build2'
local V18XCell = require('lib.test_modules').load('patches.v18x_cell')
local V183Cell = require('lib.test_modules').load('patches.v183_cell')
local V060Fixture = require('lib.test_modules').load('patches.v060_fixture')
local V160Lazy = require 'patches.v160_lazy'
local V160Fixture = require 'patches.v160_fixture'
local V186Water = require 'patches.v186_water'
local V187Astar = require 'patches.v187_astar'
local V188Restock = require 'patches.v188_restock'
local V206Restock = require 'patches.v206_restock'
local V211Leases = require 'patches.v211_leases'
local V219Survivors = require 'patches.v219_survivors'
local V235Cooldown = require 'patches.v235_cooldown'
local V237Terrain = require 'patches.v237_terrain'
local V238Resources = require 'patches.v238_resources'
local V239Trackers = require 'patches.v239_trackers'
local V240Buffs = require 'patches.v240_buffs'
local V241Entities = require 'patches.v241_entities'
local V249Seasons = require 'patches.v249_seasons'
local V250Pasture = require 'patches.v250_pasture'
local V252Unitinfo = require 'patches.v252_unitinfo'
local V068Connections = require 'patches.v068_connections'
local V253Alarm = require 'patches.v253_alarm'
local V254Field = require 'patches.v254_field'
local V255Scaffold = require 'patches.v255_scaffold'
local V257Hydro = require 'patches.v257_hydro'
local V258Clipmask = require 'patches.v258_clipmask'
local V265Terrainpatch = require 'patches.v265_terrainpatch'
local V064Gate = require 'patches.v064_gate'
local D1Matcache = require 'patches.d1_matcache'
local PerfCensus = require('lib.test_modules').load('patches.perf_census')
local V275Errand = require 'patches.v275_errand'
local V301Fault = require 'patches.v301_fault'
local V316Waiters = require 'patches.v316_waiters'
local V321Desires = require 'patches.v321_desires'
local V311Census = require('lib.test_modules').load('patches.v311_census')
local V324LadderGuard = require 'patches.v324_ladder_guard'
local V325WorkListener = require 'patches.v325_worklistener'
local V324Matrix = require('lib.test_modules').load('patches.v324_matrix')
local V247EventMemo = require 'patches.v247_eventmemo'
local V326LogArgs = require 'patches.v326_logargs'
local V327FogSpawn = require 'patches.v327_fogspawn'
local V281PointLog = require 'patches.v281_pointlog'
local V547Abandon = require 'patches.v547_dispatch_abandon'   -- V-547 abandon keeps the four dispatch quests without an abandon edge (v547_fix, default on)
local V801ShopWarm = require 'patches.v801_shop_warm'   -- V-801 shop item paths converted ahead of the first merchant restock (v801_fix, default on)
local V315PatrolPf = require 'patches.v315_patrolpf'
local V315Matrix = require 'patches.v315_matrix'
local V327Matrix = require 'patches.v327_matrix'
local V264Matrix2 = require('lib.test_modules').load('patches.v264_matrix2')
local V131Matrix = require('lib.test_modules').load('patches.v131_matrix')
local V0670Census = require('lib.test_modules').load('patches.v0670_census')
-- Chunk register cap (2026-08-21): newer modules are assigned as
-- direct MODULES fields AFTER the table literal below. Every chunk
-- local costs a permanent register, and exceeding the Lua 5.1
-- MAXVARS/complexity cap killed the whole server mod at compile time.
-- See the _extend note below.
local V165Profile = require 'patches.v165_profile'
local V165Fix = require 'patches.v165_fix'
local V202Cell = require('lib.test_modules').load('patches.v202_cell')
local V325Matrix = require 'patches.v325_matrix'
local V049Fix = require 'patches.v049_fix'
local V264PatchWater = require 'patches.v264_patchwater'
local LuaSampler = require('lib.test_modules').load('patches.lua_sampler')
local V335Mining = require 'patches.v335_miningslice'
local V172Digest = require 'patches.v172_digest'
local V297SvProbe = require('lib.test_modules').load('patches.v297_svprobe')
local V336Cell = require 'patches.v336_placementkey'
local V333Census = require 'patches.v333_stattitle'
local V0640Cells = require('lib.test_modules').load('patches.v0640_cells')
local V125Mining = require 'patches.v125_mining'
local V168Gate = require 'patches.v168_gate'
local V076Pasture = require 'patches.v076_pasture'
local V154Costs = require 'patches.v154_costs'
local V156Ray = require 'patches.v156_ray'
local V059Workshop = require 'patches.v059_workshop'
local V193Status = require 'patches.v193_status'
local V194Scenario = require 'patches.v194_scenario'
local V195Shelter = require 'patches.v195_shelter'
local V196Equipment = require 'patches.v196_equipment'
local V197Killfanout = require 'patches.v197_killfanout'
local V0650Instruments = require 'patches.v0650_instruments'
local V072Shadow = require 'patches.v072_dispatch_shadow'
local V073Shadow = require 'patches.v073_broker_shadow'
local V203Material = require 'patches.v203_material'
local V204Validity = require 'patches.v204_validity'
local V205Territory = require 'patches.v205_territory'
local V200Cell = require('lib.test_modules').load('patches.v200_cell')
local V590Wins = require 'patches.v590_wins'
local V591Wins = require 'patches.v591_wins'
local V157Census = require('lib.test_modules').load('patches.v157_census')
local V077Shadow = require 'patches.v077_shadow'
local V061Census = require 'patches.v061_census'
local K043Census = require('lib.test_modules').load('patches.k043_census')
local V106Cap = require 'patches.v106_cap'
local V156Probe = require 'patches.v156_probe'
local V113Shadow = require 'patches.v113_shadow'
local V057Fix = require 'patches.v057_fix'
local BootProbe = require('lib.test_modules').load('patches.boot_probe')
local SengameCensus = require('lib.test_modules').load('patches.sengame_census')
local G3Probe = require('lib.test_modules').load('patches.g3_probe')
local K5Probe = require('lib.test_modules').load('patches.k5_probe')
local B9Experiment = require('lib.test_modules').load('patches.b9_experiment')
local F53Probe = require('lib.test_modules').load('patches.f53_probe')
local TickCensus = require('lib.test_modules').load('patches.tick_census')
local F53Experiment = require('lib.test_modules').load('patches.f53_experiment')
local PerfCounters = require 'lib.perf_counters'
local ForceSpeed = require 'lib.force_speed'

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('main'))

-- V-1197: the host microsecond clock read whole across its 71.6-minute wrap (kill switch mods.aoc.v1197_fix=false)
require('lib.clock_us').install('server')

-- Single source of truth: the version lives ONLY in manifest.json
-- (info.mod_version); entry points and the menu badge derive it.
local MOD_VERSION = 'unknown'
do
   -- V301-EXEMPT: a failed manifest read falls back to 'unknown'.
   local ok, v = pcall(function()
      return radiant.resources.load_manifest('aoc').info.mod_version
   end)
   if ok and type(v) == 'string' and #v > 0 then
      MOD_VERSION = v
   end
end

aoc = {
   version = MOD_VERSION,
   monitor = PerfMonitor,
   state = StateMonitor,
   benchmark = Benchmark,
   gc = GcTuning,
   bugfixes = Bugfixes,
   ace_detected = false,
}

log:always('All Of The Compute (AOC) v%s (server) loading -- built and tested with ACE 0.9.6.23b', MOD_VERSION)
-- G-1343 #5 census only (mods.aoc.g1343_census, off by default): count the FilteredTrace objects built from here until
-- V-535 wraps the class at ACE's boundary (patches/v535_filteredtrace.lua takes this counter off before it pins the
-- original constructor): the traces an earlier install could still reach
if radiant.util.get_config('g1343_census', false) == true then
   pcall(function()
      local FT = radiant.mods.require('radiant.modules.filtered_trace')
      local init = rawget(FT, '__init')
      if type(init) == 'function' and rawget(FT, '_aoc_g1343_early') == nil then
         local early = { orig = init, n = 0 }
         FT._aoc_g1343_early = early
         FT.__init = function(self, ...)
            early.n = early.n + 1
            return init(self, ...)
         end
      end
   end)
end

-- V-429: the census covers exactly the window between the entry's first
-- require and this line -- the requires that happen before AOC can log
-- anything at all. Emitted here so the row is bound to that window and
-- nothing later.
do
   -- V301-EXEMPT: reporting must never be able to stop the load.
   pcall(function()
      if _v429 == nil then return end
      -- Unhook first: the census must not outlive the load window it
      -- was built to measure, and the report itself reads config.
      _v429.stop()
      -- top_n = 0 emits EVERY module row, which is what an
      -- independently auditable cold log needs (G-538).
      _v429.report(log, tonumber(radiant.util.get_config('v429_top_n', 15)) or 15, 'server')
   end)
end

-- V-431 ordered mod/manifest fingerprint (gate v431_fingerprint, default
-- OFF). Without an identical ordered fingerprint across two loads the
-- word "unchanged" is forbidden, and with it the whole ~9.2 s window as
-- a claimed win. The native phase timestamps stay in the log; this
-- supplies the half that Lua can actually prove.
do
   -- V301-EXEMPT: an instrument must never be able to stop the load.
   pcall(function()
      if radiant.util.get_config('v431_fingerprint', false) ~= true then return end
      require('lib.mod_fingerprint').report(
         log, 'server',
         tostring(radiant.util.get_config('benchmark_run_nonce', 'none')),
         radiant.util.get_config('v431_list_mods', false) == true)
   end)
end

local _k46_host = rawget(_G, '_host')
local _k46_t0 = _k46_host and _k46_host:get_realtime_us() or 0
local _k46_enabled = require('lib.telemetry_gate').enabled()
aoc.k46 = { marks = {} }
function aoc.k46.mark(name)
   if _k46_enabled and aoc.k46.marks[name] == nil and _k46_host then
      aoc.k46.marks[name] = math.floor((_k46_host:get_realtime_us() - _k46_t0) / 1000)
   end
end
aoc.k46.mark('vm_start')

-- Do not restore radiant module overrides from an unpacked mod: even identical
-- copies can fail during boot. Conditional calendar dirtying also triggered a
-- native duplicate-data-mode assertion through client datastore traces.

-- Start monitors only for telemetry or benchmark sessions.
if require('lib.telemetry_gate').enabled() then
   PerfMonitor.start('server')
else
   log:always('PerfMonitor disabled (telemetry_enabled=false; release mode)')
end
require('monitor.res_probe').install('server')   -- diagnostic, gate res_probe (default off)
GcTuning.install('server')
-- Catalog loading completes before this entry point. Any catalog interception
-- must therefore be mounted as a version-locked resource override.
Benchmark.init()

-- Class patches must apply AFTER ACE's monkey patching so every require
-- resolves to the ACE-patched class. ACE fires this on the radiant object
-- when its patching completes (stonehearth_ace_server.lua:334); when ACE
-- is absent, the fallback below applies them at radiant:required_loaded.
-- Disabling patches keeps telemetry active for a comparable baseline world.
local function _patches_enabled()
   local enabled = radiant.util.get_config('patches_enabled', true)
   if not enabled then
      log:always('PATCHES DISABLED via config -- telemetry-only baseline mode')
   end
   return enabled
end

-- Lua 5.1 caps a closure at 60 UPVALUES. With one local per patch module
-- the install closures blew past the cap on 2026-08-16 ("function at line
-- 113 has more than 60 upvalues") and the WHOLE module silently failed to
-- load. The install lists are therefore data: the closures reference ONE
-- table. Never go back to per-module locals inside these closures.
local MODULES = {
   Bugfixes = Bugfixes, LuaOptimizations = LuaOptimizations,
   QuickWins = QuickWins, ChurnFixes = ChurnFixes,
   InvisibleWins = InvisibleWins,
   V080 = V080, V090 = V090, V100 = V100, V110 = V110, V120 = V120,
   V130 = V130, V140 = V140, V150 = V150, V160 = V160, V170 = V170,
   V180 = V180, V200 = V200, V220 = V220, V260 = V260, V290 = V290,
   V300 = V300, V310 = V310, V320 = V320, V330 = V330, V340 = V340,
   V350 = V350, V370 = V370, V410 = V410, V430 = V430, V460 = V460,
   V500 = V500, V510 = V510, V520 = V520, V530 = V530,
   V064Root = V064Root, V064Fixture = V064Fixture,
   V168Census = V168Census, V172Fix = V172Fix, V049Cell = V049Cell,
   V012Shadow = V012Shadow, LadderCensus = LadderCensus,
   V131Census = V131Census, V179Fixture = V179Fixture,
   V176Fix = V176Fix, V012Cell = V012Cell, LoadAllocProf = LoadAllocProf,
   K6Fixture = K6Fixture, V073Fixture = V073Fixture,
   V025Fixture = V025Fixture, V126Fix = V126Fix,
   V540Census = V540Census, V550Census = V550Census, V550 = V550,
   V560Census = V560Census, K29Shadow = K29Shadow,
   V066Probe = V066Probe, V066Shadow = V066Shadow, V066Oracle = V066Oracle,
   V570 = V570, V575Census = V575Census, V580Census = V580Census,
   V590LuaProf = V590LuaProf, V590Wins = V590Wins, V591Wins = V591Wins,
   V128Slots = V128Slots, V128Fixture = V128Fixture,
   V127Share = V127Share, V127Fixture = V127Fixture, V128Cell = V128Cell,
   V18XBuild2 = V18XBuild2, V18XCell = V18XCell, V183Cell = V183Cell,
   V060Fixture = V060Fixture, V160Lazy = V160Lazy, V160Fixture = V160Fixture,
   V186Water = V186Water, V187Astar = V187Astar, V188Restock = V188Restock,
   V206Restock = V206Restock, V211Leases = V211Leases, V235Cooldown = V235Cooldown,
   V219Survivors = V219Survivors,
   V237Terrain = V237Terrain, V238Resources = V238Resources,
   V239Trackers = V239Trackers, V240Buffs = V240Buffs,
   V241Entities = V241Entities, V249Seasons = V249Seasons,
   V250Pasture = V250Pasture, V252Unitinfo = V252Unitinfo,
   V068Connections = V068Connections, V253Alarm = V253Alarm,
   V254Field = V254Field, V255Scaffold = V255Scaffold,
   V257Hydro = V257Hydro, V258Clipmask = V258Clipmask,
   V265Terrainpatch = V265Terrainpatch, V064Gate = V064Gate,
   D1Matcache = D1Matcache, PerfCensus = PerfCensus,
   V275Errand = V275Errand, V301Fault = V301Fault,
   V316Waiters = V316Waiters, V321Desires = V321Desires,
   V311Census = V311Census, V324LadderGuard = V324LadderGuard,
   V325WorkListener = V325WorkListener, V324Matrix = V324Matrix,
   V247EventMemo = V247EventMemo, V326LogArgs = V326LogArgs,
   V327FogSpawn = V327FogSpawn,
   V281PointLog = V281PointLog, V547Abandon = V547Abandon, V801ShopWarm = V801ShopWarm, V315PatrolPf = V315PatrolPf,
   V315Matrix = V315Matrix, V327Matrix = V327Matrix,
   V264Matrix2 = V264Matrix2,
   V165Profile = V165Profile, V165Fix = V165Fix, V202Cell = V202Cell,
   V131Matrix = V131Matrix, V0670Census = V0670Census,
   -- Modules added on 2026-08-21 are assigned as direct fields after the
   -- literal to stay below the register limit; see the require block above.
   V325Matrix = V325Matrix, V049Fix = V049Fix,
   V264PatchWater = V264PatchWater,
   LuaSampler = LuaSampler, V335Mining = V335Mining,
   V172Digest = V172Digest, V336Cell = V336Cell, V333Census = V333Census,
   V297SvProbe = V297SvProbe,
   V125Mining = V125Mining, V168Gate = V168Gate, V076Pasture = V076Pasture,
   V154Costs = V154Costs, V156Ray = V156Ray, V059Workshop = V059Workshop,
   V193Status = V193Status, V194Scenario = V194Scenario, V195Shelter = V195Shelter,
   V196Equipment = V196Equipment, V197Killfanout = V197Killfanout,
   V0650Instruments = V0650Instruments, V072Shadow = V072Shadow, V073Shadow = V073Shadow,
   V203Material = V203Material, V204Validity = V204Validity,
   V205Territory = V205Territory, V200Cell = V200Cell,
   V0640Cells = V0640Cells,
   V157Census = V157Census, V077Shadow = V077Shadow,
   V061Census = V061Census, K043Census = K043Census, V106Cap = V106Cap,
   V156Probe = V156Probe, V113Shadow = V113Shadow, V057Fix = V057Fix,
   BootProbe = BootProbe, SengameCensus = SengameCensus,
   G3Probe = G3Probe, K5Probe = K5Probe, B9Experiment = B9Experiment,
   F53Probe = F53Probe, TickCensus = TickCensus,
   F53Experiment = F53Experiment,
}
-- Modules added after the register-cap incident: direct fields only,
-- never new chunk locals (see the cap note above).
MODULES.V086Progress = require 'patches.v086_progress'
MODULES.PersistMatrix = require('lib.test_modules').load('patches.persist_matrix')
MODULES.V120Defaults = require 'patches.v120_defaults'
MODULES.V278Cell = require('lib.test_modules').load('patches.v278_cell')
MODULES.V336Fix = require 'patches.v336_fix'
MODULES.V323FilterProf = require('lib.test_modules').load('patches.v323_filterprof')
MODULES.V302Matrix = require('lib.test_modules').load('patches.v302_matrix')
MODULES.V338WorkCell = require('lib.test_modules').load('patches.v338_workcell')
MODULES.V427Census = require('lib.test_modules').load('patches.v427_census')
MODULES.V111Teardown = require 'patches.v111_ace_teardown'
MODULES.V111Collect = require 'patches.v111_collect_seam'
MODULES.V111Cell = require('lib.test_modules').load('patches.v111_cell')
MODULES.V111Ship = require 'patches.v111_shipcheck'
MODULES.V807EvolveGuard = require 'patches.v807_evolveguard'
MODULES.V450Fix = require 'patches.v450_fix'
MODULES.V451Census = require('lib.test_modules').load('patches.v451_census')
MODULES.V311Census2 = require('lib.test_modules').load('patches.v311_census2')
MODULES.V165Sampler = require('lib.test_modules').load('patches.v165_sampler')
MODULES.V356CeilCell = require('lib.test_modules').load('patches.v356_ceilcell')
MODULES.V451Cell = require('lib.test_modules').load('patches.v451_cell')
MODULES.V451Fix = require 'patches.v451_fix'
MODULES.V451ActCell = require('lib.test_modules').load('patches.v451_actcell')
MODULES.V451MatrixCell = require('lib.test_modules').load('patches.v451_matrixcell')
-- V-133 is R-133/BOM (G-682): the seam itself is real, but its value is
-- terminally immaterial (free-candidate gross ~822x below the 0.25 ms/s floor).
-- The source files (v133_cachegate/digest/costcell/cell) are kept as archive
-- evidence per the V-279 pattern; they are deliberately not registered.
MODULES.V405Cell = require('lib.test_modules').load('patches.v405_cell')
MODULES.V452Fix = require 'patches.v452_fix'
MODULES.V452Cell = require('lib.test_modules').load('patches.v452_cell')
MODULES.V442TownLeg = require 'patches.v442_townleg'
MODULES.V466HitchDag = require 'patches.v466_hitchdag'
MODULES.V313ABCensus = require('lib.test_modules').load('patches.v313ab_census')
MODULES.V313Fix3 = require 'patches.v313_fix3'
MODULES.V313Cell3 = require('lib.test_modules').load('patches.v313_cell3')
MODULES.V478Fix = require 'patches.v478_fix'
MODULES.CropListRetrofit = require 'patches.crop_list_retrofit'
MODULES.CropRetrofitCell = require('lib.test_modules').load('patches.crop_retrofit_cell')
MODULES.V478Cell = require('lib.test_modules').load('patches.v478_cell')
MODULES.V478Fixture = require('lib.test_modules').load('patches.v478_fixture')
MODULES.V084Cell = require 'patches.v084_cell'
MODULES.AocAutotestRunner = require 'patches.aoc_autotest_runner'
MODULES.V460Fix = require 'patches.v460_growth_fix'
MODULES.V279Census = require('lib.test_modules').load('patches.v279_census')
MODULES.V222Router = require 'patches.v222_router'
MODULES.V222Sleep = require 'patches.v222_sleep'
MODULES.V455Fix = require 'patches.v455_physics_empty'
MODULES.V470Teardown = require 'patches.v470_trace_teardown'
MODULES.MassCensus = require('lib.test_modules').load('patches.mass_seam_census')
MODULES.V483Fix = require 'patches.v483_fix'   -- V-483 inventory container-map restore invariant; default off (G-730).
MODULES.V484Diag = require('lib.test_modules').load('patches.v484_roster_diag')-- V-484 roster-load ownership capture; diagnostics only, default off (G-737).
MODULES.CraftGapDiag = require('lib.test_modules').load('patches.craftgap_diag')-- collect_ingredient task-gap measurement; diagnostics only, default off (player finding 2026-09-03, ID pending).
MODULES.TaskCensus = require('lib.test_modules').load('patches.task_outcome_census')-- per-activity task start/complete/interrupt census; observation only, default off (V-420/V-485 investigation).
MODULES.BuildMineCensus = require('lib.test_modules').load('patches.buildmine_census')-- ground sleep on Build2 and mining reservation census; observation only, default off (V-146/V-575 investigation).
MODULES.MineThrashDiag = require('lib.test_modules').load('patches.minethrash_diag')-- mine/build oscillation census; diagnostics only, default off (player finding 2026-09-03, ID pending).
-- V-423 retired as R-423/BOM (G-724): its fix and cell modules stay on disk
-- for the dossier but are no longer registered or installed.
MODULES.V352Broker = require 'patches.v352_broker'
MODULES.V221Hub = require 'patches.v221_hub'
MODULES.V352Cell = require('lib.test_modules').load('patches.v352_cell')
MODULES.VGulaCensus = require('lib.test_modules').load('patches.v_gula_census')
MODULES.V191Fastpath = require 'patches.v191_fastpath'
MODULES.V191Cell = require('lib.test_modules').load('patches.v191_cell')
MODULES.V312Shadow = require 'patches.v312_shadow'
MODULES.V208Dispatch = require 'patches.v208_dispatch'
-- V-355 (reopened G-1013 after R-355/BOM): transient per-restock canonical-path memo, policy C (string + nil),
-- measured by the preregistered pair benchmarks/pairs/v355_ottoman_prereg.json; default on, kill switch v355_fix=false.
MODULES.V355ShopUri = require 'patches.v355_shop_uri'
MODULES.V129Routegate = require 'patches.v129_routegate'
MODULES.V121Hostauth = require 'patches.v121_hostauth'
MODULES.V119Fix = require 'patches.v119_settings_apply'
MODULES.V362Wardrefill = require 'patches.v362_wardrefill'
-- V-350 is R-350/BOM (G-498, operator-ordered): certificate immaterial
-- in real profile (18 searches / 1 positive over 8+15 min vs 100+
-- threshold). Files remain as archive; not registered (V-279 pattern).
-- MODULES.V350Census = require 'patches.v350_census'
MODULES.V352Census = require('lib.test_modules').load('patches.v352_census')
MODULES.V353Census = require('lib.test_modules').load('patches.v353_census')
MODULES.V373Biomegate = require 'patches.v373_biomegate'
MODULES.V244Census = require('lib.test_modules').load('patches.v244_census')
MODULES.V375Ownership = require 'patches.v375_ownership'
-- MODULES.V350Fix = require 'patches.v350_fix'   -- R-350/BOM (G-498)
MODULES.V078Foreign = require 'patches.v078_foreign'
MODULES.V078Registry = require 'patches.v078_registry'
MODULES.V312Harness = require('lib.test_modules').load('patches.v312_harness')
-- V-279 is R-279/BOM (C-371 verdict): two full body replicas for
-- 0.004-0.008 percent of one core did not justify the product risk.
-- The v279_fix.lua file remains as an archive but is not registered.
MODULES.V366Roofmask = require 'patches.v366_roofmask'
MODULES.VCombatPatrolCensus = require('lib.test_modules').load('patches.v_combat_patrol_census')
MODULES.V280Census = require('lib.test_modules').load('patches.v280_census')
MODULES.V278Census = require 'patches.v278_census'
MODULES.V365Cell = require('lib.test_modules').load('patches.v365_cell')
MODULES.V365Fix = require 'patches.v365_rotatefix'
-- Group 4 (2026-09-05): source-cell-green correctness fixes, all default on, SP-only.
MODULES.V503Fix = require 'patches.v503_campaignteardown'
MODULES.V505Fix = require 'patches.v505_titancancel'
MODULES.V507Fix = require 'patches.v507_musicguard'
MODULES.V508Fix = require 'patches.v508_stackexpiry'
MODULES.V510Fix = require 'patches.v510_daybonus_restore'
MODULES.V511Fix = require 'patches.v511_buffbulletin'
MODULES.V369Fix = require 'patches.v369_sproutingowner'
MODULES.V561Fix = require 'patches.v561_scenariooffset'  -- V-561 surface scenario occupied-overwrite query inspects the visited cell; after V194Scenario (v561_fix)
MODULES.V539Fix = require 'patches.v539_aurafilter'     -- V-539/V-710 aura pulse skips the unused target player id and a rejected target's range test; before V094Fix (v539_fix)
MODULES.V612Fix = require 'patches.v612_weatherbulletin'  -- V-612 whiteout/meteor bulletins drop the close callback their controllers lack (v612_fix)
MODULES.V565Fix = require 'patches.v565_visibleclamp'  -- V-565 shown attribute clamps come from public modifiers only (v565_fix)
MODULES.V555Fix = require 'patches.v555_packmule'  -- V-555 Pack Mule releases its own speed modifier before remove_trait/clear_all_traits unlinks the trait (v555_fix)
MODULES.V556Fix = require 'patches.v556_emptyowner'  -- V-556 Empathetic retires the old town trace and score data when its citizen's owner becomes empty (v556_fix)
MODULES.V568Fix = require 'patches.v568_roommateskip'  -- V-568 a shared-room pair whose two roommate flags are already true skips its ray (v568_fix)
MODULES.V583Fix = require 'patches.v583_inc2d'  -- V-583 radiant.inc2d counts the first default increment of a new major row (v583_fix)
MODULES.V760Fix = require 'patches.v760_timerreason'  -- V-760 persistent TimerController answers get_reason for the opt-in timer stats (v760_fix)
MODULES.V288Census = require('lib.test_modules').load('patches.v288_census')-- V-288 read-only calendar timer cohort census (v288_census, default off)
MODULES.V589Fix = require 'patches.v589_fertilizelastdose'  -- V-589 an empty hand after the last fertilizer dose skips the search/walk to the next crop (v589_fix)
MODULES.V094Fix = require 'patches.v094_buffrestore'      -- V-094 six timer buff scripts keep their saved pulse deadline/period/incapacitation budget across load; default on since 2026-09-12 (v094_fix)
MODULES.V493Fix = require 'patches.v493_pasturecapture'
MODULES.V497Fix = require 'patches.v497_goldmerge'
MODULES.V499Fix = require 'patches.v499_collectioncommit'
MODULES.V332Carrier = require('lib.test_modules').load('patches.v332_cell')-- harness-only ordering hook, default off (v332_carrier_hook)
MODULES.V526Cell = require('lib.test_modules').load('patches.v526_cell')-- harness-only: journal status/release + hold hook, default off (v526_hold_registration)
MODULES.V520Fix = require 'patches.v520_stairshole'   -- default on (G-930): stairs hole region kept through copies/rotation/template placement (v520_fix)
MODULES.V498Probe = require('lib.test_modules').load('patches.v498_cell')-- V-498 read-only alternate-form probe, default off (v498_probe)
MODULES.V260Census = require('lib.test_modules').load('patches.v260_census')-- V-260 persistence-write wall census, default off (v260_census)
MODULES.V201Census = require('lib.test_modules').load('patches.v201_census')-- V-201 walk_in_formation replan counters, default off (v201_census)
MODULES.V424Census = require('lib.test_modules').load('patches.v424_census')-- V-424 FoodAvailable wakeup/finder census, default off (v424_census)
MODULES.V212Census = require('lib.test_modules').load('patches.v212_census')-- V-212 wilderness-signal population census, default off (v212_census)
MODULES.V180Census = require('lib.test_modules').load('patches.v180_census')-- V-180 combat-idle shuffle/leash instrumentation, default off (v180_census)
MODULES.V201Census = require('lib.test_modules').load('patches.v201_census')-- V-201 walk-in-formation restart census, default off (v201_census)
MODULES.V698Census = require('lib.test_modules').load('patches.v698_census')-- V-698 permanent TYPE-activation census, default off (v698_census)
MODULES.V698Fix = require 'patches.v698_typerest'  -- V-698 a place/build type task rests while its request table is empty (v698_fix, default on)
MODULES.V1584Alert = require 'patches.v1584_ogoalert'  -- V-1584 a mission's failed-search alert replaces the one before it (v1584_fix, default on)
MODULES.V884Mask = require 'patches.v884_maskfirst'  -- V-884 a chunk's allowed-mask question answered from the first remaining cube (v884_fix, default on)
MODULES.V464StopDetach = require 'patches.v464_stopdetach'  -- V-464 a stopped hit stun lets go of its own effect completion (v464_fix, default on)
MODULES.V464Census = require('lib.test_modules').load('patches.v464_census')-- V-464 HitStun generation census, default off (v464_census)
MODULES.V522Fix = require 'patches.v522_demolition'    -- V-522 demolition collects Primary + Secondary building orders, default off (v522_fix)
MODULES.V100Fix = require 'patches.v100_opstack'       -- V-100 undo history retired after plan start / instabuild / finished restore, default off (v100_fix)
MODULES.V122Fix = require 'patches.v122_settingsvalues' -- V-122 gameplay settings stored as values only, UI endpoint rebuilt from the server schema, default on (kill switch v122_fix)
MODULES.V122Cell = require 'patches.v122_cell'         -- V-122 save/load leg: snapshot of the restored settings before the client's first set, default off (v122_cell)
-- G-897 data-finding fixes on owned consumption seams (each with its own kill switch, default off until the cells pass)
MODULES.V655Fix = require 'patches.v655_catalogicon'   -- V-655 Rayya herbalist hood catalog icon (v655_fix)
MODULES.V606Fix = require 'patches.v606_gutsclamp'     -- V-606 bed-knockout guts subtraction clamped for the Master Survivalist branch (v606_fix)
MODULES.V563Fix = require 'patches.v563_harvestrecovery'   -- V-563 missing-crop harvest recovery clears the stale plot instead of throwing (v563_fix)
MODULES.V679Fix = require 'patches.v679_release_signal'    -- V-679 released building material reservation re-signals costs_changed once (v679_fix)
MODULES.V546Fix = require 'patches.v546_onceonly'          -- V-546 DispatchQuest once-only journal: owned return timer, attempted/confirmed per citizen, terminal latch (v546_fix)
MODULES.V687Fix = require 'patches.v687_projectile_abort'  -- V-687 ranged shot / projectile toward a target without a world location aborts before impact with its entity and assault (v687_fix)
MODULES.V617Fix = require 'patches.v617_departed'  -- V-617 a water that leaves every chunk of a signal revokes its membership (v617_fix)
MODULES.V512Census = require('lib.test_modules').load('patches.v512_census')-- V-512 read-only census of smart-crafting maintain products the make consumer discards (v512_census)
MODULES.V699Census = require('lib.test_modules').load('patches.v699_census')-- V-699 read-only census of WaterSignal changed-water chunk sets (v699_census, default off)
MODULES.V699Fix = require 'patches.v699_nilbucket'  -- V-699 the V-617 replica reads missing signal buckets through one shared empty table (v699_fix)
MODULES.V642Census = require('lib.test_modules').load('patches.v642_census')-- V-642 read-only census of effect starts (v642_census, default off)
MODULES.V700Census = require('lib.test_modules').load('patches.v700_census')-- V-700 read-only census of owner-stopped effect finish timers (v700_census, default off)
MODULES.V645Census = require('lib.test_modules').load('patches.v645_census')-- V-645 read-only census of lamp light_on/light_off classes (v645_census, default off)
MODULES.V098LazyMatmap = require 'patches.v098_lazy_matmap'  -- V-098 owned lazy proxy for the catalog's materials-to-uris map (v098_lazy_matmap, default off; G-1067 bounded SP pilot)
MODULES.V707Fix = require 'patches.v707_sightkey'  -- V-707 sight union keyed on projected cells over V237/R289 (v707_fix, v707_census; default off)
MODULES.V644Census = require('lib.test_modules').load('patches.v644_census')-- V-644 read-only census of healing filter/rate quality projections (v644_census, default off)
MODULES.V604Census = require('lib.test_modules').load('patches.v604_census')-- V-604 read-only census of BumpAllies zero bumps (v604_census, default off)
MODULES.V153Census = require('lib.test_modules').load('patches.v153_census')-- V-153 read-only census of same-owner fixture displacement, server half (v153_census, default off)
MODULES.V516Fix = require 'patches.v516_firstpred'  -- V-516 WallMap:apply_mask first-match predecessor in stock bucket order (v516_fix, default off)
MODULES.V358Census = require('lib.test_modules').load('patches.v358_census')-- V-358 read-only census of legacy water-tight fabricator traces (v358_shadow, default off)
MODULES.V697Census = require('lib.test_modules').load('patches.v697_census')-- V-697 read-only Commands census (v697_census, default off; v697_doc document mode)
MODULES.V178Census = require('lib.test_modules').load('patches.v178_census')-- V-178 read-only merchant-catalogue census, server half (v178_census, default off)
MODULES.V551Census = require('lib.test_modules').load('patches.v551_census')-- V-551 read-only census of the two carrying aliases (v551_census, default off)
MODULES.V539Census = require('lib.test_modules').load('patches.v539_census')-- V-539 read-only census of any-player aura target getter calls (v539_census, default off)
MODULES.V477Census = require('lib.test_modules').load('patches.v477_census')-- V-477 read-only trapping-scan census (v477_census, default off)
MODULES.V209Census = require('lib.test_modules').load('patches.v209_census')-- V-209 read-only connection service-half census (v209_census, default off)
MODULES.V131Fix = require 'patches.v131_membergen'  -- V-131 membership-bound equipment survivor lists over V219 (v131_fix; default on since 0.88.0, kill switch v131_fix=false)
MODULES.V536Fix = require 'patches.v536_noopnet'  -- V-536 no-op power-network pass skipped only when the state already equals the stock post-state (v536_fix, default on, kill switch false; G-1050)
MODULES.V424Fix = require 'patches.v424_finderowner'  -- V-424 superseded FoodAvailable finder subscriptions released after the unchanged wakeup body (v424_fix, default on since 2026-10-09 by Alviun's choice; kill switch false)
MODULES.V443Fix = require 'patches.v443_notifygate'  -- V-443 FoodAvailable wakeup skips the two notification searches while show_food_unfindable_notification is false (v443_fix, default on since 2026-10-09: G-1066 GO under Alviun's decision; kill switch false)
MODULES.V353Fix = require 'patches.v353_freestall'  -- V-353 S1: static owner+tier/uri stall filter, occupancy per query (v353_fix, default off; G-1108 build/test)
MODULES.V408Fix = require 'patches.v408_pairarea'  -- V-408 height-only water pulses reuse volume-info regions and signal intersection areas per geometry epoch (v408_fix, default off; candidate)
MODULES.V288Fix = require 'patches.v288_dephase'  -- V-288 restock director watchdogs start on a stable per-owner phase (v288_fix, default on by Alviun's decision 2026-10-20)
MODULES.V693Fix = require 'patches.v693_stalemove'  -- V-693 stale-true position callbacks skip only the dead distance test (v693_fix, default off; candidate; v693_census)
MODULES.V702Census = require('lib.test_modules').load('patches.v702_census')-- V-702 read-only TimeTracker.set_now census: calls, nesting, inclusive walls, queued upper bound (v702_census, default off)
MODULES.V702Fix = require 'patches.v702_dispatch'  -- V-702 TimeTracker.set_now replica dispatching due timers through four reusable frames (v702_fix, default on; refuses with v702_census)
MODULES.IdleCensus = require 'patches.idle_census'  -- read-only idle census for the idle-workers player report (idle_census, default off; arms on load, also with patches_enabled=false)
MODULES.LoadFussCensus = require('lib.test_modules').load('patches.loadfuss_census')   -- read-only: carrying and status changes per citizen in the first 20 s after a load (loadfuss_census, default off)
MODULES.V605Fix = require 'patches.v605_destroyledger'  -- V-605 delayed destroy/kill actions drop their own ledger entry when the entity is already gone (v605_fix, default on since its fix/control cells; kill switch false)
MODULES.V1343Steam = require 'patches.v1343_steam'   -- V-1343 water height after a terrain edit, V-1345 storage filter on a dead entry (v1343_fix, v1345_fix)
MODULES.V1326Recurring = require 'patches.v1326_recurring'   -- V-1326/V-1327/V-1330/V-1080/V-1096 recurring server work (one switch each)
MODULES.V1313PetOwner = require 'patches.v1313_petowner'   -- V-1313 ACE's pet owner command needs a pet (kill switch v1313_fix)
MODULES.V1348Trade = require 'patches.v1348_trade'   -- V-1349 a traveler at the sales shelf pays for the quality of iconic furniture (kill switch v1349_fix; V-1348 removed in 1.1.0, ACE 0.9.6.23b fixed it)
MODULES.V1097World = require 'patches.v1097_world'   -- V-1097 storm direction geometry kept, V-1056 a duration of exactly one calendar unit split into it, V-1325 evaporation pass skipped while no water body can evaporate (kill switches v1097_fix, v1056_fix, v1325_fix)
MODULES.V1284Merch = require 'patches.v1284_merch'   -- V-1284 automatic Maintain targets in items, V-1285 a merchant for a town without stalls, V-1286 the morning arrivals resumed after a load (kill switches v1284_fix, v1285_fix, v1286_fix)
MODULES.V1282Stab = require 'patches.v1282_stab'   -- V-1302 join combat leaves out a party member that is not in the world (kill switch v1302_fix; V-1301 lives in patches/v160_wins.lua, v1301_fix; V-1282 removed in 1.1.0, ACE 0.9.6.23b fixed it)
MODULES.V1321Data = require 'patches.v1321_data'   -- V-1321 the two kingdoms' level 3 engineer turret recipes name their own texts, V-1287 Elbezar's return dialog goes on after no -> yes (v1321_fix, v1287_fix, default on)
MODULES.V1023Quests = require 'patches.v1023_quests'   -- V-1023/V-1025/V-1026/V-1014/V-1082/V-1083 quest and combat server work (one switch each; V-1026's client half is ui/perf_probe/v1026_dq_observers.js)
MODULES.V733Memory = require 'patches.v733_memory'   -- V-752 hostility memo without dead ids, V-757 reembark pet list dropped after the camp (v752_fix, v757_fix)
MODULES.V1379Subjects = require 'patches.v1379_subjects'   -- V-1379 conversation subjects store sentiment, emote, subject and time; false flags and the sentiment text come from a shared metatable (v1379_fix, default on)
MODULES.V1364ForceUpdate = require 'patches.v1364_forceupdate'   -- V-1364 ACE component info stores no unread force_update
MODULES.V1335Craft = require 'patches.v1335_craft'   -- V-1335/V-1339/V-1341/V-1342 score checks, ACE's inventory score, the crafter's detail log, a resumed order's pack check-off (one switch each)
MODULES.V1334Merchant = require 'patches.v1334_merchant'   -- V-1334 ACE's merchant pick without a candidate table, and the distance forms V-1254 and quick_wins Q2 use (v1334_fix)
MODULES.V1333AI = require 'patches.v1333_ai'   -- V-1333/V-1336/V-1337/V-1340 AI-side recurring work: search constructors, pickup/putdown height, backpack callback, posture sort (one switch each)
MODULES.V1331World = require 'patches.v1331_world'   -- V-1331 teleport cooldown alarm kept until its cooldown has passed, V-1332 hydrology pulse with no channel links skips the sort and link search (kill switches v1331_fix, v1332_fix)
MODULES.V1085Gold = require 'patches.v1085_gold'   -- V-1085 gold totals kept while no gold changed, V-1086 a gold stack change scored once (kill switches v1085_fix, v1086_fix)
MODULES.V1192Gold = require 'patches.v1192_benchgold'   -- V-1192 gold put into a workbench as an ingredient is not counted or spent (kill switch v1192_fix)
MODULES.GoldCensus = require('lib.test_modules').load('patches.gold_census')-- research census of V-1085/V-1086's gold totals and score updates; off by default (gold_census=true), changes nothing
MODULES.V535Fix = require 'patches.v535_filteredtrace'  -- V-535 certified FilteredTrace filters dispatch without a per-change result table (v535_fix, default off; candidate)
MODULES.V692Fix = require 'patches.v692_posturecopy'  -- V-692 single-posture resolution without the get_postures copy (v692_fix, default off; candidate)
MODULES.V691Fix = require 'patches.v691_qualityoptout'  -- V-691 three certified tracker kinds activate without the item-quality listener (v691_fix, default off; candidate; v691_census)
MODULES.V717Clock = require 'patches.v717_clockgate'  -- V-717 ui clock updater 200 ms gated to its requested period (v717_clock_fix, default off; Alviun JA + G-1086 build/test pre-GO)
MODULES.V071OwnerFix = require 'patches.v071_ownerfix'  -- V-071 replaced Storage/QuestStorage trackers destroyed after load unless still held (v071_owner_fix, default off; candidate G-1080)
MODULES.V071OwnerCensus = require('lib.test_modules').load('patches.v071_ownercensus')-- V-071 owner census: replaced Storage/QuestStorage trackers, their activation and retention (v071_owner_census, default off; observation only)
MODULES.V570Cert = require 'patches.v570_filtercert'  -- V-570 certified food/drink container filters skip the repeated catalog eligibility call (v570_fix)
MODULES.V567Fix = require 'patches.v567_restockholes'  -- V-567 restock extras trimmed into a dense survivor list (v567_fix)
MODULES.V761Pace = require 'patches.v761_pace'  -- V-761 restock director starts queue stored items over game loops (v761_pace_fix, default on)
MODULES.V762Fix = require 'patches.v762_waitguard'  -- V-762 WaitEncounter keeps a live timer on continue and ignores fires for a destroyed node (v762_fix, default on since G-1170)
MODULES.V784Backoff = require 'patches.v784_reachbackoff'  -- V-784 path-search retry policy: FPRE backoff + same-query memo (v784_fix, default on)
MODULES.V821Backoff = require 'patches.v821_pathbackoff'  -- V-821 exhausted-search backoff per destination: FindPathToEntity and V-784's FPRE replica (v821_fix)
MODULES.V824BpThink = require 'patches.v824_bpthink'  -- V-824 a restock pickup plans with a full backpack, which the errand empties first (v824_fix)
MODULES.AStarCensus = require('lib.test_modules').load('patches.astar_census')-- read-only A* source census (astar_census, default off)
MODULES.AiKindCensus = require('lib.test_modules').load('patches.ai_kind_census')-- read-only: AI thread mains run under a function named after the figure's owner and uri, for the CPU sampler (ai_kind_census, default off)
MODULES.HarnessPeaceful = require('lib.test_modules').load('patches.harness_peaceful')-- harness-only peaceful world for paired legs (harness_peaceful + drive_rpc)
MODULES.V784Admit = require 'patches.v784_admit'  -- V-784 a worker that just failed to reach a restock item is not handed that errand again (v784_admit; default on since 0.88.0, kill switch v784_admit=false)
MODULES.V831Hold = require 'patches.v831_restockhold'  -- V-831 restock item hold after 3 memo-backed failed errands, 60 s doubling to 600 s real (v831_fix, kill switch false)
MODULES.V755Unveil = require 'patches.v755_unveil'  -- V-755 one unveil start per building completion, owned timer retirement (v755_fix, default on)
MODULES.V756LeaseTicket = require 'patches.v756_leaseticket'  -- V-756 consumed crafting items leave their holder's reservation map (v756_fix, default on)
MODULES.V789CrafterAlias = require 'patches.v789_crafteralias'  -- V-789 crafter info product lookups through the catalog path key (v789_fix, default on)
MODULES.V788RecipeProduct = require 'patches.v788_recipeproduct'  -- V-788 recipe product existence checks from the catalog paths (v788_fix, default on)
MODULES.V778Trace = require 'patches.v778_errand_trace'  -- V-778 restock errand lifecycle trace (harness gate v778_trace, default off; observation only)
MODULES.V797Census = require('lib.test_modules').load('patches.v797_census')-- V-797 AI loop spins and status changes per AI and window (harness gate v797_census, default off; observation only)
MODULES.V834Census = require('lib.test_modules').load('patches.v834_census')-- V-834 idle samples of citizens with a combat target and V-784 memo waits in combat (harness gate v834_census, default off; observation only)
MODULES.V837Census = require('lib.test_modules').load('patches.v837_census')-- V-837 need departures by distance to storage and the restockable items left behind (gate v837_census, default off; observation only)
MODULES.V838Fix = require 'patches.v838_backpackloop'  -- V-838 the "empty backpack" loop waits for every planned item instead of 2 s (v838_fix, default on)
MODULES.V839Fix = require 'patches.v839_combatdrop'  -- V-839 no backpack emptying while a hearthling has a live combat target (v839_fix, default on)
MODULES.V840Census = require('lib.test_modules').load('patches.v840_census')-- V-840 restock errands every worker is refused vs the errand limit, idle restock workers (gate v840_census, default off; observation only)
MODULES.V837Fix = require 'patches.v837_takehome'  -- V-837 a hauling citizen leaving a far work site for food or sleep takes nearby material to storage first (v837_fix, default on)
MODULES.V1420SleepAlarms = require 'patches.v1420_sleep_alarms'   -- V-1420 sleep tasks share one calendar alarm per bedtime (v1420_fix, default on)
MODULES.V1490VineSeason = require 'patches.v1490_vine_season'   -- V-1490 a seasonal vine left without models shows the outgoing season's (v1490_fix, default on)
MODULES.V1498TradeRequests = require 'patches.v1498_trade_requests'   -- V-1498 an emptied trade request group no longer blocks the trade (v1498_fix, default on)
MODULES.V1496ClosedTrade = require 'patches.v1496_closed_trade'   -- V-1496 destroying a finished trade does not release its items again (v1496_fix, default on)
MODULES.V1516SkipFixture = require 'patches.v1516_skip_furniture'   -- V-1516 a furniture item clicked away leaves the building plan (v1516_fix, default on)
MODULES.V904Egress = require 'patches.v904_egress'  -- V-904 a completed building keeps its ladders and scaffolding until its builders are down (v904_fix, default on; through V-755)
MODULES.V934Fix = require 'patches.v934_unveilnow'  -- V-934 a finished building's supports go at once instead of after the gathering (v934_fix; on R-755's start, guarded by V-904)
MODULES.V936Fix = require 'patches.v936_envelopeturn'  -- V-936 a turned item is tested against a building site in its turned shape, as the cursor tested it (v936_fix; replica of ACE's place_carrying_on_structure_adjacent run)
MODULES.V938Fix = require 'patches.v938_preciseblock'  -- V-938 a failed building plan marks the blocks under the obstacle, not the whole piece (v938_fix; set_failure_payload on the stock plan job)
MODULES.V180Ledge = require 'patches.v180_ledgeshuffle'  -- V-180 a combat-idle sidestep stays within one block of the unit's level (v180_fix; wraps stock CombatIdleShuffle:_calculate_destination)
MODULES.V502Fix = require 'patches.v502_huntleave'  -- V-502 hunting animals leave after the mission timeout unless fighting or hunted (v502_fix; ACE Mission:_create_party on the live role classes + stock RaidTimeoutObserver expiry)
MODULES.V942Fix = require 'patches.v942_healprio'  -- V-942 the special-attention waiter reads the highest rank * weight in one pass (v942_fix; ACE WaitForSpecialAttentionCondition:_on_buff_added)
MODULES.V943Spin = require 'patches.v943_aispin'  -- V-943a the AI loop counts its spins without streaming the ai component each spin (v943_fix; replica of stock AIComponent:start)
MODULES.V180Patrol = require 'patches.v180_patrolhold'  -- V-180 a soldier with an enemy on it does not leave to chase its patrol leader (v180_patrol_fix; wraps ACE ChasePatrolParty:_rethink)
MODULES.V146Fix = require 'patches.v146_sleepground'  -- V-146 a builder who must sleep on the ground walks off an unfinished building first (v146_fix, default on)
MODULES.V907Fix = require 'patches.v907_permits'  -- V-907 a full building chunk makes room by its farthest builder, not the nearest (v907_fix, default on)
MODULES.V906Fix = require 'patches.v906_rescue'  -- V-906 a builder stranded on a building gets a rescue ladder through stock's ladder request (v906_fix, default on)
MODULES.V910Fix = require 'patches.v910_affinity'  -- V-910 a builder fetching building material prefers the nearer building with the same need (v910_fix, default off: parked)
MODULES.V914Fix = require 'patches.v914_chunkworkers'  -- V-914 a building chunk lets in one builder per 4 blocks of its open band instead of 8 (v914_fix, default off: parked)
MODULES.V911Fix = require 'patches.v911_planbounds'  -- V-911 Build2's plan job skips the piece bounds and count only its disabled info log uses (v911_fix, default on)
MODULES.V916Fix = require 'patches.v916_wallnormal'  -- V-916 a Build2 wall chunk works out its direction once per adjacency update (v916_fix, default on)
MODULES.V918Fix = require 'patches.v918_wallreach'  -- V-918 a builder at a wall goes on to the next column within reach (v918_fix, default on)
MODULES.V843Fix = require 'patches.v843_fishaggro'  -- V-843 monsters never take a fish (aquatic_animals) as a combat target (v843_fix, default on)
MODULES.V844Fix = require 'patches.v844_reachring'  -- V-844 a placed storage or moved item no citizen can reach is reachable from two cells away (v844_fix, default on)
MODULES.V845Fix = require 'patches.v845_swimcache'  -- V-845 swimming checks behind V-168's gate reuse the water components of their cell (v845_fix, default on)
MODULES.V846Fix = require 'patches.v846_wildidle'  -- V-846 wild animals far from every citizen idle less often (v846_fix, default on; Alviun's gameplay decision)
MODULES.V848Fix = require 'patches.v848_requeueback'  -- V-848 restock failed-item requeue and futile watchdog rebuilds back off (v848_fix, default on)
MODULES.V852Fix = require 'patches.v852_restockfailfast'  -- V-852 a restock errand fails after two same-cell exhaustions toward a far target instead of the consider timeout (v852_fix, default on)
MODULES.V854Census = require('lib.test_modules').load('patches.v854_census')-- V-854 task action think starts/stops and their churn (gate v854_census, default off; observation only)
MODULES.V908Census = require('lib.test_modules').load('patches.v908_census')-- V-908 read-only census of the building bank surplus (v908_census, default off)
MODULES.V908Fix = require 'patches.v908_bankreturn'  -- V-908 a finished building gives back the banked material it did not use (v908_fix, default on; Alviun's alternative a)
MODULES.V722Fix = require 'patches.v722_coverclean'  -- V-722 a finished or failed restock errand uncovers its destroyed items too (v722_fix, default on)
MODULES.V952Fix = require 'patches.v952_fetchhome'  -- V-952 a hauler leaving to sleep or eat near its restock target takes it home first (v952_fix, default on)
MODULES.V952Census = require('lib.test_modules').load('patches.v952_sleepcensus')-- V-952 read-only sleep census: ready, bed, asleep, woke (v952_census, default off)
MODULES.V958Fix = require 'patches.v958_sleepreset'  -- V-958 a sleep action stopped before the citizen fell asleep gives no rest (v958_fix)
MODULES.V621Fix = require 'patches.v621_colorfree'  -- V-621 a removed player frees its colour; a new client state knows its colour name (v621_fix, default on)
MODULES.V611Fix = require 'patches.v611_stormpick'  -- V-611 storm lightning picks a citizen of every player town in proportion (v611_fix, default on)
MODULES.V608Fix = require 'patches.v608_potiononce'  -- V-608 an equipped consumable is used once: the use is saved before its effect (v608_fix, default on)
MODULES.V581Fix = require 'patches.v581_shuffle'  -- V-581 a shuffle with its own rng is uniform (Alviun G1080; v581_fix, default on)
MODULES.V961Fix = require 'patches.v961_algaemap'  -- V-961 the smart crafter maps ACE's algae drying for the dried algae item (v961_fix, default on)
MODULES.V951Census = require('lib.test_modules').load('patches.v951_census')-- V-951 read-only census of wait and meal time per eaten meal (v951_census, default off)
MODULES.V954Census = require('lib.test_modules').load('patches.v954_census')-- V-954 read-only census of buff and appeal markings per site (v954_census, default off)
MODULES.CR346Census = require('lib.test_modules').load('patches.cr346_census')-- CR-346 read-only carrier census for V-1007/V-1030/V-1092 (cr346_census, default off)
MODULES.GameloopProbe = require('lib.test_modules').load('patches.gameloop_probe')-- read-only radiant:gameloop:start/end timing (gameloop_probe, default off)
MODULES.CR346BCensus = require('lib.test_modules').load('patches.cr346b_census')-- CR-346 read-only Build2 dependency-edge census for V-1022 (cr346b_census, default off)
MODULES.CR346VCensus = require('lib.test_modules').load('patches.cr346v_census')-- CR-346 read-only mining reservation parity on native regions for V-1008 (cr346v_census, default off)
MODULES.CR346KCensus = require('lib.test_modules').load('patches.cr346k_census')-- CR-346 read-only clear-item admission census for V-1103 (cr346k_census, default off)
MODULES.CR346QCensus = require('lib.test_modules').load('patches.cr346q_census')-- CR-346 read-only delivery-quest bulletin census for V-1026 (cr346q_census, default off)
MODULES.Perf1201Census = require('lib.test_modules').load('patches.perf1201_census')-- 2026-12-01 read-only census for V-1479, V-1476, V-1456, V-1494 (perf1201_census, default off)
MODULES.V954Fix = require 'patches.v954_markskip'  -- V-954 a buff duration statistic no longer marks the buff (v954_fix, default on)
MODULES.V609Fix = require 'patches.v609_wavecopy'  -- V-609 a titanstorm wave keeps its saved travel vector (v609_fix, default on)
MODULES.V661Fix = require 'patches.v661_cmdrestore'  -- V-661 a re-added base command keeps its saved enable state through a load (v661_fix, default on)
MODULES.V965Fix = require 'patches.v965_leasewake'  -- V-965 a restock errand whose consider lease ran out is offered to idle workers again (v965_fix, default off: refuted)
MODULES.V970Fix = require 'patches.v970_tendcap'  -- V-970 the herbalist tends planters at the town item cap (v970_fix, default on since c122)
MODULES.V968Fix = require 'patches.v968_leasefree'  -- V-968 a released storage reservation resets V-848's failed-item backoff (v968_fix, default on since 2026-11-10)
MODULES.V969Fix = require 'patches.v969_defendrearm'  -- V-969 a defender whose attack was cancelled listens for the next one (v969_fix, default on since c123)
MODULES.V971Fix = require 'patches.v971_lonelyretry'  -- V-971 a citizen at zero social satisfaction keeps looking for a partner (v971_fix, default on since c123)
MODULES.V973Fix = require 'patches.v973_permitearly'  -- V-973 a full project wakes at the earliest released permit's deadline (v973_fix)
MODULES.V978Fix = require 'patches.v978_digcovered'  -- V-978 a building dig step with no zone of its own completes or waits for the covering zone (v978_fix, default on since c140)
MODULES.V979Fix = require 'patches.v979_ladderadjacent'  -- V-979 a distant unfinished mining ladder no longer aborts the miner's next block (v979_fix, default on since c322/c323 2026-11-11)
MODULES.V972Fix = require 'patches.v972_attrmark'  -- V-972 unchanged attribute updates send no dirty mark (v972_fix, default on since c138)
MODULES.V974Fix = require 'patches.v974_leasewake'  -- V-974 a waiting medicine search notices a released medicine (v974_fix, default on since c318/c319 2026-11-11)
MODULES.V981Fix = require 'patches.v981_followrevoke'  -- V-981 a released pasture animal drops its pending follow plan (v981_fix, default on since c318/c319 2026-11-11)
MODULES.V983Fix = require 'patches.v983_petplace'  -- V-983 a pet moved near the town on load is the pet, not its item form (v983_fix, default on since c135)
MODULES.V1004Fix = require 'patches.v1004_guestplace'  -- V-1004 town-upgrade guests are placed where they can walk to the celebration (v1004_fix, default on)
MODULES.V532Hat = require 'patches.v532_hatbuffs'  -- V-532 a worn piece gets a blocked buff back when the stronger piece comes off (v532_fix, default on)
MODULES.V553Food = require 'patches.v553_foodprefs'  -- V-553 ACE's food and drink traits own only the fields they name (v553_fix, default on)
MODULES.V1005Fix = require 'patches.v1005_bedupgrade'  -- V-1005 selling an old bed after an upgrade keeps its replacement (v1005_fix, default on)
MODULES.V995Fix = require 'patches.v995_realtime_clock'  -- V-995 a realtime clock that stepped back (timeGetTime wrap) no longer stops every realtime timer (v995_fix, default on)
MODULES.V1521Fix = require 'patches.v1521_jobyield'  -- V-1521 a building plan job keeps yielding across the host microsecond clock's 71.6-minute wrap (v1521_fix, default on)
MODULES.V1543Fix = require 'patches.v1543_farplan'  -- V-1543 a building with parts far outside the world fails its plan before the nav grid copy (v1543_fix, default on)
MODULES.V1527Fix = require 'patches.v1527_baittrap'  -- V-1527 a bait trap leaves alone an animal without trap data (v1527_fix, default on)
MODULES.V1529Fix = require 'patches.v1529_loopreject'  -- V-1529 an action that rejects inside a loop rejects the loop (v1529_fix, default on)
MODULES.V1530Fix = require 'patches.v1530_formation'  -- V-1530 a patrol member without a place in the world sits out the formation walk (v1530_fix, default on)
MODULES.V1533Fix = require 'patches.v1533_workrank'  -- V-1533 work priorities per town and per hearthling, 3 = the game's order (v1533_fix, default on)
MODULES.V1534Fix = require 'patches.v1534_civmove'  -- V-1534 move orders for every hearthling: toggle civilian_move_orders (default off; v1534_fix)
MODULES.V1497Fix = require 'patches.v1497_latecontact'  -- V-1497 a town founded after a camp or raid was armed is added to its contact warning (v1497_fix)
MODULES.V1499Fix = require 'patches.v1499_weatherboard'  -- V-1499 whiteout and meteor shower warnings leave every player's board when the weather stops (v1499_fix)
MODULES.V1500Fix = require 'patches.v1500_presencename'  -- V-1500 a town rename reaches the players list in a session without a new camp (v1500_fix)
MODULES.V1539Fix = require 'patches.v1539_ladderloc'  -- V-1539 a figure with no place in the world is not standing on a ladder (v1539_fix)
MODULES.V1557TaskWait = require 'patches.v1557_taskwait'  -- V-1557 a task's wait callback keeps its own task and thread (v1557_fix, default on)
MODULES.V486MineSweep = require 'patches.v486_minesweep'  -- V-486 toggle miners_finish_sweep (default off, ACE's): a miner finishes its sweep before a building takes it to carry stone (v486_fix)
MODULES.V585TreeSize = require 'patches.v585_treesize'  -- V-585 a new tree passes a size threshold only when its value reaches it (v585_fix, default on)
MODULES.V1601WaterfallSort = require 'patches.v1601_waterfallsort'  -- V-1601 water orders its waterfalls by distance without the game's scratch pairs (v1601_fix, default on)
MODULES.V1604Teardown = require 'patches.v1604_teardown'  -- V-1604 a structure torn down with its world (after radiant:shut_down) does not drop its items through the nav grid (v1604_fix, default on)
MODULES.V1565ShepherdPark = require 'patches.v1565_shepherdpark'  -- V-1565 a pasture animal's select-shepherd action is parked, not removed, while it lives (v1565_fix, default on)
MODULES.V1546Fix = require 'patches.v1546_restockfull'  -- V-1546 ACE's restock pass skips the filter calls of storage groups with no room (v1546_fix, kill switch false)
MODULES.V1548Guards = require 'patches.v1548_errguards'  -- V-1548..V-1561 nine game/ACE errors from the error review ended by guards (v1548_fix fixture cost key, v1549_fix job level, v1550_fix pet without town, v1551_fix shepherd count, v1552_fix conversation conclusion, v1553_fix blocks tool brush (client), v1554_fix second teleport, v1558_fix absent blueprint, v1561_fix fixture without mob, the game without ACE only); each default on with its own kill switch
MODULES.V1556Guards = require 'patches.v1556_errguards2'  -- V-1559/V-1560/V-1563 error review batch 2 (V-1556 removed in 1.1.0, ACE 0.9.6.23b fixed it; v1559_fix a hole skips structures without data, v1560_fix a saved scaffolding region without its chunk, v1563_fix a GM node without its file and the net worth wait's orphan timer); each default on with its own kill switch
MODULES.V1569Guards = require 'patches.v1569_errguards4'  -- V-1569/V-1570/V-1571 error review batch 4 (v1569_fix an encounter whose node has no file is created empty, v1570_fix an ownable object whose data lost the component activates, v1571_fix a season palette given as text is read as a palette file or starts empty)
MODULES.V1640Guards = require 'patches.v1640_errguards5'  -- V-1640/V-1643 error review batch 5 (v1640_fix a conversation partner without a talk animation skips its talk, v1643_fix a building template without a header is refused before a building is made; V-1644 is its client half); each default on with its own kill switch
MODULES.V1608QualityBonus = require 'patches.v1608_qualitybonus'  -- V-1608 an item quality outside the bonus table (an old save's quality 5) is read as the nearest quality the table has instead of the error at entities.lua:696 (v1608_fix, default on)
MODULES.V1611FlatWander = require 'patches.v1611_flatwander'  -- V-1611 a bored wander runs its three leaf activities in one compound (the two middle compounds only pass the walk along)
MODULES.V1612MatView = require 'patches.v1612_matview'  -- V-1612 material tracker rows are streamed without their member lists until a client asks for the tracker (v1612_fix, default on)
MODULES.V1616TroughFilter = require 'patches.v1616_troughfilter'  -- V-1616 an emptied trough asking again with the same feed material and owner gets the feed filter ACE made for it before (v1616_fix, default on; ACE only)
MODULES.V1575BeeSound = require 'patches.v1575_beesound'  -- V-1575 a pollinated crop sparkles from AOC's copy without the starter sound track, a new pollination plays the sound alone (v1575_fix, default on; ACE only)
MODULES.V1618EffectTimer = require 'patches.v1618_effecttimer'  -- V-1618 lightning and heal effects the game never ends get the length of their own tracks (v1618_fix, default on)
MODULES.V1609StoreSkip = require 'patches.v1609_storeskip'  -- V-1609 a restock search skips a storage whose every item it would refuse (v1609_fix, default on; ACE 0.9.6.23b only)
MODULES.V1621MaintainScan = require 'patches.v1621_maintainscan'  -- V-1621 a maintain order without a crafter is answered without the per-item id and component lookups, through V-130's seam (v1621_fix, default on; ACE 0.9.6.23b only)
MODULES.V1623CultStatue = require 'patches.v1623_cultstatue'  -- V-1623 a cultist skips its statue search while no entity with the statue's uri has existed since the load (v1623_fix, default on)
MODULES.V1624OldKhan = require 'patches.v1624_oldkhan'  -- V-1624 an Orc War chain from before ACE 0.9.6.23b gets its stage generator at the next stage end (v1624_fix, default on)
MODULES.V1627DeadAiTg = require 'patches.v1627_deadai_tg'  -- V-1627 a personal task group revoked after its AI shut down is ended, not an error (v1627_fix, default on)
MODULES.V1629WorkRefs = require 'patches.v1629_workrefs'  -- V-1629 a work order reference taken while a save is restored is kept (v1629_fix, default on)
MODULES.V1626WallMove = require 'patches.v1626_wallmove'  -- V-1626 a wall move skips a fixture the same edit already removed (v1626_fix, default on)
MODULES.V1631StaleFixture = require 'patches.v1631_stalefixture'  -- V-1631 a move of a fixture without data does nothing (v1631_fix, default on)
MODULES.V1632AssocRef = require 'patches.v1632_assocref'  -- V-1632 a broken link between crafting orders no longer stops an order's cleanup (v1632_fix, default on, ACE)
MODULES.V1633TraderContinue = require 'patches.v1633_tradercontinue'  -- V-1633 a returning trader resumed without a saved wait time makes no timer instead of an error (v1633_fix, default on)
MODULES.V1634PlaceTimer = require 'patches.v1634_placetimer'  -- V-1634 the placement actions keep one restart timer (v1634_fix, default on)
MODULES.V1635UnveilPos = require 'patches.v1635_unveilpos'  -- V-1635 a resource without a position no longer stops a building's completion (v1635_fix, default on)
MODULES.V1636RestockLoc = require 'patches.v1636_restockloc'  -- V-1636 a worker outside the world gets no restock errand instead of an error (v1636_fix, default on, ACE)
MODULES.V1645BuffTeardown = require 'patches.v1645_buffteardown'  -- V-1645 a creature that goes away takes all its buffs with it (v1645_fix, default on, ACE)
MODULES.V1646FightSpeed = require 'patches.v1646_fightspeed'  -- V-1646 the settings fight_speed, downed_speed, alert_speed and build_speed (default off; kill switch v1646_fix=false)
MODULES.V1648ZeroMult = require 'patches.v1648_zeromult'  -- V-1648 a percentage on healing or damage also counts when it starts from nothing (v1648_fix, default on, ACE)
MODULES.V1654NpcHealer = require 'patches.v1654_npchealer'  -- V-1654 healers among the enemies heal outside a fight (v1654_fix, default on, ACE)
MODULES.V1655DataSlips = require 'patches.v1655_dataslips'  -- V-1655 ACE's fifth raid of undead goblins answers to its own name (v1655_fix) and V-1656 effects marked not visible are hidden (v1656_fix), both default on, ACE
MODULES.V1649TonicSleep = require 'patches.v1649_tonicsleep'  -- V-1649 effects on sleepiness count on every waking hour (v1649_fix, default on)
MODULES.V1637BedFacing = require 'patches.v1637_bedfacing'  -- V-1637 an upgraded bed is checked at the old bed's facing (v1637_fix, default on, ACE)
MODULES.V1657OrphanGrowth = require 'patches.v1657_orphangrowth'  -- V-1657 a young animal whose pasture is gone can grow up (v1657_fix, default on, ACE)
MODULES.V1672Ownerless = require 'patches.v1672_ownerless'  -- V-1672 a thing whose saved reservation has no owner can be reserved again (v1672_fix, default on)
MODULES.V1714ThinkGuard = require 'patches.v1714_thinkguard'  -- V-1714 a script error while the engine lets a hearthling think no longer closes the game (v1714_fix, default on)
MODULES.V1673DrinkInHand = require 'patches.v1673_drinkinhand'  -- V-1673 a hearthling with a drink in hand drinks it instead of throwing it away for another (v1673_fix, default on, ACE)
MODULES.V1674MerchantWishes = require 'patches.v1674_merchantwishes'  -- V-1674 merchants' wishes that named nothing are corrected (v1674_fix, default on, ACE)
MODULES.V1746GearData = require 'patches.v1746_geardata'  -- V-1746 Dynasty gear's numbers (v1746_fix), V-1747 potions drunk only at what they cure (v1747_fix), V-1748 hats and vests follow the weather (v1748_fix), all default on, ACE
MODULES.V1675SnowLover = require 'patches.v1675_snowlover'  -- V-1675 the snow lover trait also counts on sunny snow days (v1675_fix, default on, ACE)
MODULES.V1658LostTimers = require 'patches.v1658_losttimers'  -- V-1658 visitors that should leave do so after a save is loaded (v1658_fix, default on)
MODULES.V1659LostWater = require 'patches.v1659_lostwater'  -- V-1659 a missing water body no longer stops all water (v1659_fix, default on)
MODULES.V1660LostFacility = require 'patches.v1660_lostfacility'  -- V-1660 a town whose hearth, banner or shrine is gone can still be upgraded (v1660_fix, default on)
MODULES.V1677Difficulty = require 'patches.v1677_difficulty'  -- V-1677 the player can change the difficulty of a running town in the town overview (kill switch v1677_fix=false)
MODULES.V1711LentGather = require 'patches.v1711_lentgather'  -- V-1711 a lent hearthling's Gather choice is kept for each town (v1711_fix, default on, ACE)
MODULES.V1712KhanWipe = require 'patches.v1712_khanwipe'  -- V-1712 the Orc War begins again when the whole town is knocked out (v1712_fix, default on, ACE)
MODULES.V1716NextThought = require 'patches.v1716_nextthought'  -- V-1716 a thought that should follow another one comes; a Loner minds only their own kind (v1716_fix, default on)
MODULES.V1717Favorites = require 'patches.v1717_favorites'  -- V-1717 the bonus is for the favorite food or drink, own thoughts are kept, orcs draw no Alcohol Intolerance (v1717_fix, default on, ACE)
MODULES.V1740ThoughtMoment = require 'patches.v1740_thoughtmoment'  -- V-1740 fear is felt after the flight; half light is no reward (v1740_fix, default on)
MODULES.V1741EffectThought = require 'patches.v1741_effectthought'  -- V-1741 a thought lasts as long as the effect it comes from (v1741_fix, default on, ACE)
MODULES.V1742BeesThrive = require 'patches.v1742_beesthrive'  -- V-1742 a thriving bee colony makes its honey faster (v1742_fix, default on, ACE)
MODULES.V1743PlaceCursor = require 'patches.v1743_placecursor'  -- V-1743 a placement step lets go of a request that is gone (v1743_fix, default on)
MODULES.V1749RecipeScroll = require 'patches.v1749_recipescroll'  -- V-1749 a festival's recipe scroll picks only recipes the kingdom has (v1749_fix, default on, ACE)
MODULES.V1750LadderOrder = require 'patches.v1750_ladderorder'  -- V-1750 a lower ladder order no longer keeps the player's higher ladder standing (v1750_fix, default on)
MODULES.V1733FoodTimes = require 'patches.v1733_foodtimes'  -- V-1733 food keeps for a time one can guess when the choice food_times is on (v1733_fix; the choice is off by default, ACE)
MODULES.V1736WeatherShelter = require 'patches.v1736_weathershelter'  -- V-1736 pasture animals go to bed for a weather only at the hours it harms; the clock knows a day that has changed (v1736_fix, default on, ACE)
MODULES.V1715TaskTexts = require 'patches.v1715_tasktexts'  -- V-1715 activity texts that fit: plowing, destroying, better equipment, upgrading (v1715_fix, default on)
MODULES.V1322SoundKeys = require 'patches.v1322_soundkeys'  -- V-1322 effects whose sound tracks share one key play every sound from AOC's copies (v1322_fix: three towers' fire, the hearthling's and the rabbit's chop_and_light)
MODULES.V1417TurkeyYoung = require 'patches.v1417_turkeyyoung'  -- V-1417 a young wild turkey gets the evolve component its data names and grows up (v1417_fix)
MODULES.V576ConvReaction = require 'patches.v576_convreaction'  -- V-576 the last talk before a conversation's conclusion plays its whole animation (v576_fix)
MODULES.V1493InvKey = require 'patches.v1493_invkey'  -- V-1493 an inventory lookup by player id string reads the inventory table without the entity test (v1493_fix)
MODULES.V962UndeadPosture = require 'patches.v962_undeadposture'  -- V-962 undead walk and stand with their own animations in the default posture (v962_fix)
MODULES.V649OrcCamps = require 'patches.v649_orccamps'  -- V-649 the base game's orc camps get every group their files name (v649_fix; without ACE only)
MODULES.V1541Guards = require 'patches.v1541_errguards3'  -- V-1541 a destroyed figure without a job file stops retrying its combat stance (v1541_fix), V-1372 ACE's restock pickup carries the next matching item or stops without a false receipt (v1372_fix); each default on with its own kill switch
MODULES.V1523Fix = require 'patches.v1523_reachspill'  -- V-1523 a crafter's spilled ingredients land where the town can reach them (v1523_fix, default on)
MODULES.V1524Fix = require 'patches.v1524_stuckhold'  -- V-1524 a held crafting order stays held until its own retry timer (v1524_fix)
MODULES.V557Fix = require 'patches.v557_gloryend'  -- V-557 Glory ends at its last wave instead of an empty wave 512 (v557_fix)
MODULES.V1536Fix = require 'patches.v1536_shepherd'  -- V-1536 toggle shepherd_animals_first (default off): animal work just above crafting, no trips on a failed find roll (v1536_fix)
MODULES.V975Fix = require 'patches.v975_revivepref'  -- V-975 the healer's near-revival patient preference works again (v975_fix, default on since c123)
MODULES.V976Fix = require 'patches.v976_restentry'  -- V-1012 rest completion test in one pass (v1012_fix); V-976 retired with ACE 0.9.6.22
MODULES.V909Fix = require 'patches.v909_fixturebatch'  -- V-909 a builder takes more of the same fixture along in its backpack (v909_fix, default off)
MODULES.V646Fix = require 'patches.v646_lampfx'  -- V-646/V-657 a lamp whose light effect is in no manifest lights without the effect error (v646_fix, default on)
MODULES.V945Fix = require 'patches.v945_happymark'  -- V-945 a happiness update marks once, only when something remoted changed (v945_fix, default on)
MODULES.V950CampaignMap = require 'patches.v950_campaignmap'  -- V-950 a loaded save learns campaigns added to the index since it was made (v950_fix, default on)
MODULES.V949Seasonal = require 'patches.v949_seasonal'  -- V-949 player-chosen ACE seasonal events per world (v949_fix, default on; choices default to Follow ACE)
MODULES.V1585Frost = require 'patches.v1585_frostreturn'  -- V-1585 Frostfeast's return year ends once every recipe is known (v1585_fix, default on)
MODULES.V945Census = require('lib.test_modules').load('patches.v945_census')-- V-945/V-714 happiness updates that change nothing remoted, absent prune keys (gate v945_census, default off; observation only)
MODULES.V858Figures = require 'patches.v858_figures'  -- V-858 figure registry for the client option perf_offscreen_figures (v858_fix, default on; filled on the first request)
MODULES.V868Fix = require 'patches.v868_chaseroads'   -- V-868 long chases walk the A* path (roads count) instead of the straight line (v868_fix, default on; Alviun 2026-10-29)
MODULES.V1094ConsumableCheck = require 'patches.v1094_consumablecheck'   -- V-1094 an equipped consumable makes its recheck function only when usable (v1094_fix, default on)
MODULES.V1236FollowPoints = require 'patches.v1236_followpoints'   -- V-1236 ACE's walk reads its path points once per mover (v1236_fix, default on); installs before V869Fix
MODULES.V869Fix = require 'patches.v869_archerrange'   -- V-869 ranged attackers close a margin into their range before a chase stops (v869_fix, default on; Alviun 2026-10-29)
MODULES.V870Fix = require 'patches.v870_farhold'   -- V-870 an area far searches keep failing toward is held for far searches and restock (v870_fix, kill switch false)
MODULES.V665Fix = require 'patches.v665_npcgear'   -- V-665 Thorulf and Karuna equip the gear their entity files list (v665_fix, default on; Alviun 2026-10-29)
MODULES.V842Fix = require 'patches.v842_eggspacing'   -- V-842 Firstbloom eggs keep the authored 15-block spacing, bounded (v842_fix, default on; Alviun 2026-10-29)
MODULES.V1160Fix = require 'patches.v1160_eggplace'   -- V-1160 a Firstbloom egg whose place cannot be found is placed anew instead of an engine error (v1160_fix, default on; Alviun 2026-11-21)
MODULES.V554Fix = require 'patches.v554_opinionated'   -- V-554 Opinionated keeps extreme opinions (v554_fix, default on; Alviun 2026-10-29)
MODULES.V560Fix = require 'patches.v560_catradius'   -- V-560 Jacko and Mila reach friends within their radius 20 (v560_fix, default on; Alviun 2026-10-29)
MODULES.V548Fix = require 'patches.v548_lootier'   -- V-548 tiered loot chests take the highest qualifying tier (v548_fix, default on; Alviun 2026-10-29)
MODULES.V637Fix = require 'patches.v637_iceeffect'   -- V-637 frost trap victims show the ice effect once (v637_fix, default on; Alviun G1001)
MODULES.V664Fix = require 'patches.v664_styles'   -- V-664 misspelled beard/skin style picks apply their index style (v664_fix, default on; Alviun 2026-10-29)
MODULES.V582Fix = require 'patches.v582_scenarioshuffle'   -- V-582 random-priority world scenarios are shuffled with the index RNG (v582_fix, default on; Alviun G1081)
MODULES.V603Fix = require 'patches.v603_stealpick'   -- V-603 stockpile picks are uniform among reservable items (v603_fix, default on; Alviun G1080)
MODULES.V737Fix = require 'patches.v737_chunkfilter'   -- V-737 the chunk filter keeps its player id, not the first builder action (v737_fix, default on; blue CR-132)
MODULES.V498Fix = require 'patches.v498_altforms'   -- V-498 a stale alternate form leaves the inventory by its id (v498_fix, default on; Alviun 2026-10-29)
MODULES.V878Fix = require 'patches.v878_nearbyowner'   -- V-878 nearby-items searches own their subscriptions (v878_fix, default on; Codex G-1223)
MODULES.V067Fix = require 'patches.v067_connectorgeom'   -- V-067 SP05-H1: connector search measures each target pair once per call (v067_fix, default on; Codex G-1226)
MODULES.V879Fix = require 'patches.v879_leaseonce'   -- V-879 item search reuses its first lease answer for its first waiting consumer (v879_fix, default on; Codex G-1223)
MODULES.V883Fix = require 'patches.v883_emptystop'   -- V-883 the empty stop of EatCarrying/DrinkCarrying removed (v883_fix, default on; Codex G-1225)
MODULES.V894Fix = require 'patches.v894_qualitycheck'   -- V-894 material ingredient quality check without a quality set (v894_fix, default on; Codex G-1232)
MODULES.V597Fix = require 'patches.v597_gongowner'   -- V-597 the dynasty gong's 12 h stop clears only its own still-last music request (v597_fix, default on)
MODULES.V902Fix = require 'patches.v902_restoreorder'   -- V-902 attribute restores evaluate each dirty derived attribute once in dependency order (v902_fix, default on)
MODULES.V873Fix = require 'patches.v873_appealmark'   -- V-873 an unchanged appeal sample does not mark the appeal component changed (v873_fix, default on)
MODULES.JobStatusCensus = require('lib.test_modules').load('patches.jobstatus_census')-- citizen job/status samples (jobstatus_census, default off; measurement only)
MODULES.V861Fix = require 'patches.v861_plough'   -- V-861 farmers till and plant plough-wise (v861_fix, default on; Alviun 2026-10-29: the order of the plots)
MODULES.V1053Fix = require 'patches.v1053_harvestfit'   -- V-1053 a harvest that fills the basket exactly is taken (v1053_fix; Alviun 2026-11-10)
MODULES.V1052Fix = require 'patches.v1052_harvestlast'  -- V-1052 a farmer whose basket takes no more drops it without going to the next crop first (v1052_fix; Alviun 2026-11-10)
MODULES.V1054Fix = require 'patches.v1054_trapperk'     -- V-1054 a newly placed trap gets the level-5 trapper bonus when it is armed (v1054_fix; Alviun 2026-11-10)
MODULES.V1057Fix = require 'patches.v1057_panicowner'   -- V-1057 a finished flight clears only its own panic (v1057_fix)
MODULES.V1058Fix = require 'patches.v1058_draindepth'   -- V-1058 a storage with an undeploy order drains once, not once per item (v1058_fix)
MODULES.V910Home = require 'patches.v910_homehouse'    -- V-910 builders keep to the house they are building: no far run for a one-place chunk (v910_far_fix), no leaving block work for another kind of errand elsewhere (v910_home_fix)
MODULES.V1104Fix = require 'patches.v1104_validwindow'  -- V-1104 a validated restock errand stays valid for the constant's 20 game seconds, not 20 ms (v1104_fix)
MODULES.V1107Fix = require 'patches.v1107_haultrip'  -- V-1107 form (a): a hauler about to eat or drink is not offered restock errands over 50 blocks (v1107_fix, default off until measured)
MODULES.V1018Census = require('lib.test_modules').load('patches.v1018_census')-- V-1018 read-only census: duplicate storage scans inside one restock selection (v1018_census, default off)
MODULES.V1109Fix = require 'patches.v1109_troughfirst'  -- V-1109 a pasture animal that is not hungry does not list the fed troughs first (v1109_fix)
MODULES.V1110Fix = require 'patches.v1110_readywithdraw'  -- V-1110 a task action stopped by its full task withdraws its ready offer (v1110_fix)
MODULES.V1048Fix = require 'patches.v1048_leasewake'  -- V-1048 a storage item search that found only leased items looks again when one is released (v1048_fix)
MODULES.V1599FoodFresh = require 'patches.v1599_foodfresh'  -- V-1599 among equal portions in the chosen storage hearthlings eat the one that spoils first (v1599_fix)
MODULES.V1048Census = require('lib.test_modules').load('patches.v1048_census')-- V-1048 read-only census: storage item searches left without output by other citizens' leases (v1048_census, default off)
MODULES.V1112Fix = require 'patches.v1112_algaesway'   -- V-1112 water plants sway only where the player looks, in saves with many of them or on the Archipelago biome (v1112_fix, default on; stock state back inside radiant:save, stock in multiplayer)
MODULES.V776Fix = require 'patches.v776_stillpose'   -- V-776 still default poses of doors, shelves and other fixtures leave the client's per-frame animation list (v776_fix, default on since 2026-11-10, cells c302; stock state back inside radiant:save, stock in multiplayer)
MODULES.V862Fix = require 'patches.v862_quietflies'   -- V-862 option quiet_flies (default off; kill switch v862_fix): rotten food keeps its flies without the buzz, stock effect back inside radiant:save
MODULES.V922Fix = require 'patches.v922_meteorbounds'   -- V-922 meteor impacts inside the map, dropped with no ground to land on (v922_fix, default on; Alviun 2026-10-31)
MODULES.V928Fix = require 'patches.v928_lazychoice'   -- V-928 combat action choice builds its candidate list only for two or more options (v928_fix, default on; Codex G-1253)
MODULES.V923Fix = require 'patches.v923_ordertalk'   -- V-923 no conversation with or by a hearthling under an army order (v923_fix, default on; Alviun 2026-10-31/11-01)
MODULES.V926Fix = require 'patches.v926_workermusic'   -- V-926 fleeing hostile NPC workers leave the threat level behind the combat music (v926_fix, default on; Alviun 2026-11-01)
MODULES.V929Fix = require 'patches.v929_permitreap'   -- V-929 each released builder keeps its own 750 ms grace on a building chunk (v929_fix, default on; Codex G-1254)
MODULES.V921Fix = require 'patches.v921_teardownfirst'   -- V-921 a starved scaffolding teardown is found before nearer chunks of other buildings (v921_fix; lives in V-451's replica)
MODULES.V930Census = require('lib.test_modules').load('patches.v930_census')-- V-930 ingredient searches cancelled before their run vs the crafter watchdog (gate v930_census, default off; observation only)
MODULES.V933Fix = require 'patches.v933_shortfailsafe'   -- V-933 builders give up a stuck plan after 1 s (chunks) / 2 s (fixtures) instead of 5 s realtime (v933_fix)
MODULES.V1116Fix = require 'patches.v1116_fishrest'   -- V-1116 fish out of view rest: an AI action above idle that suspends their AI, read from V-1112's camera (v1116_fix, default on; nothing saved, stock in multiplayer)
MODULES.V1140Fix = require 'patches.v1140_wildrest'   -- V-1140 wild animals out of view rest: an AI action above idle and below fleeing, eating and dying that suspends their AI, read from V-1112's camera (v1140_fix, default on; nothing saved, stock in multiplayer)
MODULES.V1309LampParts = require 'patches.v1309_lampparts'   -- V-1309/V-1310 the option perf_lamp_particles (default on): lit lamps run their effect without the particle tracks and constant lights the client draws itself
MODULES.V1303FarLamps = require 'patches.v1303_farlamps'   -- V-1303 the opt-in option perf_far_lamps: only the lamps nearest the camera run their light effect
MODULES.V1307ScriptCtl = require 'patches.v1307_scriptctl'   -- V-1307 load_script from a Lua cache of the engine's stored scripts; create_controller without the argument table
MODULES.V1119Fix = require 'patches.v1119_figurehold'   -- V-1119 figures out of view keep their effects out of the list the clients animate, read from V-1112's camera with its frustum (v1119_fix, default on; stock lists back inside radiant:save, stock in multiplayer)
MODULES.V1120Guards = require 'patches.v1120_dashguards'   -- V-1120..V-1123 four game errors from the diagnostics ended by guards (v1120_fix ladder builder without a place, v1121_fix pasture food without feed data, v1122_fix an effect the rig does not have, v1123_fix no social satisfaction value); each default on with its own kill switch
MODULES.V1125Fix = require 'patches.v1125_jsonpack'   -- V-1125 recipe files and game master node files from a record bound to the mods' content hashes (v1125_fix, default on; server, single player; its applied-manifest count starts in the catalog build through V-785)
MODULES.V1127Fix = require 'patches.v1127_harvestworld'   -- V-1127 a farmer without a place in the world ends the harvest instead of the engine's 'source entity is not in the world' (v1127_fix, default on; from the diagnostics)
MODULES.V1108Fix = require 'patches.v1108_furnish'   -- V-1108 a builder keeps a building fixture it still has a place for and is not offered one whose places are all being served (v1108_fix, default on)
MODULES.V1132Fix = require 'patches.v1132_shopcandidates'   -- V-1132 a shop is stocked from the items that can match each entry instead of the whole catalog per entry (v1132_fix, default on; needs V-355)
MODULES.V1201Fix = require 'patches.v1201_acegameplay'   -- V-1201 weather food/drink, V-1202 Candledark crops, V-1190 cleric heal buffs, V-1200 kill reward of survivors (v1201_fix .. v1200_fix, default on, ACE; V-1203 removed in 1.1.0, ACE 0.9.6.23b fixed it)
MODULES.V1131Fix = require 'patches.v1131_craftinghands'   -- V-1131 a crafter that reaches its workshop with something in its hands puts it down first instead of two 'assertion failed' and a lost ingredient (v1131_fix, default on; from the diagnostics, 0.96.9)
MODULES.V1114Fix = require 'patches.v1114_algaestay'   -- V-1114 an alga whose next size needs water that is not there keeps its size (v1114_fix, default on; a player's report; Alviun's decision 2026-11-15)
MODULES.V1115Fix = require 'patches.v1115_alarmbanner'   -- V-1115 the town alarm finds a banner that another citizen has reserved (v1115_fix, default on; a player's report)
MODULES.V1156Fix = require 'patches.v1156_zombietimer'   -- V-1156 a saved timer bound to a controller that was not restored ends without the game's error (v1156_fix, default on)
MODULES.V1158Fix = require 'patches.v1158_whatsstuck'   -- V-1158 What's Stuck keeps working after the town gets its hearth (v1158_fix, default on; only with What's Stuck; from the diagnostics)
MODULES.V1181Fix = require 'patches.v1181_etherealsource'   -- V-1181 Ethereal Storage hands out loot when the killer is already gone (v1181_fix, default on; only with Ethereal Storage; from the diagnostics)
MODULES.V1170Fix = require 'patches.v1170_samethought'   -- V-1170 a time-averaged thought (open space, darkness) added again with the value it already has stays the one open thought (v1170_fix, default on)
MODULES.V1172Fix = require 'patches.v1172_sight'   -- V-1172 citizens without a combat or hunter role see 32 blocks instead of 64; their own sight is put back inside every save (v1172_fix, default on; a game rule)
MODULES.V1574PastureSight = require 'patches.v1574_pasturesight'   -- V-1574 a pasture animal whose sight sensor nothing reads no longer has it tested; its own sight is put back inside every save (v1574_fix, default on)
MODULES.V1576DragonSight = require 'patches.v1576_dragonsight'   -- V-1576 option shorter_dragon_sight (default on; kill switch v1576_fix): fighting dragon pets see 72 (mature) and 88 (adult) blocks; their own sight is put back inside every save
MODULES.V1594CrafterCount = require 'patches.v1594_craftercount'   -- V-1594 an ACE crafting order whose saved crafter count outlived its list gets the count of its list back (v1594_fix, default on)
MODULES.V856HerdRest = require 'patches.v856_herdrest'   -- V-856 pasture animals out of view rest (v856_fix, default on; Alviun 2026-12-13: on by default unless very noticeable)
MODULES.V1610FarRest = require 'patches.v1610_farrest'   -- V-1610 pasture poyos far away rest in turns, breathing (player option v1610_fix, default off; needs V-856; SP)
MODULES.V1589PlanterRange = require 'patches.v1589_planterrange'   -- V-1589 an ACE herbalist planter whose range sensor no tending aura reads no longer has it tested (v1589_fix, default on; lib/aura_sensor_park)
MODULES.V1590UnlitHeat = require 'patches.v1590_unlitheat'   -- V-1590 an unlit ACE heating lamp no longer has its warmth sensor tested (v1590_fix, default on; lib/aura_sensor_park)
MODULES.V1573WildGame = require 'patches.v1573_wildgame'   -- V-1573 option show_wild_game_sightings (default on; kill switch v1573_fix): off, the wild game notice of the hunting campaign is not posted; every other sighted notice is the body's
MODULES.V1547EdgeCache = require 'patches.v1547_edgecache'   -- V-1547 a water body's edge region is reused while its top layer, channels, the world bounds and the water-tight region are unchanged (v1547_fix, default on)
MODULES.V1249GcStep = require 'patches.v1249_gcstep'   -- V-1249 a smaller collector step inside the work while the Lua heap is steady (v1249_fix, default on in the 64-bit game)
MODULES.V1250RestSearch = require 'patches.v1250_restsearch'   -- V-1250 an exhausted item search whose filter nothing passes rests without an engine finder (v1250_fix, default on)
MODULES.V1252RevealSkip = require 'patches.v1252_revealskip'   -- V-1252 a scenario reveal round is skipped when every citizen stands where the map is already revealed (v1252_fix, default on)
MODULES.V1254PetFriends = require 'patches.v1254_petfriends'   -- V-1254 a pet looking for friends tests the distance before the suspension lookup (v1254_fix, default on)
MODULES.V1145Guards = require 'patches.v1145_dashguards2'   -- V-1145, V-1147, V-1148 three game errors from players ended by guards (v1145_fix a camp asked for when the roster is gone, v1147_fix a trait whose file does not load, v1148_fix an ingredient search ended for a crafter without a conversation component); each default on with its own kill switch
MODULES.V1186Guards = require 'patches.v1186_guards3'   -- V-1186..V-1189 four game errors from players ended by guards (v1186_fix a full water body and water one block up at a merge, v1187_fix a job change with an empty talisman text, v1188_fix the job index asked for a non-entity, v1189_fix a loot table entry without items); each default on with its own kill switch
MODULES.V1198TitanAce = require 'patches.v1198_titanace'   -- V-1198/V-1199 two ACE errors in the Titan Gary campaign (v1198_fix the tentacle trap's weighted set, v1199_fix a party destroyed with members in it; default on; ACE only)
MODULES.V1182Restart = require 'patches.v1182_restartfar'   -- V-1182 a running path search restarts only after its walker is more than v1182_restart_tiles (8) from its start, not 2 (v1182_restart_fix, default off: no gain measured 2026-11-17)
MODULES.V642Anim = require 'patches.v642_animmeta'   -- V-642 an effect start reads its animations' duration and reposition from a per-path cache (v642_fix, default on)
MODULES.V527Delay = require 'patches.v527_effectdelay'   -- V-527 a delayed effect's server timers count from its start, not from the call (v527_fix, default on)
MODULES.V1581Citizen = require 'patches.v1581_citizenfallback'   -- V-1581 a new citizen's fallback spot survives a save during the search (v1581_fix, default on)
MODULES.V1582Source = require 'patches.v1582_collectionsource'   -- V-1582 a loaded collection quest watches its giver again (v1582_fix, default on)
MODULES.V1579Orders = require 'patches.v1579_ordermove'   -- V-1579 a craft order is not moved into a full queue; a loaded queue's cache matches its lists (v1579_fix, default on)
MODULES.V1204DropWait = require 'patches.v1204_dropwait'   -- V-1204 a crafter whose finished item no storage takes puts it down at once instead of waiting 2 game minutes (v1204_fix, default on)
MODULES.V1208DestroyRoute = require 'patches.v1208_destroyroute'   -- V-1208 an entity removal reaches only the stockpiles holding it, through one shared pre_destroy listener (v1208_fix, default on)
MODULES.V1209Census = require('lib.test_modules').load('patches.v1209_census')-- V-1209 census of stockpile data marks and their stocked_items size (v1209_census, default off; cells only)
MODULES.V1013EquipValue = require 'patches.v1013_equipvalue'   -- V-1013 + V-1015 an equipment value with one season read and one quality read (v1013_fix, default on)
MODULES.V1016ChaseHistory = require 'patches.v1016_chasehistory'   -- V-1016 a chase counts its target history with # instead of a pairs walk (v1016_fix, default on)
MODULES.V1008MineLocal = require 'patches.v1008_minelocal'   -- V-1008 a mining candidate is tested zone-locally and translated to world only when taken (v1008_fix, default on)
MODULES.V1007CarryGuard = require 'patches.v1007_carryguard'   -- V-1007 a harvest think while carrying skips its unused search setup (v1007_fix, default on)
MODULES.V1081PetHunger = require 'patches.v1081_pethunger'   -- V-1081 a pet's hunger rethink reads its calories once (v1081_fix, default on)
MODULES.V1078WorkshopDead = require 'patches.v1078_workshopdead'   -- V-1078 a workshop handing back ingredients skips an unused position read (v1078_fix, default on)
MODULES.V1042TerrainRoot = require 'patches.v1042_terrainroot'   -- V-1042 the two terrain helpers test the root's key instead of walking the entity map (v1042_fix, default on; also installed on the client)
MODULES.V1021Wins = require 'patches.v1021_wins'   -- V-1021, V-1027, V-1079, V-1084, V-1088, V-1090, V-1091: seven pinned replicas that do the same work with fewer steps (one kill switch each, default on)
MODULES.V1281ChildGone = require 'patches.v1281_childgone'   -- V-1281 removing all children of an entity skips a child destroyed meanwhile (v1281_fix, default on)
MODULES.V1276Gone = require 'patches.v1276_gone'   -- V-1276 / V-1277 two errors about state that is gone: a typeless attribute entry, a destroyed population (v1276_fix, v1277_fix, v1278_fix, default on)
MODULES.V1032QuestStorage = require 'patches.v1032_queststorage'   -- V-1032 a quest storage's all-requirements check stops at the first unsatisfied storage (v1032_fix, default on)
MODULES.V1033PastureCount = require 'patches.v1033_pasturecount'   -- V-1033 a pasture counts its queued slaughters in the cleanup pass (v1033_fix, default on)
MODULES.V1214TracePrune = require 'patches.v1214_traceprune'   -- V-1214 dead change traces on the town's entities released through their records (v1214_fix, default on)
MODULES.V1225AceLatent = require 'patches.v1225_acelatent'   -- V-1225 rarely reached ACE/stock Lua errors found by tools/code_audit.py (v1225_fix and v1225_<part>, default on)
MODULES.V1224LogWarn = require 'patches.v1224_logwarn'   -- V-1224 the town desires tracker writes its two warnings instead of raising an error (v1224_fix, default on)
MODULES.V1227FloraOrphan = require 'patches.v1227_floraorphan'   -- V-1227 world generation destroys the flora it could not place; a load sweep removes old leftovers (v1227_fix, v1227_sweep, default on)
MODULES.V1228TerrainRepeat = require 'patches.v1228_terrainrepeat'   -- V-1228 embark terrain without repeated quantization, tables and noise (v1228_fix and v1228_<part>, default on)
MODULES.V1229WorldgenRelease = require 'patches.v1229_worldgenrelease'   -- V-1229 world generation drops its finished blueprint and generators (v1229_fix, default on)
MODULES.V1230PrimeTraits = require 'patches.v1230_primetraits'   -- V-1230 a roster reroll keeps one main trait per hearthling (v1230_fix, default on)
MODULES.V1231RosterCopies = require 'patches.v1231_rostercopies'   -- V-1231 the roster makes the other gender only when needed (v1231_fix, default on)
MODULES.V1234GenYield = require 'patches.v1234_genyield'   -- V-1234 embark world generation pauses after 40 ms of work instead of after every phase (v1234_fix, default on)
MODULES.V1235OverviewSums = require 'patches.v1235_overviewsums'   -- V-1235 the overview map's window scores from integer prefix sums, exact (v1235_fix, default on)
MODULES.V1237CraftOrderDead = require 'patches.v1237_craftorderdead'   -- V-1237 a destroyed ACE crafting order lets go of its own associated-order list (v1237_fix, default on)
MODULES.V1238DailyReportPair = require 'patches.v1238_dailyreportpair'   -- V-1238 a finished daily report lets go of its bulletin (v1238_fix, default on)
MODULES.NewgameTiming = require('lib.test_modules').load('patches.newgame_timing_census')-- new-game phase times, fix counters and a world fingerprint for the new-game cells (newgame_timing, default off)
MODULES.V1222SpongeRain = require 'patches.v1222_spongerain'   -- V-1222 a water sponge on wet ground in rain leaves the water in place instead of ACE's nil-arithmetic error (v1222_fix, default on)
MODULES.V1221SaveStrip = require 'patches.v1221_savestrip'   -- V-1221 a save leaves out the command definitions rebuilt on load, put back before the next game loop (v1221_fix, default on)
MODULES.V1362NodeInfo = require 'patches.v1362_nodeinfo'   -- V-1362 a save leaves out the file copies game master nodes rebuild on load (v1362_fix, default on)
-- ACE 0.9.6.22 corrections (CR-660; Codex G-1369/G-1370; Alviun 2026-11-27: "bygg alla 13")
MODULES.V1394EsSpawns = require 'patches.v1394_esspawns'   -- V-1394 Ethereal Storage's loot output hands spawns to ACE's spawning (v1394_fix, default on; only with the mod)
MODULES.V1395PastureRetype = require 'patches.v1395_pastureretype'   -- V-1395 a pasture that changes type frees its old animals (v1395_fix, default on)
MODULES.V1447EmptyAggro = require 'patches.v1447_empty_aggro'   -- V-1447 a sight change with an empty aggro table skips its lookup (v1447_fix, default on)
MODULES.V1464HarvestGuard = require 'patches.v1464_harvestguard'   -- V-1464 a crop gone or replaced during the fiddle animation is not harvested (v1464_fix, default on)
MODULES.V1355ReembarkNo = require 'patches.v1355_reembark_no'   -- V-1355 a "no" to an already answered Reembark offer does nothing (v1355_fix, default on)
MODULES.V1452SplitBfs = require 'patches.v1452_splitbfs'   -- V-1452 a mechanical network split searches each node once (v1452_fix, default on)
MODULES.V1443RecipeAncestry = require 'patches.v1443_recipe_ancestry'   -- V-1443 a craft request reads its linked orders once for all candidate recipes (v1443_fix, default on)
MODULES.V1444DirtyTiles = require 'patches.v1444_dirtytiles'   -- V-1444 a physics drain asks each tile once (v1444_fix, default on)
MODULES.V1457TraderMemo = require 'patches.v1457_trader_memo'   -- V-1457 a returning trader's offer asks about each ingredient once (v1457_fix, default on)
MODULES.V1448RestockDone = require 'patches.v1448_restock_done'   -- V-1448 a restock search filled by its own storage starts no further storage search (v1448_fix, default on)
MODULES.V1407Shuffle = require 'patches.v1407_shuffle'   -- V-1407 a fighter or target without a place gets no shuffle step instead of an error (v1407_fix, default on)
MODULES.V1399BeeSkep = require 'patches.v1399_beeskep'   -- V-1403 a bee skep's candidate list built once per update (v1403_fix, default on; ACE 0.9.6.22b bodies)
MODULES.V1402LootLog = require 'patches.v1402_lootlog'   -- V-1402 loot and mining build no log text for loggers that are off (v1402_fix, default on)
MODULES.V1405CropBuff = require 'patches.v1405_cropbuff'   -- V-1405 a pollinated crop's buff runs out after 4 days (v1405_fix, default on)
MODULES.V1421LadderHandles = require 'patches.v1421_ladderhandles'   -- V-1421 a building destroys the ladder requests it lets go of (v1421_fix, default on)
MODULES.V1421Census = require('lib.test_modules').load('patches.v1421_census')   -- V-1421 old-save census: ladder requests and builders as the load activates them (v1421_census, default off; read only)
MODULES.V1475MiningEnemies = require 'patches.v1475_miningenemies'   -- V-1475 toggle block_mining_golems (default off, ACE's golems; on leaves them out of mining rolls; v1475_fix)
MODULES.V1472EmptyLease = require 'patches.v1472_emptylease'   -- V-1472 lease components left empty by the load's clean-up are removed (v1472_fix, default on)
MODULES.V1375LevelTitles = require 'patches.v1375_leveltitles'   -- V-1375 a level-up sends the level statistic's change to ACE's titles (v1375_fix, default on)
MODULES.V1486PotionCheck = require 'patches.v1486_potioncheck'   -- V-1486 an automatic potion is used only while it is the one readied and still needed (v1486_fix, default on)
MODULES.V1419RootsRelease = require 'patches.v1419_rootsrelease'   -- V-1419 a pumpkin root buff ends at its drawn release time, kept in the save (v1419_fix, default on)
MODULES.V1489VineGround = require 'patches.v1489_vineground'   -- V-1489 a vine's walk falls back only to a cell over ground it can grow on (v1489_fix, default on)
MODULES.V531DeadHive = require 'patches.v531_deadhive'   -- V-531 a dead beehive gives its 0-1 extra honey (v531_fix, default on)
MODULES.V1418SkepTimer = require 'patches.v1418_skeptimer'   -- V-1418 a bee skep keeps its pollination timer over a save and a load (v1418_fix, default on)
MODULES.V1519TrapSpawn = require 'patches.v1519_trapspawn'   -- V-1519 a trapping ground does not spawn an animal where it would be lifted onto a tree crown (v1519_fix, default on)
MODULES.V1344TerrainRestore = require 'patches.v1344_terrainrestore'   -- V-1344 a dirt pile gets its Restore Terrain command back when its project is gone (v1344_fix, default on)
MODULES.V1157PlacedCount = require 'patches.v1157_placedcount'   -- V-1157 a ghost without a catalog root is not counted as placed and does not throw (v1157_fix, default on)
MODULES.V1484GoldCount = require 'patches.v1484_goldcount'   -- V-1484 a craft order keeps the recipe count the workshop UI sent as count x min_stacks (v1484_fix, default on)
MODULES.V1485RestBand = require 'patches.v1485_restband'   -- V-1485 a combat job rests until its own rest threshold (v1485_fix, default on)
MODULES.V1481ErrandPick = require 'patches.v1481_errandpick'   -- V-1481 a restock errand is chosen without a new closure per ask (v1481_fix, default on)
MODULES.V1392HappyStack = require 'patches.v1392_happystack'   -- V-1392 a happiness category with one thought key counts its stacks without a table (v1392_fix, default on)
MODULES.V1469SignalSame = require 'patches.v1469_signalsame'   -- V-1469 a water signal moving inside its chunks keeps its buckets (v1469_fix, default on)
MODULES.V1495ChaseQuiet = require 'patches.v1495_chasequiet'   -- V-1495 a found chase path fetches its end points only for a live debug line (v1495_fix, default on)
MODULES.V454UnequipCheck = require 'patches.v454_unequipcheck'   -- V-454 negative equipment is checked at the first think after load and after an equipment, job or season change (v454_fix, default on)
MODULES.V1478TalkPick = require 'patches.v1478_talkpick'   -- V-1478 a conversation partner pick drops the dense list's last slot without table.remove (v1478_fix, default on)
MODULES.V1482SkyRays = require 'patches.v1482_skyrays'   -- V-1482 a field's sky check builds its sun rays once (v1482_fix, default on)
MODULES.V1470BumpIndex = require 'patches.v1470_bumpindex'   -- V-1470 a loose push sorts its squares by index without a table per candidate (v1470_fix, default on)
MODULES.V1492GrassSlice = require 'patches.v1492_grassslice'   -- V-1492 a pasture's grass spots from one terrain query for the layer (v1492_fix, default on)
MODULES.V1506FishStart = require 'patches.v1506_fishstart'   -- V-1506 a new world's water signals are measured when the world is made (v1506_start_fix, default on)
MODULES.V1507RaidChoice = require 'patches.v1507_raidchoice'   -- V-1507/V-1508 Undergrowth raids and raid pause: player choices, off by default (v1507_lighter, v1507_off, v1508_fix)
MODULES.V1693DeadFilters = require 'patches.v1693_deadfilters'  -- V-1693 fourteen storage filter boxes that nothing passed take their own item (v1693_fix, default on)
MODULES.V1699AvoidRegion = require 'patches.v1699_avoidregion'  -- V-1699 a removed extension of a chandelier or chimney leaves no spot that is walked around (v1699_fix, default on)
MODULES.V1155NanWatch = require 'patches.v1155_nanwatch'   -- V-1155 a figure's position or rotation that is not a number is logged and reported (v1155_watch, default on; read only)
MODULES.V1191Rescue = require 'patches.v1191_rescue'   -- V-1191 the rescue cleanup spares a creature a campaign waits to see killed (v1191_fix, default on)
MODULES.V1350RescueCancel = require 'patches.v1350_rescuecancel'   -- V-1350 the town's cancel of a rescue request also drops its rescue task (v1350_fix, default on)
MODULES.V1512RedBox = require 'patches.v1512_redbox'   -- V-1512 a failed building plan draws its red see-through (v1512_fix, default on)
MODULES.V1449RootedSkip = require 'patches.v1449_rootedskip'   -- V-1449 the building plan skips the horizontal sort of anchored pieces (v1449_fix, default on)
MODULES.V1194DoorCache = require 'patches.v1194_doorcache'   -- V-1194 door filter caches keep a visitor's answer until its player, diplomacy, gear or follow state changes (v1194_fix, default on; v1194_count counts door filter calls for cells); proposed by Cyber
MODULES.V864Census = require('lib.test_modules').load('patches.v864_census')-- V-864 fish trap water lookups and region updates at load (gate v864_census, default off; observation only)
MODULES.V847Census = require('lib.test_modules').load('patches.v847_census')-- V-847 timer callback wall per reason on every TimeTracker (gate v847_census, default off; observation only)
MODULES.V846Census = require('lib.test_modules').load('patches.v846_census')-- V-845/846/848/849 idle loops, errand generation, appeal samples, swimming queries (gates v845_census/v846_census/v848_census/v849_census, default off; observation only)
MODULES.V838Census = require('lib.test_modules').load('patches.v838_census')-- V-838 backpack leftovers at restock errand finish and backpack contents dropped on the ground (gate v838_census, default off; observation only)
MODULES.V318Census = require('lib.test_modules').load('patches.v318_census')-- V-318 Build2 chunks with work: empty adjacency, paused, waiting, exhausted searches (harness gate v318_census, default off; observation only)
MODULES.V234Probe = require('lib.test_modules').load('patches.v234_probe')-- V-234 load-flush probe, harness only (v234_probe = field list; needs drive_rpc)
MODULES.V564Fix = require 'patches.v564_nearcap'  -- V-564 near restock errands cap extra pickups at the reserved total minus the primary (v564_fix)
MODULES.V613Fix = require 'patches.v613_grasscap'  -- V-613 a pasture whose grass already reaches the area bound skips its voxel scan (v613_fix)
MODULES.V573Fix = require 'patches.v573_ladderscan'  -- V-573 a contiguous 1x1 ladder column picks its next rung without rescanning built rungs (v573_fix)
MODULES.V534Fix = require 'patches.v534_threat_revalidate' -- V-534 tracked threats re-validated at consumption (valid, owned tracker, currently threatening); k3 row ownership kept (v534_fix)
MODULES.V574Fix = require 'patches.v574_local_nearest'     -- V-574 nearest mining block measured against the zone-local worker position; world contracts unchanged (v574_fix)
MODULES.V549Fix = require 'patches.v549_yield'            -- V-549 location searcher pauses also after failed reachability tests; candidates and tests unchanged (v549_fix)
MODULES.V599Fix = require 'patches.v599_handoff'          -- V-599 ACE FindBest: item finder subscription bound to its start generation before a cached/exhausted replay (v599_fix)
MODULES.V643Fix = require 'patches.v643_feasibility'       -- V-643 craft readiness vetoed only when no distinct-item assignment exists after the shipped true (v643_fix)
MODULES.V602Fix = require 'patches.v602_typed_pool'        -- V-602 private exact/adjacent proxy pools for the certified transient contracts (v602_fix)
MODULES.V521Fix = require 'patches.v521_fixturedirection'  -- V-521 fixture rotations turn a fresh copy of the direction; the object shared with undo snapshots stays unchanged (v521_fix)
MODULES.V515Fix = require 'patches.v515_roadreflow'        -- V-515 road split re-parents fixtures onto new fragments at O + L - N instead of the shipped -N + 2L (v515_fix)
MODULES.V614Fix = require 'patches.v614_paddytimer'        -- V-614 paddy pause clears its destroyed growth timer, the reflood rearms once; installs after V590Wins (v614_fix)
MODULES.V595Fix = require 'patches.v595_dropcap'  -- V-595 crafting ingredient drops animate at most the recipe cap; the boundary item is placed instantly (v595_fix)
MODULES.V596Fix = require 'patches.v596_craftvisuals'      -- V-596 the three known crafting visual scripts queue their yields; the produce action drains them after its commit (v596_fix)
MODULES.V372Fix = require 'patches.v372_neutraldefault'    -- V-372 net thrower dmg-received modifier defaults to the neutral 1 when absent; default on since 2026-09-12 (v372_fix)
MODULES.V622Fix = require 'patches.v622_permitwake'        -- V-622 denied worker permit queries re-arm the expire timer the sweep stopped (v622_fix)
MODULES.V628Fix = require 'patches.v628_egghuntrebind'     -- V-628 restored Firstbloom egg hunts re-bind their collection listener once (v628_fix)
MODULES.V630Legacy = require 'patches.v630_legacylist'  -- V-630 sparse Firstbloom egg list made dense before a real collection/reveal (v630_legacy_fix)
MODULES.V584Fix = require 'patches.v584_chasecontinue'     -- V-584 chase continuation assigned before the next mover; run/mover generations guard stale callbacks (v584_fix)
MODULES.V453Fix = require 'patches.v453_targetepoch'       -- V-453 primary-target think output bound to its start epoch; no write or listener after stop/restart (v453_fix)
MODULES.V731Fix = require 'patches.v731_bulletintarget'    -- V-731 each bulletin owns one target generation; a re-bind or nil target releases the previous listener (v731_fix)
MODULES.V741Fix = require 'patches.v741_pasturegrowth'     -- V-741 pasture tag retires its growth listener before free/destroy/re-attach (v741_fix)
MODULES.V712Drain = require 'patches.v712_drain'           -- V-712 a destroyed sensor AI injector revokes the AI it injected (v712_fix)
MODULES.V732Fix = require 'patches.v732_fishtrap_registry' -- V-732 a fish trap releases the water registrations of a replaced, cleared or dead water (v732_fix)
MODULES.V591Fix = require 'patches.v591_planterseed'       -- V-591 planter seed stays in the hand through the planting effect and is consumed at the commit (v591_fix)
MODULES.V600Fix = require 'patches.v600_rangedheight'      -- V-600 ranged range check follows the documented elevation formula on its own domain; reach and public callers keep stock (v600_fix)
MODULES.V579Fix = require 'patches.v579_autoharvest'       -- V-579 automatic resource-node harvest: explicit result, refusal keeps the durability, partial/zero roll booked complete (v579_fix)
MODULES.V580Fix = require 'patches.v580_partialharvest'    -- V-580 automatic renewable harvest: a mixed loot/base outcome is booked as complete with its delivered representative (v580_fix)
MODULES.V590Fix = require 'patches.v590_bankafter'         -- V-590 building material banked and consumed after the putdown effect on the revalidated building/target/carrying (v590_fix)
MODULES.V634Fix = require 'patches.v634_soulfireduration'  -- V-634 Soulfire ward damage buff activates with duration 20m instead of the unparsed "20" (v634_fix)
MODULES.V533Fix = require 'patches.v533_finitewake'  -- V-533 a finite task's freed slot wakes the actions its exhausted availability left waiting (v533_fix)
MODULES.V518Fix = require 'patches.v518_donationexpiry'  -- V-518 a restored timed donation's expiry rebinds ACE's lost listener (v518_fix)
MODULES.V671Fix = require 'patches.v671_rabbitmaps'    -- V-671 rabbit _2 fur material maps served from corrected copies (v671_fix)
MODULES.V638Fix = require 'patches.v638_rabbitchop'   -- V-638 rabbit iron/steel chop completion without the typeless sound2 (v638_fix, default on; G-1099)
MODULES.V420Fix = require 'patches.v420_compoundpolicy'
MODULES.V449Fix = require 'patches.v449_taskledger'
MODULES.VGronCensus = require('lib.test_modules').load('patches.v_gron_census')
-- V-351 is R-351/BOM (G-503): mechanism real (64-69 % no-op fanout)
-- but the valid 10+10 min pair sat entirely inside noise (~40 ms/10
-- min gross ceiling). All four census/shadow/fix modules removed.
MODULES.V368Cistern = require 'patches.v368_cistern'
MODULES.V367Weatherstop = require 'patches.v367_weatherstop'
MODULES.V383Marketstall = require 'patches.v383_marketstall'
MODULES.V379Siegegate = require 'patches.v379_siegegate'
MODULES.V387Micromap = require 'patches.v387_micromap'
MODULES.V384V386Census = require('lib.test_modules').load('patches.v384_v386_census')
MODULES.V208Digest = require 'patches.v208_digest'
MODULES.V2082PFixture = require('lib.test_modules').load('patches.v208_2pfixture')
MODULES.V0782PFixture = require('lib.test_modules').load('patches.v078_2pfixture')
MODULES.V208Nettoprobe = require('lib.test_modules').load('patches.v208_nettoprobe')
MODULES.V202Alarmcell = require('lib.test_modules').load('patches.v202_alarmcell')
MODULES.V221Census = require('lib.test_modules').load('patches.v221_census')
MODULES.V389Wfcache = require 'patches.v389_wfcache'
MODULES.V393Neighbors = require 'patches.v393_neighbors'
MODULES.V101Reserve = require('lib.test_modules').load('patches.v101_reserve_census')
MODULES.V400Evolve = require 'patches.v400_evolve_gate'
-- V391Fix/V391Cell/V391Digest deregistered: R-391/BOM (G-510). Files
-- archived under benchmarks/evidence/v391/.
MODULES.V352Siege = require 'patches.v352_siege'
MODULES.V352Bshadow = require 'patches.v352_bshadow'
MODULES.V311Liveshadow = require 'patches.v311_liveshadow'
MODULES.V405Fix = require 'patches.v405_assaulttimer'
MODULES.V276Fix = require 'patches.v276_recalc'   -- V-276 five-block recalc band (USER_DECISION 2026-09-04)
MODULES.V276Cell = require('lib.test_modules').load('patches.v276_cell')-- V-276 host cell (gate v276_cell, default off; throwaway worlds)
MODULES.V463Census = require('lib.test_modules').load('patches.v463_census')-- V-463 repeated-pair reach census (gate v463_census, default off)
MODULES.AI2Shadow = require 'patches.ai2_shadow'  -- AI2 phase 0 shadow instrumentation (gate ai2_shadow, default off; observer only, G-773)
MODULES.V418Cell = require('lib.test_modules').load('patches.v418_cell')-- V-418 null/valid oracle fixture + pre-start probe (gate v418_cell, default off; RPC-driven)
MODULES.V489Hunt = require 'patches.v489_hunt'    -- V-489 ACE HuntAnimalAction avoid_hunting wake polarity (gate v489_fix, default ON since G-787; exact-body replica)
MODULES.V413Ledger = require 'patches.v413_ledger'
MODULES.CpuTreasureCensus = require('lib.test_modules').load('patches.cpu_treasure_census')
MODULES.V439Fixture = require('lib.test_modules').load('patches.v439_fixture')
MODULES.CpuCarrierFixtures = require('lib.test_modules').load('patches.cpu_carrier_fixtures')
MODULES.V417Census = require('lib.test_modules').load('patches.v417_fastcensus')
MODULES.V217Census = require('lib.test_modules').load('patches.v217_census')
MODULES.V435Cell = require('lib.test_modules').load('patches.v435_cell')
MODULES.V417Fix = require 'patches.v417_fix'
-- V417Directcell deregistered per G-625: direct-call permanently
-- falsified (reset re-presentation + FRC caching semantics); archived
-- under benchmarks/evidence/v417_directcell/.
-- V-412 is R-412/BOM (G-623): ceiling cell bound H=367 to ~26 us/call,
-- ~123x under the pre-registered 3.19 ms/call gate. Cell and fix are
-- deregistered; files archived under benchmarks/evidence/v412/.
-- V-419 is R-419/SOURCE-STOPP (G-625): 188/384 false reuse on the
-- clear-item axis -- the second solve's ordered path cannot be
-- predicted lossless from token fields. All modules, actions and
-- mixintos removed; files archived under benchmarks/evidence/v419/.
MODULES.V278SaveLoad = require 'patches.v278_saveload'
MODULES.V393SpecCell = require('lib.test_modules').load('patches.v393_speccell')
-- V-448 closed as R-448/BOM (G-637): the URI->bool memo pessimized the
-- warm hit by ~34% in the R79 seam bench; module archived under
-- benchmarks/evidence/v448/.
MODULES.V386Epoch = require 'patches.v386_epoch'
MODULES.V439Handoff = require 'patches.v439_handoff'
MODULES.V418Oracle = require 'patches.v418_oracle'
-- V-444 is R-444/BOM (G-631): the historical finish->take tail no
-- longer exists in the current default-on baseline (109/198 ms off,
-- 109/207 ms on at speed 1). Fix and dedicated census deregistered;
-- files archived under benchmarks/evidence/v444/.
MODULES.V422Census = require('lib.test_modules').load('patches.v422_census')
-- V442Cell must install BEFORE V442Fix: its body probe sits under
-- the fix wrap (fix -> probe -> stock) so both cell polarities are
-- decisive.
MODULES.V442Cell = require('lib.test_modules').load('patches.v442_cell')
MODULES.V442Fix = require 'patches.v442_nomaterial'
MODULES.V386Fault = require('lib.test_modules').load('patches.v386_faultcell')
MODULES.V386Digest = require 'patches.v386_digest'
MODULES.V386Live = require 'patches.v386_live'
MODULES.V442Driver = require 'patches.v442_driver'
MODULES.V439Driver = require 'patches.v439_driver'
MODULES.V376Cell = require('lib.test_modules').load('patches.v376_cell')
MODULES.V376Waiter = require 'patches.v376_waiter'
MODULES.V390Fix = require 'patches.v390_travelerevents'
MODULES.V388Fix = require 'patches.v388_cisterntoggle'
MODULES.V404Fix = require 'patches.v404_blueprintdiff'
MODULES.V398Probe = require 'patches.v398_storagescan'
MODULES.V392Fix = require 'patches.v392_supportunion'
MODULES.V688Fix = require 'patches.v688_healerpos'  -- V-688 healer score returns 0 for a positionless target/healer instead of throwing (v688_fix, default off)
MODULES.V647Fix = require 'patches.v647_campguard'  -- V-647 broken ACE camp rule treated as absent (v647_fix, default off)
MODULES.V648Fix = require 'patches.v648_shopalias'  -- V-648 16 broken ACE shop aliases resolved through V-355 (v648_fix, default off; Alviun YES)
MODULES.V353EvalCensus = require 'patches.v353_evalcensus'  -- V-353 read-only stall-filter evaluation census (v353_evalcensus, default off)
MODULES.V689Fix = require 'patches.v689_nearbyunits'  -- V-689 death effect skipped for an entity that died with no world position (v689_death_effect); the nearby-units half is ACE's own since 0.9.6.22
MODULES.V403Fix = require 'patches.v403_roofshape'
MODULES.V408Census = require('lib.test_modules').load('patches.v408_watercensus')
MODULES.V114Census = require('lib.test_modules').load('patches.v114_census')-- V-114 read-only merge-pass census (v114_census)
MODULES.V409Fix = require 'patches.v409_fishtrap'
MODULES.V210Fix = require 'patches.v210_recipecutover'
MODULES.V360BoolFix = require 'patches.v360_bool_fix'
-- V-278 fix lives in the existing G-420 module (v278_census.lua,
-- gate v278_fix): a 2026-08-26 duplicate was deleted after its drift
-- guard correctly refused the already-owned seam.
MODULES.V353Cycles = require 'patches.v353_cycles'
MODULES.V311Bind = require 'patches.v311_bind'
MODULES.V352Bind = require 'patches.v352_bind'
MODULES.V353Ident = require 'patches.v353_ident'
MODULES.V311Seamcell = require('lib.test_modules').load('patches.v311_seamcell')
-- V-355 is owned by the earlier, contract-exact V355ShopUri module
-- (replica form + G-386 reentrancy suspension). A duplicate shopmemo
-- module built 2026-08-23 was retired the same day -- grep patches/
-- for the V-number BEFORE building (it ran once in micro_boot4; its
-- V355CELL PASS arms=5 line there belongs to the retired duplicate).

-- Order is deliberate: bundles in dependency order (later bundles may wrap
-- earlier hooks) and V530 restore ownership BEFORE V520's component
-- replica. Probes/experiments (default off) last.
-- 2026-08-21: the lists are built via _extend in blocks -- a single
-- giant table constructor hit Lua 5.1's "function or expression too
-- complex" compile limit and silently killed the WHOLE server mod.
local function _extend(dst, src)
   for _, v in ipairs(src) do
      dst[#dst + 1] = v
   end
   return dst
end

local INSTALL_ACE = {}
_extend(INSTALL_ACE, {
   'Bugfixes', 'LuaOptimizations', 'QuickWins', 'ChurnFixes',
   'InvisibleWins',
   'V080', 'V090', 'V100', 'V110', 'V120', 'V130', 'V140', 'V150',
   'V160', 'V170', 'V180', 'V200',
   'V220', 'V260', 'V290', 'V300', 'V310', 'V320', 'V330', 'V340',
   -- V208Dispatch installs BEFORE V410 (C-369 direct form): the trace
   -- replica must own the exact stock body; v410's z27 census wrap
   -- then composes on top of it.
   'V350', 'V370', 'V208Dispatch', 'V410', 'V430', 'V460', 'V500', 'V510',
   'V530', 'V520', 'V064Root', 'V064Fixture', 'V168Gate', 'V168Census', 'V172Fix',
   'V049Cell', 'V012Shadow', 'LadderCensus',
   'V540Census', 'V550Census', 'V550', 'V560Census',
   'V066Probe', 'V066Shadow', 'V066Oracle',
})
-- V-179: V590LuaProf must install AFTER V591Wins. The profiler wraps
-- task_feeder._feed; installed first it made V591's pristine guard fail
-- so v060_fix silently SKIPPED whenever lua_subprofiler=true -- profiled
-- and normal runs then executed DIFFERENT AI bodies. Order swapped
-- 2026-08-17; the profiler now times the composed live body.
_extend(INSTALL_ACE, {
   'V570', 'V575Census', 'V580Census', 'V590Wins',
   'V614Fix',       -- default on (G-961): after V590Wins (R155 owns _set_growth_timer), paddy pause clears its destroyed growth timer (v614_fix)
   'V591Wins', 'K29Shadow', 'V219Survivors', 'V131Fix', 'V131Census', 'V590LuaProf',
   'V128Slots', 'V128Fixture', 'V127Share', 'V127Fixture', 'V128Cell',
   'V18XBuild2', 'V18XCell', 'V183Cell', 'V060Fixture', 'V160Lazy',
   'V160Fixture', 'V186Water', 'V187Astar',
   'V188Restock', 'V206Restock', 'V1546Fix', 'V211Leases', 'V235Cooldown',   -- V1546Fix after V206Restock: its replica of ACE's _eval_item_for_restocking takes V206._dep_eval
   'V237Terrain', 'V238Resources', 'V239Trackers', 'V240Buffs',
   'V241Entities', 'V249Seasons', 'V250Pasture', 'V252Unitinfo',
   'V068Connections', 'V253Alarm', 'V254Field', 'V255Scaffold',
   'V257Hydro', 'V258Clipmask', 'V265Terrainpatch', 'V064Gate',
   'D1Matcache', 'V275Errand', 'V301Fault', 'V316Waiters',
})
_extend(INSTALL_ACE, { 'V707Fix' })   -- after V237Terrain (wraps its slot), before PerfCensus (pins stock _update_regions)
_extend(INSTALL_ACE, {
   'V321Desires',   -- moved here unchanged in order when V131Fix joined the previous block (50 entries per block)
   -- V176Fix installs AFTER V324LadderGuard (see the vanilla list note).
   'V311Census', 'V324LadderGuard', 'V176Fix', 'V325WorkListener', 'V324Matrix',
   'V247EventMemo', 'V326LogArgs', 'V327FogSpawn', 'V327Matrix',
   'V281PointLog', 'V315PatrolPf', 'V315Matrix',
   'V264PatchWater', 'V264Matrix2', 'V165Profile', 'V165Fix', 'V202Cell', 'V325Matrix',
   'V131Matrix', 'V0670Census', 
   'PersistMatrix', 'V120Defaults', 'V336Fix', 'V302Matrix', 'V338WorkCell', 'V427Census', 'V111Teardown', 'V111Collect', 'V111Cell', 'V111Ship',
   'V450Fix', 'V451Census', 'V311Census2', 'V165Sampler', 'V356CeilCell', 'V451Cell', 'V451Fix', 'V451ActCell', 'V451MatrixCell',
   'V279Census', 'VGulaCensus', 'V335Mining',
   'V172Digest', 'V297SvProbe', 'V336Cell', 'V333Census',
   'LuaSampler', 'PerfCensus', 'V0640Cells', 'V125Mining',
   'V493Fix', 'V076Pasture', 'V154Costs', 'V157Census', 'V077Shadow',
   'V061Census', 'K043Census', 'V106Cap', 'V156Probe', 'V156Ray',
   'V059Workshop', 'V193Status', 'V194Scenario', 'V561Fix', 'V195Shelter',
})
_extend(INSTALL_ACE, {
   'V196Equipment', 'V197Killfanout', 'V191Fastpath', 'V191Cell',
   'V0650Instruments', 'V072Shadow', 'V073Shadow',
   'V203Material', 'V204Validity', 'V205Territory', 'V200Cell',
   'V113Shadow', 'V057Fix',
   'BootProbe', 'SengameCensus',
   -- V-026: F53Experiment MUST install before F53Probe so the probe
   -- wraps outermost and can unhook itself without stranding a
   -- pass-through layer during dual diagnostics.
   'G3Probe', 'K5Probe', 'B9Experiment', 'V221Hub', 'V222Router', 'V222Sleep', 'V455Fix', 'V470Teardown', 'MassCensus', 'V483Fix', 'V484Diag', 'CraftGapDiag', 'TaskCensus', 'MineThrashDiag', 'BuildMineCensus',
   'V278Cell', 'V313Fix3', 'V313Cell3', 'V129Routegate', 'V121Hostauth',
   -- V119Fix after V121Hostauth: they share NO method (V119 wraps the
   -- per-player set_gameplay_settings and the non-host_only title handler;
   -- V121 wraps host_only handlers and the bulk command), so the order is
   -- for determinism only. V-119's title part is default on (kill switch v119_title_routing=false); its server no-op stays opt-in.
   'V119Fix',
   'V362Wardrefill',
   'V352Census', 'V353Census', 'V373Biomegate', 'V244Census',
   'V375Ownership', 'V078Foreign', 'V078Registry', 'V312Harness',
   'V366Roofmask', 'VCombatPatrolCensus', 'V280Census', 'V278Census',
   'V365Fix', 'V365Cell', 'VGronCensus', 'V388Fix', 'V368Cistern',
   'V367Weatherstop', 'V383Marketstall',
   'V379Siegegate', 'V387Micromap', 'V384V386Census', 'V208Digest',
   'V2082PFixture', 'V0782PFixture', 'V208Nettoprobe', 'V202Alarmcell',
   'V221Census', 'V389Wfcache', 'V393Neighbors',
   'V101Reserve', 'V400Evolve',
   'V323FilterProf', 'V086Progress',
   'V312Shadow', 'F53Experiment', 'F53Probe',
   'TickCensus',
   'V179Fixture',
   'V012Cell',
   'LoadAllocProf',
   'K6Fixture',
   'V073Fixture',
   'V025Fixture',
   'V126Fix',
})
-- 2026-08-25 additions, all default-off gates. (V391* removed here
-- per R-391/BOM, G-510.)
_extend(INSTALL_ACE, {
   'V352Siege', 'V353Cycles',
   'V311Bind', 'V352Broker', 'V352Cell', 'V352Bind',
   'V353Ident', 'V311Seamcell', 'V352Bshadow',
   'V311Liveshadow', 'V405Fix', 'V405Cell', 'V452Fix', 'V452Cell', 'V413Ledger', 'CpuTreasureCensus', 'V439Fixture', 'CpuCarrierFixtures', 'V417Census', 'V217Census', 'V435Cell', 'V417Fix', 'V278SaveLoad', 'V393SpecCell', 'V386Epoch', 'V439Handoff', 'V418Oracle', 'V422Census', 'V442Cell', 'V442Fix', 'V442TownLeg', 'V466HitchDag', 'V313ABCensus', 'V478Fix', 'CropListRetrofit', 'CropRetrofitCell', 'V478Cell', 'V478Fixture', 'V084Cell', 'AocAutotestRunner', 'V386Fault', 'V386Digest', 'V386Live', 'V442Driver', 'V439Driver', 'V376Cell', 'V376Waiter',
   'V390Fix', 'V404Fix',
   'V398Probe', 'V392Fix',
   'V403Fix', 'V408Census', 'V114Census',
   -- V276Fix installs after VCombatPatrolCensus so the band check wraps outermost.
   'V276Fix',
   -- The V-276 cell wraps outermost (installs after the fix) so a band skip
   -- counts as a move with zero rescore.
   'V276Cell',
   'V463Census', 'AI2Shadow', 'V418Cell', 'V489Hunt',
   -- Group 4 (2026-09-05): V508 before V509/V511 so the buff timer replica wraps the
   -- untouched ACE body; each module pins its own ACE/stock line span.
   'V503Fix', 'V505Fix', 'V507Fix', 'V508Fix', 'V510Fix', 'V511Fix',
   'V409Fix',
   'V210Fix',   -- default off until the server/handshake/UI/persistence matrix is green
   'V360BoolFix',   -- default on, kill switch v360_bool_fix=false (G-1050): authoritative read-back of booleans lost to V-360 holes
   -- V369 wraps the script-controller seam V510 owns (installs after it); V493 sits before V076Pasture above.
   'V369Fix', 'V497Fix', 'V499Fix',
   'V539Fix',       -- default on since 0.90.0 (kill switch v539_fix=false): aura _on_pulse replica on the live class; must precede V094Fix, which admits it through V539F.fns/orig
   'V094Fix',       -- default on since 2026-09-12 (G-939 GO after batch191/192b save + paused load fix/control cells): per-instance adapter on the captured V510/V369 chain of Buff._create_script_controller for the six timer scripts (v094_fix)
   'V612Fix',       -- default on since 2026-10-02 (fix/control cells; kill switch v612_fix=false; blue contract 2026-09-11): Bulletin:set_data / BulletinBoardService:get_datastore drop the unbound weather close callback (v612_fix)
   'V583Fix',       -- default on since 2026-10-02 (fix/control cells; kill switch v583_fix=false; diagnostic only): replica of radiant.inc2d with the new-row default 1 (v583_fix)
   'V760Fix',       -- default on (kill switch v760_fix=false; diagnostic-only path): persistent TimerController get_reason label so the opt-in timer stats do not throw in set_now
   'V288Census',    -- default off (v288_census): read-only instance wrappers on the live calendar's _create_timer and its tracker's set_now
   'V568Fix',       -- default on since its fix/control cells (C720; kill switch v568_fix=false): replica of stock SleepinessObserver:_check_for_shared_room with the two-true-flags pair skip
   'V565Fix',       -- default on since 2026-10-02 (fix/control cells; kill switch v565_fix=false; bounded display pre-GO): replica of stock AttributesComponent:_recalculate with public-only visible clamps (v565_fix)
   'V555Fix',       -- default on since its fix/control cells (C720; kill switch v555_fix=false): wrappers on TraitsComponent.remove_trait/clear_all_traits and three PackMule guards; after V565Fix, whose _recalculate replica it accepts (v555_fix)
   'V556Fix',       -- default on since its fix/control cells (C720; kill switch v556_fix=false): wrappers on the Empathetic trait's town trace, thought update and destroy
   'V589Fix',       -- default on since 2026-10-02 (fix/control cells; kill switch v589_fix=false): wrapper on ACE FertilizeCropAdjacent:_move_to_next_available_crop
   'V332Carrier',   -- default off: harness ordering hook for the V-332 carrier loads only
   'V526Cell',      -- default off: V-526 carrier status/release and the hold hook (after V080: wraps the journal's register wrapper)
   'V520Fix',       -- default on (G-930): four pinned wrappers on StairsData._new/dangerous_rotate, template_utils.load_template_from_data and Building:add_blueprint (v520_fix)
   'V498Probe',     -- default off: classifies stock _remove_alternate_forms calls (natural-producer probe, nothing repaired)
   'V260Census',    -- default off: wall time of the 07:30 persistence write
   'V201Census',    -- default off: formation replan counters (yellow sprint census)
   'V424Census',    -- default off: hungry-wakeup finder census (yellow sprint census)
   'V212Census',    -- default off: wilderness-signal population census (yellow sprint census)
   'V180Census',    -- default off: combat-idle branch instrumentation (yellow sprint census)
   'V201Census',    -- default off: walk-in-formation restart census (stock compound base action)
   'V464StopDetach', -- V-464 default on: pinned wrapper on the game's HitStun.stop; before the census, which then wraps it
   'V464Census',    -- default off: HitStun generation census (yellow sprint census)
   'V522Fix',       -- default off (beta-five): Secondary building orders retired on demolition
   'V100Fix',       -- default off (beta-five): building undo history retired once the plan is permanent
   'V122Fix',       -- default on since 2026-09-11 (beta-five, G-895): per-player gameplay settings stored as values only
   'V122Cell',      -- default off: restored-settings snapshot for the V-122 save/load leg (after V122Fix: wraps the live setter)
   'V655Fix', 'V671Fix',   -- G-897 data fixes (default on since batch131 except v655) + V-592 after V593 (default on since batch134)
   'V606Fix',       -- default on since 2026-09-11 (batch142-144 fix/control green): bed-knockout guts subtraction for the Master Survivalist branch (v606_fix)
   'V563Fix',       -- default on since 2026-09-11 (batch143 fix/control green): missing-crop harvest recovery clears the stale harvestable plot (v563_fix)
   'V679Fix',       -- default off until its cells: released building material reservation re-signals costs_changed once after the shipped silent clear (v679_fix)
   'V546Fix',       -- default on (G-961 after the persistence fixture): DispatchQuest journal, second delivery refused, terminal latch (v546_fix)
   'V547Abandon',   -- default on: four dispatch quests without an abandon edge keep the quest; after V546Fix, whose _on_abandon wrapper it accepts as its inner body (v547_fix)
   'V801ShopWarm',  -- default on: shop item paths converted ahead of the first merchant restock (v801_fix)
   'V807EvolveGuard', -- default on: a destroyed ACE evolve component skips the recalculation its leftover growth-rate listener calls (v807_fix)
   'V687Fix',       -- default on since 2026-10-04 (G-1019 default-GO after the fix/control cells; kill switch v687_fix=false): ACE AttackRanged:_shoot wrapper, stock _create_projectile + ACE ProjectileComponent:start replicas, before impact only (v687_fix)
   'V613Fix',       -- default on since its fix/control cells (C720; kill switch v613_fix=false): wrapper on ACE ShepherdPastureComponent:_spawn_grass; after V250Pasture, whose _find_all_grass it certifies
   'V573Fix',       -- default on since its fix/control cells (kill switch v573_fix=false): LadderBuilder grow_ladder next-rung pick for a contiguous 1x1 column (v573_fix)
   'V567Fix',       -- default on since its fix/control cells (C720; kill switch v567_fix=false): RestockDirector _generate_next_errand replica with a dense survivor list; after V417Fix (binds its resolver) (v567_fix)
   'V534Fix',       -- default on since 2026-09-18 (C-720 rule 1 after the batch243/245/246 fix + control pairs; kill switch v534_fix=false): a friendly-again NPC cannot re-arm fear through a stale threat row; after V120's k3 owner (v534_fix)
   'V574Fix',       -- default off since V-826 (halved mining with workers set to mining only): local_from in both nearest-point operations of ACE get_block_to_mine (v574_fix=true enables)
   'V549Fix',       -- default on since 2026-09-27 (C-720 rule 1 after the cells_fix_20260927_123153 + cells_control_20260927_123603 pair, 8/8 each; kill switch v549_fix=false; G-936 blue, scheduling change accepted by Alviun): pinned searcher replica with the pause block moved out of the reachability branch (v549_fix)
   'V599Fix',       -- default on since 2026-09-27 (C-720 rule 1 after the G-984 corrections: cells_fix_20260927_164239 + cells_control_20260927_164700, 6/6 each; kill switch v599_fix=false; ACE form, R350 not loaded): after V130 (R130's ItemFinder seam) and ACE's FindBest mixin (v599_fix)
   'V643Fix',       -- default on since 2026-09-28 (C-720 rule 1 after the corrected fix/control pair, G-993; kill switch v643_fix=false; G-928 blue): bounded unique-identity feasibility veto after the shipped has_ingredients true (v643_fix)
   'V602Fix',       -- default on since 2026-09-18 (C-720 rule 1 after the batch239 fix + control pair; kill switch v602_fix=false): typed proxy pools for RunToLocation's exact/adjacent transient contracts (v602_fix)
   'V521Fix',       -- default on (G-957 GO for the default path): fixture rotations turn a fresh copy of the direction, the object shared with undo snapshots stays unchanged (v521_fix)
   'V515Fix',       -- default on (G-962 GO for the default path after the transaction fix): road split re-parents fixtures onto new fragments at their real world position (v515_fix)
   'V596Fix',       -- default on (G-961): crafting visuals queue their yields until after the output/ingredient/order commit (v596_fix)
   'V372Fix',       -- default on since 2026-09-12 (batch178b/178c fix/control green, batch182 fired-net receipt): one pinned wrapper on AttributesComponent:_get_default_value for the net thrower's absent dmg-received modifier (v372_fix)
   'V622Fix',       -- default on since 2026-09-11 (batch148 fix/control green): denied worker permit queries re-arm the stopped expire timer (v622_fix)
   'V973Fix',       -- default on since c366/c367 (kill switch v973_fix=false): earliest-deadline _start_expire_timer on stock WorkerPermitManager; after V622Fix, which pins that body (v973_fix)
   'V617Fix',       -- default on since its fix/control cells (C720; kill switch v617_fix=false): replica of ACE WaterSignalService:_on_tick revoking departed-water memberships; after V408Census (v617_fix)
   'V570Cert',      -- default on since its fix/control cells (C720; kill switch v570_fix=false): exact replicas of ACE's food/drink filter makers and four container start_thinking bodies (v570_fix)
   'V628Fix',       -- default on since 2026-09-11 (batch149-151 fix/control green): restored Firstbloom egg hunts re-bind their collection listener (v628_fix)
   'V630Legacy',    -- default on since its fix/control cells (C720; kill switch v630_legacy_fix=false; G-1027 legacy-only GO): dense sparse _sv.eggs before a real collection/reveal; after V628Fix (pins the live _resolve_interaction span) (v630_legacy_fix)
   'V584Fix',       -- default on since 2026-09-11 (batch151 fix/control green): chase continuation assigned before the next mover (v584_fix)
   'V453Fix',       -- default on since 2026-09-11 (batch153 fix/control green): primary-target think output bound to its start epoch (v453_fix)
   'V591Fix',       -- default on since 2026-09-11 (batch157 fix/control green, batch158 delivery): planter seed kept in hand through the planting effect (v591_fix)
   'V600Fix',       -- default on since 2026-09-12 (G-932 GO, range-only): ranged range check on the documented elevation formula (v600_fix)
   'V579Fix',       -- default on since 2026-09-11 (batch158/161 fix + batch159 control green): automatic resource-node harvest result (v579_fix)
   'V580Fix',       -- default on since 2026-09-11 (batch161 fix + batch159 control green; Alviun: partial harvest counts as complete): automatic renewable partial harvest booked complete (v580_fix)
   'V590Fix',       -- default on (C-720 rule 1 after the batch164/167 fix + control pairs): building material banked after the putdown effect (v590_fix)
   'V634Fix',       -- default on since 2026-09-28 (C-720 rule 1 after the fix + control pair; kill switch v634_fix=false; G-928 blue, Alviun: 20m): pinned Buff.activate wrapper for the exact Soulfire ward damage buff (v634_fix)
   'V511Fix',       -- second entry on purpose (the first, in Group 4, waits while V-634 is still to come): V-511 wraps Buff.activate over V-634's pinned wrapper and installs both of its slots here (v511_fix)
   'V533Fix',       -- default on since 0.96 (kill switch v533_fix=false): after V160/V172, finite-task availability waiter on the composed _start_stop_thinking
   'V518Fix',       -- default on since 2026-10-02 (C-720 rule 1 after the fix + control load pair; kill switch v518_fix=false): ACE Bulletin/Donation expiry listener rebind + terminal journal; ACE-only, not in the vanilla list (v518_fix)
   'V420Fix',   -- default off (G-806: construction + cells only)
   'V449Fix',   -- default off (G-807: construction + cell only; ACE ghost/town bodies)
   'V731Fix',   -- default on since 2026-10-13 (C-720 rule 1 after the fix + control cells; kill switch v731_fix=false; G-1147 GO): Bulletin target listener generation; after V612Fix (set_data reaches the seam through self)
   'V741Fix',   -- default on since 2026-10-13 (C-720 rule 1 after the fix + control cells; kill switch v741_fix=false; G-1147 GO): pasture tag growth listener retirement
   'V712Drain', -- default on since 2026-10-22 (C-720 rule 1 after the fix + control cells; kill switch v712_fix=false): a destroyed sensor AI injector revokes its injected AI (stock class)
})
_extend(INSTALL_ACE, { 'V688Fix' })
_extend(INSTALL_ACE, { 'V689Fix' })      -- stock RunDeathEffect.run; reached off-world only through ACE's kill path, so installed with ACE
_extend(INSTALL_ACE, { 'V355ShopUri' })   -- V-355 default on since G-1013 (policy C; kill switch v355_fix=false): ACE stock_shop + matcher replica, ACE-only
_extend(INSTALL_ACE, { 'V648Fix' })       -- after V355ShopUri: wraps V355._canon for the 16 broken ACE shop aliases
_extend(INSTALL_ACE, { 'V1132Fix' })      -- V-1132 default on (kill switch v1132_fix=false): outermost on Shop.stock_shop over V-355's wrapper; candidate replica of ACE's stock_shop
_extend(INSTALL_ACE, { 'V1201Fix' })      -- V-1201/V-1202/V-1203/V-1190/V-1200 default on (five kill switches): pinned ACE seams on the weather service and state, TrickedScript, the herbalist planter, the heal action and CombatService._on_target_killed (no other AOC patch holds these)
_extend(INSTALL_ACE, { 'V647Fix' })       -- ACE create-camp rule without item/type (Encounter.check_requirement_met)
_extend(INSTALL_ACE, { 'V353EvalCensus' })   -- read-only; after V383Marketstall/LuaOptimizations/V290 (all installed above)
_extend(INSTALL_ACE, { 'V564Fix' })   -- V-564 default on since its fix/control cells (C720; kill switch v564_fix=false; G-1023 GO): binds R275's near-cap hook (after V275Errand) or a pinned ACE replica; observes PutAnother after F52 (v564_fix)
_extend(INSTALL_ACE, { 'V595Fix' })   -- V-595 default on since its fix/control cells (C720; kill switch v595_fix=false): pinned replica of ACE drop_crafting_ingredients run, cap boundary '>=' only (v595_fix)
_extend(INSTALL_ACE, { 'V698Fix' })   -- V-698 rest on the composed TaskAction._start_stop_thinking (after V-160/V-172/V-533; V-450 active) and the four leaf starts; before the census
_extend(INSTALL_ACE, { 'V698Census' })   -- V-698 read-only census, default off (v698_census): last, outside V-160/V-172/V-533 and the ACE Town requests
_extend(INSTALL_ACE, { 'V551Census' })   -- V-551 read-only census, default off (v551_census): after V128Slots
_extend(INSTALL_ACE, { 'V512Census' })   -- V-512 read-only census, default off (v512_census)
_extend(INSTALL_ACE, { 'V697Census' })   -- V-697 read-only census, default off (v697_census)
_extend(INSTALL_ACE, { 'V178Census' })   -- V-178 read-only census, default off (v178_census): after MassCensus
_extend(INSTALL_ACE, { 'V516Fix' })   -- V-516 default on since its fix/control cells (C720; kill switch v516_fix=false): after V366Roofmask/V365Fix; refuses the slot while the V-366 census owns it (v516_fix)
_extend(INSTALL_ACE, { 'V358Census' })   -- V-358 read-only census, default off (v358_shadow): after VGronCensus/MassCensus, which keep the seam when on
_extend(INSTALL_ACE, { 'V642Census', 'V645Census', 'V604Census', 'V153Census' })   -- CPU census batch I, default off; V153 accepts MassCensus's counter
_extend(INSTALL_ACE, { 'V699Census' })   -- V-699 read-only census, default off (v699_census): after V617Fix/V618Fix; pins the live _on_tick (ACE body or the V-617 replica), touches no slot
_extend(INSTALL_ACE, { 'V699Fix' })   -- V-699 default on since 0.95.0 (kill switch v699_fix=false): attaches V-617's replica hook; refuses while V408Census is requested
_extend(INSTALL_ACE, { 'V539Census' })   -- V-539 read-only census, default off (v539_census): per-instance observers wrap V-094's adapter; no class or global slot changes
_extend(INSTALL_ACE, { 'V098LazyMatmap' })   -- V-098 default off (v098_lazy_matmap): the catalog is built at stonehearth's radiant:init, before this install
_extend(INSTALL_ACE, { 'V644Census' })   -- V-644 read-only census, default off (v644_census): after V517Fix, whose install pins FindHealingItem._check_healing_item/_check_ready to ACE
_extend(INSTALL_ACE, { 'V477Census', 'V209Census' })   -- read-only censuses, default off, ACE-only: V-477 refuses with mass_census, V-209 with v067_census
-- Offline-green candidates integrated default off for their fix/control cells (Alviun 2026-10-05); no default flip
-- before Codex review. V536Fix after V130 (S10a/S10b in front); V424Fix after V130 k6a, V570 (V-145), V413Ledger,
-- MassCensus and V424Census; V353Fix after V290 and LuaOptimizations; V408Fix after V168Gate (its set_region wrapper is
-- an accepted pin) and V408Census (refuses while that census is requested), touching no V617Fix/V618Fix/V699Census slot;
-- V693Fix over V340's z20 position callback; V691Fix after V239Trackers (its add is one of the certified pairs).
_extend(INSTALL_ACE, { 'V536Fix', 'V424Fix', 'V353Fix', 'V408Fix', 'V693Fix', 'V691Fix' })
_extend(INSTALL_ACE, { 'V071OwnerFix', 'V071OwnerCensus' })   -- after V691Fix: its activate wrapper is outermost (pass-through), V-691's resolved-callback check untouched
_extend(INSTALL_ACE, { 'V717Clock' })   -- V-717 stock calendar call handler (ACE leaves get_clock_object alone); default off
_extend(INSTALL_ACE, { 'V443Fix' })   -- V-443 default on since its fix/control cells (C720; kill switch v443_fix=false): after V424Fix (wraps its live _wakeup) and V120Defaults (accepted getter owner)
_extend(INSTALL_ACE, { 'V700Census' })   -- V-700 read-only census, default off (v700_census): refuses v642_census (same effect-start path); after V584Fix, whose slot it does not touch
_extend(INSTALL_ACE, { 'V692Fix' })   -- V-692 candidate, default off: the live EffectManager get_resolved_action; disjoint from the V640/V642/V700 slots
_extend(INSTALL_ACE, { 'V638Fix' })   -- V-638: binds the live EffectManager class from the first natural get_effect_mgr call
_extend(INSTALL_ACE, { 'V1335Craft' })   -- before GoldCensus and V1085Gold: V-1086's wrapper (and the census, when on) wraps V-1339's replica of ACE's _update_score_for_item; pinned bodies, MPGate first
_extend(INSTALL_ACE, { 'GoldCensus' })   -- after ACE has copied its Inventory functions into the class
_extend(INSTALL_ACE, { 'V1343Steam' })   -- after V408Fix (V-1343 accepts V-408's writer wrapper); MPGate first
_extend(INSTALL_ACE, { 'V1326Recurring' })   -- pinned replicas on stock/ACE bodies; V-1096 needs V565Fix live at call time; MPGate first
_extend(INSTALL_ACE, { 'V1313PetOwner' })   -- V-1313 on ACE's pet call handler class; MPGate first
_extend(INSTALL_ACE, { 'V1348Trade' })   -- V-1349: with ACE 0.9.6.23's own sell_next_items it is not needed and says so; MPGate first
_extend(INSTALL_ACE, { 'V1097World' })   -- V-1097 on stock SandstormWeather/TitanstormWave (ACE leaves both; V-609's damage wrapper is another slot), V-1056 on stock CalendarService (ACE's mixin leaves both methods), V-1325 on stock HydrologyService._evaporate_from_water_bodies and ACE's _create_water_body_internal (V-1222's later evaporate wrapper accepted at run time); MPGate first
_extend(INSTALL_ACE, { 'V1284Merch' })   -- V-1284/V-1285/V-1286 on ACE's craft order list (request_order_of) and player mercantile controller (_get_merchants_to_spawn replica, post_activate); body-hash pins, V-130's conditions_fulfilled memo accepted; MPGate first
_extend(INSTALL_ACE, { 'V1282Stab' })   -- the pinned replica of the game's JoinCombat._update_think_output, or the guard over ACE 0.9.6.22c's body (no other AOC module holds the slot); MPGate first
_extend(INSTALL_ACE, { 'V1334Merchant' })   -- V-1334 on ACE's pinned Work:_get_close_citizen (no other AOC owner); MPGate.latched_for first
_extend(INSTALL_ACE, { 'V1333AI' })   -- V-1333/V-1336/V-1337/V-1340 on pinned stock bodies (no ACE or AOC owner); V-1337's class method is read by AIComponent:start (stock or V943Spin) when each AI starts; MPGate first
_extend(INSTALL_ACE, { 'V1331World' })   -- V-1331 on stock TeleportationComponent.update_enabled (destroy pinned, ACE leaves both alone); V-1332 on stock HydrologyService._process_water_queue with 13 path bodies pinned (ACE's fill_links accepted); MPGate first
_extend(INSTALL_ACE, { 'V1085Gold' })   -- V-1085/V-1086 after the census (it then counts the sums that ran) and after ACE's Inventory functions; MPGate first
_extend(INSTALL_ACE, { 'V1192Gold' })   -- after V1085Gold: wraps the installed gold count (the game's or V-1085's kept total), ACE's _subtract_gold_from and radiant.entities.add_child; MPGate first
_extend(INSTALL_ACE, { 'V1023Quests' })   -- pinned replicas on ACE's quest, magic cure, shuffle and heal bodies and the stock delivery recalculation; after V1201Fix (V-1190's _heal is an accepted dependency of V-1083) and before CR346QCensus (its pass-through on _on_recalculate_requirements then wraps this one); MPGate first
_extend(INSTALL_ACE, { 'V535Fix' })   -- V-535 candidate, default off: FilteredTrace.__init (objects built earlier keep stock); the client half installs from aoc_client
_extend(INSTALL_ACE, { 'V605Fix' })
_extend(INSTALL_ACE, { 'V288Fix' })   -- V-288 default on (kill switch v288_fix=false; Alviun 2026-10-20): wraps the live Inventory._create_restock_directors (ACE's factory); before any inventory activates
_extend(INSTALL_ACE, { 'V702Census' })   -- V-702 read-only census, default off (v702_census): set_now pass-through only (G-1039: no global xpcall swap); refuses with res_probe   -- candidates, default off: V-605 before any AI runs (empty original ledgers); V-660 on HerbalistPlanter.activate (V110 owns other planter slots)
_extend(INSTALL_ACE, { 'V702Fix' })   -- V-702 dispatch frames, default on (v702_fix): pinned set_now replica; import-time captures bound by probe; MP and foreign xpcall run stock
_extend(INSTALL_ACE, { 'V762Fix' })   -- V-762 default on since its fix/control cells (G-1170; kill switch v762_fix=false): stock WaitEncounter continue/_timer_callback (ACE leaves wait_encounter alone)
_extend(INSTALL_ACE, { 'V784Backoff' })   -- V-784 retry policy, default on (kill switch v784_fix=false): stock FindPathToReachableEntity start_thinking, live FindPathToEntity._start_pathfinder and AStarSearch terminals
_extend(INSTALL_ACE, { 'V821Backoff' })   -- V-821 (kill switch v821_fix=false): stock FindPathToEntity.start_thinking (owner pinned :24); V-784's FPRE replica reads its flag at run time
_extend(INSTALL_ACE, { 'V824BpThink' })   -- V-824 (kill switch v824_fix=false): ACE PickupItemIntoBackpack.start_thinking (owner pinned :20-25, is_restocking form)
_extend(INSTALL_ACE, { 'V234Probe' })   -- harness only, no row when off: wraps job info / commands / subject matter load hooks
_extend(INSTALL_ACE, { 'V789CrafterAlias' })   -- ACE crafter info; uses V-785's certified resolver
_extend(INSTALL_ACE, { 'V961Fix' })   -- V-961 wraps CrafterInfoController._format_recipe; after V-789, which pins that body at its install
_extend(INSTALL_ACE, { 'V788RecipeProduct' })   -- ACE job info recipe init; uses V-785's resolver and loaded-path set
_extend(INSTALL_ACE, { 'V778Trace' })   -- ACE restock director; observation only under v778_trace
_extend(INSTALL_ACE, { 'V797Census' })  -- ACE's AIComponent.set_status_text_key; observation only under v797_census
_extend(INSTALL_ACE, { 'V049Fix' })     -- V-049 default on (kill switch v049_fix=false): stock TimerController fire/bind; after V760Fix, which admits only the stock fire body
_extend(INSTALL_ACE, { 'V318Census' })  -- read-only scan of Build2 chunks and V-784's path memo under v318_census
_extend(INSTALL_ACE, { 'V732Fix' })     -- V-732 default on (kill switch v732_fix=false): ACE FishTrapComponent set_water_entity + __user_destroy; V409Fix keeps _update_water_region
_extend(INSTALL_ACE, { 'V755Unveil', 'V756LeaseTicket' })   -- V-755 / V-756 default on (kill switches v755_fix / v756_fix = false): stock BuildingCompletionJob, stock Lease/LeaseHolder (ACE release mixin pinned)
_extend(INSTALL_ACE, { 'V965Fix' })   -- V-965 pass-through on ACE's pinned take_errand_to_consider; before AStarCensus/V840Census, which wrap it when on
_extend(INSTALL_ACE, { 'AStarCensus' })   -- read-only, default off (astar_census): stock AStarSearch
_extend(INSTALL_ACE, { 'HarnessPeaceful' })   -- harness only (harness_peaceful, refused without drive_rpc)
_extend(INSTALL_ACE, { 'V784Admit' })   -- V-784 default on since 0.88.0 (A/B/B/A pairs + correctness cells; kill switch v784_admit=false): wraps the live RestockDirector._are_reachable (V-206) and AStarSearch terminals (V-187); after both
_extend(INSTALL_ACE, { 'V831Hold' })    -- V-831 (kill switch v831_fix=false): live RestockDirector give_up_on_errand / mark_errand_failed (stock) and _eval_item_for_restocking (V-206's wrapper); reads V-784's memo
_extend(INSTALL_ACE, { 'V834Census' })  -- V-834 read-only census, default off (v834_census): takes V-784's memo hook, no class slot
_extend(INSTALL_ACE, { 'V837Census' })  -- V-837 read-only census, default off (v837_census): samples citizens, no class slot
_extend(INSTALL_ACE, { 'V838Fix' })     -- V-838 default on (kill switch v838_fix=false): stock LooperAction.get_break_timeout, loop "empty backpack" only
_extend(INSTALL_ACE, { 'V839Fix' })     -- V-839 default on (kill switch v839_fix=false): stock DropCarryingWhenIdle.start_thinking (ACE mixes in run only)
_extend(INSTALL_ACE, { 'V840Census' })  -- V-840 read-only census, default off (v840_census): pass-through RestockDirector counts, installed after every restock wrapper
_extend(INSTALL_ACE, { 'V837Fix' })     -- V-837 default on (kill switch v837_fix=false): instance instantiate_action on ACE's eat and goto_sleep factories
_extend(INSTALL_ACE, { 'V952Fix' })     -- V-952 after V837Fix: hooks V-837's planner (own_errand) and wraps its on_start
_extend(INSTALL_ACE, { 'V1420SleepAlarms' })   -- V-1420 on ACE's pinned GoToSleep start/stop_thinking and the calendar's pinned alarm bodies; after V837Fix, which checks start_thinking; MPGate first
_extend(INSTALL_ACE, { 'V1490VineSeason' })   -- V-1490 on ACE's pinned VineComponent post_activate/_update_season/_update_models; after it, MPGate inside
_extend(INSTALL_ACE, { 'V1498TradeRequests' })   -- V-1498 on the stock Trade remove_requests/accept (ACE leaves them); MPGate first
_extend(INSTALL_ACE, { 'V1496ClosedTrade' })   -- V-1496 on the stock Trade destroy/release_all_items; MPGate first
_extend(INSTALL_ACE, { 'V1516SkipFixture' })   -- V-1516 on the stock NewFixtureNode _create_listener and PlaceItemCallHandler destroy_item (ACE leaves both); MPGate first
_extend(INSTALL_ACE, { 'V958Fix' })      -- V-958 (v958_fix=false): wrapper on the live SleepinessObserver.finish_sleeping (ACE's body); before the censuses, which wrap it too
_extend(INSTALL_ACE, { 'V952Census' })   -- V-952 read-only sleep census, default off: ACE GoToSleep._rethink, the bed action's run, finish_sleeping
_extend(INSTALL_ACE, { 'V621Fix', 'V611Fix' })   -- V-621 ClientStateService add/remove, V-611 storm pickers: stock bodies, pinned
_extend(INSTALL_ACE, { 'V608Fix', 'V581Fix' })   -- V-581 radiant.util.shuffle_list (pinned :51-57), explicit-rng route only; V-608 ACE UseEquippedConsumable.run replica (pinned :124-136) + load sweep; V-569 ACE pet storage-pull start (pinned :28-34)
_extend(INSTALL_ACE, { 'V904Egress' })  -- V-904 default on (kill switch v904_fix=false): no class slot; R-755's support interval asks it before each removal pass
_extend(INSTALL_ACE, { 'V934Fix' })  -- V-934 after R-755 and V-904 (wraps R-755's start; kill switch v934_fix=false)
_extend(INSTALL_ACE, { 'V936Fix', 'V938Fix', 'V180Ledge', 'V502Fix', 'V942Fix', 'V943Spin', 'V180Patrol' })  -- V-936 ACE's place_carrying_on_structure_adjacent run (kill switch v936_fix=false); V-938 stock ComputePlanJob (kill switch v938_fix=false)
_extend(INSTALL_ACE, { 'V146Fix' })     -- V-146 default on (kill switch v146_fix=false): instance instantiate_action on stock's sleep_on_ground factory (V-837 owns goto_sleep)
_extend(INSTALL_ACE, { 'V907Fix' })     -- V-907 default on (kill switch v907_fix=false): stock ChunkPermits can_acquire_permit / acquire (ACE does not touch them)
_extend(INSTALL_ACE, { 'V906Fix' })     -- V-906 default on (kill switch v906_fix=false): no class slot; a calendar watch and stock's ladder request
_extend(INSTALL_ACE, { 'V910Fix' })     -- V-910 default OFF (parked; v910_fix=true): wraps the live collect_building_material start_thinking (ACE-only action)
_extend(INSTALL_ACE, { 'V914Fix' })     -- V-914 default OFF (parked; v914_fix=true): stock Chunk:_update_max_workers (ACE does not touch it)
_extend(INSTALL_ACE, { 'V911Fix' })     -- V-911 default on (kill switch v911_fix=false): stock BlueprintsToBuildingPiecesJob.structures_to_building_pieces (ACE does not touch it)
_extend(INSTALL_ACE, { 'V916Fix' })     -- V-916 default on (kill switch v916_fix=false): stock Chunk:_update_adjacent_region (ACE does not touch it)
_extend(INSTALL_ACE, { 'V918Fix' })     -- V-918 default on (kill switch v918_fix=false): ACE's FabricateChunkAdjacent:build_adjacent_to_current_block mixin
_extend(INSTALL_ACE, { 'V843Fix' })     -- V-843 default on (kill switch v843_fix=false): stock AggroObserver._on_added_to_sensor (ACE wraps _is_killable only)
_extend(INSTALL_ACE, { 'V844Fix' })     -- V-844 default on (kill switch v844_fix=false): stock EntityFormsComponent._on_parent_changed and ACE's _place_item
_extend(INSTALL_ACE, { 'V845Fix' })     -- V-845 default on (kill switch v845_fix=false): V-168's query seam, after V168Gate
_extend(INSTALL_ACE, { 'V846Fix' })     -- V-846 default on (kill switch v846_fix=false): stock Idle.run, before V846Census wraps it
_extend(INSTALL_ACE, { 'V848Fix' })     -- V-848 default on (kill switch v848_fix=false): ACE RestockDirector requeue/get_last_success_time/destroy, ACE storage remove_item
_extend(INSTALL_ACE, { 'V968Fix' })     -- V-968 default on (kill switch v968_fix=false): replica of ACE's pinned storage reserve_space; needs V-848 installed (calls its _space_freed)
_extend(INSTALL_ACE, { 'V852Fix' })     -- V-852 default on (kill switch v852_fix=false): pass-through on the live ExecuteRestockErrand take/start/stop_thinking, after R275/V564; observes V-784's path memo records
_extend(INSTALL_ACE, { 'V870Fix' })     -- V-870 (kill switch v870_fix=false): no class slot; V-784's far_hold and R-831's area_hold hooks and the path memo observers, after V784Backoff and V831Hold
_extend(INSTALL_ACE, { 'V665Fix' })     -- V-665 default on (kill switch v665_fix=false): outer pass-through on ACE's game_master_lib.create_citizens
_extend(INSTALL_ACE, { 'V842Fix' })     -- V-842 default on (kill switch v842_fix=false): pass-through on ACE EggHunt._create_egg (pinned), after V630Legacy
_extend(INSTALL_ACE, { 'V1160Fix' })    -- V-1160 default on (kill switch v1160_fix=false): outermost pass-through on ACE EggHunt._create_egg, after V842Fix (whose pin reads ACE's own body)
_extend(INSTALL_ACE, { 'V554Fix' })     -- V-554 default on (kill switch v554_fix=false): OpinionatedTrait._get_extreme_sentiment adapter (pinned)
_extend(INSTALL_ACE, { 'V560Fix' })     -- V-560 default on (kill switch v560_fix=false): pass-through on RaycastLib.get_visible_items_in_radius (pinned)
_extend(INSTALL_ACE, { 'V548Fix' })     -- V-548 default on (kill switch v548_fix=false): pass-through on TieredChest:create_piece (pinned)
_extend(INSTALL_ACE, { 'V637Fix' })     -- V-637 default on (kill switch v637_fix=false): pass-through on Buff:_create_effect (pinned)
_extend(INSTALL_ACE, { 'V1618EffectTimer' })   -- V-1618 default on: a wrapper on the live EffectManager._add_effect (V-642's live class), before V642Anim and V527Delay so their one-shot discovery wrappers stay outermost and come off; V-1119 and V-1120 wrap on top later (V-1120 accepts an AOC wrapper)
_extend(INSTALL_ACE, { 'V664Fix' })     -- V-664 default on (kill switch v664_fix=false): pass-throughs on CustomizationComponent _add_styles_from_package/_add_style (pinned)
_extend(INSTALL_ACE, { 'V582Fix' })     -- V-582 default on (kill switch v582_fix=false): pass-through on ScenarioIndex:_sort_scenarios (pinned)
_extend(INSTALL_ACE, { 'V603Fix' })     -- V-603 default on (kill switch v603_fix=false): ChooseItemInStockpileAction.start_thinking replica (pinned)
_extend(INSTALL_ACE, { 'V737Fix' })     -- V-737 default on (kill switch v737_fix=false): ACE FabricateChunk.start_thinking replica (pinned); calls the live _start_item_finder (R-451)
_extend(INSTALL_ACE, { 'V498Fix' })     -- V-498 default on (kill switch v498_fix=false): Inventory:_remove_alternate_forms replica (pinned)
_extend(INSTALL_ACE, { 'V878Fix' })     -- V-878 default on (kill switch v878_fix=false): GetNearbyItems start_thinking/_exhausted_ground_item_finder replicas + _cleanup pass-through (pinned), after ACE's _consider_storage mixin
_extend(INSTALL_ACE, { 'V067Fix' })     -- V-067 default on (kill switch v067_fix=false): ACE PlayerConnections:_find_best_potential_connectors replica with a call-local pair memo (pinned)
_extend(INSTALL_ACE, { 'V879Fix' })     -- V-879 default on (kill switch v879_fix=false): ItemSearch:_start_item_finder replica (pinned with _call_found_cbs/_call_found_cb)
_extend(INSTALL_ACE, { 'V883Fix' })     -- V-883 default on (kill switch v883_fix=false): empty stop slots of EatCarrying and ACE DrinkCarrying cleared (pinned), restored on MP latch
_extend(INSTALL_ACE, { 'V894Fix' })     -- V-894 default on (kill switch v894_fix=false): CraftOrder._has_multiple_qualities_material_ingredient replica, original registered for V-098
_extend(INSTALL_ACE, { 'V597Fix' })     -- V-597 default on (kill switch v597_fix=false): cached gong script's transform replica, last-request listener
_extend(INSTALL_ACE, { 'V902Fix' })     -- V-902 default on (kill switch v902_fix=false): after V565Fix (its census counts the live _recalculate)
_extend(INSTALL_ACE, { 'V972Fix' })     -- V-972 default on (kill switch v972_fix=false): pinned stock set_attribute (after V372Fix pins it) and V-565's replica skip flag; before V954Census wraps set_attribute
_extend(INSTALL_ACE, { 'V873Fix' })     -- V-873 default on (kill switch v873_fix=false): stock AppealComponent._sample_environment at its pinned span, before V846Census wraps it
_extend(INSTALL_ACE, { 'JobStatusCensus' })   -- read-only census, default off (jobstatus_census): realtime samplers only, no class slot
_extend(INSTALL_ACE, { 'V847Census' })  -- V-847 read-only census, default off (v847_census): TimeTracker.set_timer on the live class
_extend(INSTALL_ACE, { 'V864Census' })  -- V-864 read-only census, default off (v864_census): ACE FishTrapComponent water methods, pass-through
_extend(INSTALL_ACE, { 'V846Census' })  -- V-845/846/848/849 read-only censuses, default off: outermost on Idle/IdleBreathe run, RestockDirector generation, appeal sample, _is_swimming
_extend(INSTALL_ACE, { 'V838Census' })  -- V-838 read-only census, default off (v838_census): outermost pass-through on RestockDirector.finish_errand and DropBackpackContentsOnGround.run
_extend(INSTALL_ACE, { 'V854Census' })  -- V-854 read-only census, default off (v854_census): outermost pass-through on TaskAction._start_stop_thinking, after V-160/V-172
_extend(INSTALL_ACE, { 'V950CampaignMap' })   -- V-950 stock CampaignCategoryManager.activate (ACE leaves it alone); before any manager activates
_extend(INSTALL_ACE, { 'V951Census' })   -- V-951 read-only census, default off: outermost pass-through on EatItem.run
_extend(INSTALL_ACE, { 'V954Fix' })   -- V-954 replica of ACE's pinned Buff._update_duration_stat without its mark; before the census
_extend(INSTALL_ACE, { 'V609Fix' })   -- V-609 on the pinned stock TitanstormWave._apply_wavicle_damage (ACE leaves the class; V500's z37 owns destroy)
_extend(INSTALL_ACE, { 'V970Fix' })   -- V-970 instance instantiate_action on ACE's tend_herbalist_planter factory (no other AOC patch on it)
_extend(INSTALL_ACE, { 'V661Fix' })   -- V-661 replica of the pinned stock CommandsComponent.restore; default on (kill switch v661_fix=false)
_extend(INSTALL_ACE, { 'V954Census' })   -- V-954 read-only census, default off: Buff methods that mark (ACE ace_buff + stock buff), AppealComponent _update_effective_appeal / _sample_environment
_extend(INSTALL_ACE, { 'CR346Census' })   -- CR-346 read-only census, default off: outermost pass-throughs (after V565Fix) on the live _recalculate, parse_time and two harvest start_thinking
_extend(INSTALL_ACE, { 'GameloopProbe' })   -- read-only game loop timing probe, default off
_extend(INSTALL_ACE, { 'CR346BCensus' })   -- CR-346 read-only census, default off: outermost pass-through on Build2 _add_dependency after V18XBuild2's R-185 guard
_extend(INSTALL_ACE, { 'CR346VCensus' })   -- CR-346 read-only census, default off: outermost pass-through on ACE's get_reserved_region_for_block
_extend(INSTALL_ACE, { 'CR346KCensus' })   -- CR-346 read-only census, default off: pass-throughs on TaskTracker request/cancel, ClearItem and find_path start_thinking, the clear filter
_extend(INSTALL_ACE, { 'CR346QCensus' })   -- CR-346 read-only census, default off: pass-throughs on DeliveryQuest._on_recalculate_requirements and Bulletin.set_data
_extend(INSTALL_ACE, { 'Perf1201Census' })   -- read-only census, default off: outermost pass-throughs on CraftOrder.conditions_fulfilled, radiant.entities.output_items, the farm humidity update and WaitForTownInventorySpace
_extend(INSTALL_ACE, { 'V949Seasonal' })   -- V-949 after V647Fix (wraps its live Encounter.check_requirement_met); stock GameMaster/CampaignCategoryManager
_extend(INSTALL_ACE, { 'V1585Frost' })   -- V-1585 after V647Fix and V949Seasonal (wraps their live Encounter.check_requirement_met); data guard on ACE's Frostfeast JSON; MPGate first
_extend(INSTALL_ACE, { 'V945Census' })
_extend(INSTALL_ACE, { 'V945Fix', 'V646Fix' })
_extend(INSTALL_ACE, { 'V908Census', 'V908Fix' })   -- V-908 fix after its census (refuses while it is on); both after V590 and V679. V-908 read-only census, default off: after V590Fix (pins try_bank_resource at install) and V679 (wraps _on_plan_complete)   -- V-945 after V945Census (refuses while it is on); V-646 ACE's light_on (refuses while v645_census is on)  -- V-945/V-714 read-only census, default off (v945_census): outermost pass-throughs on HappinessComponent _update/_prune_thought_summary/_add_to_thought_summary, after v090's e5
_extend(INSTALL_ACE, { 'V722Fix' })   -- V-722 outermost pass-through on RestockDirector finish_errand/_on_errand_failed: after every other restock wrapper
_extend(INSTALL_ACE, { 'V858Figures' })  -- V-858 figure registry (v858_fix): a post_create listener only, no class slot
_extend(INSTALL_ACE, { 'V868Fix' })  -- V-868 default on (kill switch v868_fix=false): stock ChaseEntity direct-path methods (V-584 owns run/destroy only)
_extend(INSTALL_ACE, { 'V1094ConsumableCheck' })  -- V-1094 default on (kill switch v1094_fix=false): pinned copy of ACE's UseConsumableOnCondition._consider_using
_extend(INSTALL_ACE, { 'V1236FollowPoints' })  -- V-1236 default on (kill switch v1236_fix=false): pinned copy of ACE's FollowPathAction.run; before V869Fix, which wraps it
_extend(INSTALL_ACE, { 'V869Fix' })  -- V-869 default on (kill switch v869_fix=false): outer pass-through on ChaseEntity.run, after V584Fix (whose run reads the callback from its arguments)
_extend(INSTALL_ACE, { 'V861Fix' })  -- V-861 default on (kill switch v861_fix=false): stock till/plant _move_to_next_available_till_location (ACE patches only plant's _plant_at_current_location)
_extend(INSTALL_ACE, { 'V1053Fix', 'V1052Fix' })  -- after V-861 (V-1052 wraps its harvest next-crop slot): stock HarvestCropAdjacent _can_carry_more and _move_to_next_available_crop; kill switches v1053_fix=false, v1052_fix=false
_extend(INSTALL_ACE, { 'V1054Fix' })  -- V-1054 (kill switch v1054_fix=false): wrapper on stock BaitTrapComponent:arm (ACE adds only get_trapping_grounds)
_extend(INSTALL_ACE, { 'V1057Fix', 'V1058Fix' })  -- V-1057 (v1057_fix=false): stock PanicWatcher._set_panicking and StopPanicking.run; V-1058 (v1058_fix=false): ACE StorageComponent.drop_all
_extend(INSTALL_ACE, { 'V1104Fix' })  -- V-1104 (v1104_fix=false): wrapper on RestockDirector._is_errand_valid (ACE :940-960); no other owner of that slot
_extend(INSTALL_ACE, { 'V776Fix' })  -- V-776 default on (kill switch v776_fix=false): post_create, radiant:save and game_loaded listeners, a 10 s and a 1 s poll, no class slot
_extend(INSTALL_ACE, { 'V1112Fix' })  -- V-1112 default on (kill switch v1112_fix=false): post_create, radiant:save and game_loaded listeners and a 1 s poll, no class slot; ACE's algae only, so not in the vanilla list
_extend(INSTALL_ACE, { 'V862Fix' })  -- V-862 quiet_flies (v862_fix): post_create and radiant:save listeners, no class slot; ACE-only (the quiet effect uses ACE's fly particles)
_extend(INSTALL_ACE, { 'V928Fix' })  -- V-928 default on (kill switch v928_fix=false): pinned replica of stock CombatService._choose_combat_action (ACE only calls it)
_extend(INSTALL_ACE, { 'V923Fix' })  -- V-923 default on (kill switch v923_fix=false): outer pass-through on stock ConversationService.can_talk_to_entity (QuickWins owns _is_in_range only)
_extend(INSTALL_ACE, { 'V969Fix', 'V971Fix' })  -- default off: V-969 on stock DefendMelee's timer callback (ACE replaces only run); V-971 on stock InitiateConversation
_extend(INSTALL_ACE, { 'V975Fix' })  -- default off: wraps the patient-search rating_fn of ACE's heal_entity and heal_entity_with_magic
_extend(INSTALL_ACE, { 'V976Fix' })  -- default on (kill switches): V-1012 on ACE's RunRestEffect mixin (_on_status_changed); V-977 on ACE's special-attention waiter (start_thinking, destroy; V942Fix owns _on_buff_added)
_extend(INSTALL_ACE, { 'V909Fix' })  -- default off: V-909 instance instantiate_action on ACE's build_item_type_on_structure factory (V-450/V-698/V-933 wrap the class's _try_next_entry/start_thinking, not the factory)
_extend(INSTALL_ACE, { 'V922Fix' })  -- V-922 default on (kill switch v922_fix=false): pinned replica of ACE EventMeteorShowerWeather._spawn_meteorite; ACE-only
_extend(INSTALL_ACE, { 'V926Fix' })  -- V-926 default on (kill switch v926_fix=false): pinned replica of stock PopulationFaction._update_threat_level (ACE leaves it; V-221 owns _monitor_citizen only)
_extend(INSTALL_ACE, { 'V929Fix' })  -- V-929 default on (kill switch v929_fix=false): pinned replica of stock ChunkPermits.release (V-907 owns can_acquire_permit / acquire)
_extend(INSTALL_ACE, { 'V921Fix' })  -- V-921 default on (kill switch v921_fix=false): after V451Fix, whose found_cb calls it; pass-through on stock ReduceScaffoldingNode start/restore
_extend(INSTALL_ACE, { 'V930Census' })  -- V-930 census, default off (v930_census): pass-through on ACE's CollectIngredient
_extend(INSTALL_ACE, { 'V933Fix' })  -- V-933 default on (kill switch v933_fix=false): after V451Fix (sets its failsafe_ms) and on ACE's BuildItemTypeOnStructure._try_next_entry
_extend(INSTALL_ACE, { 'V1116Fix' })  -- V-1116 default on (kill switch v1116_fix=false): post_create and game_loaded listeners and a 1 s poll, no class slot; after V1112Fix, whose camera it reads; ACE's fish only, so not in the vanilla list
_extend(INSTALL_ACE, { 'V1140Fix' })  -- V-1140 default on (kill switch v1140_fix=false): post_create and game_loaded listeners and a 1 s poll, no class slot; after V1112
_extend(INSTALL_ACE, { 'V856HerdRest' })  -- V-856 default on (kill switch v856_fix=false): no class slot; a 1 s poll over the human players' pasture animals with V-1112's camera, a rest action below every other pasture-animal action; MPGate first; after V1112Fix, whose camera it reads
_extend(INSTALL_ACE, { 'V1610FarRest' })  -- V-1610 after V-856: sets V-856's in-view rule only when the player's option is on
_extend(INSTALL_ACE, { 'V1594CrafterCount' })  -- V-1594 default on (kill switch v1594_fix=false): a wrapper on ACE's live CraftOrder.activate (no other AOC fix there) and a radiant:game_loaded check; MPGate first
_extend(INSTALL_ACE, { 'V1309LampParts' })  -- V-1309 (kill switch v1309_fix=false; the option perf_lamp_particles default on): post_create, radiant:save and game_loaded listeners and a 1 s poll; MP included (the host's option)
_extend(INSTALL_ACE, { 'V1303FarLamps' })  -- V-1303 (kill switch v1303_fix=false; the option perf_far_lamps default off): post_create, radiant:save and game_loaded listeners and a 1 s poll, SP only
_extend(INSTALL_ACE, { 'V1307ScriptCtl' })  -- V-1307 (kill switch v1307_fix=false): radiant.mods.load_script and radiant.create_controller on the stock functions only, MP delegates
_extend(INSTALL_ACE, { 'V1119Fix' })  -- V-1119 default on (kill switch v1119_fix=false): post_create, radiant:save and game_loaded listeners, a 1 s poll and a wrapper on the live EffectManager:_add_effect at the first hold; after V1112Fix, whose camera it reads (the camera client is installed with ACE only)
_extend(INSTALL_ACE, { 'V1120Guards' })  -- V-1120..V-1123 default on: wrappers on three pinned stock action bodies and on the live EffectManager:_add_effect (armed at the first effect manager); after V971Fix (V-1123 sits outside its wrapper) and V1119Fix
_extend(INSTALL_ACE, { 'V1125Fix' })  -- V-1125 default on (kill switch v1125_fix=false): a scope wrapper on JobInfoController._build_craftable_recipe_list OVER whatever holds the slot (after V210Fix, which pins the builder there) and a wrapper on the pinned Node.load_json in the five node classes; keep it last among the wrappers of that slot
_extend(INSTALL_ACE, { 'V1127Fix' })  -- V-1127 default on (kill switch v1127_fix=false): outermost wrapper on HarvestCropAdjacent._move_to_next_available_crop, after V-861 and V-1052
_extend(INSTALL_ACE, { 'V1108Fix' })  -- V-1108 default on (kill switch v1108_fix=false): last on ACE's BuildItemTypeOnStructure _try_next_entry/start/stop, after V-450, V-909 (pins start) and V-933; its hold rides V-839's seam
_extend(INSTALL_ACE, { 'V1131Fix' })  -- V-1131 default on (kill switch v1131_fix=false): outermost pass-through on DropCraftingIngredients.run, after V-595 (its wrapper or ACE's pinned body below)
_extend(INSTALL_ACE, { 'V1115Fix' })  -- V-1115 default on (kill switch v1115_fix=false): an instance instantiate_action on stock's run_to_safety compound factory and a pass-through on its start; ACE leaves the action alone
_extend(INSTALL_ACE, { 'V1114Fix' })  -- V-1114 default on (kill switch v1114_fix=false): outermost on EvolveComponent.evolve, after V400Evolve (its wrapper or ACE's pinned body below)
_extend(INSTALL_ACE, { 'V1156Fix' })   -- V-1156 default on: outermost on TimerController.fire, after V049Fix (the pinned stock body or AOC's own wrapper)
_extend(INSTALL_ACE, { 'V1158Fix' })   -- V-1158 default on (kill switch v1158_fix=false): pass-through on What's Stuck's tracker _set_stuck_hearthlings; skipped without the mod
_extend(INSTALL_ACE, { 'V1181Fix' })   -- V-1181 default on (kill switch v1181_fix=false): pass-through on radiant.entities.output_items while it is Ethereal Storage's body; skipped without the mod
_extend(INSTALL_ACE, { 'V1170Fix' })   -- V-1170 default on (kill switch v1170_fix=false): guard on HappinessComponent.add_thought above the pinned stock body or AOC's own V-140 wrapper; after V140
_extend(INSTALL_ACE, { 'V1172Fix' })   -- V-1172 default on (kill switch v1172_fix=false): no class slot; a walk of the human players' citizens every 5 s, radiant:save and radiant:game_loaded listeners
_extend(INSTALL_ACE, { 'V1574PastureSight' })   -- V-1574 default on (kill switch v1574_fix=false): no class slot; a walk of the towns' pasture animals every 5 s, radiant:save and radiant:game_loaded listeners; MPGate first
_extend(INSTALL_ACE, { 'V1576DragonSight' })   -- V-1576 shorter_dragon_sight (v1576_fix): no class slot; a walk of the towns' pets every 5 s, radiant:save and radiant:game_loaded listeners; MPGate first; ACE-only (Town:get_pets, ACE's dragon stages)
_extend(INSTALL_ACE, { 'V1589PlanterRange', 'V1590UnlitHeat' })   -- V-1589/V-1590 default on (kill switches v1589_fix, v1590_fix): no class slot; one shared post_create handler, one load walk, a walk of the covered planters and lamps every 5 s, radiant:save; MPGate first; ACE-only (ACE's planters and warmth sensors)
_extend(INSTALL_ACE, { 'V1573WildGame' })   -- V-1573 show_wild_game_sightings (v1573_fix): ACE's pinned Mission._create_sighted_bulletins and its copies in the five mission roles; no other AOC patch wraps it; MPGate first; ACE-only
_extend(INSTALL_ACE, { 'V1547EdgeCache' })   -- V-1547 default on (kill switch v1547_fix=false): ACE's pinned WaterComponent._get_edge_region (no other AOC patch wraps it; V-1097 and V-1186 wrap other water functions); one SYNC delta trace of the water-tight region made at the first call; MPGate first; ACE-only
_extend(INSTALL_ACE, { 'V1249GcStep' })   -- V-1249 default on in the 64-bit game (kill switch v1249_fix=false): no class slot; collectgarbage('setstepmul') with a heap watch every 2 s; set_mode switches at run time for the A/B
_extend(INSTALL_ACE, { 'V1250RestSearch' })   -- V-1250 default on (kill switch v1250_fix=false): no class slot; hooks in V-130's item finder component and V-879's replica (lib.search_rest), a 250 ms poll, one engine ItemFilterFinder per filter
_extend(INSTALL_ACE, { 'V1252RevealSkip' })   -- V-1252 default on (kill switch v1252_fix=false): guard outside the pinned stock StaticScenarioService._reveal_around_entities and clear_all_scenarios; no other AOC patch holds them
_extend(INSTALL_ACE, { 'V1254PetFriends' })   -- V-1254 default on (kill switch v1254_fix=false): the pinned stock pet_lib.get_friends_nearby with the distance test first; no other AOC patch holds it
_extend(INSTALL_ACE, { 'V1145Guards' })  -- V-1145..V-1148 default on: outermost wrappers on ACE's pinned create_camp_command, set_growth_stage and collect_ingredient._stop_searching and on stock TraitsComponent.add_trait (no other AOC patch holds these four)
_extend(INSTALL_ACE, { 'V1186Guards' })  -- V-1186..V-1189 default on: outermost wrappers on stock HydrologyService._pre_merge_fixup, on ACE's pinned _drop_talisman, get_job_index and loot table _load_from_json (no other AOC patch holds these four slots)
_extend(INSTALL_ACE, { 'V1198TitanAce' })   -- V-1198/V-1199 default on: the tentacle trap start (pinned ACE body, run with the base game's weighted set) and a guard outside ACE's unregister_patroller
_extend(INSTALL_ACE, { 'V1182Restart' })   -- V-1182 default off (no gain measured): guard outside the pinned base game FindPathToEntity._on_position_changed
_extend(INSTALL_ACE, { 'V642Anim' })   -- V-642 default on: the base EffectTracks:__init copied with a per-path animation cache, reached from the first real effect
_extend(INSTALL_ACE, { 'V1584Alert' })   -- V-1584 default on: ACE's pinned CreateMission _start_mission and stop (ACE's own encounter monkey patch)
_extend(INSTALL_ACE, { 'V884Mask' })   -- V-884 default on: pinned wrapper on the game's Chunk._update_allowed_mask (no other owner)
_extend(INSTALL_ACE, { 'V527Delay' })   -- V-527 default on: wraps the live EffectTracks.__init (the base body or V-642's) from the same first effect; after V642Anim so it is the outer one
_extend(INSTALL_ACE, { 'V1581Citizen' })   -- V-1581: the game's AddCitizenEncounter start and callback (pinned); MPGate first
_extend(INSTALL_ACE, { 'V1582Source' })   -- V-1582: the game's CollectionQuest post_activate (pinned); MPGate first
_extend(INSTALL_ACE, { 'V1579Orders' })   -- V-1579: ACE's CraftOrderList toggle_order_priority and restore (pinned); MPGate first
_extend(INSTALL_ACE, { 'V1194DoorCache' })  -- V-1194 default on: wrappers on ACE's pinned door _get_filter_cache and set_following (no other AOC patch holds them)
_extend(INSTALL_ACE, { 'V1204DropWait' })   -- V-1204 default on: guard outside the pinned base DropItemNearWorkshop:start_thinking, asking ACE's pinned storage search (V398Probe/V797 probes, default off, would hold that seam first and make this SKIP)
_extend(INSTALL_ACE, { 'V1208DestroyRoute', 'V1209Census' })   -- V-1208 default on: outermost on the live StockpileComponent._install_traces, after V208Dispatch (which requires the base body there); V-1209 census default off, outermost on the stock add/remove/filter bodies
_extend(INSTALL_ACE, { 'V1013EquipValue', 'V1016ChaseHistory', 'V1008MineLocal', 'V1007CarryGuard', 'V1081PetHunger', 'V1078WorkshopDead', 'V1032QuestStorage', 'V1033PastureCount', 'V1214TracePrune' })   -- V-1013/V-1015 on ACE's pinned get_value (V-131 only calls it), V-1016 on the base chase body, V-1008 on ACE's pinned get_block_to_mine after V574Fix (which owns it when on), V-1007 guards on ACE's two pinned harvest start_thinking bodies (cr346_census, default off, would hold them first), V-1081 on ACE's pinned PetEat:_rethink with the base hunger getters pinned, V-1078 on ACE's pinned _redistribute_ingredients, V-1032 on ACE's pinned quest storage check (V071OwnerCensus wraps restore only), V-1033 on ACE's pinned _consider_maintain_animals (V493Fix calls it through self), V-1214 a realtime interval
_extend(INSTALL_ACE, { 'V1042TerrainRoot' })   -- V-1042 default on (kill switch v1042_fix=false): replicas of the two pinned radiant.terrain helpers
_extend(INSTALL_ACE, { 'V1021Wins' })   -- seven default-on replicas (v1021_fix, v1027_fix, v1079_fix, v1084_fix, v1088_fix, v1090_fix, v1091_fix): each pins the game's or ACE's own body in its slot, so a slot another patch already holds is skipped with a row
_extend(INSTALL_ACE, { 'V761Pace' })   -- V-761 default on (kill switch v761_pace_fix=false): wrappers around ACE RestockDirector's start; after V1021Wins, whose V-1027 pins ACE's _on_storage_added
_extend(INSTALL_ACE, { 'V1281ChildGone' })   -- V-1281 default on (kill switch v1281_fix=false): replica of the pinned stock radiant.entities.remove_all_children; no other AOC patch on it
_extend(INSTALL_ACE, { 'V1276Gone' })   -- V-1276/V-1277 default on (two kill switches): switches the guarded branch on in V-565's and V-926's pinned copies, after both
_extend(INSTALL_ACE, { 'V1225AceLatent' })   -- V-1225 default on (kill switch v1225_fix=false, one switch per part): two library globals and pinned replicas of ACE's universal storage, auto craft, connection and the donation dialog start
_extend(INSTALL_ACE, { 'V1224LogWarn' })   -- V-1224 default on (kill switch v1224_fix=false): `warn` on the pinned stock DesiresTracker module's own logger; no class slot
_extend(INSTALL_ACE, { 'V1227FloraOrphan', 'V1228TerrainRepeat', 'V1229WorldgenRelease', 'V1230PrimeTraits', 'V1231RosterCopies', 'V1234GenYield', 'V1235OverviewSums', 'NewgameTiming', 'V1237CraftOrderDead', 'V1238DailyReportPair' })   -- V-1227..V-1231 the new-game chain (CR-482): pinned stock world generation, population and game creation bodies
_extend(INSTALL_ACE, { 'V1222SpongeRain' })   -- V-1222 default on (kill switch v1222_fix=false): wrapper on ACE's pinned WaterComponent.evaporate (Steam or upstream body), the sponge body pinned; no other AOC owner
_extend(INSTALL_ACE, { 'V1221SaveStrip' })   -- V-1221 default on (kill switch v1221_fix=false): radiant:save and game loop listeners and an added CommandsComponent.activate; after V661Fix, which pins that class
_extend(INSTALL_ACE, { 'V1362NodeInfo' })   -- V-1362 default on (kill switch v1362_fix=false): radiant:save and game loop listeners; activate of the pinned ACE node classes registers nodes
_extend(INSTALL_ACE, { 'AiKindCensus' })  -- read-only, default off (ai_kind_census): outermost on AIComponent.start, after V943Spin
_extend(INSTALL_ACE, { 'V978Fix' })  -- V-978 default on (kill switch v978_fix=false): stock Build2 NewMiningNode start/restore/destroy (ACE's listed patch for it ships no file)
_extend(INSTALL_ACE, { 'V979Fix' })  -- V-979 (kill switch v979_fix=false): replica of ACE's pinned DigAdjacent._move_to_next_available_block (MineThrashDiag wraps it only when on)
_extend(INSTALL_ACE, { 'V974Fix' })  -- V-974 (kill switch v974_fix=false): ACE FindHealingItem _check_healing_item/_check_ready (pinned) and the live start/destroy, after V517Fix (pins these bodies)
_extend(INSTALL_ACE, { 'V981Fix' })  -- V-981 (kill switch v981_fix=false): stock SelectShepherd start/stop_thinking and _on_follow_changed (ACE leaves the action)
_extend(INSTALL_ACE, { 'V983Fix' })  -- V-983 default on (kill switch v983_fix=false): replica of ACE's pinned PetComponent.activate (no other AOC patch on the pet component)
_extend(INSTALL_ACE, { 'V995Fix' })  -- V-995 default on (kill switch v995_fix=false): wrapper on stock TimeTracker.increment_now, realtime tracker only
_extend(INSTALL_ACE, { 'V1521Fix' })  -- V-1521 default on (kill switch v1521_fix=false): wrapper on stock PersistentJob.maybe_yield, the class the five building jobs inherit it from
_extend(INSTALL_ACE, { 'V1543Fix' })  -- V-1543 default on (kill switch v1543_fix=false): wrapper on stock BlueprintsToBuildingPiecesJob.clone_nav_grid (ACE does not touch it)
_extend(INSTALL_ACE, { 'V1004Fix' })  -- V-1004 default on (kill switch v1004_fix=false): stock TownUpgradeEncounter.stage_2_congregate, its guest search through ACE's find_placement_point (pinned)
_extend(INSTALL_ACE, { 'V532Hat' })  -- V-532: the game's _inject_buffs and ACE's _remove_buffs (both pinned) on EquipmentPieceComponent; MPGate first
_extend(INSTALL_ACE, { 'V553Food' })  -- V-553: ACE's FoodPreferenceTrait activate and destroy (both pinned); MPGate first
_extend(INSTALL_ACE, { 'V1005Fix' })  -- V-1005 default on (kill switch v1005_fix=false): ACE TransformComponent.transform (pinned) + a load repair of placed items whose iconic sits in another item's root
_extend(INSTALL_ACE, { 'V910Home' })  -- V-910 (v910_far_fix=false, v910_home_fix=false): last, outermost on the live start/stop_thinking of build_ladder, teardown_ladder, ACE's fixture and material actions (V-203, V-450, V-698 below it) and pass-through on FabricateChunk.start; its far rule is called from V451Fix's replica
_extend(INSTALL_ACE, { 'V1107Fix' })  -- V-1107 (default off; v1107_fix=true): last on the live ExecuteRestockErrand _try_take_errand, after R275 (V275Errand), V-564 and V-852, which pin and wrap the same class
_extend(INSTALL_ACE, { 'V1048Fix' })  -- V-1048 (v1048_fix=false): wrapper on ACE FindEntityTypeInStorage.start_thinking and an added stop_thinking; no other AOC owner of that class, before its census
_extend(INSTALL_ACE, { 'V1599FoodFresh' })  -- V-1599 (v1599_fix=false): outside V-1048's wrapper on ACE FindEntityTypeInStorage.start_thinking (V-1048 pins ACE's body, so it goes first) and on EatingLib.make_food_rater
_extend(INSTALL_ACE, { 'V1109Fix' })  -- V-1109 (v1109_fix=false): replica of ACE EatTroughFeed._rethink (no other AOC owner); census v1109_census
_extend(INSTALL_ACE, { 'V1110Fix' })  -- V-1110 (v1110_fix=false): outermost wrapper on the composed TaskAction._start_stop_thinking (after V-160/V-172/V-533 and V-698); census v1110_census
_extend(INSTALL_ACE, { 'V1018Census', 'V1048Census' })  -- read-only censuses, default off: outermost pass-through on RestockDirector's selection pair and on ACE FindEntityTypeInStorage.start_thinking
_extend(INSTALL_ACE, { 'V1321Data' })   -- V-1321 on ACE's pinned JobInfoController._initialize_recipe_data or V-788's wrapper of it (after V788RecipeProduct, which pins ACE's body in that slot); V-1287 on the game's pinned DialogTreeEncounter._on_dialog_tree_choice (no other AOC owner); MPGate.latched_for first
_extend(INSTALL_ACE, { 'V733Memory' })   -- V-752 on stock _get_threat_level, V-757 outermost on create_camp_command (after V1145Guards); MPGate first
_extend(INSTALL_ACE, { 'V1379Subjects' })   -- V-1379 default on (kill switch v1379_fix=false): 14 pinned stock SubjectMatterComponent bodies, wraps activate, _start_new_subject and set_sentiment_transform_fn (ACE leaves the class; V234Probe's armed subject arm makes it SKIP); MPGate.latched_for first
_extend(INSTALL_ACE, { 'V1364ForceUpdate' })   -- V-1364 default on (kill switch v1364_fix=false): ACE ComponentInfo initialize pinned, restore added or wrapped
_extend(INSTALL_ACE, { 'V1394EsSpawns', 'V1395PastureRetype', 'V1399BeeSkep', 'V1402LootLog', 'V1405CropBuff' })   -- CR-660: ACE 0.9.6.22 corrections (V-1396 and V-1401 are ACE's own since 0.9.6.23); V1394 after V1181Fix (it recognises V-1181's guard)
_extend(INSTALL_ACE, { 'V1447EmptyAggro' })   -- V-1447 on ACE's pinned FindTargetObserver._on_sensor_contents_changed; MPGate first
_extend(INSTALL_ACE, { 'V1448RestockDone' })   -- V-1448: with ACE it says not needed (ACE 0.9.6.23 stops the storage search itself)
_extend(INSTALL_ACE, { 'V1464HarvestGuard' })   -- V-1464 on ACE's pinned HarvestCropAdjacent._harvest_one_time; MPGate first
_extend(INSTALL_ACE, { 'V1355ReembarkNo' })   -- V-1355 on the game's pinned ReembarkationEncounter._on_reject (ACE keeps it); MPGate first
_extend(INSTALL_ACE, { 'V1452SplitBfs' })   -- V-1452 on ACE's pinned PlayerConnections._split_graph_deep_disconnected; MPGate first
_extend(INSTALL_ACE, { 'V1443RecipeAncestry' })   -- V-1443 on ACE's pinned PlayerJobsController._get_recipe_info_from_products; MPGate first
_extend(INSTALL_ACE, { 'V1444DirtyTiles' })   -- V-1444 on the game's pinned PhysicsService._update_dirty_tiles; MPGate first
_extend(INSTALL_ACE, { 'V1457TraderMemo' })   -- V-1457 on ACE's pinned ReturningTrader._get_desired_items/_is_item_craftable; MPGate first
_extend(INSTALL_ACE, { 'V1407Shuffle' })   -- V-1407 on the game's pinned CombatIdleShuffle._choose_destination; MPGate first
_extend(INSTALL_ACE, { 'V1421LadderHandles' })   -- V-1421 around the live Building __user_destroy/instabuild/_unveil_done, after ACE, V-100, V-176 and V-324; MPGate first
_extend(INSTALL_ACE, { 'V1421Census' })   -- V-1421 old-save census, default off (v1421_census): records ladder requests and builders at activate
_extend(INSTALL_ACE, { 'V1475MiningEnemies' })   -- V-1475 around ACE's MiningService.roll_loot; MPGate first
_extend(INSTALL_ACE, { 'V1472EmptyLease' })   -- V-1472 around the game's LeaseComponent._cleanup_loaded_leases; MPGate first
_extend(INSTALL_ACE, { 'V1484GoldCount' })   -- V-1484 around ACE's live CraftOrder.activate (new and loaded orders); MPGate first; ACE's UI only
_extend(INSTALL_ACE, { 'V1485RestBand' })   -- V-1485 outermost on the live RunRestEffect._on_status_changed, after V976 (V-1012's replica); MPGate first
_extend(INSTALL_ACE, { 'V1481ErrandPick' })   -- V-1481 ACE's take_errand_to_consider (pinned :141-189) as a replica without the per-ask closure; MPGate first
_extend(INSTALL_ACE, { 'V1392HappyStack' })   -- V-1392 stock _compile_normal_thoughts (pinned :973-1022); MPGate first
_extend(INSTALL_ACE, { 'V1469SignalSame' })   -- V-1469 ACE's _update_signal_region (pinned :138-167); after V617Fix, which pins the same body at its own install; MPGate first
_extend(INSTALL_ACE, { 'V1495ChaseQuiet' })   -- V-1495 stock _try_recalculate_path (pinned :142-154); after V584Fix, which pins the same body at its own install; MPGate first
_extend(INSTALL_ACE, { 'V454UnequipCheck' })   -- V-454 ACE's ConsiderUnequipping start_thinking (pinned :10-19, _consider_unequipping :25-50) wrapped: one check while the gear is unchecked; MPGate first
_extend(INSTALL_ACE, { 'V1478TalkPick' })   -- V-1478 stock get_citizen_to_talk_to of citizens (:101-143) and animals (:63-94), pinned; MPGate first
_extend(INSTALL_ACE, { 'V1375LevelTitles' })   -- V-1375 outermost on ACE's pinned JobComponent.level_up (:162-249); MPGate first
_extend(INSTALL_ACE, { 'V1486PotionCheck' })   -- V-1486 outermost on ACE's UseEquippedConsumable.run, over V-608's replica (installed earlier in this list); MPGate first
_extend(INSTALL_ACE, { 'V1419RootsRelease' })   -- V-1419 around ACE's pinned RootsScript.start (:7-35; no other AOC owner); MPGate first
_extend(INSTALL_ACE, { 'V1489VineGround' })   -- V-1489 replica of ACE's pinned VineComponent._grow_via_horizontal_walk (:476-521; V-1490 owns other slots); MPGate first
_extend(INSTALL_ACE, { 'V531DeadHive' })   -- V-531 the dead beehive's cached resource node data, exact ACE 0.9.6.22 shape only
_extend(INSTALL_ACE, { 'V1418SkepTimer' })   -- V-1418 on ACE's pinned BeeSkepComponent._create_timers (:77-82; V-1399 owns _update, not this); MPGate first
_extend(INSTALL_ACE, { 'V1519TrapSpawn' })   -- V-1519 on the game's pinned TrappingGroundsComponent._get_actual_spawn_location (:603-607; ACE keeps it, no other AOC owner); MPGate first
_extend(INSTALL_ACE, { 'V1344TerrainRestore' })   -- V-1344 around the game's pinned Building2 restore_terrain_command (:290-321) and TerrainRestoration.restore (:22-29; ACE keeps both, no other AOC owner); MPGate first
_extend(INSTALL_ACE, { 'V1157PlacedCount' })   -- V-1157 around the game's pinned Inventory:update_placeable_items_placed (:744-759; ACE keeps it, no other AOC owner); MPGate first
_extend(INSTALL_ACE, { 'V1482SkyRays' })   -- V-1482 ACE's get_sky_visibility (pinned :34-56); rays still cast through raycast_lib as looked up (V-156); MPGate first
_extend(INSTALL_ACE, { 'V1470BumpIndex' })   -- V-1470 stock _bump_to_standable_location (pinned :284-335); MPGate first
_extend(INSTALL_ACE, { 'V1492GrassSlice' })   -- V-1492 ACE's _find_grass_spawn_points (pinned :523-538); after V613Fix, which pins the same body; MPGate first
_extend(INSTALL_ACE, { 'V1506FishStart' })   -- V-1506 ACE's water-signal service tick once at world_generation_complete and player_embarked; MPGate first
_extend(INSTALL_ACE, { 'V1507RaidChoice' })   -- V-1507/V-1508 ACE's Undergrowth raids and raid generator; per town in its own ambient threats arc
_extend(INSTALL_ACE, { 'V1693DeadFilters' })   -- V-1693 the catalog of items is ready
_extend(INSTALL_ACE, { 'V1699AvoidRegion' })   -- V-1699 ACE extensible_object component
_extend(INSTALL_ACE, { 'V1191Rescue' })   -- V-1191 ACE's rescue cleanup (ClearHostiles:start)
_extend(INSTALL_ACE, { 'V1155NanWatch' })   -- V-1155 read-only transform watch every 30 s
_extend(INSTALL_ACE, { 'V1350RescueCancel' })   -- V-1350 Town:remove_town_tasks_on_item (stock body, pinned)
_extend(INSTALL_ACE, { 'V1512RedBox' })   -- V-1512 Building:_on_plan_job_failed (the game's body)
_extend(INSTALL_ACE, { 'V1449RootedSkip' })   -- V-1449 after V18X, whose V-184 installer took V1449.core as the body it wraps; alone without V-184; MPGate first
_extend(INSTALL_ACE, { 'LoadFussCensus' })   -- read-only load census; install() is empty, it arms itself at radiant:game_loaded when loadfuss_census is set
_extend(INSTALL_ACE, { 'V1527Fix' })   -- V-1527 wrapper on the game's pinned BaitTrapComponent.try_trap; no other AOC owner
_extend(INSTALL_ACE, { 'V1529Fix' })   -- V-1529 LooperAction.__init (pinned) and the missing _loop_reject; no other AOC owner
_extend(INSTALL_ACE, { 'V1533Fix' })   -- V-1533 work priorities: ranks stored on the population and work order data; the AI follows only unequal ranks
_extend(INSTALL_ACE, { 'V1534Fix' })   -- V-1534 wrappers on the live CombatServerCommandsService (after V-1255's pass-through and V-1525's cancel_order_on_target)
_extend(INSTALL_ACE, { 'V1497Fix' })   -- V-1497 after-call wrappers on the game's pinned CreateCamp._create_combat_listeners and ACE's Mission._listen_for_sighted in the five role classes (V-502 wraps _create_party there)
_extend(INSTALL_ACE, { 'V1499Fix' })   -- V-1499 wrappers on ACE's pinned whiteout stop/destroy and meteor shower stop; V-612 pins the producers, which stay ACE's
_extend(INSTALL_ACE, { 'V1500Fix' })   -- V-1500 one town-name subscription for the session, written to the presence service's component; no class slot (PresenceComponent bodies are pinned only)
_extend(INSTALL_ACE, { 'V1539Fix' })   -- V-1539 wrapper on the game's pinned radiant.entities.is_standing_on_ladder; no other AOC owner
_extend(INSTALL_ACE, { 'V486MineSweep' })   -- V-486 pass-through on the live DigAdjacent._mine_block (ACE's) and ACE's CollectBuildingMaterial start/stop_thinking and destroy; the toggle is read live; MPGate first
_extend(INSTALL_ACE, { 'V585TreeSize' })   -- V-585 replaces the game's pinned NonUniformQuantizer.quantize_down (:65-78), whose only caller is the landscaper; MPGate first
_extend(INSTALL_ACE, { 'V1601WaterfallSort' })   -- V-1601 replaces the game's pinned ChannelManager._sort_channels_by_proximity (:255-273); ACE and V-1332 leave it alone; MPGate first
_extend(INSTALL_ACE, { 'V1604Teardown' })   -- V-1604 wraps the game's pinned Structure:_pre_destroy (structure.lua:71-114; ACE leaves it); MPGate first
_extend(INSTALL_ACE, { 'V1565ShepherdPark' })   -- V-1565 wrappers on the game's pinned AIComponent.add_action (:244-253) and remove_action (:312-350); V-160 wraps only the custom variants; MPGate first
_extend(INSTALL_ACE, { 'V1557TaskWait' })   -- V-1557 replaces the game's pinned Task.wait (:153-187); ACE and other AOC modules leave it alone; MPGate first
_extend(INSTALL_ACE, { 'V1523Fix' })   -- V-1523 scopes radiant.terrain.find_placement_point only inside ACE's pinned _distribute_all_crafting_ingredients (V-1004 pins the function, so the swap is scoped, not permanent); MPGate first
_extend(INSTALL_ACE, { 'V1524Fix', 'V557Fix' })   -- 0.99.6 (Alviun 2026-12-09): ACE's stuck-order timer and Glory town bonus; pinned bodies, MPGate first
_extend(INSTALL_ACE, { 'V1536Fix' })   -- V-1536 wrappers on the shared TaskGroupAction and the create-animal action (ACE's crafting shepherd)
_extend(INSTALL_ACE, { 'V1530Fix' })   -- V-1530 wrapper on the game's pinned WalkInFormation.start_thinking; V-201's census (default off) wraps it too and then refuses it
_extend(INSTALL_ACE, { 'V1548Guards' })   -- V-1548..V-1558 default on: wrappers on the pinned stock bodies (ACE's _ace_old_ slots for the job level and the pet destroy); V-1561 is not needed with ACE and says so; no other AOC patch holds these slots
_extend(INSTALL_ACE, { 'V1556Guards' })   -- V-1559..V-1563 default on: the game's add_hole, ScaffoldingRegion.activate, the four node classes' can_start and WaitForNetWorthEncounter continue/_check_net_worth; no other AOC patch holds these slots
_extend(INSTALL_ACE, { 'V1569Guards' })   -- V-1569..V-1571 default on: the game's pinned Encounter.create and OwnableObject.activate, ACE's SeasonsService._get_season_data; no other AOC patch wraps these three
_extend(INSTALL_ACE, { 'V1640Guards' })   -- V-1640 and V-1643 default on: the game's pinned ConversationManager._pick_animation and BuildingService.load_building_from_data_command (ACE replaces neither); no other AOC patch wraps them
_extend(INSTALL_ACE, { 'V1608QualityBonus' })   -- V-1608 default on: the game's pinned radiant.entities.apply_item_quality_bonus (entities.lua:691-707; ACE leaves the slot, its get_appeal_optimized reads the table itself); no other AOC patch holds it; MPGate first
_extend(INSTALL_ACE, { 'V1611FlatWander' })   -- V-1611 default on: WanderWhenBored's factory instantiates choose_point_around_leash, find_direct_path_to_location and follow_path itself while the middle verbs have only the game's actions; MP runs the game's chain
_extend(INSTALL_ACE, { 'V1612MatView' })   -- V-1612 default on: the inventory service's pinned get_item_tracker_command on its instance (no other AOC patch holds it) and a sweep that sets a private metatable on material rows' items tables (V-691 pins only the controller functions, which stay the game's); MPGate opens every tracker
_extend(INSTALL_ACE, { 'V1616TroughFilter' })   -- V-1616 default on: a wrapper on the live Town.create_task_for_group touching only ACE's trough feed task (ACE's _create_restock_tasks pinned; no other AOC patch wraps the method); MPGate keeps the new filter
_extend(INSTALL_ACE, { 'V1609StoreSkip' })   -- V-1609 default on: a wrapper on ACE 0.9.6.23b's pinned NearbyItemSearch._search (V-334 and V-1448 skip on 23b, V-370 is research-only), with _exhausted_ground_item_finder, _add_result and the restockable predicate pinned; MPGate first
_extend(INSTALL_ACE, { 'V1621MaintainScan' })   -- V-1621 default on: sets V-130's seam (V130._v1621) after V-130 has wrapped CraftOrder.conditions_fulfilled; ACE's body (pinned through _sperf_old_conditions_fulfilled) and the inventory's get_items_of_type/public_container_for/container_for pinned; MPGate first
_extend(INSTALL_ACE, { 'V1623CultStatue' })   -- V-1623 default on: a wrapper on the game's pinned CultistTrait._get_statues_nearby (no other AOC patch holds it), the shared post_create listener and a game_loaded walk of V-1622's shared list; MPGate first
_extend(INSTALL_ACE, { 'V1575BeeSound' })   -- V-1575 default on: a pass-through on Buff:_create_effect installed after V-637 (whose wrapper on the slot it accepts as the inner function); only ACE's pollinated-crop buff and effect; MPGate keeps ACE's effect
_extend(INSTALL_ACE, { 'V1624OldKhan' })   -- V-1624 default on: a wrapper on the game's pinned game_master_lib.destroy_tree (ACE does not touch it, no other AOC patch holds it); answers only the missing orc_war_colors_generator from ACE 0.9.6.23b's clear_quest; MPGate first
_extend(INSTALL_ACE, { 'V1627DeadAiTg' })   -- V-1627 default on: a wrapper on the game's pinned AIComponent.remove_personal_task_group (ACE does not touch it, no other AOC patch holds it); only a dead AI without reference counts; MPGate first
_extend(INSTALL_ACE, { 'V1629WorkRefs' })   -- V-1629 default on: wrappers on the game's pinned WorkOrderComponent (ACE does not touch it, no other AOC patch holds it); active only until radiant:game_loaded
_extend(INSTALL_ACE, { 'V1626WallMove' })   -- V-1626 default on: wrappers on the game's pinned WallMap.apply_polygon and PerimeterWallData.get_fixtures (ACE does not replace wall_map/perimeter_wall_data, no other AOC patch holds them); a read-only view during apply_polygon; MPGate first
_extend(INSTALL_ACE, { 'V1631StaleFixture' })   -- V-1631 default on: a wrapper on the game's pinned BuildingService.displace_fixture_command (ACE keeps it, no other AOC patch holds it); the game's own has_data guard of destroy_structure_command; MPGate first
_extend(INSTALL_ACE, { 'V1632AssocRef' })   -- V-1632 default on: a wrapper on ACE's pinned AceCraftOrder.remove_associated_order (V-1237 wraps the destroy, not this slot); MPGate first
_extend(INSTALL_ACE, { 'V1633TraderContinue' })   -- V-1633 default on: a wrapper on the game's pinned ReturningTrader.continue (ACE leaves it); MPGate first
_extend(INSTALL_ACE, { 'V1634PlaceTimer' })   -- V-1634 default on: outermost on ACE's Place, PlaceTag and BuildTag _try_next_entry (over V-450/V-336), each pinned on its _on_items_changed; MPGate first
_extend(INSTALL_ACE, { 'V1635UnveilPos' })   -- V-1635 default on: a wrapper on the game's pinned BuildingCompletionJob._collect_and_teleport_resources (ACE leaves it, V-755 calls it); MPGate first
_extend(INSTALL_ACE, { 'V1636RestockLoc' })   -- V-1636 default on: outermost on take_errand_to_consider (after V-1481's replica), pinned on ACE's rating; MPGate first
_extend(INSTALL_ACE, { 'V1645BuffTeardown' })   -- V-1645 default on: outermost on BuffsComponent.add_buff (after V-240 and V-1279) and its destroy; MPGate first
_extend(INSTALL_ACE, { 'V1646FightSpeed' })   -- V-1646 wraps PopulationFaction._on_combat_started; does nothing while the setting is off or others are in the session
_extend(INSTALL_ACE, { 'V1648ZeroMult' })   -- V-1648 wraps AttributesComponent._recalculate after V-565's replica
_extend(INSTALL_ACE, { 'V1654NpcHealer' })   -- V-1654 wraps ACE's FindHealableTargetObserver._heal_target; no other AOC patch holds that slot
_extend(INSTALL_ACE, { 'V1655DataSlips' })   -- V-1655 wraps Encounter.get_in_edge, V-1656 outermost on Buff.activate after V-511
_extend(INSTALL_ACE, { 'V1649TonicSleep' })   -- V-1649 wraps SleepinessObserver._on_hourly (ACE's body); no other AOC patch holds that slot
_extend(INSTALL_ACE, { 'V1637BedFacing' })   -- V-1637 default on: a wrapper on ACE's pinned transform_lib.transform (module table, looked up per call); MPGate first
_extend(INSTALL_ACE, { 'V1657OrphanGrowth' })   -- V-1657 outermost on transform_lib.transform, after V-1637's pinned wrapper
_extend(INSTALL_ACE, { 'V1672Ownerless' })   -- V-1672 outermost on LeaseComponent.acquire, after V-756's pinned wrapper
_extend(INSTALL_ACE, { 'V1673DrinkInHand' })   -- V-1673 wraps GetDrinkTrivial.start_thinking
_extend(INSTALL_ACE, { 'V1674MerchantWishes' })   -- V-1674 wraps MercantileService._load_merchant_data
_extend(INSTALL_ACE, { 'V1675SnowLover' })   -- V-1675 wraps the activate of the trait script replace_thought
_extend(INSTALL_ACE, { 'V1658LostTimers' })   -- V-1658 after each owner's own post_activate (kittens, summons, travelling shop); no other AOC patch holds those slots
_extend(INSTALL_ACE, { 'V1659LostWater' })   -- V-1659 outside V-1332 on _process_water_queue (V-1331's module installs first and pins the bodies) and on the channel manager's update_all_channels
_extend(INSTALL_ACE, { 'V1660LostFacility' })   -- V-1660 the upgrade step's search; no other AOC patch holds that slot
_extend(INSTALL_ACE, { 'V1677Difficulty' })   -- V-1677 after ACE: its four levels and its town overview
_extend(INSTALL_ACE, { 'V1711LentGather' })   -- V-1711 wraps WorkOrderComponent._update_work_order_player_id; no other AOC patch holds that slot
_extend(INSTALL_ACE, { 'V1712KhanWipe' })   -- V-1712 wraps Arc.trigger_next_encounter for the war's own check only; no other AOC patch holds that slot
_extend(INSTALL_ACE, { 'V1716NextThought' })   -- V-1716 wraps HappinessComponent._expire_thought_event and LonerTrait._on_conversation_results; no other AOC patch holds those slots
_extend(INSTALL_ACE, { 'V1717Favorites' })   -- V-1717 after ACE: ConsumptionComponent's two meals and two questions, FoodPreferenceTrait._map_thoughts (V-553 holds activate and destroy), PopulationFaction._pick_random_trait
_extend(INSTALL_ACE, { 'V1740ThoughtMoment' })   -- V-1740 wraps CombatStateComponent.set_panicking_from and HappinessComponent._get_thought_data_for_value; no other AOC patch holds those slots
_extend(INSTALL_ACE, { 'V1741EffectThought' })   -- V-1741 wraps Buff.on_repeat_add (after V-634, which pins ACE's body) and is outermost on BuffsComponent.add_buff (after V-1645)
_extend(INSTALL_ACE, { 'V1742BeesThrive' })   -- V-1742 no slot: one number in the cached JSON of ACE's effect
_extend(INSTALL_ACE, { 'V1743PlaceCursor' })   -- V-1743 outermost on the summon stone step's _try_next_entry (ACE's file; ACE's own four copies hold)
_extend(INSTALL_ACE, { 'V1749RecipeScroll' })   -- V-1749 wraps use() of ACE's scroll script and job_lib.show_recipe_unlock_bulletin; no other AOC patch holds them
_extend(INSTALL_ACE, { 'V1750LadderOrder' })   -- V-1750 wraps the game's pinned LadderBuilder.add_point (ACE leaves it; V-573 holds grow_ladder); MPGate first
_extend(INSTALL_ACE, { 'V1746GearData' })   -- V-1746..V-1748 no slot: numbers in the cached JSON of ACE's gear, before a town is read
_extend(INSTALL_ACE, { 'V1733FoodTimes' })   -- V-1733 on the live food decay service: _get_decay_rate, _convert_to_rotten_form, _on_decay; no other AOC patch holds those slots
_extend(INSTALL_ACE, { 'V1736WeatherShelter' })   -- V-1736 PastureAnimalSleepInBedInBadWeather._rethink; no other AOC patch holds it (v435_cell only counts)
_extend(INSTALL_ACE, { 'V1715TaskTexts' })   -- V-1715 outermost on AIComponent.set_status_text_key (after V-193, which pins ACE's body, and V-1534) and get_status_text_key; texts on two compound actions, a start on ClearItemAdjacent
_extend(INSTALL_ACE, { 'V1322SoundKeys', 'V1417TurkeyYoung' })   -- V-1322 default on: the live EffectManager._get_effect_path, reached at the first effect manager (V-638's discovery; V-1120 and V-1119 wrap _add_effect, V-638 get_effect_json, none this slot); V-1417 default on: the pinned TrivialDeathComponent.activate, no other AOC patch wraps it; MPGate first in both
_extend(INSTALL_ACE, { 'V1541Guards' })   -- V-1541 wrapper on the game's pinned JobComponent.reset_to_default_combat_stance; V-1372 copy of ACE's pinned PickupItemTypeFromBackpack.run; no other AOC patch holds these slots
_extend(INSTALL_ACE, { 'V576ConvReaction' })   -- V-576 default on: the game's pinned DefaultConversationScript.should_play_entire_animation (ACE mixes only get_stages into that class) with the pinned ConversationManager._get_talk_animation_data as premise; no other AOC patch holds either; MPGate first
_extend(INSTALL_ACE, { 'V1493InvKey' })   -- V-1493 default on: the game's pinned InventoryService.get_inventory (ACE does not touch it, no other AOC patch holds it); no per-call gate, a latched MP gate puts the body back
_extend(INSTALL_ACE, { 'V962UndeadPosture' })   -- V-962 default on: no class slot; the key 'stonehearth:default_posture' added beside "default" in five cached posture maps (after V-960's rig file exists)
_extend(INSTALL_ACE, { 'V649OrcCamps' })   -- V-649 logs SKIPPED with ACE (ACE overrides the three camps' groups)
_extend(INSTALL_ACE, { 'V1714ThinkGuard' })   -- V-1714 last: the action classes are wrapped at the next game loop, after every install that pins one of their methods

-- Vanilla path: no V320 (ACE-bound), no V550, no BootProbe/SengameCensus.
-- Shared bundles self-gate features that require ACE.
local INSTALL_VANILLA = {}
_extend(INSTALL_VANILLA, {
   'V478Fix', 'V478Cell', 'V478Fixture', 'V084Cell', 'AocAutotestRunner', 'V460Fix', 'V365Fix', 'V521Fix', 'V515Fix', 'V503Fix', 'V505Fix', 'V510Fix', 'V420Fix', 'Bugfixes', 'LuaOptimizations', 'QuickWins', 'ChurnFixes',
   'InvisibleWins',
   'V080', 'V090', 'V100', 'V110', 'V120', 'V130', 'V140', 'V150',
   'V160', 'V170', 'V180', 'V200',
   'V220', 'V260', 'V290', 'V300', 'V310', 'V330', 'V340',
   -- Same ordering rule as the primary list: V208Dispatch before V410.
   'V350', 'V370', 'V208Dispatch', 'V410', 'V430', 'V460', 'V500', 'V510',
   'V530', 'V520', 'V064Root', 'V168Gate', 'V168Census', 'V172Fix', 'V049Cell',
   'V012Shadow', 'LadderCensus',
   'V540Census', 'V550Census', 'V560Census',
   'V066Probe', 'V066Shadow', 'V066Oracle',
   'V570', 'V575Census', 'V580Census', 'V590Wins',
   'V614Fix',       -- default on (G-961): after V590Wins (R155 owns _set_growth_timer), paddy pause clears its destroyed growth timer (v614_fix)
})
_extend(INSTALL_VANILLA, {
   'V591Wins', 'K29Shadow', 'V219Survivors', 'V131Census', 'V590LuaProf',
   'V128Slots', 'V128Fixture', 'V127Share', 'V127Fixture', 'V128Cell',
   'V18XBuild2', 'V18XCell', 'V183Cell', 'V060Fixture', 'V160Lazy',
   'V160Fixture', 'V186Water', 'V187Astar',
   'V188Restock', 'V206Restock', 'V211Leases', 'V235Cooldown',
   'V237Terrain', 'V238Resources', 'V239Trackers', 'V240Buffs',
   'V241Entities', 'V249Seasons', 'V250Pasture', 'V252Unitinfo',
   'V068Connections', 'V253Alarm', 'V254Field', 'V255Scaffold',
   'V257Hydro', 'V258Clipmask', 'V265Terrainpatch', 'V064Gate',
   'D1Matcache', 'V275Errand', 'V301Fault', 'V316Waiters', 'V321Desires',
})
_extend(INSTALL_VANILLA, { 'V707Fix' })   -- after V237Terrain, before PerfCensus (see INSTALL_ACE)
_extend(INSTALL_VANILLA, { 'V688Fix' })
_extend(INSTALL_VANILLA, { 'V1447EmptyAggro' })   -- V-1447: the game's own observer, the same without ACE
_extend(INSTALL_VANILLA, { 'V1448RestockDone' })   -- V-1448: the game's own NearbyItemSearch, the same without ACE
_extend(INSTALL_VANILLA, { 'V1355ReembarkNo' })   -- V-1355: the game's own reject handler, the same without ACE
_extend(INSTALL_VANILLA, { 'V1444DirtyTiles' })   -- V-1444: the game's own physics service, the same without ACE
_extend(INSTALL_VANILLA, { 'V1407Shuffle' })   -- V-1407: the game's own class, the same without ACE
_extend(INSTALL_VANILLA, { 'V1309LampParts' })   -- V-1309 lamp particles: the game's own lamps too   -- the stock evaluator bug exists without ACE too
_extend(INSTALL_VANILLA, { 'V609Fix' })   -- the stock titanstorm wave bug exists without ACE too
_extend(INSTALL_VANILLA, { 'V661Fix' })   -- the stock commands restore exists without ACE too
_extend(INSTALL_VANILLA, { 'V978Fix' })   -- the stock Build2 dig node exists without ACE too
_extend(INSTALL_VANILLA, { 'V981Fix' })   -- the stock shepherd selector exists without ACE too
_extend(INSTALL_VANILLA, {
   -- V176Fix installs AFTER V324LadderGuard: v324 pins the stock source of
   -- _unveil_done/get_all_support_ladders, so the V-176 owner-boundary wrap
   -- must sit outside it (its preflight accepts the v324/ACE live owners).
   'V311Census', 'V324LadderGuard', 'V176Fix', 'V325WorkListener', 'V324Matrix',
   'V247EventMemo', 'V326LogArgs', 'V327FogSpawn', 'V327Matrix',
   'V281PointLog', 'V547Abandon', 'V315PatrolPf', 'V315Matrix',
   'V264PatchWater', 'V264Matrix2', 'V325Matrix',
   'V049Fix', 'V131Matrix', 'V0670Census', 'V172Digest', 'V297SvProbe',
   'LuaSampler', 'PerfCensus', 'V0640Cells', 'V125Mining',
   'V493Fix', 'V076Pasture', 'V154Costs', 'V157Census', 'V077Shadow',
   'V061Census', 'K043Census', 'V106Cap', 'V156Probe', 'V156Ray',
   'V059Workshop', 'V193Status', 'V194Scenario', 'V561Fix', 'V195Shelter',
   'V196Equipment', 'V197Killfanout', 'V191Fastpath', 'V191Cell',
   'V0650Instruments', 'V072Shadow', 'V073Shadow',
   'V203Material', 'V204Validity', 'V205Territory', 'V200Cell',
   'V113Shadow', 'V057Fix',
})
_extend(INSTALL_VANILLA, {
   -- V-026: F53Experiment MUST install before F53Probe so the probe
   -- wraps outermost and can unhook itself without stranding a
   -- pass-through layer during dual diagnostics.
   'G3Probe', 'K5Probe', 'B9Experiment', 'V221Hub', 'V222Router', 'V222Sleep', 'V455Fix', 'V470Teardown', 'MassCensus', 'V483Fix', 'V484Diag', 'CraftGapDiag', 'TaskCensus', 'MineThrashDiag', 'BuildMineCensus',
   'V278Cell', 'V313Fix3', 'V313Cell3', 'V129Routegate',
   'V323FilterProf', 'V086Progress',
   'V312Shadow', 'F53Experiment', 'F53Probe',
   'TickCensus',
   'V179Fixture',
   'V533Fix',       -- after V172Fix (same preflight as the primary list)
   'V573Fix',       -- default on since its fix/control cells; pins decide whether the vanilla grow_ladder shape matches
   'V516Fix',       -- default on since its fix/control cells (C720); stock lib (v516_fix)
   'V358Census',    -- read-only census, default off; stock legacy fabricator (v358_shadow)
})
_extend(INSTALL_VANILLA, { 'V642Census', 'V604Census', 'V153Census' })   -- stock seams; V645Census is ACE-only
_extend(INSTALL_VANILLA, { 'V360BoolFix' })   -- stock commands data; default on (v360_bool_fix)
_extend(INSTALL_VANILLA, { 'V1715TaskTexts' })   -- V-1715: the game's own actions, the same without ACE
_extend(INSTALL_VANILLA, { 'V717Clock' })   -- stock calendar call handler; default off
_extend(INSTALL_VANILLA, { 'V762Fix' })   -- stock WaitEncounter; default on (kill switch v762_fix=false)
_extend(INSTALL_VANILLA, { 'V784Backoff' })   -- stock FindPathToReachableEntity; default on (kill switch v784_fix=false)
_extend(INSTALL_VANILLA, { 'V839Fix' })   -- stock DropCarryingWhenIdle.start_thinking and DropBackpackContentsOnGround.run; default on (kill switch v839_fix=false)
_extend(INSTALL_VANILLA, { 'V838Fix' })   -- stock LooperAction.get_break_timeout (fill_storage_from_backpack); default on (kill switch v838_fix=false)
_extend(INSTALL_VANILLA, { 'V821Backoff' })   -- stock FindPathToEntity.start_thinking (kill switch v821_fix=false)
_extend(INSTALL_VANILLA, { 'V755Unveil' })   -- stock BuildingCompletionJob; default on (kill switch v755_fix=false). V-751/V-756 are ACE-bound
_extend(INSTALL_VANILLA, { 'V938Fix', 'V180Ledge', 'V943Spin' })   -- V-938 on stock ComputePlanJob (v938_fix); V-936 is ACE-only (it pins ACE's run)
_extend(INSTALL_VANILLA, { 'V904Egress', 'V934Fix', 'V146Fix', 'V907Fix', 'V906Fix', 'V911Fix', 'V914Fix', 'V916Fix' })   -- V-904 through V-755's interval; V-146 on stock's sleep_on_ground; V-907 on stock ChunkPermits; V-911 on stock's plan job; V-916 on stock Chunk
_extend(INSTALL_VANILLA, { 'AStarCensus' })   -- read-only, default off (astar_census)
_extend(INSTALL_VANILLA, { 'HarnessPeaceful' })   -- harness only (harness_peaceful, refused without drive_rpc)
_extend(INSTALL_VANILLA, { 'V858Figures' })   -- V-858 figure registry (v858_fix); stock entities, ACE not required
_extend(INSTALL_VANILLA, { 'V1053Fix', 'V1052Fix', 'V1054Fix' })   -- V-1053/V-1052 stock harvest loop, V-1054 stock trap arming; ACE not required
_extend(INSTALL_VANILLA, { 'V1057Fix' })   -- V-1057 stock panic actions; ACE not required (V-1058 answers an ACE body and stays ACE-only)
_extend(INSTALL_VANILLA, { 'V1104Fix' })   -- V-1104 stock RestockDirector._is_errand_valid (:614-634) has the same 20 ms window
_extend(INSTALL_VANILLA, { 'V958Fix' })    -- V-958 stock SleepinessObserver.finish_sleeping; without ACE's asleep flag only the clear after each finish applies
_extend(INSTALL_VANILLA, { 'V1649TonicSleep' })   -- V-1649 the game's own Energy Tonic has the same fault
_extend(INSTALL_VANILLA, { 'V776Fix' })   -- V-776 still default poses (v776_fix); stock effect lists, ACE not required
_extend(INSTALL_VANILLA, { 'V928Fix' })   -- V-928 on stock CombatService (v928_fix)
_extend(INSTALL_VANILLA, { 'V923Fix' })   -- V-923 on stock ConversationService (v923_fix)
_extend(INSTALL_VANILLA, { 'V969Fix', 'V971Fix' })   -- V-969 on stock DefendMelee, V-971 on stock InitiateConversation (default off)
_extend(INSTALL_VANILLA, { 'V1618EffectTimer' })   -- V-1618 the same stock effects without ACE, before V1120Guards
_extend(INSTALL_VANILLA, { 'V1627DeadAiTg' })   -- V-1627 the game's own AI component, the same without ACE
_extend(INSTALL_VANILLA, { 'V1629WorkRefs' })   -- V-1629 the game's own component, the same without ACE
_extend(INSTALL_VANILLA, { 'V1626WallMove' })   -- V-1626 the game's own wall classes, the same without ACE
_extend(INSTALL_VANILLA, { 'V1631StaleFixture' })   -- V-1631 the game's own building service, the same without ACE
_extend(INSTALL_VANILLA, { 'V1633TraderContinue' })   -- V-1633 the game's own ReturningTrader, the same without ACE
_extend(INSTALL_VANILLA, { 'V1634PlaceTimer' })   -- V-1634 the game's own Place (the tag classes are ACE's)
_extend(INSTALL_VANILLA, { 'V1743PlaceCursor' })   -- V-1743 the same on the game's own summon stone step and Place, over V-1634
_extend(INSTALL_VANILLA, { 'V1750LadderOrder' })   -- V-1750 the same body without ACE
_extend(INSTALL_VANILLA, { 'V1635UnveilPos' })   -- V-1635 the game's own BuildingCompletionJob, the same without ACE
_extend(INSTALL_VANILLA, { 'V1120Guards' })   -- V-1120..V-1123 stock action bodies and radiant's EffectManager; ACE not required
_extend(INSTALL_VANILLA, { 'V1127Fix' })   -- V-1127 stock harvest loop (after V1052Fix above); ACE not required
_extend(INSTALL_VANILLA, { 'V1115Fix' })   -- V-1115 stock town alarm; ACE not required
_extend(INSTALL_VANILLA, { 'V1156Fix' })   -- V-1156 radiant's TimerController; ACE not required; after V049Fix above
_extend(INSTALL_VANILLA, { 'V1145Guards' })   -- V-1145 on stock create_camp_command and V-1147 on stock add_trait; V-1148 needs ACE and says so
_extend(INSTALL_VANILLA, { 'V1186Guards' })   -- V-1186, V-1187 and V-1189 on the stock bodies; V-1188 needs ACE and says so
_extend(INSTALL_VANILLA, { 'V1182Restart' })   -- V-1182 on the base game's own action
_extend(INSTALL_VANILLA, { 'V642Anim' })   -- V-642 default on: the base EffectTracks:__init copied with a per-path animation cache, reached from the first real effect
_extend(INSTALL_VANILLA, { 'V884Mask' })   -- V-884 the same without ACE
_extend(INSTALL_VANILLA, { 'V527Delay' })   -- V-527 the same without ACE
_extend(INSTALL_VANILLA, { 'V1581Citizen' })   -- V-1581 the same without ACE
_extend(INSTALL_VANILLA, { 'V1582Source' })   -- V-1582: the game's CollectionQuest post_activate (pinned); MPGate first
_extend(INSTALL_VANILLA, { 'V1194DoorCache' })   -- V-1194 on the stock door getter and set_following
_extend(INSTALL_VANILLA, { 'V1204DropWait' })   -- V-1204 with the base game's own storage search
_extend(INSTALL_VANILLA, { 'V1208DestroyRoute', 'V1209Census' })   -- V-1208 on the base game's stockpiles
_extend(INSTALL_VANILLA, { 'V1016ChaseHistory', 'V1214TracePrune' })   -- V-1016 on the base chase body (V-1013 and V-1008 pin ACE bodies)
_extend(INSTALL_VANILLA, { 'V1225AceLatent' })   -- the stock entity_forms_lib reader and the stock donation dialog exist without ACE; ACE parts report absent
_extend(INSTALL_VANILLA, { 'V1224LogWarn' })   -- the stock desires tracker's warn exists without ACE too
_extend(INSTALL_VANILLA, { 'V1227FloraOrphan', 'V1228TerrainRepeat', 'V1229WorldgenRelease', 'V1230PrimeTraits', 'V1231RosterCopies', 'V1234GenYield', 'V1235OverviewSums', 'NewgameTiming', 'V1238DailyReportPair' })   -- the same stock bodies without ACE
_extend(INSTALL_VANILLA, { 'V1155NanWatch' })   -- V-1155 the same read-only watch without ACE
_extend(INSTALL_VANILLA, { 'V1350RescueCancel' })   -- V-1350 the same wrapper without ACE
_extend(INSTALL_VANILLA, { 'V1512RedBox' })   -- V-1512 the same without ACE
_extend(INSTALL_VANILLA, { 'V1221SaveStrip' })   -- stock CommandsComponent; after V661Fix, which pins CommandsComponent before this adds activate
_extend(INSTALL_VANILLA, { 'V975Fix' })   -- V-975 on stock heal_entity's rating_fn (default off)
_extend(INSTALL_VANILLA, { 'V926Fix' })   -- V-926 on stock PopulationFaction (v926_fix); without ACE the music starts at any threat above 0
_extend(INSTALL_VANILLA, { 'V1042TerrainRoot' })   -- V-1042 on the game's own radiant.terrain helpers
_extend(INSTALL_VANILLA, { 'V1021Wins' })   -- without ACE only the three on the game's own bodies (V-1079, V-1084, V-1091); the four on ACE's functions report that ACE is not loaded
_extend(INSTALL_VANILLA, { 'V1281ChildGone' })   -- V-1281 on stock radiant.entities.remove_all_children (the same check raises in stock's remove_child)
_extend(INSTALL_VANILLA, { 'V1276Gone' })   -- V-1277 on stock PopulationFaction after V926Fix; V-1276 reports its copy as not installed without it
_extend(INSTALL_VANILLA, { 'V929Fix' })   -- V-929 on stock ChunkPermits (v929_fix)
_extend(INSTALL_VANILLA, { 'V950CampaignMap' })   -- V-950 on stock CampaignCategoryManager (v950_fix)
_extend(INSTALL_VANILLA, { 'V945Fix' })   -- V-945 on stock HappinessComponent (v945_fix)
_extend(INSTALL_VANILLA, { 'V621Fix', 'V611Fix' })   -- the same stock bodies without ACE
_extend(INSTALL_VANILLA, { 'V581Fix' })   -- V-581 the same radiant util without ACE
_extend(INSTALL_VANILLA, { 'V995Fix' })   -- V-995 the same stock realtime tracker without ACE
_extend(INSTALL_VANILLA, { 'V1348Trade' })   -- V-1349 on stock's pinned sell_next_items
_extend(INSTALL_VANILLA, { 'V1097World' })   -- the same stock bodies without ACE (stock evaporate, _mark_water_added and _create_water_body_internal accepted)
_extend(INSTALL_VANILLA, { 'V1282Stab' })   -- V-1302 on the game's JoinCombat
_extend(INSTALL_VANILLA, { 'V733Memory' })   -- V-752 on stock PopulationFaction; V-757 needs ACE and says so
_extend(INSTALL_VANILLA, { 'V1379Subjects' })   -- the same stock SubjectMatterComponent without ACE
_extend(INSTALL_VANILLA, { 'V1333AI' })   -- the same four stock bodies without ACE
_extend(INSTALL_VANILLA, { 'V1331World' })   -- the same stock teleportation and hydrology bodies without ACE (stock fill_links accepted)
_extend(INSTALL_VANILLA, { 'V1421LadderHandles' })   -- the stock Building drops its ladder requests without ACE too
_extend(INSTALL_VANILLA, { 'V1498TradeRequests' })   -- the stock Trade without ACE too
_extend(INSTALL_VANILLA, { 'V1496ClosedTrade' })   -- the stock Trade without ACE too
_extend(INSTALL_VANILLA, { 'V1516SkipFixture' })   -- the stock building plan without ACE too
_extend(INSTALL_VANILLA, { 'V1472EmptyLease' })   -- the stock lease component without ACE too
_extend(INSTALL_VANILLA, { 'V1672Ownerless' })   -- the stock lease component without ACE too
_extend(INSTALL_VANILLA, { 'V1519TrapSpawn' })   -- the game's trapping grounds without ACE too
_extend(INSTALL_VANILLA, { 'V1344TerrainRestore' })   -- the game's Building2 terrain restoration without ACE too
_extend(INSTALL_VANILLA, { 'V1157PlacedCount' })   -- the game's own ghost form counts through the same call
_extend(INSTALL_VANILLA, { 'V1392HappyStack' })   -- the stock happiness compile without ACE too
_extend(INSTALL_VANILLA, { 'V1495ChaseQuiet' })   -- the stock chase recalculation without ACE too
_extend(INSTALL_VANILLA, { 'V1478TalkPick' })   -- the stock conversation partner picks without ACE too
_extend(INSTALL_VANILLA, { 'V1470BumpIndex' })   -- the stock loose push without ACE too
_extend(INSTALL_VANILLA, { 'V1449RootedSkip' })   -- the stock building plan without ACE too (alone when V-184 is not installed)
_extend(INSTALL_VANILLA, { 'V1521Fix' })   -- the stock building jobs without ACE too
_extend(INSTALL_VANILLA, { 'V1543Fix' })   -- the stock building plan without ACE too
_extend(INSTALL_VANILLA, { 'V1527Fix', 'V1529Fix', 'V1530Fix', 'V1533Fix' })   -- the game's bait trap, loop action and formation walk without ACE too
_extend(INSTALL_VANILLA, { 'V1500Fix' })   -- the game's presence component without ACE too
_extend(INSTALL_VANILLA, { 'V1539Fix' })   -- the game's ladder check without ACE too
_extend(INSTALL_VANILLA, { 'V585TreeSize' })   -- the game's tree size threshold without ACE too
_extend(INSTALL_VANILLA, { 'V1601WaterfallSort' })   -- the game's waterfall order without ACE too
_extend(INSTALL_VANILLA, { 'V1604Teardown' })   -- the same teardown without ACE
_extend(INSTALL_VANILLA, { 'V1565ShepherdPark' })   -- the game's pasture collar without ACE too
_extend(INSTALL_VANILLA, { 'V1557TaskWait' })   -- the game's Task.wait without ACE too
_extend(INSTALL_VANILLA, { 'V1548Guards' })   -- the same guards on the stock bodies without ACE
_extend(INSTALL_VANILLA, { 'V1556Guards' })   -- V-1559 and V-1560 on the stock bodies; V-1563 needs ACE and says so
_extend(INSTALL_VANILLA, { 'V1569Guards' })   -- V-1569 and V-1570 on the stock bodies; V-1571 needs ACE and says so
_extend(INSTALL_VANILLA, { 'V1640Guards' })   -- the same two guards on the same stock bodies without ACE
_extend(INSTALL_VANILLA, { 'V1322SoundKeys' })   -- V-1322 on the base game: the turnip shooter's fire; the pairs whose source is ACE's are not armed
_extend(INSTALL_VANILLA, { 'V1541Guards' })   -- V-1541 on the stock body; V-1372 needs ACE and says so
_extend(INSTALL_VANILLA, { 'V576ConvReaction' })   -- V-576 on the base game: its DEFAULT_STAGES end with the reaction
_extend(INSTALL_VANILLA, { 'V1493InvKey' })   -- V-1493 the same stock service without ACE
_extend(INSTALL_VANILLA, { 'V1608QualityBonus' })   -- V-1608 the same stock function without ACE
_extend(INSTALL_VANILLA, { 'V1611FlatWander' })   -- V-1611 the same stock chain without ACE
_extend(INSTALL_VANILLA, { 'V1612MatView' })   -- V-1612 the same stock tracker and command without ACE
_extend(INSTALL_VANILLA, { 'V962UndeadPosture' })   -- V-962 the game's four undead maps without ACE
_extend(INSTALL_VANILLA, { 'V464StopDetach' })   -- V-464 the same stock HitStun without ACE
_extend(INSTALL_VANILLA, { 'V649OrcCamps' })   -- V-649 default on without ACE: no class slot; the lost group of three camps added to the cached encounter json
_extend(INSTALL_VANILLA, { 'V1693DeadFilters' })   -- V-1693 the game's own item catalog
_extend(INSTALL_VANILLA, { 'V1660LostFacility' })   -- V-1660 the game's own upgrade step
_extend(INSTALL_VANILLA, { 'V1659LostWater' })   -- V-1659 the game's own water list
_extend(INSTALL_VANILLA, { 'V1658LostTimers' })   -- V-1658 the game's two kittens and the travelling shop without ACE
_extend(INSTALL_VANILLA, { 'V1714ThinkGuard' })   -- V-1714 the same engine and the same AI component without ACE
_extend(INSTALL_VANILLA, { 'V1716NextThought' })   -- V-1716 the game's own thoughts and Loner without ACE
_extend(INSTALL_VANILLA, { 'V1740ThoughtMoment' })   -- V-1740 the game's own flight without ACE (its light has no step that rewards the dark)

local function _install_all(list)
   -- Diagnostic bisection for crash localisation (tools/reload_probe.ps1): mods.aoc.bisect_server = 'r<lo>-<hi>' installs
   -- only that 1-based slice of the list ('r0-0' installs none; the letter keeps the engine from reading a number).
   -- Unset installs every module; a malformed value is logged and installs every module.
   local lo, hi = 1, #list
   local spec = radiant.util.get_config('bisect_server', '')
   local a, b = tostring(spec):match('^%a*(%d+)%-(%d+)$')
   if a then
      lo, hi = tonumber(a), tonumber(b)
      log:always('BISECT server installs %d-%d of %d (%s .. %s)', lo, hi, #list, tostring(list[lo]), tostring(list[hi]))
   elseif spec ~= '' and spec ~= nil then
      log:always('BISECT server value ignored (%s %s); every module installs', type(spec), tostring(spec))
   end
   for i, name in ipairs(list) do
      local m = MODULES[name]
      if i < lo or i > hi then
         -- outside the bisection slice
      elseif m and type(m.install) == 'function' then
         m.install('server')
         require('lib.ace_pins').close()   -- a capture boot: the module's replaced slots end with it
      else
         log:always('INSTALL ERROR: module %s missing from MODULES table', tostring(name))
      end
   end
end

radiant.events.listen_once(radiant, 'radiant:game_loaded', function()
   aoc.k46.mark('game_loaded')
end)
radiant.events.listen_once(radiant, 'radiant:new_game', function()
   aoc.k46.mark('new_game')
end)

radiant.events.listen_once(radiant, 'stonehearth_ace:server:required_loaded', function()
   aoc.k46.mark('ace_required_loaded')
   if not _patches_enabled() then return end
   -- SP-only gate must arm before any sp-only fix installs (G-319 form).
   require('lib.mp_gate').install()
   -- Freeze TXN slot snapshots HERE: after ACE's monkey-patch phase,
   -- before the first owner install (R81: a module-load snapshot reads
   -- pre-ACE method slots and misclassifies them as foreign).
   require('lib.txn_registry').freeze_snapshots()
   -- code pins in place of the ACE version lock: the originals of every pinned slot, before the first install
   pcall(function() require('lib.ace_pins').prepass('server') end)
   _install_all(INSTALL_ACE)
   -- V-1264: from here on a mod that mixes its functions over a slot of an AOC fix is reported
   pcall(function() require('lib.late_mixin').install('server') end)
   require('lib.body_dump').report(log, 'server')
   require('lib.quiet_log').summary(log, 'server')
   -- Publish registered counters alongside the engine's own counter stream.
   -- Publish diagnostics only during telemetry or benchmark sessions.
   if require('lib.telemetry_gate').enabled() then
      PerfCounters.start()
   end
   ForceSpeed.start()   -- Disabled by default; save_pair.ps1 supplies the target.
end)

-- After every mod has loaded: detect ACE and start the state monitor.
-- ACE applies its monkey patches on radiant:required_loaded and then fires
-- stonehearth_ace:server:required_loaded -- the future patch hook for us.
radiant.events.listen_once(radiant, 'radiant:required_loaded', function()
   local ace = rawget(_G, 'stonehearth_ace')
   if ace then
      aoc.ace_detected = true
      local version_info = ''
      -- V301-EXEMPT: Failures are reported through the owning result channel.
      local ok, info = pcall(function()
         return radiant.resources.load_json('/stonehearth_ace/version.json')
      end)
      if ok and type(info) == 'table' then
         version_info = string.format(' (%s %s)', tostring(info.branch or '?'), tostring(info.version or '?'))
         -- Include the observed ACE version in benchmark environment evidence.
         aoc.ace_version = tostring(info.version or '?')
         aoc.ace_branch = tostring(info.branch or '?')
      end
      log:always('ACE detected%s -- patches will target ACE variants', version_info)
   else
      log:always('ACE not present -- patches will target vanilla')
      if not _patches_enabled() then return end
      -- SP-only gate must arm before any sp-only fix installs (G-319 form).
      require('lib.mp_gate').install()
      -- G-638 p2: the vanilla branch must freeze TXN slot snapshots
      -- too (no ACE monkey-patch phase here, but probes still require
      -- a frozen stock base before the first owner install).
      require('lib.txn_registry').freeze_snapshots()
      _install_all(INSTALL_VANILLA)
      pcall(function() require('lib.late_mixin').install('server') end)   -- V-1264
      require('lib.body_dump').report(log, 'server')
      require('lib.quiet_log').summary(log, 'server')
      if require('lib.telemetry_gate').enabled() then
         PerfCounters.start()
      end
      ForceSpeed.start()   -- Disabled by default; save_pair.ps1 supplies the target.
   end
end)

local _world_poll = nil
if require('lib.telemetry_gate').enabled() then
   _world_poll = radiant.set_realtime_interval('aoc world poll', 2000, function()
      -- V301-EXEMPT: Failures are reported through the owning result channel.
      local ok, has_world = pcall(function()
         return stonehearth.town ~= nil
            and stonehearth.town:get_town('player_1') ~= nil
      end)
      if ok and has_world then
         _world_poll:destroy()
         _world_poll = nil
         -- This global player_1 check is a diagnostic signal only. Adaptive
         -- release uses the separate per-session readiness RPC.
         aoc.world_ready = true
         aoc.k46.mark('town_player_1')
         log:always('world detected -- starting state monitor and benchmark hooks')
         if StateMonitor.should_start() then   -- V-850: telemetry and benchmark sessions only
            StateMonitor.start()
         end
         Benchmark.on_new_game()
      end
   end)
end

-- Play-session reporter (gate mods.aoc.play_report, default OFF; the
-- play-session lane, tools/play_session.ps1). Normal play has no benchmark
-- window, so the modules that only summarize at aoc:benchmark:complete
-- would leave no judgeable rows. Same world-poll form as above (a realtime
-- interval created at load survives into the world): 90 s after the town
-- exists and every five minutes after that, print one PLAY REPORT row and
-- each listed module's zero-argument report(). Telemetry-quiet when off.
if radiant.util.get_config('play_report', false) == true then
   local PLAY_REPORTERS = { 'V222Sleep', 'V455Fix', 'V470Teardown', 'MassCensus', 'V352Broker', 'V221Hub', 'V460Fix', 'V483Fix', 'V484Diag', 'CraftGapDiag', 'MineThrashDiag' }
   local _play_n = 0
   local function _play_report(tag)
      _play_n = _play_n + 1
      local now = 0
      pcall(function() now = radiant.gamestate.now() end)
      log:always('PLAY REPORT n=%d tag=%s game_ms=%d', _play_n, tag, now)
      for _, key in ipairs(PLAY_REPORTERS) do
         local m = MODULES[key]
         if m and type(m.report) == 'function' then
            -- V301-EXEMPT: a reporter must never take the session down.
            local ok, err = pcall(m.report)
            if not ok then log:always('PLAY REPORT %s error: %s', key, tostring(err)) end
         end
      end
   end
   local _play_poll = nil
   _play_poll = radiant.set_realtime_interval('aoc play poll', 2000, function()
      local ok, has_world = pcall(function()
         return stonehearth.town ~= nil and stonehearth.town:get_town('player_1') ~= nil
      end)
      if ok and has_world then
         _play_poll:destroy()
         _play_poll = nil
         radiant.set_realtime_timer('aoc play report first', 90000, function() _play_report('t+90s') end)
         radiant.set_realtime_interval('aoc play report', 300000, function() _play_report('periodic') end)
      end
   end)
end

require('lib.test_modules').done('server')
return aoc
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 5dcfb903
