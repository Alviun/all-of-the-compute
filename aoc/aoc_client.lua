-- Client entry point for render, UI, telemetry and compatibility patches.

-- V-1369: the test modules below load through lib/test_modules (left out outside a test session).
require('lib.test_modules').begin()

-- V-429 require census (gate v429_census, default OFF). The client is
-- measured SEPARATELY from the server (G-538): it runs its own entry in
-- its own Lua host with its own empty module cache, so folding the two
-- together would hide which host actually pays what.
local _v429c = nil
do
   -- V301-EXEMPT: a census must never be able to stop the mod loading.
   pcall(function()
      if radiant.util.get_config('v429_census', false) ~= true then return end
      local RC = require 'lib.require_census'
      if RC.start() then _v429c = RC end
   end)
end

-- Fix status for Advanced Settings (kill switch fix_status=false): records the PATCH rows written from here on.
-- V301-EXEMPT: the module catches its own faults; a failure here must never stop the mod from loading.
pcall(function() require('lib.fix_status').install('client') end)

-- V-177 pre-init probe (gate v177_probe, default OFF): does the client
-- BuildingClientService already exist when AOC's client script loads? If
-- not, a load-time class patch can still reach _collect_default_templates
-- before initialize; if yes, only an upstream/pre-init route can (VERIFIED
-- V-177). One row per boot, read-only.
pcall(function()
   if radiant.util.get_config('v177_probe', false) ~= true then return end
   local sh = rawget(_G, 'stonehearth')
   local has = sh and rawget(sh, 'building') ~= nil
   require('lib.quiet_log').wrap(radiant.log.create_logger('v177')):always('V177PROBE aoc_client load: stonehearth.building exists=%s', tostring(has))
end)

-- V-785: the module ran inside the client catalog build (catalog_scripts mixinto), before this entry; this only logs
-- its bounded receipt (census/digest rows only under their harness gates).
pcall(function()
   local m = require 'patches.v785_catalog'
   m.report('client')
   local sh = rawget(_G, 'stonehearth')
   local svc = sh and rawget(sh, 'catalog_client')
   m.report_digest('client', svc and svc._sv and svc._sv.catalog)
end)
-- V-1124: the catalog this session built is written as a record, or the record it came from is reported
pcall(function()
   local m = require 'patches.v1124_catalogrecord'
   local sh = rawget(_G, 'stonehearth')
   local svc = sh and rawget(sh, 'catalog_client')
   m.finish('client', svc and svc._sv and svc._sv.catalog)
end)
pcall(function()
   local m = require 'patches.v529_matsubsets'
   m.report('client')
end)

local PerfMonitor = require 'monitor.perf_monitor'
local GcTuning = require 'patches.gc_tuning'
local Bugfixes = require 'patches.bugfixes'
local ClientMusic = require 'patches.client_music'
local ClientWeather = require 'patches.client_weather'
local V570Client = require 'patches.v570_client_wins'
local V110Client = require 'patches.v110_client'
local V120Client = require 'patches.v120_client'
local V667Stairs = require 'patches.v667_stairsgravity'   -- V-667 stairs widget ignore_gravity on mob (client-local, v667_fix)
local V220Client = require 'patches.v220_client'
local V470Client = require 'patches.v470_client'
local RenderCensus = require('lib.test_modules').load('patches.render_census')
local LoadAllocProf = require('lib.test_modules').load('patches.loadalloc_prof')   -- research: Lua heap and engine memory profile at radiant:game_loaded (loadalloc_prof, default off)
local V580Client = require 'patches.v580_client'
local V139Census = require 'patches.v139_census'
local V191Client = require 'patches.v191_client'
local V191Ledger = require 'patches.v191_ledger'
local V139Cell = require('lib.test_modules').load('patches.v139_cell')
local V116Cell = require('lib.test_modules').load('patches.v116_cell')
local V142Pattern = require 'patches.v142_pattern'
local V115Cell = require('lib.test_modules').load('patches.v115_cell')
local V138FieldNodes = require 'patches.v138_fieldnodes'
local V062Fix = require 'patches.v062_fix'
local V117Fishtrap = require 'patches.v117_fishtrap'
local V137Heatmap = require 'patches.v137_heatmap'
local V171Fixture = require('lib.test_modules').load('patches.v171_fixture')
local V272Cursor = require 'patches.v272_cursor'
-- V-343 is owned SOLELY by v343_roof_visibility (the contracted
-- new-before-old/orphan-ledger form with the G-361 handle-identity
-- STOP). A pre-destroy duplicate (v343_roofvis) built 2026-08-23 ran
-- default-on in boots 5-7 (its V343CELL PASS 4/4 + freed_old=4 lines
-- there belong to the retired duplicate) and was consolidated away
-- per C-369/G-418 the same day.
local V342Census = require('lib.test_modules').load('patches.v342_census')
local V152Census = require('lib.test_modules').load('patches.v152_census')
local V382Combatmusic = require 'patches.v382_combatmusic'
local V384V386Census = require('lib.test_modules').load('patches.v384_v386_census')
local BootProbe = require('lib.test_modules').load('patches.boot_probe')
local V282Widget = require 'patches.v282_widget'
local V343Roof = require 'patches.v343_roof_visibility'
local XrayFallback = require 'patches.xray_fallback'
local V1562Portrait = require 'patches.v1562_portraitzone'
local V1600Hover = require 'patches.v1600_hoverterrain'
local V181Toast = require 'patches.v181_toast'
local V070PatternBound = require 'patches.v070_patternbound'
local TemplateDepGuard = require 'patches.template_dep_guard'
local V283Census = require('lib.test_modules').load('patches.v283_census')
local V363Census = require('lib.test_modules').load('patches.v363_census')
local V364Census = require('lib.test_modules').load('patches.v364_census')
local V363Fix = require 'patches.v363_fix'
local V1209Census = require('lib.test_modules').load('patches.v1209_census')
local V364Fix = require 'patches.v364_fix'
local V394Census = require('lib.test_modules').load('patches.v394_census')
local V269NameOverlay = require 'patches.v269_nameoverlay_lazy'
local V403Fix = require 'patches.v403_roofshape'
local V365Fix = require 'patches.v365_rotatefix'
local V521Fix = require 'patches.v521_fixturedirection'
local V469Fix = require 'patches.v469_terrainready'
local V495Fix = require 'patches.v495_templatesave'
local V488Fix = require 'patches.v488_selectedstage'
local V181BFix = require 'patches.v181b_presence_nonnpc'
local V286Ruler = require 'patches.v286_rulerrebuild'

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('main'))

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
   gc = GcTuning,
   bugfixes = Bugfixes,
   _ui_watch = { game_joined = false, ui_ready = false },
}

