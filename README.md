# All Of The Compute (AOC)

Performance, stability and quality-of-life fixes for **Stonehearth** and **ACE** (Stonehearth: Authentic Campaign
Experience), made by Alviun.

This repository holds AOC's source: the `aoc/` folder is the mod exactly as released on the Steam Workshop, file for
file. The current version is **0.99.9** (pre-release), built and tested with Stonehearth release-949 and ACE 0.9.6.23.

## Install

Subscribe to AOC on the Steam Workshop and enable it in the game's Mods menu. That is the only supported way to install
AOC; there are no game files to replace and nothing to run besides the game.

ACE is optional. Without it, the fixes for ACE code stay off.

The player guide (settings, the optional rules, reporting problems) is [`aoc/README.md`](aoc/README.md).

## What is in `aoc/`

| Folder | Contents |
|---|---|
| `patches/` | The fixes, one module per fix, each with its own switch (`mods.aoc.*` in `user_settings.json`) |
| `ui/` | The interface fixes and AOC's own screens (Settings, Graphics, loading bar, diagnostics question) |
| `data/` | Shaders and render pipelines (AOC's shadows and lamps), sounds, game data mixins |
| `lib/`, `call_handlers/`, `components/`, `ai/`, `mixins/` | Shared code and the game hooks the fixes use |
| `locales/` | English, Chinese, Japanese and Russian text |

Comments refer to internal finding numbers (`V-…`); the changelog on the Workshop describes each release in plain
words.

## License

AOC's own work is under the zlib License ([`LICENSE.txt`](LICENSE.txt)): free to use, change and share, as long as a
changed copy says it is changed and does not present itself as AOC. Parts copied from Stonehearth ACE are used under
ACE's MIT License, parts copied from Stonehearth remain Radiant Entertainment's, and the bundled fonts are under the SIL
Open Font License; see [`NOTICE.txt`](NOTICE.txt).

## AI disclosure

AOC is made with generative AI under Alviun's direction: its code (Lua, JavaScript, shaders), its text (setting names
and descriptions, in-game notices, change notes and translations) and its data files (JSON) are AI-generated. It
contains no AI-generated models, sounds or music. Every change is reviewed and tested in the game before release.
