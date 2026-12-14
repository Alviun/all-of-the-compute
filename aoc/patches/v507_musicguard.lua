--[[
   V-507 (gate v507_fix, default ON, SP-only via lib.mp_gate; kill switch
   mods.aoc.v507_fix=false).

   ACE Node can restore an encounter whose JSON no longer exists
   (`node.lua:372-377` -> `_sv._info = nil`). ACE's AceEncounter:activate
   (monkey_patches/ace_encounter.lua:13-23) registers music for a restored
   encounter with a parent BEFORE stock Encounter.post_activate (:47-56)
   reaps encounters whose JSON vanished, and get_encounter_music (:53-70)
   dereferences `self._sv._info.encounter_music` unguarded -- the restore
   throws before the intended cleanup (batch33 Ottoman archives: `_info=nil`
   at ace_encounter.lua:56 with the archipelago mod missing).

   Form (G-810: small delegating guard, no body replica): when the music is
   not yet resolved and `_sv._info` is nil, return nil WITHOUT committing
   `_encounter_music = false`, so a later valid load can still resolve the
   music; every other call goes to ACE's original body unchanged. Whether the
   encounter is then reaped is stock post_activate's decision, not this
   guard's claim. Registration is untouched.
]]

local V507 = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v507'))
local _installed = false
local _c = { calls = 0, missing_info = 0, cell_missing = 0, err = 0 }
V507.counters = _c
V507._in_cell = false

local function _install()
   local Encounter = radiant.mods.require('stonehearth.services.server.game_master.controllers.encounter')
   assert(type(Encounter) == 'table', 'Encounter missing')
   assert(rawget(Encounter, '_aoc_v507') == nil, 'already patched')
   local old = Encounter.get_encounter_music
   assert(type(old) == 'function', 'get_encounter_music missing')
   local d = debug.getinfo(old, 'S')
   assert(d.short_src:find('ace_encounter', 1, true)
      and d.linedefined == 53 and d.lastlinedefined == 70,
      'get_encounter_music is not the ACE body: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined))
   local MPG = require 'lib.mp_gate'
   Encounter._aoc_v507 = true
   Encounter._aoc_v507_old = old

   -- Small delegating guard: only the missing-_info case is answered here
   -- (nil, nothing committed); everything else is ACE's original body.
   Encounter.get_encounter_music = function(self)
      if MPG.latched() then return old(self) end   -- SP-only
      _c.calls = _c.calls + 1
      if self._encounter_music == nil and self._sv ~= nil and self._sv._info == nil then
         if V507._in_cell then
            _c.cell_missing = _c.cell_missing + 1
         else
            _c.missing_info = _c.missing_info + 1
            -- One bounded receipt per VM at the first real delivery: ACE raised
            -- at :56 here; nothing is committed and stock decides what follows.
            if _c.missing_info == 1 then
               log:always('V507 DELIVERED #1 restored encounter without JSON asked for music: nil returned, nothing committed (ACE raised at _sv._info)')
            end
         end
         return nil
      end
      return old(self)
   end
end

-- V507CELL (gate v507_cell): synthetic encounters through the installed replica.
local function _run_cell()
   local Encounter = radiant.mods.require('stonehearth.services.server.game_master.controllers.encounter')
   assert(rawget(Encounter, '_aoc_v507') == true, 'cell requires the fix installed')
   local fails = {}
   local function check(cond, name) if not cond then fails[#fails + 1] = name end end
   local function mk(info) return setmetatable({ _sv = { _info = info } }, { __index = Encounter }) end
   V507._in_cell = true
   local mi0 = _c.missing_info
   -- Arm 1: missing JSON -> nil, nothing committed, retry possible; the cell call is not a real receipt.
   local a = mk(nil)
   local ok1, r1 = pcall(function() return a:get_encounter_music() end)
   check(ok1 and r1 == nil and rawget(a, '_encounter_music') == nil and _c.missing_info == mi0 and _c.cell_missing >= 1,
      'arm1: saknad _info -> nil utan permanent false (cellprovenans, inget riktigt kvitto)')
   a._sv._info = { encounter_music = { music = 'm1', ambient = 'a1' } }
   local r1b = a:get_encounter_music()
   check(type(r1b) == 'table' and r1b.music == 'm1' and r1b.ambient == 'a1', 'arm1b: senare giltig JSON löser musiken')
   -- Arm 2: present JSON without music -> false committed (stock parity).
   local b = mk({})
   check(b:get_encounter_music() == nil and rawget(b, '_encounter_music') == false, 'arm2: JSON utan musik -> false som stock')
   -- Arm 3: sound keys resolve through sound_constants exactly like stock.
   local c = mk({ encounter_music = { music = 'plain' } })
   local r3 = c:get_encounter_music()
   check(type(r3) == 'table' and r3.music == 'plain' and r3.combat == nil, 'arm3: musiktabell byggd som stock')
   -- Arm 4 (control): the saved ACE body raises on missing _info.
   local d = mk(nil)
   local ok4 = pcall(function() return Encounter._aoc_v507_old(d) end)
   check(not ok4, 'arm4: stock (ACE) getter kastar på saknad _info -- defekten')
   V507._in_cell = false
   log:always('V507CELL %s arms=5%s', #fails == 0 and 'PASS' or 'FAIL',
      #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
end

function V507.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v507_fix', true) ~= true then
      log:always('PATCH v507_fix SKIPPED (kill switch mods.aoc.v507_fix=false)')
      return
   end
   if rawget(_G, 'stonehearth_ace') == nil then
      log:always('PATCH v507_fix SKIPPED (ACE not present; stock has no encounter music getter)')
      return
   end
   local ok, err = pcall(_install)
   if not ok then
      log:always('PATCH v507_fix SKIPPED err=%s', tostring(err))
      return
   end
   log:always('PATCH v507_fix INSTALLED (delegating nil guard: get_encounter_music returns nil for a restored encounter without JSON, nothing committed; ACE body otherwise)')
   pcall(function() require('lib.perf_counters').register('v507', _c) end)
   local want_cell = radiant.util.get_config('v507_cell', false)
   if want_cell == true or want_cell == 'true' then
      local fired = false
      local function arm() if fired then return end; fired = true; local okc, errc = pcall(_run_cell); if not okc then log:always('V507CELL FAIL err=%s', tostring(errc)) end end
      radiant.events.listen_once(radiant, 'aoc:benchmark:world_ready', arm)
      radiant.events.listen_once(radiant, 'radiant:new_game', arm)
      radiant.events.listen_once(radiant, 'radiant:game_loaded', arm)
   end
end

return V507
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file f51db0ed
