--[[
   Generic cell dispatcher for the cell sprint (USER_DECISION 2026-09-05: Codex
   builds the host cells of 33 IDs). The manifest maps drive_v<nnn> for every
   ID below to this file; each call forwards to patches.v<nnn>_cell, whose
   module must return a table with `drive(cmd, arg) -> table`. The cell module
   owns its arms, rows and teardown; this file never changes per cell, so no
   two authors edit the same file. Gated by mods.aoc.drive_rpc like every
   other driver; a missing or malformed cell module is a resolved error, never
   a crash.
]]

local CellDispatch = class()
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('celldispatch'))

-- Codex's 33 (disjoint from Claude's 33); the set is fixed by the letter C-711.
local IDS = { 49, 100, 106, 121, 129, 131, 157, 180, 244, 258, 327, 328, 334, 353, 367, 369, 375, 379,
              383, 388, 389, 390, 400, 403, 404, 408, 435, 439, 493, 500,
              332,          -- V-332 release-blocker host carrier (Claude, 2026-09-08)
              425, 498,     -- yellow sprint 2026-09-08: V-425 tile-vs-cube cell, V-498 alternate-form probe
              114,          -- yellow sprint 2026-09-08: V-114 first-party water-merge fixture
              520, 522,          -- beta-five 2026-09-08: V-522 demolition fixture (V-100 rides the existing 100 slot)
              122,          -- beta-five 2026-09-11: V-122 values-only gameplay settings (state/ui/roundtrip)
              593, 615, 655, 658, 671,    -- G-897 data-fix cells 2026-09-11 (probe/state)
   592,                             -- V-592 any-type recipe gate on the V-593 seam (probe)
   606,                             -- V-606 bed-knockout guts clamp (setup/result/cleanup)
   563,                             -- V-563 missing-crop harvest recovery (probe)
   601,                             -- V-601 training start re-validation abort (probe)
   622,                             -- V-622 worker permit expire re-arm (setup/result/cleanup)
   628,                             -- V-628 restored egg hunt re-bind (probe)
   630,                             -- V-630 legacy egg list: real Firstbloom hunts, C2 reveal/collect, V-628 re-bind (seq/deadline/parity/rebind/natural)
   584,                             -- V-584 chase continuation on the real class (setup/start/result/cleanup)
   517,                             -- V-517 healing tracker survivors (setup/select/wait/result/cleanup)
   453,                             -- V-453 primary-target epoch (setup/start/probe/result/cleanup)
   590, 591,                             -- V-591 planter seed kept in hand through the effect (setup/cancel/normal/cleanup)
   600,                             -- V-600 ranged range check on the documented elevation formula (probe)
   526, 540,                             -- V-540 mechanical flush registration token on the real service (probe/fault/result/cleanup)
   579,                             -- V-579 automatic resource-node harvest on a real boulder + input container (probe/refused/success/cleanup)
   580,                             -- V-580 automatic renewable partial harvest on a real bee skep + input container (probe/mixed/refused/full/cleanup)
   484,                             -- V-484 reembark roster CAPTURE on a disposable npc player (probe/cleanup)
   538,                             -- V-538 real mercantile view leg: one real merchant through the ACE spawn path (spawn/state/cleanup)
   478,                             -- V-478 restored scaffolding maps/ladder handles census on a loaded world (census)
   94,                              -- V-094 native timer API certification on a real calendar interval (probe/result/cleanup)
   546,                             -- V-546 second queued dispatch RPC on a live DispatchQuest controller (setup/state/complete_first/cleanup)
   372,                             -- V-372 real net thrower under the real holding-net debuff (setup/apply/remove/cleanup)
   509,                             -- V-509 carrier: a real saved buff whose resource is missing in the fixture's own save copy (carrier_setup/state/find/cleanup)
   507,                             -- V-507 carrier: a real running encounter whose json_path is missing in the fixture's own save copy (carrier_setup/state/find/cleanup)
   365,                             -- V-365 real verdict: a real Build2 room rotated through rotate_command with paint/hole digests (real_setup/rotate/undo/redo/state/cleanup)
   679,                             -- V-679 real carrier: a built wall whose last material units are reserved by fixture actors, one released as the drop-off stop does (real_setup/state/release/cleanup)
   534,                             -- V-534 real carrier: a worker's live avoid-threat observer, an inert goblins-owned log with menace, amenity flips and delivered callbacks (real_setup/state/flip/deliver/cleanup)
   486,                             -- V-486 natural carrier: no loose stone, an ordered cobblestone wall and a real mining zone; minethrash_diag books the workers (setup/state/cleanup)
   599,                             -- V-599 real carrier: a retained real item finder search joined by a live FindBest start (keep/keep_state/start/state/cleanup)
   392,                             -- V-392 real parity: a shipped ACE template through load_building, union vs the stock rebuild, interleaved fix/stock wall (place/cleanup)
   549,                             -- V-549 real carrier: a live location searcher against a produced sealed anchor (seal/seal_state/search/destroy_now/state/end_search/cleanup)
   574,                             -- V-574 real carrier: the live get_block_to_mine on disposable two-block zones at terrain steps, created/asked/destroyed per RPC (real_probe/cleanup)
   587,                             -- V-587 real carrier: the village carpenter, a disposable request order, one live craft_items + on_item_created (real_setup/craft/cleanup)
   643,                             -- V-643 real carrier: real ground items in the usable tracker, a disposable disabled mason order, live has_ingredients + the pure oracle (real_setup/check/add/cleanup)
   602,                             -- V-602 real carrier: the live CreateEntity class + origin region driven with a stub ai on real transient proxies (real_probe/cleanup)
   521,                             -- V-521 real verdict: a real Build2 room with a door, rotate_command and undo; the fixture's shared direction object before/after (real_setup/rotate/undo/state/cleanup)
   515,                             -- V-515 real verdict: a real Build2 road with two lanterns split by add_hole_command; the moved lantern's world origin (real_setup/split/undo/state/cleanup)
   504,                             -- V-504 real verdict: real wait_for_event controllers with ACE track_source bulletins, the live stop tracked/untracked/event-first/repeated (real_setup/tracked_stop/untracked_stop/event_first/repeated_stop/state/cleanup)
   264,                             -- V-264 real terrain patch: dry / water / rotated obstruction + placement order, save fixture
   503,                             -- V-503 debug-campaign carrier: dragonborn_king wait_to_start's direct children, torn down by another campaign's trigger (spawn/arc/after)
   506,                             -- V-506 delivery fixture: the real hearth_quest_cheer delivery quest via the game master's debug spawn (spawn/state)
   634,                             -- V-634 real carrier: a real pumpkin ward's Soulfire aura on a goblins-owned candledark skeleton (real_setup/state/move_out/cleanup)
596,                             -- V-596 real crafting/interrupt: a parked carpenter, a real bench + legendary bow order, the live produce run (real_setup/real_run/real_result/real_cleanup)
   614,                             -- V-614 real verdict: a real field with ACE's paddy crop, water through the field's flood callback, the growth timer handle/progress/stage (real_setup/flood/modifier/fire/state/cleanup)
   113,                             -- V-113 real fixture: a level-2 herbalist and ACE Exploration Gardens (setup/place/state/owner/offworld/destroy/adopt/cleanup)
   488,                             -- V-488 CLIENT route: hover hilight + Selected stage toggles for the paired screenshots (find/hilight/stage/cleanup)
   233,                             -- V-233 renderer scene: emissive light strings for the disposable v233_scene save (scene_setup/scene_state)
   136,                             -- V-136 delivery fixture: one real comfy bed whose owner picker the page opens through change_owner (bed_setup/bed_cleanup)
   210,                             -- V-210/V-066 UI integration: a promotion to an unheld crafter job and the job info's own manual unlock (promote/unlock/cleanup/state)
   533,                             -- V-533 finite-task carrier: a stock firepit's once() light task, abort of the slot holder, waiter counters (state/task/setup/abort/teardown)
   518,                             -- V-518 Amberstones timed-donation fixture on the real amberstone campaign (setup/state/speed/teardown)
   561,                             -- V-561 live selector places the shipped 64x_ruin_tower on two one-candidate habitat maps, add_scenario captured (run)
   541,                             -- V-541 mechanical component-info fixture: real gear box / water wheel, a cell-scoped setter fault, identical retry (run)
   675,                             -- V-675 knight promotion fixture: three citizens request knight through the real JobCallHandler in one RPC (run)
   598,                             -- V-598 ground feed fixture: disposable sheep eat real ACE fodder through the live stop in one RPC (feed)
   610,                             -- V-610 Pumpling roots fixture: a real Pumpling casts the live Roots script on 8 low-menace rabbits, paused (setup/state/speed/cleanup)
   589,                             -- V-589 fertilize fixture: real field, a disposable citizen with real fertilizer, the live action run in one RPC (case)
   635,                             -- V-635 swept_off fixture: two disposable citizens, the real buff, expiry/re-hit/forced removal (setup/add/remove/state/speed/find/cleanup)
   636,                             -- V-636 Denutrition Toxin fixture: a disposable citizen, the real buff through add_buff, paused readings (setup/pulse/remove/state/find/cleanup)
   613,                             -- V-613 pasture fixture: a real 10x10 pasture, real grass at and under the cap, block queries counted (run)
   545,                             -- V-545 dispatch fixture: two real DispatchQuest encounters, a mason demoted after the pick, the client's own _on_try_dispatch call (setup/demote/state/cleanup)
   583,                             -- V-583 inc2d fixture: a disposable real TimeTracker with opt-in stats, real native timers fired by set_now (run)
   568,                             -- V-568 shared-room fixture: three real beds, disposable citizens mounted, the real observer check per sleeper (setup/run/cleanup)
   565,                             -- V-565 visible clamp fixture: a disposable citizen's probe attribute, private/public clamps through modify_attribute (setup/cases/cleanup)
   612,                             -- V-612 weather bulletin fixture: real whiteout/meteor controllers post, client dismissal, restore-shaped and dirty-fault bulletins (post/restore_shape/read/fault/cleanup)
   501,                             -- V-501 fish trap fixture: a real anchor on a dug and filled pit; trip, capture toggle and transform consumption in winter (prep/fill/place/status/run/cleanup)
   555, 595, 617, 618,              -- agent batch 1 (2026-10-04): V-555 Pack Mule modifier, V-595 drop cap, V-617 departed water (run / real_* ), V-618 bucket prune (run)
   573,                             -- V-573 ladder rung pick: real ladders, twin live/original grow_ladder (run / persist_setup/persist_resume/persist_cleanup)
   567, 586, 578,                   -- V-567 restock holes, V-586 shepherd promotion, V-578 population inventory-state fixture
   684,                             -- V-684 craftability marker: a disposable mason, real stone, bench place/remove driving the real workshop page
   663,                             -- V-663 roe lock: real water bodies, carp roe and algae through their own location handlers (run / cleanup)
   699,                             -- V-699 WaterSignal chunk-set census: natural window + large-bounds/few-signals probe (begin/window/probe/cleanup)
   539,                             -- V-539 any-player aura target getter census (server)
   536,                             -- V-536 no-op power-network pass: mill/axle/water-wheel fixture (server)
   424,                             -- V-424 FoodAvailable superseded subscriptions: two disposable logs, a real basket (server)
   552,                             -- V-552 fixture-widget retry teardown (CLIENT)
   384,                             -- V-384 sound-service city-tier generation (CLIENT)
   693, 691,                        -- V-693 stale-true position callbacks (disposable citizen), V-691 quality-listener opt-out (real trackers) (server)
   692,                             -- V-692 singleton posture resolution: a parked citizen, six posture-list configurations (server)
   535,                             -- V-535 FilteredTrace dispatch: real grid-location and gold producers, pushes driven through push_object_state (server)
   605,                             -- V-605 destroy/kill ledger (arm/check/cleanup)
   528,                             -- V-528 XZ selector endpoint formatting on the live class (CLIENT)
   1114,                            -- V-114 multilink merge-pass carrier: patches/v1114_cell shim -> patches/v114multi_cell (dig/build/read/cleanup)
   642, 645, 604, 153,              -- CPU census batch I: effect starts, lamp no-op, zero bumps, same-owner fixture (server half)
   516, 358,                        -- building CPU batch: V-516 predecessor parity, V-358 legacy water-tight census
   558,                             -- CLIENT route: V-558 build editor capture window and coordinate replay (real OS input)
   696, 137,                        -- CLIENT routes (CPU batch K): V-696 filter census + twin certification, V-137 heatmap census
   697, 178,                        -- CPU batch K: V-697 Commands census + mutated-event_data arm, V-178 merchant-catalogue census
   523, 512,                        -- CPU crafting batch: V-523 kingdom-listener owner, V-512 maintain-product census
   551,                             -- CPU listener batch: V-551 carrying-alias census
   570,                             -- V-570 container filter certificates: real ale/basket/log items, live makers + start_thinking, one real search (run/state/cleanup)
   569,                             -- V-569 pet storage pull: twin start/run on real pull classes (run)
   556,                             -- V-556 Empathetic empty owner: disposable traitless citizens with the real trait (server)
   644,                             -- V-644 healing projection census: parked patient, eight medicines, real FindHealingItem searches, natural heal
   443,                             -- V-443 notification-off search skip: private observers through ACE's single-setting writer (server)
   283,                             -- V-283 placer hover formatting replica on the live class (CLIENT)
   1696,                            -- V-696 fix cell (pseudo-id; the census keeps drive_v696): twin rig, activation end-state parity (CLIENT)
   564,                             -- V-564 near restock cap: disposable errands taken through the live _try_take_errand and PutAnother think (run)
   588, 616,                        -- CLIENT routes: V-588 box-move chain (real boxMove + item placers), V-616 encounter music snapshot
   562,                             -- CLIENT route: V-562 live SignalService state (first ping after an empty snapshot)
   662,                             -- CLIENT route: V-662 live SkyRenderer sun light across 20:00 (snow, chilly rain)
   519,                             -- CLIENT route: V-519 stairs tool rotation on a live tool with a scripted binding stand-in
   690,                             -- V-690 wrapper-net leg: closure vs quiet V-061 fast-filter wrapper around the live stock original (bench)
   687,                             -- V-687 projectile abort fixture: real arrows from the real AttackRanged at disposable targets (setup/preshot/normal/nstate/flight/lose/lstate/window/cleanup)
   355,                             -- V-355 shop restock bench: every ACE merchant's real shop, stock/memo/memo+nil restocks in rotating order (bench/status)
   688,                             -- V-688 positionless healer target through the live evaluator slot (probe/run/cleanup)
   689,                             -- V-689 real kill handler with an off-world goblin and a placed footman (setup/kill/state/cleanup)
   1424, 1605,                      -- natural DELIVERY cells (G-963): V-424 hungry citizen in a food-less pit, V-605 despawn race on the critter's own DestroyEntity timer (deliver_setup/state/[hold]/cleanup)
   1379, 1687,                      -- natural DELIVERY cells (G-963): V-379 witch bolt in flight re-thinks the siege action; V-687 target dispatched while the witch's bolt flies
   1389,                            -- V-389 natural DELIVERY cell (G-963): first-party simple_waterfall + basin, the waterfall's own level events
   1496,                            -- natural DELIVERY cell (G-963/G-996): V-496 debug-spawned shrine_quest_deity completed by the page's own Complete button
   647,                             -- V-647 abandoned ACE camp rule through the live Encounter slot (probe/run)
   648,                             -- V-648 real shops of every alias-naming ACE merchant stocked through the V-355 matcher (probe/stock)
   1290,                            -- V-290 research: server realtime-interval census (start/read/stop)
   348,                             -- V-348 CLIENT route: real Workshop templates through template_utils.load_template_as_temp (load/counters/cleanup)
   363, 1363,                       -- V-363 native pair: a real defense zone and member churn (server), its renderer observed (CLIENT 1363)
   1286,                            -- V-286 targeted HOST cell: one real ACE XYZRulerWidget on real render nodes (CLIENT)
   1365,                            -- V-363/V-364 natural delivery fixture: two footmen in party_1 and terrain points (server; product steps via page RPC)
   1762,                            -- V-762 research: read-only sweep of the calendar's encounter timers and their arc contexts (server)
   1288,                            -- V-288 native test: read-only view of the restock watchdog proxies and their deadlines (server)
   176,                             -- V-176 repaired-copy comparison: read-only world census at the paused world-ready boundary (counts)
   731, 741,                        -- V-731 bulletin re-target on disposable logs, V-741 pasture tag on young poyos (run)
   744,                             -- V-744 res_probe method-cache retention census (setup/check)
   742,                             -- debugtools UI delivery fixture: debug-spawned encounter, citizen addresses (dtdeliver)
   702, 743,                        -- V-702 dispatch-frame trace parity (server), V-743 ledger marker observation (client)
   762,                             -- V-762 trader wait encounter: resume/paired/orphan on the real arc, destroy time per game loop
   784,                             -- V-784 retry-policy recovery: a log at a sealed serpentine's dead end, a stair opened, a real pickup (setup/state/open/cleanup)
   751, 755, 756,                   -- V-751 twin director drain, V-755 completion jobs on a disposable building, V-756 lease backpointers (run / setup/state/cleanup)
   566,                             -- V-566 two crates, A's only match leased: custom pickup (setup/...) and the hunger chain (food_*)
   712,                             -- V-712 snare-trap injector beside a live citizen: injected action refs after destroy/remove (setup/state/destroy/remove/cleanup)
   502,                             -- V-502 read-only population census: non-player AI entities by player/uri, raid-timeout carriers (census)
   795,                             -- V-795 disposable turnip field: flood/frozen flags through the field's callbacks, growth modifiers (setup/flood/frozen/climate/state/cleanup)
   796,                             -- V-796 pit + player ladder + mining zone under it, mined by the village; ladder builder census (setup/state/cleanup)
   775,                             -- V-775 private native spatial caches: filter calls after the Lua owner let go (create/calls/churn/unchurn/drop)
   745,                             -- V-745 player_1 bulletins posted and removed through the stock service (post/remove/cleanup)
   571,                             -- V-571 untraced server datastores changed four times a second (create/cleanup)
   738,                             -- V-738 craft filter through the installed start_thinking, weak-key crafter witness (run)
   732,                             -- V-732 two hydrology pits and a real fish trap moved A -> B -> nil (setup/fill/place/resolve/state/move/clear/cleanup)
   547,                             -- V-547 two real dispatch quests (known missing-edge / authored edge) for the abandon path (setup/check/cleanup)
   801,                             -- V-801 shop path warm-up: state, the session's first real merchant restock timed, conversion digest (state/restock/digest)
   802,                             -- V-802 read-only census of ACE interaction proxies on a loaded world (census)
   843,                             -- V-843 a hydrology pit, a real ACE fish and a real npc monster on the bank; its aggro table (natural/setup/fill/place/state/cleanup)
   858, 1858,                       -- V-858 research: AI entity ids (server) and their render entities hidden/shown through visibility overrides (CLIENT 1858)
   1868,                            -- V-868/V-869 chase measurement: an archer and a goblin that steps back (setup/step/state/teardown)
   1867,                            -- V-867 trapper measurement: one trapper sets and checks a real trapping grounds (setup/check/state/result/teardown)
   866,                             -- V-866 shepherd measurement: one shepherd harvests a real sheep pasture (setup/state/result/teardown)
   865,                             -- V-865 ACE's watchdog reboots player_1's restock directors; R-832's pool counters per generation
   382,                             -- V-382 real client sound service: combat end, restart inside the fade window, what the stale timer does (CLIENT)
   861,                             -- V-861 one farmer, one field: till/plant order, time and walking per plot (setup/state/result/teardown)
   862,                             -- V-862 quiet flies on real rotten food: effect names, swap, radiant:save round trip (setup/on/save/state/off/cleanup)
   665,                             -- V-665 Thorulf and Karuna through create_citizens from human_npcs: equipped slots (spawn/teardown)
   1095,                            -- 0.95 server fix cells: V-554/607/560/548/637/664/582/603/737/498/754 on their real class bodies
   1096,                            -- 0.95 CLIENT fix cells (V-723 ... on the live client services)
   1960,                            -- 0.96 server fix cells: V-922 meteor bounds, V-923 order talk, V-926 worker music
   1992,                            -- 0.96.4 CLIENT FPS batch: V-992 bubble ambient, V-993 weather anchor, V-999 camera pan, V-1000 ladder origin
   1226,                            -- V-1226 sentinel: the base game's location/region traces on the town's storage and items, fires without a change (arm/read/stop)
   1225,                            -- V-1225 rarely reached ACE/stock Lua errors: one probe per part on the live methods (globals/storage/autocraft/connection/donation/cleanup)
   1224,                            -- V-1224 desires tracker warn: the real player_1 tracker's unrequest_item/material under pcall (probe)
   1222,                            -- V-1222 sponge in rain: real wetting puddle, weather override, the pump's real _try_remove_water (setup/rain/probe/cleanup)
   1221,                            -- V-1221 save strip: page traces of the picked datastores, marks inside a save, positive hold/release, census (pick/mark/census/set/hold/release/state)
   190,                             -- V-190 native finder certificate, helper parity and the real seek body with V-190 on/off (cert/setup/helper/seek/cleanup)
   1099,                            -- V-1099 recipe costs on the real crafter info: ACE's function against the replica with a build's memo, both timed (run)
   1087,                            -- V-1087 a batch of logs through the live _output_to_inputs: a full crate with an Input, then an empty one (run)
   1271,                            -- V-1271 the live crafter info map build on a stand-in for a player without population (run)
   1094,                            -- V-1094 the live consumable check on a stand-in: negative and positive calls, async events read later (run/read)
   1352,                            -- builders above ground: V-1352 celebration unveil, V-1353 roof rescue, V-1354 wall stance, V-318 chunk adjacency (lab)
   492,                             -- CLIENT route (startheat): V-492 settings getters at page start, V-137 heatmap probe publications (lab)
   468,                             -- world cost lab: V-542 fence publications, V-468 HUD renderer rebuilds (client half via exec_script_client), V-454 restarts and negative gear (fence/axle/qsz/trap/unequip)
   1021,
   1447,                            -- the server fixes built offline on 2026-11-28 (tools/cells/b1447.ps1): V-1447 aggro, V-1448 restock, V-1438 task text, V-1439 diag roster
   1395 }                           -- ACE 0.9.6.22 corrections (CR-660): pasture, skep, transform, summon, jacko, lootlog, es_start/es_read                           -- six performance fixes on real carriers: a cleric's healing table, job counts, the herbalist gardens' job listener, a calendar alarm over midnight, a mining zone (active/heal_*/jobs/garden_*/alarm/zone)