log:always('All Of The Compute (AOC) v%s (client) loading -- built and tested with ACE 0.9.6.23b', MOD_VERSION)

-- V-429: the client's own pre-log require window, reported under its
-- own tag so it is never folded into the server's.
do
   -- V301-EXEMPT: reporting must never be able to stop the load.
   pcall(function()
      if _v429c == nil then return end
      _v429c.stop()
      _v429c.report(log, tonumber(radiant.util.get_config('v429_top_n', 15)) or 15, 'client')
   end)
end

-- The watchdog may heal only after the engine's normal game-joined event.
radiant.events.listen(radiant, 'radiant:client:game_joined', function()
   aoc._ui_watch.game_joined = true

   -- Route repair is patch behavior and must stay off in stock mode. The
   -- watchdog bookkeeping above only records state and remains harmless.
   -- Keep the native config result in a local instead of tail-calling it.
   local enabled = radiant.util.get_config('patches_enabled', true)
   if enabled == false then
      return
   end
   -- own kill switch (mods.aoc.ui_route_reassert=false), V-815 localisation
   local reassert = radiant.util.get_config('ui_route_reassert', true)
   if reassert == false then
      return
   end

   -- Reapply the current route after join. Do not force `game`, because camp
   -- placement may legitimately remain on shell/select_game_story.
   radiant.set_realtime_timer('aoc ui route re-assert', 5000, function()
      -- V301-EXEMPT: Failures are reported through the owning result channel.
      pcall(function()
         local data = _radiant.client.get_ui_route_datastore():get_data()
         if data and data.route and data.route ~= '' then
            radiant.ui.navigate(data.route, data.options)
         end
      end)
   end)
end)

-- Direct-load boots (benchmark worlds) can emit game_joined before this
-- client VM registers the listener, leaving the watchdog gate false in a
-- de-facto joined game (proven 2026-08-24: route='game', joined=false).
-- Reconcile once from the engine route -- it is set to 'game' only by
-- the join path itself, so this records history, never invents it.
radiant.set_realtime_timer('aoc ui_watch joined reconcile', 15000, function()
   if aoc._ui_watch.game_joined then
      return
   end
   -- V301-EXEMPT: read-only reconcile; failure just leaves the flag false.
   pcall(function()
      local data = _radiant.client.get_ui_route_datastore():get_data()
      if data and type(data.route) == 'string' and data.route:find('game', 1, true) == 1 then
         aoc._ui_watch.game_joined = true
      end
   end)
end)

-- Start monitors only for telemetry or benchmark sessions.
if require('lib.telemetry_gate').enabled() then
   PerfMonitor.start('client')
end
require('monitor.res_probe').install('client')   -- diagnostic, gate res_probe (default off)
require('monitor.frame_meter').install()          -- diagnostic load-hitch meter, gate frame_meter (default off, silent)
require('monitor.widget_cost').install()          -- diagnostic build-widget cost meter, gate widget_cost (default off, silent)
GcTuning.install('client')
-- Catalog loading completes before this entry point; see the server entry.

-- The client receives only VM-local fixes. Install after all client monkey
-- patches so later mixins cannot replace the entity-liveness guard.
-- Install after ACE has finished client monkey patching.
local function _patches_enabled()
   -- Never tail-call get_config: it resolves the mod name at fixed stack level
   -- 3 (util.lua:228-233), and a tail call removes the required frame.
   local enabled = radiant.util.get_config('patches_enabled', true)
   return enabled
end

