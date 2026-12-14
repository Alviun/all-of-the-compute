--[[
   V-446 config reserve (gate mods.aoc.v446_config_fix, DEFAULT ON since 2026-10-11: Alviun's explicit default-on choice
   with the persistent key and scope below, Codex G-1106 GO after the fix/control cells; kill switch =false; scope G-1052).

   The engine's Lua->JSON converter shares one process-global JSONNode per Lua constant and copies it with an
   unlocked refcount inc/dec from both the client and the simulation thread; a lost update frees the shared `true`
   node while handles remain (V-360 boolean holes, then the 0xC0000374 double free). Array elements keep sharing the
   node, and the engine's config store kept them where a datastore did not: C-965/C-966 measured +4096 on both nodes
   after a set_config of N true + N false, unchanged through a real world -> menu in the same process (the old
   ballast, anchored in a datastore, fell 8193 -> 1 at that boundary; G-950). A normal Quit with the reserve in place
   exited cleanly in every observed leg (C-967: 8/8, deficits down to -3; C-969: after a second world in the same
   process); that bounds the exit path for the deficits seen, it is no guarantee for larger ones.

   The reserve is written once per server VM by the first executable statement of the server entry point, through
   _host:set_config (radiant/lib/util.lua:250-252). C-966 read it from outside ~4.6 s before `world detected`;
   converter use before the server VM exists is not covered. Only the top-level key aoc_v446_reserve is written,
   deliberately outside mods.*: AOC's UI gates read the whole mods.aoc subtree and ACE's settings screen reads all of
   mods, and neither should carry the array. set_config persists it to user_settings.json (~94 KB at N=4096).
   C-968/C-969 measured a key read back from the file as inert for the converter's shared constants (separate nodes;
   the shared count stayed 1 through whole boots with the key present and the module or all patches off); Alviun
   accepted that a key left behind after disabling or removing the mod stays in the file (2026-10-07). It is never
   cleared in-process: a live reserve may carry a deficit, and Lua cannot tell converter copies from file copies.

   The reserve is finite and the race stays: inc/dec remain non-atomic, so this only keeps a deficit away from zero.
   It refuses while the old ballast (v446_fix, v446_ballast_server, v446_ballast) is on, so that form can never
   carry this prototype's outcome.

   Scope, as implemented (G-1055): only the engine build the mechanism was measured on (product version 1.1.0.949,
   read from _radiant.sim at entry) and only with _host:set_config present; anything else writes nothing and logs the
   value it read. The reserve protects only this process (set_config still persists the key to user_settings.json,
   where it is inert) and changes no session, saved or remoted state, so it is the same in SP and on an MP host
   (whose MP state is not known this early); a remote MP client runs no server entry, so its process gets no reserve
   from it, but its process still gets the reserve from its own title session's server VM (c149, V-786). V-786
   (install_catalog below) writes the reserve earlier, at the server VM's catalog build. MP host and remote client were
   measured in c149 (local 2P on loopback).

   V-1283 (gate mods.aoc.v1283_fix, default on, kill switch =false; every refusal above applies too): the converter
   (stonehearthd FUN_180c51500) shares more constants than the two booleans, each copied with the same unlocked count.
   A table without array and hash part is answered with the shared empty-object node (FUN_180c5e210 returns -2) and a
   function with the shared "function" string; as array elements both keep the shared node, as the booleans do
   (measured from outside, cells_fix_20261123_102202: 1000 new empty tables raised the first by exactly 1000, 1000
   references to one function the second). Without a reserve each of those counts is 1, so a single lost update frees
   the node: an ordinary start died on libjson's "decRef on a 0 refcount internal" with the boolean reserve in place
   (2026-11-06, cells_fix_20261106_105117). The same array therefore also carries N_OBJECT new empty tables and N_FN
   references to one function, which adds about 33 KB to user_settings.json (7 bytes per empty table and 15 per
   function reference, cells_fix_20261123_103329). An extended write that fails is followed by the booleans alone.
   Not covered: the null constant (only a top-level nil is answered with it, and a named config key takes a private
   copy: 200 keys set to nil left the count unchanged), the duplicate-entry constant (it can be held: 1000 references
   to one table raised it by 997; left out because the reserve would put its text, "INVALID -- DUPLICATE TABLE ENTRY",
   into the player's settings file) and the userdata constant (every use logs a row; none in 13,300 archived logs).
]]