CellDispatch.IDS = IDS

for _, n in ipairs(IDS) do
   local fname = string.format('drive_v%03d', n)
   local modname = string.format('patches.v%03d_cell', n)
   CellDispatch[fname] = function(self, session, response, cmd, arg)
      if radiant.util.get_config('drive_rpc', false) ~= true then
         response:reject({ error = 'drive_rpc gate off' })
         return
      end
      local out = { ok = false, id = string.format('V-%03d', n), cmd = tostring(cmd), err = '' }
      local ok, err = pcall(function()
         -- plain call inside a Lua closure (not `pcall(require, ...)`, not a
         -- tail call): env.lua resolves the owning mod from this frame
         local CELL = require(modname)
         assert(type(CELL) == 'table' and type(CELL.drive) == 'function', modname .. ' has no drive(cmd, arg)')
         local r = CELL.drive(cmd, arg)
         if type(r) == 'table' then
            for k, v in pairs(r) do
               -- `n` would make the engine serialize the response as an array (no named fields).
               assert(k ~= 'n', "response key 'n' is not serializable; use count")
               out[k] = v
            end
         end
         out.ok = true
      end)
      if not ok then
         out.err = tostring(err)
         log:always('DRIVE v%03d %s FAILED err=%s', n, tostring(cmd), out.err)
      end
      -- V-360 class: a degraded remoting encoder delivers `true` as null on the
      -- client while numbers survive (batch46 v470ctl, batch51 C1). Every boolean
      -- reply field is mirrored as <key>_n = 1/0 so a driver verdict never depends
      -- on a boolean surviving the wire. Never the key `n` itself.
      -- Nested result rows (e.g. arm_all's `results` array) get the same mirrors,
      -- two levels deep; the key `n` itself is never produced.
      local function mirror(t, depth)
         local keys = {}
         for k, v in pairs(t) do
            if type(v) == 'boolean' and type(k) == 'string' then keys[#keys + 1] = k end
            if type(v) == 'table' and depth > 0 then mirror(v, depth - 1) end
         end
         -- a mirror never overwrites a <key>_n the cell set itself: the dispatcher's own ok=true would otherwise turn
         -- a cell's caught failure (ok_n = 0) into ok_n = 1 (found 2026-10-04)
         for _, k in ipairs(keys) do
            if t[k .. '_n'] == nil then
               t[k .. '_n'] = t[k] and 1 or 0
            end
         end
      end
      mirror(out, 2)
      response:resolve(out)
   end
end

return CellDispatch
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 2049d6ee
