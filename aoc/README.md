# All Of The Compute (AOC)

**Current release build: 1.3.0**

Performance, stability and quality-of-life fixes for Stonehearth and ACE, made by Alviun. Built and tested with
Stonehearth release-949 and ACE 0.9.6.23b. Keep backups of important saves.

## What it does

- **Less work, faster loading:** leaked listeners, timers and traces are released, and repeated scans and redundant
  updates are removed, so long sessions stay faster and the game loads sooner.
- **Bug fixes:** hundreds of fixes for bugs in Stonehearth and ACE code, such as stuck interface states, lost
  reservations, broken cleanup and script errors caused by broken game data.
- **New things to use:** work priorities, move orders for every hearthling, a rebuilt Graphics tab, a recommended town
  size, a mod conflict check and a loading bar that shows real progress.
- **Optional rules (off by default):** shepherds tend their animals before crafting, no golems from mining, lighter
  Undergrowth raids, a longer pause between random raids, and food that keeps for times one can guess.

The changelog distinguishes performance improvements from bug fixes and optional changes to the game rules.

## Install

Subscribe on the Steam Workshop and enable AOC in the Mods menu. Without Steam, put AOC's `.smod` file in the game's
`mods` folder instead. Use one copy of AOC. The 64-bit game is recommended; Force 32-bit is also supported.

ACE is optional. If you play without it, fixes for ACE code stay off.

## Settings

AOC's choices are in two places in the Settings window:

- **Graphics**: shadows, lamps, draw distance and field of view. AOC shadows need ACE.
- **Gameplay → All Of The Compute (AOC)**: everything else. This list needs ACE; without it the game has no place
  for a mod's own settings, and AOC keeps its defaults.

Hover over a name to see what it does; the last line says what it is by default and whether the host decides.

A few settings do more than fits there:

- **Move any hearthling, not only soldiers**: a hearthling with an order walks the ordinary way and runs from enemies.
  One told to stay at the banner or a safety standard has a "!" over its head, still eats, sleeps and joins
  celebrations, and comes back to the spot afterwards.
- **Miners finish digging before hauling**: a miner goes on while the zone has blocks left and one was mined in
  the last five minutes, for at most half an hour. Then the stone is carried to the building.
- **Shepherds tend their animals first**: strays wait until the pastures are full. An animal that wanders out and
  back is left alone; one that stays out for two hours is fetched.
- **Food spoils by kind**: the times count for food that lies on the ground; storage and cold storage make them longer, as in ACE.
  Rotten food stays for a day, so you see what was lost. Food from other mods keeps its own time.
- **Shorter dragon sight**: the dragons' own sight is put back while the game saves, so the save works without AOC.
  **Quiet flies** does the same with the flies' sound.

At the end of the list, open **Individual fixes (troubleshooting)** to look up a fix by name, topic or ID (for
example, `V-821`). Hover over its name to see what it changes. A tick means the fix is enabled in your settings. If it says
**not active**, check the reason next to it. Some fixes need ACE, a particular version of the game code,
or a single-player game. Server status is available only after a world loads.

Click **OK** to save. Closing the window or choosing **Cancel** discards your changes. Individual fixes take
effect when you next start or load a game. For a clean comparison, restart Stonehearth after changing settings.
To turn AOC off completely, disable it in the Mods menu.

## Multiplayer

The host controls **AOC fixes in multiplayer** and the game rules. Some fixes are single-player only, including
resting wild animals, fish and water plants outside the camera's view.

The host can see the recommended town size below the max hearthlings slider. The estimate counts hearthlings
across connected players and shows both a total and a per-town recommendation. Guests do not see it.

## Compatibility

The main menu warns about mods that are known to be broken or to conflict with AOC, and says when a mod needs a helper
such as Mod Repairer. Mods that change the same game code as AOC (Steady Hearth, Colony Kernel, HearthOptimizer,
Effective Hearth and Gomgom's Stonehearth Optimizer) are named as not compatible; AOC never turns them off for you.

If an ACE update or another mod changes a function that a version-sensitive fix expects, AOC can skip that fix.
Check **Individual fixes (troubleshooting)** for its status.

AOC also corrects a few game data files directly (such as sound names in some effects and the male zombie's
animations) and uses its own copy of the loading page. These stay active while AOC is enabled.
When another mod overrides the same file, mod load order decides which one is used.

## Known limitations

- A loading crash with Windows status `0xC0000374` has also occurred without AOC. Restart Stonehearth and try
  loading again. If it fails at the same point, keep the original save and report which save was affected.
- Saves can keep objects or data from removed mods. AOC cannot repair every such save.
- Rarely, the game starts with parts of the interface not responding. AOC recovers the known cases on its own;
  otherwise a restart helps.

## Optional diagnostics

On the title screen AOC asks once whether you want to send short technical reports to its developer. Nothing is sent
unless you choose Yes. **What exactly is sent?** lists every item, and **Show a report** shows the exact report before
you decide. Save, town and hearthling names, Steam and Windows names, and files from your computer are never sent.
With ACE, turn it on or off at any time under Settings → Gameplay → All Of The Compute (AOC). Turning it off stops
sending at once and, while online, deletes everything your installation sent. Without ACE that list is not there: set
`diag_share` to `false` under `mods` → `aoc` in `user_settings.json` in the game folder.

## Reporting problems

If you opted in, AOC can send error details and flag a session that ended unexpectedly. That alone does not
tell us whether the game crashed, froze or was closed. You may be asked what happened the next time you start.

For a reproducible problem, send Alviun a message on the ACE Discord or by DM. Include:

- What you did, what you expected and what happened. For a loading issue, say whether you reached the menu,
  saw the world or got as far as placing the banner.
- Your AOC and ACE versions (or no ACE), other mods, and whether you were playing solo, hosting or joining.
- Whether it happens on a new world, a particular save or both, if known.

If possible, copy `stonehearth.log` from the game folder **before restarting**. This is the full game log,
not the optional diagnostic report. Check it for personal details before sharing it.

## Changelog

The changes in each release are listed in the Steam Workshop change notes.

## License and credits

AI disclosure: All Of the Compute (AOC) is made with generative AI under my direction. It contains AI-generated code
(Lua, JavaScript, shaders), AI-generated text (setting names and descriptions, in-game notices and the change notes)
and AI-generated data files (JSON). AOC's small translation of its own texts into Chinese, Japanese and Russian is also
made with AI. The intro is drawn by AI-written code. AOC contains NO AI-generated models, sounds or music. Every change is reviewed and tested in the game before it
is released.

AOC's own work is released under the zlib License (`LICENSE.txt`): free to use, change and share, as long as a changed
copy says it is changed and does not present itself as AOC. Parts copied from Stonehearth ACE are used under ACE's MIT
License, parts copied from Stonehearth remain Radiant Entertainment's, and the bundled fonts are under the SIL Open Font
License; see `NOTICE.txt`.