local V446Cfg = {}

local KEY = 'aoc_v446_reserve'
local N = 4096
local OLD_GATES = { 'v446_fix', 'v446_ballast_server', 'v446_ballast' }
local KNOWN_BUILD = '1.1.0.949'
local N_OBJECT = 4096   -- V-1283: empty tables are as common in converted data as booleans
local N_FN = 256        -- V-1283: a function in converted data is rare

V446Cfg.KEY = KEY
V446Cfg.N = N
V446Cfg.N_OBJECT = N_OBJECT
V446Cfg.N_FN = N_FN
V446Cfg.KNOWN_BUILD = KNOWN_BUILD
V446Cfg.state = 'pending'

-- Seams for the offline test; the real ones read the engine and write its config store.
V446Cfg._set_config = function(key, value) _host:set_config(key, value) end
V446Cfg._product_version = function() return _radiant.sim.get_product_version_string() end
V446Cfg._has_set_config = function() return _host ~= nil and _host.set_config ~= nil end
V446Cfg._is_server = function() return radiant.is_server == true end
-- Seconds of real time, or nil: only for the receipt's duration.
V446Cfg._now = function()
   local ok, t = pcall(function() return _host:get_realtime() end)
   return ok and type(t) == 'number' and t or nil
end

-- V-786 (default on since 0.96.4 after the c149 2P fix/control; kill switch mods.aoc.v786_fix=false; the
-- v446_config_fix kill switch and every refusal below apply too): the same write at the catalog build of the SERVER
-- VM, which ACE's catalog_lib runs before the server entry (it requires the catalog scripts AOC's mixinto enables,
-- aoc/data/v785/catalog_scripts_mixin.json). That covers the server VM's Lua before its entry (c149: 10 s earlier).
-- Still once per VM: a VM that wrote here skips the server entry write. A client VM never writes: every game process
-- has its own server VM first (the title session, or the host's world), whose reserve stays in the process-global
-- config store, so a remote MP client is already covered (c149 control: P2's shared true/false counts 4097/4097 from
-- its title session's server entry), and a client VM has no build reader (_radiant.client has no version API).
function V446Cfg.install_catalog()
   local okV, server = pcall(V446Cfg._is_server)
   if not okV or not server then
      return
   end
   local okG, on = pcall(function() return radiant.util.get_config('v786_fix', true) ~= false end)
   if not okG or not on then
      require('lib.quiet_log').wrap(radiant.log.create_logger('v446cfg')):always('PATCH v786_fix SKIPPED (kill switch mods.aoc.v786_fix=false)')
      return
   end
   V446Cfg._write('the catalog build of the server VM', 'v786_fix')
end

function V446Cfg.install_early()
   if V446Cfg.state == 'installed' and V446Cfg.where ~= nil then
      -- V-786 wrote this VM's reserve at the catalog build; keep the row for the install baseline, no second write
      require('lib.quiet_log').wrap(radiant.log.create_logger('v446cfg')):always('PATCH v446_config_fix INSTALLED (config reserve already written at %s; no second write at server entry)', V446Cfg.where)
      return
   end
   V446Cfg._write('server entry', 'v446_config_fix')
end

local function _held() end   -- the one function the reserve references

-- The reserve array: N true, N false and, with V-1283, N_OBJECT new empty tables and N_FN references to _held. Every
-- element is written in order from 1, so the table has an array part only: a hash part would make the converter write
-- named members, and a named member takes a private copy instead of the shared node.
local function _build(with_more)
   local arr = {}
   for i = 1, N do arr[i] = true end
   for i = N + 1, 2 * N do arr[i] = false end
   if with_more then
      local at = 2 * N
      for i = at + 1, at + N_OBJECT do arr[i] = {} end
      at = at + N_OBJECT
      for i = at + 1, at + N_FN do arr[i] = _held end
   end
   return arr
end
V446Cfg._build = _build

-- The shared refusals; nil when the reserve may be written, else the SKIPPED reason. The second value is the build read.
local function _refusal()
   if radiant.util.get_config('patches_enabled', true) == false then
      return 'patches disabled -- baseline mode'
   end
   if radiant.util.get_config('v446_config_fix', nil) == false then
      return 'kill switch mods.aoc.v446_config_fix=false'
   end
   for _, k in ipairs(OLD_GATES) do
      if radiant.util.get_config(k, false) == true then
         return string.format('old ballast gate mods.aoc.%s is on; the two forms never run together', k)
      end
   end
   local okV, ver = pcall(V446Cfg._product_version)
   if not okV or ver ~= KNOWN_BUILD then
      return string.format('engine build %s is not the measured %s', okV and tostring(ver) or ('unreadable: ' .. tostring(ver)), KNOWN_BUILD)
   end
   local okA, hasA = pcall(V446Cfg._has_set_config)
   if not okA or hasA ~= true then
      return '_host:set_config is not available'
   end
   return nil, ver
end

-- where: 'server entry' or a catalog build. A refusal at the catalog build leaves the VM pending, so the server entry
-- still decides (and logs) on its own; the server entry consumes the VM either way.
function V446Cfg._write(where, row_key)
   if V446Cfg.state ~= 'pending' then
      return
   end
   local entry = (row_key == 'v446_config_fix')
   if entry then V446Cfg.state = 'skipped' end
   local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v446cfg'))
   local ok, err = pcall(function()
      local why, ver = _refusal()
      if why then
         log:always('PATCH %s SKIPPED (%s)', row_key, why)
         if entry then log:always('PATCH v1283_fix SKIPPED (the config reserve is not written; its own row names why)') end
         return
      end
      -- V-1283: the other shared constants ride in the same array; a fault there never costs the booleans
      local more_off = radiant.util.get_config('v1283_fix', true) == false
      local more, more_err = not more_off, nil
      local t0 = V446Cfg._now()
      if more then
         local okM, errM = pcall(function() V446Cfg._set_config(KEY, _build(true)) end)
         if not okM then more, more_err = false, errM end
      end
      if not more then
         V446Cfg._set_config(KEY, _build(false))
      end
      local t1 = V446Cfg._now()
      V446Cfg.state = 'installed'
      if entry then
         log:always('PATCH v446_config_fix INSTALLED (config reserve %s: %d true + %d false array elements through _host:set_config at server entry; build %s; this process only -- SP or MP host, remote MP clients not covered)', KEY, N, N, ver)
      else
         V446Cfg.where = where
         log:always('PATCH %s INSTALLED (config reserve %s: %d true + %d false array elements through _host:set_config at %s; build %s; this process only)', row_key, KEY, N, N, where, ver)
      end
      -- One bounded receipt per VM for the write (a return to the menu starts a new VM, so a process can log two).
      -- Deliberately no in-process read-back: reading the array back through
      -- the converter would itself run 2N unlocked inc/dec pairs on the shared nodes, the very race this guards
      -- against. Activation (shared count >= N+1) is bound from outside the process (tools/v446_immortal_statics.ps1).
      log:always('%s DELIVERED #1 config reserve written: %d true + %d false under %s at %s (activation is read from outside the process)', entry and 'V446' or 'V786', N, N, KEY, where)
      if more then
         log:always('PATCH v1283_fix INSTALLED (the config reserve also holds %d new empty tables and %d references to one function: the shared empty-object and function constants of the Lua->JSON converter; same write and scope as the reserve)', N_OBJECT, N_FN)
         log:always('V1283 DELIVERED #1 the config reserve also holds %d empty tables and %d function references, written at %s; the whole write took %s ms (activation is read from outside the process)', N_OBJECT, N_FN, where, (t0 and t1) and string.format('%d', math.floor((t1 - t0) * 1000 + 0.5)) or '?')
      elseif more_off then
         log:always('PATCH v1283_fix SKIPPED (kill switch mods.aoc.v1283_fix=false)')
      else
         log:always('PATCH v1283_fix SKIPPED err=%s (the booleans were written alone)', tostring(more_err))
      end
   end)
   if not ok then
      if entry then V446Cfg.state = 'skipped' else V446Cfg.state = 'pending' end
      log:always('PATCH %s SKIPPED err=%s', row_key, tostring(err))
      if entry then log:always('PATCH v1283_fix SKIPPED (the config reserve is not written; its own row names why)') end
   end
end

return V446Cfg
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 037757e8
