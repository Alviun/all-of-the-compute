<h1 align="center">All Of The Compute (AOC)</h1>

<p align="center">
  <b>Performance, stability and quality-of-life fixes for Stonehearth and ACE</b><br>
  made by Alviun
</p>

<p align="center">
  <a href="https://steamcommunity.com/sharedfiles/filedetails/?id=3783969029"><img alt="Steam Workshop" src="https://img.shields.io/badge/Steam%20Workshop-subscribe-1b2838?logo=steam"></a>
  <a href="https://github.com/Alviun/all-of-the-compute/releases"><img alt="Version" src="https://img.shields.io/badge/version-1.4.0-3987e5"></a>
  <img alt="Stonehearth" src="https://img.shields.io/badge/Stonehearth-release--949-6c6045">
  <img alt="ACE" src="https://img.shields.io/badge/ACE-0.9.6.23b-6c6045">
  <a href="https://github.com/StonehearthACE-team/stonehearth_ace/commits/unstable-work/"><img alt="AOC reports with changes in ACE: 117" src="https://img.shields.io/badge/AOC%20reports%20with%20changes%20in%20ACE-117-2f8f5b"></a>
  <a href="LICENSE.txt"><img alt="License: zlib" src="https://img.shields.io/badge/license-zlib-green"></a>
</p>

<p align="center">
  <img src="docs/images/time_to_play.png" alt="Time until you can play, with and without AOC" width="820">
</p>

AOC makes Stonehearth load sooner, run smoother and break less. Changes to the rules of the game are options in the
settings. It works with **ACE** (Stonehearth: Authentic Campaign Experience) and on its own.

## What you get

- **Faster loading.** Starting the game and loading a town take about half the time.
- **Smoother play.** Leaked listeners, timers and traces are released, and repeated scans and redundant updates are
  removed, so the game draws more frames and long sessions stay fast. Trees, crops, furniture and houses outside
  the picture are not drawn, and the slice view and x-ray cost nothing until you turn them on; the picture is the same.
- **Hundreds of bug fixes** in Stonehearth and ACE code: stuck interface states, lost reservations, broken cleanup,
  script errors caused by broken game data, and many more.
- **AOC reports in ACE.** Of the 120 issues we've reported, 117 now have matching changes in ACE, including
  fixes on its development branch that aren't on Steam yet. We've confirmed full or partial fixes for 116 of them.
- **New things to use:** work priorities, move orders for any hearthling, a rebuilt Graphics tab with AOC's own
  shadows, a camera that zooms in closer, a difficulty you can change in a running town (ACE), a recommended town size,
  a mod conflict check, a loading bar that shows real progress and a map pick that shows the land that will load.
  In single-player the game autosaves when you pause, if a save is soon due.
- **Optional savings and views, off by default:** cheaper item shadows, resting for pasture poyos far from the camera
  (ACE, single-player) and x-ray that keeps low turf huts visible.
- **Optional controls, off by default:** the game slows down or pauses when a fight starts, a hearthling goes down, an
  alarm comes or while you build (single-player), the camera moves at the screen edges, and it comes closer to the
  ground.
- **Optional rules, off by default:** shepherds tend their animals before crafting, no golems from mining, lighter
  Undergrowth raids, a longer pause between random raids, and food that keeps for times that make sense.

Every fix has its own switch, and every release lists its changes in plain words.

## Measured

AOC 0.99.9 against ACE 0.9.6.23 without AOC, on one PC (AMD Radeon RX 9070 XT), on 14 December 2026: starting the game,
three test towns and three players' towns, two runs with and two without AOC in each (one each in one player's town).

| | With AOC |
|---|---|
| Time until you can play | **−45 % to −65 %** |
| FPS while playing | **+100 % to +205 %** in towns of some size (+7 % in a small town that already runs at 420 FPS) |
| Slowest frames (1 % low FPS) | **+42 % to +115 %** in towns of some size |
| Server thread work | **−19 % to −56 %** |
| Server script memory | **−30 % to −54 %** |
| Highest RAM use | **−7 % to −20 %** |
| Video memory (VRAM) | +13 % to +19 %: AOC's own shadow maps |

