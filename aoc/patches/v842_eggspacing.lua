--[[
   V-842 (gate v842_fix, default on; kill switch mods.aoc.v842_fix=false; SP only via lib.mp_gate; Alviun 2026-10-29
   chose a bounded spacing search). ACE's Firstbloom EggHunt authors a 15-block spacing between eggs
   (egg_hunt_encounter.lua:147-152), but start_hunt fills _sv.eggs count-down (:59), the list is sparse in Lua 5.1 and
   the ipairs scan never sees an egg, so fresh hunts place eggs with no spacing at all. Making the list dense (V-630's
   v630_fix, reserved) would arm the scan inside an unbounded while loop that can hang the server when the territory
   has no room left.

   Fix: a pass-through on _create_egg (pinned span 101-164 and body hash). Stock places one egg; when that egg lies
   within 15 blocks of an egg already listed (pairs, so the sparse list counts), it is destroyed and stock runs again,
   at most TRIES placements per egg. The last placement is kept whatever its distance, so the hunt never waits longer
   than TRIES stock placements and never ends with fewer eggs than stock. Placement rules, water check and RNG use
   are stock's own; only the number of stock placements per egg changes.
]]

local MPGate = require 'lib.mp_gate'

local V842 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v842'))
local _installed = false
local _c = { eggs = 0, retries = 0, spaced = 0, kept_close = 0, mp = 0, delivered = 0 }
V842.counters = _c
V842._cell_active = false
V842.TRIES = 20
V842.SPACING = 15

local MODULE = 'stonehearth_ace.services.server.game_master.controllers.encounters.firstbloom.egg_hunt_encounter'
local SRC = 'egg_hunt_encounter.lua'
-- ACE 0.9.6.22 egg_hunt_encounter.lua: span and string.dump body hash (V-630's body_hash form)
local PIN = { 101, 164, '0032700e:3723' }

local function _too_close(self, egg)
   local at = radiant.entities.get_world_grid_location(egg)
   if not at then return false end
   for _, other in pairs(self._sv.eggs or {}) do
      if other ~= egg and other and other:is_valid() then
         local p = radiant.entities.get_world_grid_location(other)
         if p and p:distance_to(at) <= V842.SPACING then return true end
      end
   end
   return false
end

function V842._wrap(orig)
   return function(self, uri, hidden_uris)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return orig(self, uri, hidden_uris)
      end
      _c.eggs = _c.eggs + 1
      local egg = orig(self, uri, hidden_uris)
      local tries = 1
      while tries < V842.TRIES and egg and egg:is_valid() and _too_close(self, egg) do
         radiant.entities.destroy_entity(egg)
         _c.retries = _c.retries + 1
         egg = orig(self, uri, hidden_uris)
         tries = tries + 1
      end
      if tries > 1 then
         if egg and egg:is_valid() and _too_close(self, egg) then
            _c.kept_close = _c.kept_close + 1
         else
            _c.spaced = _c.spaced + 1
            if _c.delivered == 0 and not V842._cell_active then
               _c.delivered = 1
               pcall(function() log:always('V842 DELIVERED #1 a Firstbloom egg was placed again to keep the authored %d-block spacing', V842.SPACING) end)
            end
         end
      end
      return egg
   end
end

local function _basename(short_src)
   local s = tostring(short_src):gsub('\\', '/')
   return (s:match('([^/]+)%.lua$') or s) .. '.lua'
end

local function _install()
   local C = radiant.mods.require(MODULE)
   assert(type(C) == 'table', 'EggHunt missing')
   assert(rawget(C, '_aoc_v842') == nil, 'already patched')
   local orig = rawget(C, '_create_egg')
   assert(type(orig) == 'function', '_create_egg missing')
   local d = debug.getinfo(orig, 'S')
   assert(_basename(d.short_src) == SRC and d.linedefined == PIN[1] and d.lastlinedefined == PIN[2],
      '_create_egg drifted: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   local h, why = require('patches.v630_legacylist').body_hash(orig)
   assert(h == PIN[3], '_create_egg body differs: read ' .. tostring(h or why) .. ' pinned ' .. PIN[3])
   rawset(C, '_aoc_v842', true)
   rawset(C, '_create_egg', V842._wrap(orig))
end

function V842.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v842_fix', true) == false then
      log:always('PATCH v842_fix SKIPPED (kill switch mods.aoc.v842_fix=false)')
      return
   end
   local ok, err = pcall(_install)
   if not ok then
      log:always('PATCH v842_fix SKIPPED (fault: %s)', tostring(err))
      return
   end
   pcall(function() require('lib.perf_counters').register('v842', _c) end)
   log:always('PATCH v842_fix INSTALLED (Firstbloom eggs keep the authored %d-block spacing, at most %d placements per egg; MP keeps stock)', V842.SPACING, V842.TRIES)
end

return V842
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file eda27ec2
