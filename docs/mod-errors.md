# Mod error reports

These are errors seen in modded Stonehearth games by players who opted into AOC diagnostics. **A mod name tells you where to start looking, not necessarily what caused the error.** Every report here came from a game running AOC, so an interaction with AOC is possible too.

**Is your mod listed?** [Open an issue][help] with the mod name and the row you're interested in. I'm happy to help track it down or check a fix. If it's already fixed, tell me which version changed it and I'll update the entry. No need to post a save or a full log.

[Script and UI errors](#script-and-ui-errors) · [Checks and changed code](#checks-and-changed-code) · [Missing content](#missing-content) · [How to read the numbers](#how-to-read-the-numbers)

## Script and UI errors

The file and line point to the reported version. They can move between releases. **Installs** counts distinct installations for that row; **hits** counts occurrences, not crashes.

| Mod | Where it failed | Installs | Hits | Last seen |
|---|---|---:|---:|---|
| [`whats_stuck`][whats_stuck] | `whats_stuck_tracker.lua:113`<br>After the hearth is placed, the tracker can read the previous `no_hearth` flag as a citizen and look for a timer on `true`. | 12 | 29 | 19 Nov |
| [`core_dani`][core_dani] | `passive_transformer_component.lua:171`<br>The sunlight timer checks four blocks above a processor even when it has no world position. Reproduced offline with simulated data. | 10 | 22 | 13 Dec |
| [`archipelago_biome`][archipelago_biome] | `fisher.lua:242`<br>The fisher looks up gathering XP in a missing `harvested_target` rewards table. The code already checks the target itself. | 5 | 38 | 13 Dec |
| [`homf`][homf] | `customizer.lua:130`<br>Finishing customization asks for the ID of an invalid entity. The trace does not show when it became invalid. | 5 | 12 | 11 Dec |
| [`swamp_goblins`][swamp_goblins] | `spirit_walker.lua:69`<br>Placing the spirit ball fails when the game adds an offset to the caster’s position. The two values are not both valid points. | 5 | 10 | 5 Dec |
| [`prioritera`][prioritera] | `prio.lua:79`<br>While assigning a worker, the distance check reaches the engine without a valid region and point pair. | 5 | 5 | 9 Dec |
| [`paladin_vyr`][paladin_vyr] | `ruins_encounter.lua:13`<br>The Last Oath encounter collects entities recursively and requests an ID from an invalid reference. | 4 | 22 | 9 Dec |
| [`archipelago_biome`][archipelago_biome] | `ocean_renderer.lua:59`<br>While looking for water for a gust, the renderer checks the type of a selection hit that has no entity. | 4 | 18 | 14 Dec |
| [`stonehearth_beam`][stonehearth_beam] | `beam_roster.js:127`<br>A delayed roster update tries to read traits when there is no selected character. | 4 | 11 | 28 Nov |
| [`cy_build_expansion`][cy_build_expansion] | `cy_building_vision_client.lua:327`<br>The structure renderer hits a missing value while looking up an old roof entry in `service.roofs`. | 4 | 4 | 8 Dec |
| [`creative_mode`][creative_mode] | `creative_mode_call_handler.lua:358`<br>A command uses a missing entity. The report does not identify which player action triggered it. | 3 | 3 | 14 Dec |
| [`care_cats`][care_cats] | `mod_support/homf/customizer_controller.lua:32`<br>The `homf` integration asks for a kingdom before it has a population object. | 2 | 5 | 19 Nov |
| [`whats_stuck`][whats_stuck] | `whats_stuck_tracker.lua:133`<br>The item scan reads the list of failed deliveries when the restock director is unavailable. | 2 | 4 | 1 Dec |
| [`smart_crafter`][smart_crafter] | `smart_craft_order_list.lua:149`<br>The crafting list tries to use an order that is missing at the time of the callback. | 2 | 3 | 29 Nov |
| [`hunter`][hunter] | `hunter_dispatch_quest_encounter.lua:73`<br>When returning citizens at the end of a quest, the game tries to read the player ID from a missing quest context. | 2 | 2 | 29 Nov |

## Checks and changed code

These checks can deliberately stop a request. Neither report establishes a bug in the current release.

| Mod | What the check saw | Installs | Hits | Last seen |
|---|---|---:|---:|---|
| [`citizen_equipment`][citizen_equipment] | `equipment_call_handler.lua:13`<br>An equipment request failed the citizenship check. The copy checked on 14 Dec returns early for a non-citizen instead. **Code changed; not retested.** | 16 | 34 | 7 Dec |
| [`colony_kernel`][colony_kernel] | `lib/compatibility.lua:67`<br>A load-time check expected ACE’s reconsideration function directly beneath its own. Another wrapper, including one from AOC, could change that order. The report does not identify which one. | 6 | 7 | 21 Nov |

## Missing content

Here the mod name identifies the **content being requested**, not necessarily the mod that requested it. A save or building template can reference an older version or a mod that isn't installed. For example, both `jobs:fisher` and `decoration:lei` are present in the copy of `archipelago_biome` checked on 14 December.

| Mod | What could not be loaded | Installs | Hits | Last seen |
|---|---|---:|---:|---|
| [`kitsune`][kitsune] | `moon_sheep`<br>Creating an entity | 5 | 7 | 9 Dec |
| [`settlementdecor`][settlementdecor] | `jobs:gardener`<br>Loading a job | 4 | 6 | 12 Dec |
| [`miner_prof`][miner_prof] | `jobs:miner`<br>Loading a job | 3 | 37 | 11 Dec |
| [`swamp_goblins`][swamp_goblins] | `jobs:npc:baby`<br>Loading a job | 3 | 22 | 27 Nov |
| [`cm`][cm] | `build:brushes:pattern:wood_blended_diagonal`<br>A building template needs Clan Muramasa | 3 | 13 | 14 Dec |
| [`cm`][cm] | `jobs:npc:big_bird_worker`<br>Loading a job | 3 | 4 | 11 Dec |
| [`dvoid_mbs_training`][dvoid_mbs_training] | `jobs:trainee`<br>Loading a job | 2 | 6 | 29 Nov |
| [`dvoid_mbs_training`][dvoid_mbs_training] | `jobs:scholar`<br>Loading a job | 2 | 6 | 29 Nov |
| [`dvoid_mbs_training`][dvoid_mbs_training] | `jobs:disciple`<br>Loading a job | 2 | 6 | 29 Nov |
| [`cy_furnitures`][cy_furnitures] | `furniture:green_comfy_bed`<br>Looking up furniture for an inventory tracker in AOC | 2 | 5 | 2 Dec |
| [`box_o_vox_necromancer`][box_o_vox_necromancer] | `data:effects:summon_necronomicon`<br>Playing a summoning animation | 2 | 3 | 29 Nov |
| [`settlementdecor`][settlementdecor] | `robust_door`<br>Loading a building template | 2 | 2 | 28 Nov |
| [`nordlingmod`][nordlingmod] | `fireplace_big`<br>Loading a building fixture | 2 | 2 | 6 Dec |
| [`archipelago_biome`][archipelago_biome] | `jobs:fisher`<br>Loading a job | 2 | 2 | 21 Nov |
| [`kingdoms_ex`][kingdoms_ex] | `jobs:paladin`<br>Loading a job | 2 | 2 | 11 Dec |
| [`archipelago_biome`][archipelago_biome] | `decoration:lei`<br>Loading a building template | 2 | 2 | 1 Dec |

## How to read the numbers

- **14 December 2026 snapshot.** The 30-day overview returned 300 of 992 error groups, ordered by distinct installations, then by hits. This page selects third-party mod entries seen on at least two installations. It leaves out the base game, ACE, AOC and cases based only on which mods were installed.
- **One row per selected error group.** Where a template warning and a missing item point to the same lookup, only one is shown. Installations can appear in several rows. Don't add the counts or use them to rank mods: we don't know how often each feature was used.
- **Last seen** is the most recent report in the snapshot (UTC), not a test of the latest release. Hits are the stored totals for groups active in the window and can include earlier occurrences.
- **Privacy.** Only summaries and aggregate counts are shown. No raw logs, player details, installation IDs or individual mod lists are published.

[help]: https://github.com/Alviun/all-of-the-compute/issues/new?title=Mod%20error%20report%3A%20
[archipelago_biome]: https://steamcommunity.com/sharedfiles/filedetails/?id=1370165251
[box_o_vox_necromancer]: https://steamcommunity.com/sharedfiles/filedetails/?id=1379763084
[care_cats]: https://steamcommunity.com/sharedfiles/filedetails/?id=2976091472
[citizen_equipment]: https://steamcommunity.com/sharedfiles/filedetails/?id=3816688239
[cm]: https://steamcommunity.com/sharedfiles/filedetails/?id=2976091683
[colony_kernel]: https://steamcommunity.com/sharedfiles/filedetails/?id=3801171519
[core_dani]: https://steamcommunity.com/sharedfiles/filedetails/?id=1403214892
[creative_mode]: https://steamcommunity.com/sharedfiles/filedetails/?id=2830847774
[cy_build_expansion]: https://steamcommunity.com/sharedfiles/filedetails/?id=3766836432
[cy_furnitures]: https://steamcommunity.com/sharedfiles/filedetails/?id=3677669187
[dvoid_mbs_training]: https://steamcommunity.com/sharedfiles/filedetails/?id=1502731871
[homf]: https://steamcommunity.com/sharedfiles/filedetails/?id=1366808772
[hunter]: https://steamcommunity.com/sharedfiles/filedetails/?id=2232330782
[kingdoms_ex]: https://steamcommunity.com/sharedfiles/filedetails/?id=1949676233
[kitsune]: https://steamcommunity.com/sharedfiles/filedetails/?id=3839189861
[miner_prof]: https://steamcommunity.com/sharedfiles/filedetails/?id=3795575196
[nordlingmod]: https://steamcommunity.com/sharedfiles/filedetails/?id=3659877729
[paladin_vyr]: https://steamcommunity.com/sharedfiles/filedetails/?id=3823082146
[prioritera]: https://steamcommunity.com/sharedfiles/filedetails/?id=3809282393
[settlementdecor]: https://steamcommunity.com/sharedfiles/filedetails/?id=1360101870
[smart_crafter]: https://steamcommunity.com/sharedfiles/filedetails/?id=1366720561
[stonehearth_beam]: https://steamcommunity.com/sharedfiles/filedetails/?id=1617895793
[swamp_goblins]: https://steamcommunity.com/sharedfiles/filedetails/?id=1620908839
[whats_stuck]: https://steamcommunity.com/sharedfiles/filedetails/?id=1489421545