The graphics card works harder with AOC, mostly because it draws about twice as many frames.

<p align="center">
  <img src="docs/images/fps.png" alt="FPS while playing, with and without AOC" width="820">
</p>

<details>
<summary><b>More measurements</b></summary>

<p align="center">
  <img src="docs/images/change_map.png" alt="Every measure and scenario: the change with AOC" width="820"><br><br>
  <img src="docs/images/history_time_to_play.png" alt="Time until you can play, every round measured" width="820"><br><br>
  <img src="docs/images/ram_peak.png" alt="Highest RAM during the run" width="820"><br><br>
  <img src="docs/images/server_breakdown.png" alt="Server work by kind" width="820">
</p>

</details>

## Install

### 1. With Steam (recommended)

1. Subscribe to AOC on the [Steam Workshop](https://steamcommunity.com/sharedfiles/filedetails/?id=3783969029).
2. Start Stonehearth, open **Mods** and enable **All Of The Compute (AOC)**.

Steam keeps AOC up to date.

### 2. Without Steam

1. Download `aoc-v<version>.smod` from the [latest release](https://github.com/Alviun/all-of-the-compute/releases/latest).
2. Put it in the game's `mods` folder. It is in the folder where Stonehearth is installed, next to `Stonehearth.exe`,
   and already holds `stonehearth.smod` and `radiant.smod`:
   - a Steam copy: `C:\Program Files (x86)\Steam\steamapps\common\Stonehearth\mods` (or in Steam: right-click
     Stonehearth → **Manage** → **Browse local files**, then open `mods`)
   - another copy: the folder you installed Stonehearth into, then `mods`
3. Start Stonehearth and check that **All Of The Compute (AOC)** is enabled under **Mods**.

To update, replace the file with the one from the newest release.

### Good to know

- Use one copy of AOC: the Workshop subscription or the `.smod` file, not both.
- ACE is optional. Without it, the fixes for ACE code stay off.
- There are no game files to replace and nothing to run besides the game.
- The player guide (settings, the optional rules, reporting problems) is [`aoc/README.md`](aoc/README.md).

## For mod authors

See [Mod error reports](docs/mod-errors.md) for errors players have shared through AOC's opt-in diagnostics, which files or items came up, and how often. If you'd like a hand tracking one down, [open an issue](https://github.com/Alviun/all-of-the-compute/issues/new).

## This repository

The `aoc/` folder is the mod exactly as released, file for file; each release has a tag and an entry under
[Releases](https://github.com/Alviun/all-of-the-compute/releases) with its change notes.

| Folder | Contents |
|---|---|
| `aoc/patches/` | The fixes, one module per fix, each with its own switch (`mods.aoc.*` in `user_settings.json`) |
| `aoc/ui/` | The interface fixes and AOC's own screens (Settings, Graphics, loading bar, diagnostics question) |
| `aoc/data/` | Shaders and render pipelines (AOC's shadows and lamps), sounds, game data mixins |
| `aoc/lib/`, `aoc/call_handlers/`, `aoc/components/`, `aoc/ai/`, `aoc/mixins/` | Shared code and the game hooks the fixes use |
| `aoc/locales/` | English, Chinese, Japanese and Russian text |

Comments refer to internal finding numbers (`V-…`).

## License

AOC's own work is under the zlib License ([`LICENSE.txt`](LICENSE.txt)): free to use, change and share, as long as a
changed copy says it is changed and does not present itself as AOC. Parts copied from Stonehearth ACE are used under
ACE's MIT License, parts copied from Stonehearth remain Radiant Entertainment's, and the bundled fonts are under the SIL
Open Font License; see [`NOTICE.txt`](NOTICE.txt).

## AI disclosure

AOC is made with generative AI under Alviun's direction: its code (Lua, JavaScript, shaders), its text (setting names
and descriptions, in-game notices, change notes and translations) and its data files (JSON) are AI-generated. It
contains no AI-generated models, sounds or music. Every change is reviewed and tested in the game before release.