-- V-763: 64-bit guidance and the session record start as early as the client runs (title-screen crashes count
-- too); own kill switch mods.aoc.crash_guard=false.
if _patches_enabled() then require('lib.crashguard').install() end
-- V-1133: the title screen is drawn at a bounded frame rate (kill switch mods.aoc.v1133_fix=false; mods.aoc.menu_fps).
-- Installed at client start: the title screen is up before any world, and the module prints its own SKIPPED rows.
require('patches.v1133_menucap').install('client')
-- V-1542: the client writes a row when the server has not answered it for 30 s (kill switch mods.aoc.v1542_fix=false).
if _patches_enabled() then pcall(function() require('patches.v1542_stallwatch').install('client') end) end
-- V-174 / V-230: two clears that the next pass overwrites are left out of the HQ pipeline (the pipeline file holds them in
-- stages off by default); this puts them back for a kill switch or the baseline mode, and prints its own rows.
require('patches.v230_clears').install('client')
-- V-229: the anti-aliasing keeps its edges in bytes instead of floats (the HQ pipeline file); this draws the game's own
-- stage again for a kill switch or the baseline mode, and prints its own rows.
require('patches.v229_smaaedges').install('client')
-- V-1347: a vine whose drawn faces did not change keeps its face models (kill switch mods.aoc.v1347_fix=false; ACE).
if _patches_enabled() then pcall(function() require('patches.v1347_vinekeep').install('client') end) end
-- V-140: a remote player's unchanged box selection and ghost are not rebuilt (kill switch mods.aoc.v140_fix=false; MP).
if _patches_enabled() then pcall(function() require('patches.v140_presencekeep').install('client') end) end
-- V-1365: LostEms' catalog skin scan from a record (kill switch mods.aoc.v1365_fix=false; only with LostEms 4.2.1).
-- Installed at client start: it must be armed before LostEms' own script registers its radiant:init.
if _patches_enabled() then require('patches.v1365_lostemsskin').install('client') end
-- V-1197: the host microsecond clock read whole across its 71.6-minute wrap (kill switch mods.aoc.v1197_fix=false)
require('lib.clock_us').install('client')

-- V-438 v2 (G-580): the LIVE BuildingVision singleton's two exact
-- handle fields are the adoption seam, so the module installs at the
-- normal required_loaded point below -- no pre-init hook needed.

