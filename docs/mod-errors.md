# Mod error reports

These are errors seen in modded Stonehearth games by players who opted into AOC diagnostics. **A mod name tells you where to start looking, not necessarily what caused the error.** Every report here came from a game running AOC, so an interaction with AOC is possible too.

**Is your mod listed?** [Open an issue][help] with the mod name and the row you're interested in. I'm happy to help track it down or check a fix. If it's already fixed, tell me which version changed it and I'll update the entry. No need to post a save or a full log.

[Script and UI errors](#script-and-ui-errors) · [Checks and changed code](#checks-and-changed-code) · [Missing content](#missing-content) · [How to read the numbers](#how-to-read-the-numbers)

## Script and UI errors

The file and line point to the reported version. They can move between releases. **Installs** counts distinct installations for that row; **hits** counts occurrences, not crashes.

| Mod | Where it failed | Installs | Hits | Last seen |
|---|---|---:|---:|---|
| [`core_dani`][core_dani] | `passive_transformer_component.lua:171`<br>The sunlight timer checks four blocks above a processor even when it has no world position. Reproduced offline with simulated data. | 11 | 25 | 21 Dec |
| [`archipelago_biome`][archipelago_biome] | `ocean_renderer.lua:59`<br>While looking for water for a gust, the renderer checks the type of a selection hit that has no entity. | 6 | 23 | 22 Dec |
| [`archipelago_biome`][archipelago_biome] | `fisher.lua:242`<br>The fisher looks up gathering XP in a missing `harvested_target` rewards table. The code already checks the target itself. | 5 | 35 | 18 Dec |
| [`cy_enemy_expansion`][cy_enemy_expansion] | `destroy_trash_mobs.json:7` → `game_master_lib.lua:115`<br>Probable cause: 24 game hours into a boss mission, its clean-up looks for the raid root `generate_random_raiding_party`, which only exists in the other branch of the ambient threats. Which boss each report came from is not known. | 5 | 14 | 20 Dec |
| [`cy_build_expansion`][cy_build_expansion] | `cy_building_vision_client.lua:327`<br>The structure renderer hits a missing value while looking up an old roof entry in `service.roofs`. | 4 | 4 | 8 Dec |
| [`cy_editor`][cy_editor] / [`homf`][homf] | `App.CyEditorCustomizerBGView` / `App.HomfCustomizerBGView`<br>Both mods register the character customizer’s background view with the id `null`, so the interface stops when the second one registers. | 3 | 34 | 22 Dec |
| [`prioritera`][prioritera] | `prio.lua:79`<br>While assigning a worker, the distance check reaches the engine without a valid region and point pair. | 3 | 3 | 9 Dec |
| [`swamp_goblins`][swamp_goblins] | `spirit_walker.lua:69`<br>Placing the spirit ball fails when the game adds an offset to the caster’s position. The two values are not both valid points. | 2 | 7 | 5 Dec |
| [`homf`][homf] | `customizer.lua:130`<br>Finishing customization asks for the ID of an invalid entity. The trace does not show when it became invalid. | 2 | 6 | 11 Dec |
| [`stonehearth_beam`][stonehearth_beam] | `beam_roster.js:127`<br>A delayed roster update tries to read traits when there is no selected character. | 2 | 4 | 28 Nov |
| [`whats_stuck`][whats_stuck] | `whats_stuck_tracker.lua:133`<br>The item scan reads the list of failed deliveries when the restock director is unavailable. | 2 | 4 | 1 Dec |
| [`box_o_vox`][box_o_vox] | `portrait_renderer_service.lua:47`<br>The mod’s own copy of the portrait code expects a head bone. A model without one stops the portrait. | 2 | 4 | 21 Dec |
| [`smart_crafter`][smart_crafter] | `smart_craft_order_list.lua:149`<br>The crafting list tries to use an order that is missing at the time of the callback. | 2 | 3 | 29 Nov |
| [`creative_mode`][creative_mode] | `creative_mode_call_handler.lua:358`<br>A command uses a missing entity. The report does not identify which player action triggered it. | 2 | 2 | 14 Dec |
| [`hunter`][hunter] | `hunter_dispatch_quest_encounter.lua:73`<br>When returning citizens at the end of a quest, the game tries to read the player ID from a missing quest context. | 2 | 2 | 29 Nov |
| [`archipelago_biome`][archipelago_biome] | `go_fish_action.lua:40–41`<br>An empty fishing loot table passes the check, but has no data to read. | 2 | 2 | 19 Dec |
| [`mod_repairer`][mod_repairer] / [`kmnky_traits`][kmnky_traits] | `kmnky_traits/barbarian.lua:61` → `ace_job_component.lua:435`<br>Probable cause: Mod Repairer’s Barbarian script puts equipment on a character that is being removed. An older report points straight at that line; the newer ones only show the trait’s clean-up failing. | 2 | 2 | 19 Dec |

## Checks and changed code

This check can deliberately stop a request. The report does not establish a bug in the current release.

| Mod | What the check saw | Installs | Hits | Last seen |
|---|---|---:|---:|---|
| [`cy_kmt`][cy_kmt] / [`kmnky_traits`][kmnky_traits] | `cy_kmt_server.lua:281–284`<br>Cy’s rebalance tries trait names from Kai Monkey’s Traits one prefix at a time inside `pcall`. The engine still reports each miss, so nine missing aliases are reported; this is not evidence of nine broken traits. | 3 | 27 | 20 Dec |

## Missing content

Here the mod name identifies the **content being requested**, not necessarily the mod that requested it. A save or building template can reference an older version or a mod that isn't installed. For example, `decoration:lei` is present in the copy of `archipelago_biome` checked on 14 December.

| Mod | What could not be loaded | Installs | Hits | Last seen |
|---|---|---:|---:|---|
| [`gobbo`][gobbo], asked for by [`cy_firefly_plus`][cy_firefly_plus] | `weapons:steel_sword`, `weapons:bone_sword`, `upgrades:bronze_beast_tamer_claw` and 34 more products<br>Firefly+ (`cy_firefly_plus`) adds recipes that make `gobbo` items and lists `gobbo` as required, but most of these games ran without it. Not a fault in `gobbo`: with both mods on, the recipes load. The hits are one per recipe and load | 3 | 314 | 22 Dec |
| [`swamp_goblins`][swamp_goblins] | `jobs:worker`, `jobs:warrior`, `kingdoms:warrior_hearth` and nine more jobs and kingdom entries<br>Loading saved games made with the mod after it was switched off | 3 | 84 | 20 Dec |
| [`swamp_goblins`][swamp_goblins] | `jobs:npc:baby`<br>Loading a job | 3 | 22 | 21 Dec |
| [`cm`][cm] | `build:brushes:pattern:wood_blended_diagonal`<br>A building template needs Clan Muramasa | 3 | 14 | 14 Dec |
| [`miner_prof`][miner_prof] | `jobs:miner`<br>Loading a job | 3 | 11 | 21 Dec |
| [`cm`][cm] | `jobs:npc:big_bird_worker`<br>Loading a job | 3 | 5 | 18 Dec |
| [`nordlingmod`][nordlingmod] | `jobs/ruler/ruler_outfit_rc/ruler_helm_rc.json`<br>Creating the ruler’s helmet | 2 | 6 | 19 Dec |
| [`cy_furnitures`][cy_furnitures] | `furniture:green_comfy_bed`<br>Looking up furniture for an inventory tracker in AOC | 2 | 5 | 2 Dec |
| [`nordlingmod`][nordlingmod] | `jobs/ruler/ruler_outfit_ac/ruler_helm_ac.json`<br>Creating the ruler’s helmet | 2 | 5 | 19 Dec |
| [`kitsune`][kitsune] | `moon_sheep`<br>Creating an entity | 2 | 4 | 9 Dec |
| [`settlementdecor`][settlementdecor] | `jobs:gardener`<br>Loading a job | 2 | 3 | 12 Dec |
| [`box_o_vox_necromancer`][box_o_vox_necromancer] | `data:effects:summon_necronomicon`<br>Playing a summoning animation | 2 | 3 | 29 Nov |
| `jomaxro_doorway_mod` | `wooden_doorway`<br>A building template needs the mod | 2 | 3 | 19 Dec |
| [`archipelago_biome`][archipelago_biome] | `decoration:lei`<br>Loading a building template | 2 | 2 | 1 Dec |
| [`kingdoms_ex`][kingdoms_ex] | `jobs:paladin`<br>Loading a job | 2 | 2 | 11 Dec |
| [`settlementdecor`][settlementdecor] | `robust_door`<br>A building template needs the mod | 2 | 2 | 20 Dec |

## How to read the numbers

- **22 December 2026 snapshot.** The 30-day overview returned 300 of 816 error groups, ordered by distinct installations, then by hits. This page selects third-party mod entries seen on at least two installations. It leaves out the base game, ACE, AOC and cases based only on which mods were installed.
- **One row per selected error group.** We remove reports once we verify a fix in the Workshop release. Where a template warning and a missing item, or an error and the failed task it ended, point to the same lookup, only one is shown. The twelve `swamp_goblins` entries share a row, and so do the `gobbo` products, with their hits added. Installations can appear in several rows. Don't add the counts or use them to rank mods: we don't know how often each feature was used.
- **Last seen** is the most recent report in the snapshot (UTC), not a test of the latest release. Hits are the stored totals for groups active in the window and can include earlier occurrences.
- **Privacy.** Only summaries and aggregate counts are shown. No raw logs, player details, installation IDs or individual mod lists are published.

[help]: https://github.com/Alviun/all-of-the-compute/issues/new?title=Mod%20error%20report%3A%20
[archipelago_biome]: https://steamcommunity.com/sharedfiles/filedetails/?id=1370165251
[box_o_vox]: https://steamcommunity.com/sharedfiles/filedetails/?id=1359693360
[box_o_vox_necromancer]: https://steamcommunity.com/sharedfiles/filedetails/?id=1379763084
[cm]: https://steamcommunity.com/sharedfiles/filedetails/?id=2976091683
[core_dani]: https://steamcommunity.com/sharedfiles/filedetails/?id=1403214892
[creative_mode]: https://steamcommunity.com/sharedfiles/filedetails/?id=2830847774
[cy_build_expansion]: https://steamcommunity.com/sharedfiles/filedetails/?id=3766836432
[cy_editor]: https://steamcommunity.com/sharedfiles/filedetails/?id=3786991888
[cy_enemy_expansion]: https://steamcommunity.com/sharedfiles/filedetails/?id=3695309202
[cy_firefly_plus]: https://steamcommunity.com/sharedfiles/filedetails/?id=3778485076
[cy_furnitures]: https://steamcommunity.com/sharedfiles/filedetails/?id=3677669187
[cy_kmt]: https://steamcommunity.com/sharedfiles/filedetails/?id=3669074083
[gobbo]: https://steamcommunity.com/sharedfiles/filedetails/?id=1865245283
[homf]: https://steamcommunity.com/sharedfiles/filedetails/?id=1366808772
[hunter]: https://steamcommunity.com/sharedfiles/filedetails/?id=2232330782
[kingdoms_ex]: https://steamcommunity.com/sharedfiles/filedetails/?id=1949676233
[kitsune]: https://steamcommunity.com/sharedfiles/filedetails/?id=3839189861
[kmnky_traits]: https://steamcommunity.com/sharedfiles/filedetails/?id=1410871392
[miner_prof]: https://steamcommunity.com/sharedfiles/filedetails/?id=3795575196
[mod_repairer]: https://steamcommunity.com/sharedfiles/filedetails/?id=1846248864
[nordlingmod]: https://steamcommunity.com/sharedfiles/filedetails/?id=3659877729
[prioritera]: https://steamcommunity.com/sharedfiles/filedetails/?id=3809282393
[settlementdecor]: https://steamcommunity.com/sharedfiles/filedetails/?id=1360101870
[smart_crafter]: https://steamcommunity.com/sharedfiles/filedetails/?id=1366720561
[stonehearth_beam]: https://steamcommunity.com/sharedfiles/filedetails/?id=1617895793
[swamp_goblins]: https://steamcommunity.com/sharedfiles/filedetails/?id=1620908839
[whats_stuck]: https://steamcommunity.com/sharedfiles/filedetails/?id=1489421545