radiant.events.listen_once(radiant, 'stonehearth_ace:client:required_loaded', function()
   if not _patches_enabled() then return end
   -- Freeze TXN slot snapshots after ACE's client monkey-patch phase,
   -- before the first owner install (mirrors the server chain).
   require('lib.txn_registry').freeze_snapshots()
   -- code pins in place of the ACE version lock: the originals of every pinned slot, before the first install
   pcall(function() require('lib.ace_pins').prepass('client') end)
   Bugfixes.install('client')
   ClientMusic.install('client')
   ClientWeather.install('client')
   V570Client.install('client')   -- Install before the later sky-frame gate.
   require('patches.v676_fog2target').install('client')   -- V-676 a weather transition blends fog2 toward the next sky (stock SkyRenderer); default off until Alviun has seen it (v676_fix=true opts in).
   V110Client.install('client')
   V120Client.install('client')
   require('patches.thought_icon_guard').install('client')   -- Bubbles whose icon URI no longer resolves show without icon instead of a native error (client-local); default on (kill switch thought_icon_guard=false).
   require('patches.v728_cosmeticready').install('client')   -- V-728 a cosmetic child renderer made before the terrain is ready waits for terrain_ready once and gives the wait up when destroyed (stock renderer); default on (kill switch v728_fix=false).
   V667Stairs.install('client')
   require('patches.v1544_plancopies').install('client')   -- V-1544 the building plan's hidden copies of fixtures drop their still default effect (kill switch v1544_fix=false; client-local)
   require('patches.v1674_merchantwishes').install('client')   -- V-1674 five wares a merchant may ask for are for sale to that merchant (kill switch v1674_fix=false; marks the client's own catalog before the shop window reads it)
   require('patches.v1746_geardata').install('client')   -- V-1746/V-1748 the tooltip shows the corrected value and heat protection (kill switches v1746_fix=false, v1748_fix=false; the client's own catalog)
   V220Client.install('client')
   require('patches.v995_realtime_clock').install('client')   -- V-995 (CR-783): the client's own realtime tracker keeps its timers when the clock steps back at the 2^32 ms uptime wrap (kill switch v995_fix=false; client-local, no MP gate)
   require('patches.v1531_heattown').install('client')   -- V-1531 ACE's ore and appeal heatmaps read an unreadable town reference as no town (kill switch v1531_fix=false; client-local)
   require('patches.v461_client').install('client')   -- V-461 heartbeat (default off).
   require('patches.v451_saveleg').install('client')   -- V-451 M3 save leg (default off).
   -- v360_session_guard retired (G-740): it cannot repair a boolean the degraded
   -- encoder drops later and its `(raw == true)` coercion fabricates false from
   -- every unknown form. The file stays on disk as historical evidence; the
   -- exact repair is the client-side v360_host_fix.js.
   V470Client.install('client')   -- Weather-anchor cleanup.
   V117Fishtrap.install('client')   -- HUD-gated fish trap trace; default on. Before the census wrap.
   V137Heatmap.install('client')   -- Lossless heatmap phase 1; default on.
   -- Client TXN fault matrix (gate v302_matrix, default off): drives
   -- the client-VM registry entries (v137_fix). Run matrix legs with
   -- the owner gates OFF so the matrix owns every install.
   require('lib.test_modules').load('patches.v302_matrix').install('client')
   require('patches.v438_camera').install('client')   -- V-438 v2: late adoption on the live singleton.
   require('patches.v1042_terrainroot').install('client')   -- V-1042 the two terrain helpers test the root's key instead of walking the entity map; default on (kill switch v1042_fix=false)
   require('patches.v1102_cutkeep').install('client')   -- V-1102 a mining zone's unchanged terrain cut is not written again (ACE's renderer body); default on (kill switch v1102_fix=false)
   require('patches.v552_fixtureretry').install('client')   -- V-552 FixtureWidget retires its pending owner retries on destroy (client-local); default on since its fix/control cells (G-1033, C720; kill switch v552_fix=false).
   require('patches.v535_filteredtrace').install('client')   -- V-535 certified client grid-location filters dispatch without a per-change result table (client-local); default off (v535_fix).
   require('patches.v528_xzformat').install('client')   -- V-528 XZ selector endpoint resolution skips discarded spam formatting while spam is off (client-local); default on, kill switch v528_fix=false.
   require('patches.v616_encountermusic').install('client')   -- V-616 encounter music as a full snapshot incl. nil with one owned GM trace; default on since its fix/control cells (C720; kill switch v616_fix=false). After V-384: binds its destroy wrapper by identity.
   require('patches.v152_decoration_key').install('client')   -- V-152 DecorationTool placement key; default off.
   require('patches.v588_boxmove').install('client')   -- V-588 box-move terminal forwarding (client-local); default on since its fix/control cells (C720; kill switch v588_fix=false).
   require('patches.v290_clientgate').install('client')   -- V-290 presence update call gated to its requested 33 ms (client-local); default on since its fix/control cells 2026-10-11 (C720; kill switch v290_client_gate=false). Before server_ready creates the timer.
   require('patches.v519_stairsrotate').install('client')   -- V-519 stairs tool rotate-left turns -90 (client-local); default off.
   require('patches.v723_hilightzero').install('client')   -- V-723 the last hilight release removes the entity's count (client-local); default on (kill switch v723_fix=false).
   require('patches.v729_partyhilight').install('client')   -- V-729 a destroyed party renderer releases its own hilights, the editor forgets a removed selection (client-local); default on (kill switch v729_fix=false).
   require('patches.v896_modelskeep').install('client')   -- V-896 named extra models with unchanged build inputs keep their nodes (client-local); default on (kill switch v896_fix=false).
   require('patches.v562_firstping').install('client')   -- V-562 the first ping after an empty signal snapshot is shown (client-local); default on (kill switch v562_fix=false).
   require('patches.v1713_pinghandoff').install('client')   -- V-1713 a new ping keeps its arrow when the one before it runs out (client-local; after V-110's part of the same service); default on (kill switch v1713_fix=false).
   require('patches.v662_skylabel').install('client')   -- V-662 the snow and chilly rain skies dim through the afternoon instead of jumping at 20:00 (client-local); default on (Alviun 2026-11-03; kill switch v662_fix=false).
   require('patches.v1003_hshadow').install('client')   -- V-1003 AOC shadows: sun, lamps and fires shadowed from the height map, no engine shadow maps (client-local render stages); off by default in 0.96.4, on since 0.96.5 (Alviun 2026-11-08; kill switch v1003_fix=false).
   require('patches.v1256_lod0').install('client')   -- V-1256 the scene drawn once at LOD 0 instead of in two LOD slices and a cross-fade pass (client-local render stages; needs ACE and the deferred renderer); default on (kill switch v1256_fix=false).
   require('lib.test_modules').load('patches.v137_census').install('client')   -- V-137 read-only heatmap census; default off (v137_census). After V137Heatmap: v137 pins _update_tiles.
   require('patches.v1111_xraycycle').install('client')   -- V-1111 x-ray/slice visibility test: a cycle through a parent hop is cut; default on (v1111_fix).
   require('patches.v520_previewhole').install('client')   -- V-520 client half: a template preview keeps the hole of its stairs (template_utils.load_template_as_temp/load_template_data, TempBuilding.add_data); default on (kill switch v520_preview_fix=false). Before the seam census and the V-348 guard: both wrap the same slot afterwards and stay outermost.
   require('patches.v1731_tmplshape').install('client')   -- V-1731 a held house template asks the engine with its shape merged once (client-local); default on (kill switch v1731_fix=false); after V-520's client half
   require('patches.v1732_slicewalk').install('client')   -- V-1732 the slice view and x-ray hide and show the town over a few frames (client-local); default on (kill switch v1732_fix=false); after V-1111, which pins the class
   require('patches.v803_leanview').install('client')   -- V-803 the slice view and x-ray keep nothing per object while they are off (client-local); default on (kill switch v803_fix=false); after V-1732, whose methods it stands on
   require('lib.test_modules').load('patches.mass_seam_census').install('client')   -- mass-test seam counters (client seams); default off.
   require('lib.test_modules').load('patches.v153_census').install('client')   -- V-153 read-only census, client half (preview drags); default off (v153_census)
   -- V-447 must wrap OUTERMOST on SkyRenderer._update (after
   -- V110Client's e8 frame gate above) so the skip contract holds.
   local V447M = require('patches.v447_lowqwater')
   V447M.install('client')   -- V-447 lowq-water ambient continuity; default off.
   V447M.run_cell('client') -- V-447 source cell (gate v447_cell, default off).
   require('patches.v1274_waterpass').install('client')   -- V-1274 the water's sky light in one pass instead of one geometry pass per light (follows V-1001's mix; AOC's HQ pipeline and water material); kill switch v1274_fix=false.
   require('patches.v1001_watermix').install('client')   -- V-1001 high-quality water lit by the sun and the moon together at dawn and dusk; default on (v1001_fix). After V-447: it sits outermost on SkyRenderer._update and accepts V-447's or V-110's wrapper below it.
   require('patches.sun_noontilt').install('client')   -- the sun and the moon pass beside the zenith so midday shadows stay; default on (sun_noon_tilt). After V-1001: that module takes _light_angles only from the stock body, this one sits outside its pass-through, so the water and both kinds of shadows follow the same tilted light.
   require('patches.v1113_honeylight').install('client')   -- V-1113 ACE's honey dims and takes the tint of the sky light instead of staying at full brightness; default on since Alviun judged the before/after pictures 2026-11-19 (kill switch v1113_fix). After V-1001: outermost on SkyRenderer._update.
   require('patches.v1511_skyfade').install('client')   -- V-1511 AOC's sun shadow fades out and in while the sun and the moon swap instead of turning round in one frame; default on, no settings row (kill switch v1511_fix=false). After V-1113: outermost on SkyRenderer._update.
   require('patches.v1112_camera').install('client')   -- V-1112 client half: reports the camera to the server for the water plants in view; default on (v1112_fix); no class slot.
   require('patches.v1610_farrest').install('client')   -- V-1610 client half: the player's selection goes to the server so a selected poyo stays awake; only with the option on (v1610_fix, default off).
   require('patches.v1619_gcstep').install('client')   -- V-1619 the client GC works in smaller steps (step multiplier 40, memory guard); default on (v1619_fix); after gc_tuning, which owns the settings when on
   -- V-445 order law: the cell captures each renderer's RAW
   -- _update_time before the fix wraps it (red stock control), and
   -- runs its arms after the fix is in place.
   local V445CellM = require 'patches.v445_cell'
   V445CellM.capture('client')
   require('patches.v445_midnight').install('client')   -- V-445 weather-deadline midnight fix; default off.
   V445CellM.install('client')   -- V-445 pure source cell; default off.
   V342Census.install('client')   -- Structure double-node rebuild census; disabled by default.
   require('lib.test_modules').load('patches.cr346c_census').install('client')   -- CR-346 V-1037 contained wilderness sample census; disabled by default.
   require('patches.v1045_render').install('client')   -- V-1045 ordinary-view water from its own region, V-1046 an unchanged waterfall outline kept while the effect is not due, V-1346 display furniture stops filling slots after one search finds every item shown (stock water/waterfall renderers, ACE's or stock's storage _update; pinned bodies); kill switches v1045_fix, v1046_fix, v1346_fix. Before cr346w_census: that census wraps the same two water slots when enabled.
   require('lib.test_modules').load('patches.cr346w_census').install('client')   -- CR-346 V-1045/V-1046 water region parity and waterfall repeat census; disabled by default.
   require('lib.test_modules').load('patches.cr346m_census').install('client')   -- CR-346 V-1102 unchanged mining-zone terrain cut census; disabled by default.
   V152Census.install('client')   -- Decoration tool per-event preview census; disabled by default.
   V382Combatmusic.install('client')   -- Owned combat-end music timer; disabled by default.
   V384V386Census.install('client')   -- Clock-trace overwrite census; disabled by default.
   RenderCensus.install('client')   -- Optional render census; disabled by default.
   LoadAllocProf.install('client')   -- research probe; default off
   V580Client.install('client')   -- Harvest census; disabled by default.
   V139Census.install('client')   -- Widget render-key census; disabled by default.
   V139Cell.install('client')   -- V-139 exact-body-cell; disabled by default.
   V116Cell.install('client')   -- V-116 exact-body-cell; disabled by default.
   V142Pattern.install('client')   -- V-142 shared PatternXZ frame handle; default on.
   require('lib.ace_pins').close()   -- a capture boot: this module's replaced slots end here
   V115Cell.install('client')   -- V-115 exact-body-cell; disabled by default.
   V138FieldNodes.install('client')   -- V-138 identical node-list gate; default on.
   require('lib.ace_pins').close()   -- a capture boot: this module's replaced slots end here
   require('patches.v819_dirtreuse').install('client')   -- V-819 field dirt nodes rebuilt only where the model changes; after V-138 (it pins the helper); default on.
   require('lib.ace_pins').close()
   V062Fix.install('client')   -- Lazy pathfinder debug pipe; default on.
   V191Client.install('client')   -- V-191 flag-change consumer hook; default on.
   V191Ledger.install('client')   -- V-191 flip->payload->draw frame ledger; default off (G-498).
   V272Cursor.install('client')   -- V-272 cursor/target cache assignment; default on.
   V171Fixture.install('client')   -- V-171 regression fixture; disabled by default.
   BootProbe.install('client')   -- Sacrificial one-shot; disabled by default.
   V282Widget.install('client')   -- V-282 hoisted mouse reads; default on (kill switch v282_fix=false), respects the patches_enabled master.
   require('patches.v793_footprint').install('client')   -- V-793 fixture footprints without a render entity are not created at the world root (client-local); kill switch v793_fix=false, census v793_census.
   V343Roof.install('client')   -- V-343 abandoned roof visibility handle; default off.
   XrayFallback.install('client')   -- V-410 in x-ray a building without standing walls keeps its roof (xray_fallback, default off); after V-343, wraps it.
   V1562Portrait.install('client')   -- V-1562 a portrait of an entity without render info is left empty (v1562_fix, default on); ACE's _stage_scene pinned.
   V1600Hover.install('client')   -- V-1600 the cursor hover skips its unread terrain classification (v1600_fix, default on); the game's _on_frame pinned.
   V181Toast.install('client')   -- V-181 no synthetic gain toast on offset init; default off (ACE body).
   V070PatternBound.install('client')   -- V-070 bounded PatternXZ render scan; default off (ACE body).
   TemplateDepGuard.install('client')   -- Readable missing-mod template errors; default off (ACE lib target).
   V283Census.install('client')   -- V-283 hover formatting census; default off (ACE body).
   V363Census.install('client')   -- V-363 identical-region census; default off.
   V364Census.install('client')   -- V-364 identical-snapshot census; default off (ACE body).
   V363Fix.install('client')   -- V-363 snapshot-memo fix; default off.
V1209Census.install('client')   -- V-1209 census of StockpileRenderer:_update time and kept zone nodes (v1209_census, default off; cells only)
   V364Fix.install('client')   -- V-364 snapshot-memo fix; default off (ACE body).
   V394Census.install('client')   -- Xray camera-listener census; default off.
   V269NameOverlay.install('client')   -- V-269 monotone-lazy overlay traces; default off (ACE body).
   require('patches.v1041_nameoverlay').install('client')   -- V-1041 a name tag is rebuilt only when its name, height or visibility changes (ACE's _update_name_overlay pinned 99-150; client-local); default on (kill switch v1041_fix=false). V-269 replaces initialize, this wraps the update.
   V403Fix.install('client')   -- V-403 roof shape reuse; stock lib, drives the client roof tool/preview; default on since 2026-09-05.
   V365Fix.install('client')   -- V-365 wall paint/hole rotation; stock lib, drives the client rotation preview; default on.
   V521Fix.install('client')   -- V-521 fixture direction copied before the shared rotation helper; stock lib, drives the client preview; default on (G-957).
   require('patches.v516_firstpred').install('client')   -- V-516 first-match predecessor (stock lib, client tool previews); default on since its cells (C720; kill switch v516_fix=false).
   require('patches.v558_inputquery').install('client')   -- V-558 build editor capture: native non-left-down events return after the tool guard; default on since its fix/control cells (kill switch v558_fix=false; census v558_census with the kill switch).
   V469Fix.install('client')   -- V-469 ClientBuilding terrain_ready one-shot retired on destroy; stock class, default on.
   V495Fix.install('client')   -- V-495 template save keeps the requested building identity; stock client service, default on.
   V488Fix.install('client')   -- V-488 HQ Selected stage gated on the primary selection; stock client service, default on.
   V181BFix.install('client')   -- V-181B stock is_non_npc answers false for a player without a presence entry; stock client service, default on.
   V286Ruler.install('client')   -- V-286 ruler render-node reuse; ACE body, default on since 0.89.0 (kill switch v286_fix=false).
   require('patches.v805_perfrender').install('client')   -- V-805 opt-in performance shadows / no distance fog (client-local settings, default off); after V570Client's add_celestial wrapper.
   require('patches.v817_shadowskip').install('client')   -- V-817 a structure keeps its shadow node across vision switches when its inputs are unchanged (client-local); kill switch v817_fix=false.
   require('patches.v1503_wholeshadow').install('client', require('patches.v1003_hshadow').wanted())   -- V-1503 the whole building casts AOC's shadows: its shadow node stands at its exact location (over V-817's wrapper); kill switch v1503_fix=false.
   require('patches.v1737_stillview').install('client')   -- V-1737 trees, crops and furniture that neither show nor shade the picture are not drawn (client-local); default on (kill switch v1737_fix=false).
   require('patches.v858_offscreen').install('client')   -- V-858 opt-in perf_offscreen_figures (part of the Graphics performance preset; reads V-805's options); kill switch v858_fix=false.
   require('patches.v931_erroroutline').install('client')   -- V-931 a stuck building outlined in thin red on its visible edges instead of a strobing glow (stock renderer, ACE leaves it); default on since Alviun accepted the look (kill switch v931_fix=false).
   require('patches.v939_stackedplace').install('client')   -- V-939 the placement cursor refuses a spot that already holds the same item, placed or ordered (post-filter on ACE's _location_filter or V-283's replica, so after V-283); default off (v939_fix=true opts in).
   require('patches.v559_placerfresh').install('client')   -- V-559 the placer's envelope check tests the spot under the mouse, not the cursor's previous spot (outermost on _location_filter, so after V-939); kill switch v559_fix=false.
   require('patches.v993_weatheranchor').install('client')   -- V-993 the camera weather anchor is not moved to the place it already stands (ACE _on_weather_changed + radiant move_to_absolute); kill switch v993_fix=false.
   require('patches.aoc_weather').install('client')   -- AOC weather: rain, snow, blizzards, thunderstorms and hail by one GPU pass instead of particles (wraps _on_weather_changed after V-993, which pins the original body); kill switch gpu_weather=false
   require('patches.v999_camerapan').install('client')   -- V-999 no keyboard-pan vector math on frames without a pan key (stock camera controller); kill switch v999_fix=false.
   require('patches.v1647_camera').install('client')   -- V-1647 the player's camera settings (how close to the ground, inverted mouse, screen edges); over V-999; kill switch v1647_fix=false.
   require('patches.v1000_ladderorigin').install('client')   -- V-1000 a ladder rebuild scales its origin once (stock ladder renderer); kill switch v1000_fix=false.
   require('patches.v1118_terrainpalette').install('client')   -- V-1118 the first season palette after a load meshes the ground in one frame (stock seasons render service); kill switch v1118_fix=false.
   require('patches.v1154_painthover').install('client')   -- V-1154 the paint tool leaves an unchanged hover preview as it is, for at most 250 ms (stock PaintTool); opt-in v1154_fix=true, off by default (a candidate: the stall is not reproduced).
   require('patches.v1548_errguards').install('client')   -- V-1553 blocks tool without a voxel brush, V-1561 a fixture without mob (client half, the game without ACE); kill switches v1553_fix, v1561_fix.
   require('patches.v1640_errguards5').install('client')   -- V-1644 cancelling the order of a banner that is no longer an entity does nothing (stock combat commands service); kill switch v1644_fix.
   pcall(function() require('lib.late_mixin').install('client') end)   -- V-1264 a mod that mixes its functions over a slot of an AOC fix after this point is reported; kill switch v1264_audit=false.
   require('patches.v1309_lampparts_client').install('client')   -- V-1309 draws the particle tracks of the lamps the server swapped and lights them (V-1310) (the option perf_lamp_particles, default on; kill switch v1309_fix=false).
   require('patches.v1312_pathtail').install('client')   -- V-1312 a hearthling moving along an unchanged path redraws only its first path line (after V-062); kill switch v1312_fix=false.
   require('patches.v1387_activebuilding').install('client')   -- V-1387 a mode switch marks only the buildings whose outline turns on or off; kill switch v1387_fix=false.
   require('patches.v1591_renderlistener').install('client')   -- V-1591 a building listens to the render dispatch only while it waits for a render entity (stock ClientBuilding; V-469 owns its other slots); kill switch v1591_fix=false.
   require('patches.v1592_stalepending').install('client')   -- V-1592 a removed building part leaves no waiting render or blueprint entry (stock ClientBuilding; after V-1591, which pins the handler's stock body); kill switch v1592_fix=false.
   require('patches.v1308_rpgwidgets').install('client')   -- V-1308 a hidden build widget waits for build mode instead of a rebuild on an RPG switch (stock WidgetRenderer); kill switch v1308_fix=false.
   require('patches.v1223_samesound').install('client')   -- V-1223 a day/night boundary keeps a weather sound playing when its description is the same; kill switch v1223_fix=false.
   require('patches.v1037_zones').install('client')   -- V-1037 the wilderness heatmap values a sample inside its sampling cube without the region intersection (ACE heatmap settings through _import_settings; R-137 untouched); kill switch v1037_fix=false.
   require('patches.v1626_wallmove').install('client')   -- V-1626 the client's wall move preview hides the same removed fixtures as the server; kill switch v1626_fix=false.
   require('lib.test_modules').load('patches.g1343_census').install('client')   -- G-1343 research census of the fixture owner lookups and the path redraws; off by default (g1343_census=true), changes nothing.
end)
radiant.events.listen_once(radiant, 'radiant:required_loaded', function()
   if not rawget(_G, 'stonehearth_ace') and _patches_enabled() then
      Bugfixes.install('client')
      ClientMusic.install('client')
      ClientWeather.install('client')
      V570Client.install('client')   -- Install before the later sky-frame gate.
      require('patches.v676_fog2target').install('client')   -- Stock SkyRenderer; ACE not required.
      V110Client.install('client')
      V120Client.install('client')
      require('patches.v1713_pinghandoff').install('client')   -- V-1713 stock client service; ACE not required.
      require('patches.thought_icon_guard').install('client')   -- Stock renderer; ACE not required.
      require('patches.v728_cosmeticready').install('client')   -- Stock renderer; ACE not required.
      V220Client.install('client')
      V470Client.install('client')
      -- ACE-only render patches skip themselves when their target is absent.
      RenderCensus.install('client')
      V580Client.install('client')
      V139Census.install('client')
      V062Fix.install('client')
      V272Cursor.install('client')
      V171Fixture.install('client')
      V343Roof.install('client')     -- Stock client service; ACE not required.
      XrayFallback.install('client') -- Stock client service; ACE not required.
      V1562Portrait.install('client') -- the game's _stage_scene without ACE.
      V1600Hover.install('client') -- the game's hover without ACE.
      V403Fix.install('client')      -- Stock lib; ACE not required.
      V365Fix.install('client')      -- Stock lib; ACE not required.
      require('patches.v1626_wallmove').install('client')   -- V-1626 stock lib; ACE not required.
      V521Fix.install('client')      -- Stock lib; ACE not required.
      require('patches.v1309_lampparts_client').install('client')   -- V-1309 lamp particles (stock lamps too); ACE not required.
      require('patches.v1312_pathtail').install('client')   -- V-1312 stock path renderer (after V-062); ACE not required.
      require('patches.v1387_activebuilding').install('client')   -- V-1387 stock ActiveBuilding; ACE not required.
      require('patches.v1591_renderlistener').install('client')   -- V-1591 stock ClientBuilding; ACE not required.
      require('patches.v1592_stalepending').install('client')   -- V-1592 stock ClientBuilding, after V-1591; ACE not required.
      require('patches.v1308_rpgwidgets').install('client')   -- V-1308 stock WidgetRenderer; ACE not required.
      require('patches.v1223_samesound').install('client')   -- V-1223 stock sound service; ACE not required.
      require('patches.v516_firstpred').install('client')    -- Stock lib; ACE not required.
      require('patches.v558_inputquery').install('client')   -- Stock client service; ACE not required.
      require('patches.v793_footprint').install('client')   -- Stock client widget; ACE not required.
      require('lib.test_modules').load('patches.v153_census').install('client')   -- V-153 census, client half; stock seams.
      require('patches.v1042_terrainroot').install('client')   -- V-1042 on the game's own radiant.terrain helpers; ACE not required
      require('patches.v552_fixtureretry').install('client')   -- V-552 stock FixtureWidget (composition stock/stock); default on (kill switch v552_fix=false).
      V469Fix.install('client')      -- Stock class; ACE not required.
      V495Fix.install('client')      -- Stock client service; ACE not required.
      require('patches.v520_previewhole').install('client')   -- V-520 client half on the stock template_utils; ACE not required.
      require('patches.v1731_tmplshape').install('client')   -- V-1731 a held house template asks the engine with its shape merged once (client-local); default on (kill switch v1731_fix=false); after V-520's client half
      require('patches.v1732_slicewalk').install('client')   -- V-1732 stock client service; ACE not required.
      require('patches.v803_leanview').install('client')   -- V-803 the slice view and x-ray keep nothing per object while they are off (client-local); default on (kill switch v803_fix=false); after V-1732, whose methods it stands on
      TemplateDepGuard.install_game('client')   -- V-1628 the template guard on the game's own template_utils/fixture_utils (v1628_fix, default on); after V-520's client half, as on the ACE path.
      V488Fix.install('client')      -- Stock client service; ACE not required.
      V181BFix.install('client')     -- Stock client service; ACE not required.
      require('patches.v445_midnight').install('client') -- Vanilla windy wraps; ACE classes skip normally.
      require('patches.v805_perfrender').install('client')   -- Stock sky renderer/pipeline; set in user_settings without ACE's menu.
      require('patches.v817_shadowskip').install('client')   -- Stock StructureRenderer; ACE not required.
      require('patches.v1503_wholeshadow').install('client', require('patches.v1003_hshadow').wanted())   -- Stock StructureRenderer; with AOC shadows only.
      require('patches.v1737_stillview').install('client')   -- V-1737 trees, crops and furniture that neither show nor shade the picture are not drawn (client-local); ACE not required.
      require('patches.v858_offscreen').install('client')   -- Stock render entities; set in user_settings without ACE's menu.
      require('patches.v931_erroroutline').install('client')   -- V-931 stock BuildingMonitorRenderer; default on (kill switch v931_fix=false).
      require('patches.v993_weatheranchor').install('client')   -- V-993 stock _on_weather_changed (:75-139); default on (kill switch v993_fix=false).
      require('patches.aoc_weather').install('client')   -- AOC weather on the stock weather render service; after V-993 (it pins the original body)
      require('patches.v999_camerapan').install('client')   -- V-999 stock camera controller; default on (kill switch v999_fix=false).
      require('patches.v1000_ladderorigin').install('client')   -- V-1000 stock ladder renderer; default on (kill switch v1000_fix=false).
      require('patches.v1118_terrainpalette').install('client')   -- V-1118 stock seasons render service; default on (kill switch v1118_fix=false).
      require('patches.v1154_painthover').install('client')   -- V-1154 stock PaintTool; opt-in v1154_fix=true, off by default.
      require('patches.v1548_errguards').install('client')   -- V-1553/V-1561 on the stock blocks tool and fixture_utils; ACE not required.
      require('patches.v1640_errguards5').install('client')   -- V-1644 on the stock combat commands service; ACE not required.
      pcall(function() require('lib.late_mixin').install('client') end)   -- V-1264 (as in the ACE chain above)
   end
   require('lib.test_modules').load('patches.v812_census').install('client')   -- V-812 ui mode listener census; last, so it wraps the effective methods; gate v812_census, off by default.
   require('lib.body_dump').report(log, 'client')
   require('lib.quiet_log').summary(log, 'client')
   require('lib.test_modules').done('client')
end)

return aoc
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file e85f8622
