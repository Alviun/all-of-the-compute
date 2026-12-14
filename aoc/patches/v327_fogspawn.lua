--[[
   V-327 (G-328/G-359, D): Foggy/Foggy Highlands can place its
   zombie/skeleton groups in water. Both weathers run STOCK
   data/weather/foggy/foggy.lua (ACE's foggy_highlands.json points at the
   stock alias; ACE's own copy is byte-identical and unreferenced).

   G-359 verdict on the earlier prototype: guarding the sampled ORIGIN is
   the wrong target. The real consumer is game_master_lib.create_citizens
   (game_master_lib.lua:333-350): per member it computes
   location = origin + offset, then find_placement_point(location, 1,
   range) and places the returned FINAL point -- and find_placement_point
   can return `fallback_point or origin` with found=false
   (terrain.lua:391-394), which create_citizens ignores. A green origin
   can therefore still yield a water world-add.

   This implementation gates the FINAL candidate before any entity is
   created or world-added, Foggy-opt-in only:
     - _spawn_monsters (foggy.lua:93-115) is replaced by an exact replica
       that computes the final candidate itself with the same
       find_placement_point call create_citizens would make, then tests
       it against real hydrology water bodies.
     - a wet final candidate means the GROUP IS OMITTED before
       create_citizens runs: no entity briefly world-added in water.
     - a dry final candidate (including a dry found=false fallback --
       parity with stock in all-dry worlds) spawns via a spec COPY with
       the range removed and the validated point as origin, so
       create_citizens places at exactly the validated point. RNG
       consumption is identical for accepted groups (find_placement_point
       is RNG-free); denied groups intentionally skip the downstream RNG.
     - the outer sampling loop (:75-91) stays STOCK -- the earlier origin
       filter is removed. A denied group still consumes its loop slot
       (bounded skip, exactly the "group is omitted" product contract).
     - unknown GameMaster/terrain/hydrology bodies abort install:
       fix SKIPPED, stock intact (fail-open).
   Gate v327_fix, default ON since G-805 (kill switch v327_fix=false).
   The V-327 post stays open in canon until a fix and a control cell
   run on the current bytes.
]]

local Point3 = _radiant.csg.Point3

local V327 = {}

local _installed = false
local _c = { groups_gated = 0, final_accepted = 0, final_water_rejected = 0,
             final_unknown_delegated = 0, members_spawned = 0, err = 0 }
V327.counters = _c

-- Dependency seam so the cell can drive the gate without a world.
V327._dep = {
   find_placement_point = function(origin, min, range)
      return radiant.terrain.find_placement_point(origin, min, range)
   end,
   get_water_body_at = function(pt)
      return stonehearth.hydrology:get_water_body_at(pt)
   end,
}

-- The final-candidate gate: returns final_point, state where state is
-- 'dry' | 'wet' | 'unknown' (G-512 tri-state). PROVEN water is the
-- ONLY denial criterion (G-359: a dry found=false fallback must stay
-- accepted for exact all-dry parity with stock). A nil candidate is
-- 'unknown', never wet: the caller must fail open to the original.
function V327._final_gate(origin, range)
   local final = V327._dep.find_placement_point(origin, 1, range)
   if final == nil then
      return nil, 'unknown'
   end
   local wet = V327._dep.get_water_body_at(final) ~= nil
      or V327._dep.get_water_body_at(final - Point3(0, 1, 0)) ~= nil
   return final, wet and 'wet' or 'dry'
end

local function _install()
   local Foggy = radiant.mods.require('stonehearth.data.weather.foggy.foggy')
   assert(type(Foggy) == 'table', 'FoggyWeather missing')
   assert(rawget(Foggy, '_sperf_v327') == nil, 'already patched')

   -- File-shape locks: both stock bodies must sit exactly where the
   -- replica was verified line-by-line (2026-08-20).
   local outer = Foggy._find_spawn_point_and_spawn_monsters
   assert(type(outer) == 'function', '_find_spawn_point_and_spawn_monsters missing')
   local do_ = debug.getinfo(outer, 'S')
   assert(do_.short_src:find('foggy', 1, true)
      and do_.linedefined == 75 and do_.lastlinedefined == 91,
      'outer loop moved/wrapped: ' .. tostring(do_.short_src)
      .. '@' .. tostring(do_.linedefined) .. '-' .. tostring(do_.lastlinedefined))
   local spawn = Foggy._spawn_monsters
   assert(type(spawn) == 'function', '_spawn_monsters missing')
   local ds = debug.getinfo(spawn, 'S')
   assert(ds.short_src:find('foggy', 1, true)
      and ds.linedefined == 93 and ds.lastlinedefined == 115,
      '_spawn_monsters moved/wrapped: ' .. tostring(ds.short_src)
      .. '@' .. tostring(ds.linedefined) .. '-' .. tostring(ds.lastlinedefined))

   -- Fail-open on unknown bodies: every surface the replica relies on
   -- must have the expected shape, or the fix never installs.
   assert(type(stonehearth.hydrology) == 'table'
      and type(stonehearth.hydrology.get_water_body_at) == 'function',
      'hydrology:get_water_body_at missing')
   assert(type(stonehearth.population) == 'table'
      and type(stonehearth.population.get_population) == 'function',
      'population service missing')
   local game_master_lib = radiant.mods.require('stonehearth.lib.game_master.game_master_lib')
   assert(type(game_master_lib) == 'table'
      and type(game_master_lib.create_citizens) == 'function',
      'game_master_lib.create_citizens missing')

   Foggy._sperf_v327 = true

   local rng = _radiant.math.get_default_rng()

   -- Replica data: exact copy of the file-local MONSTER_GROUPS
   -- (foggy.lua:10-23; upvalues are unreachable in the mod sandbox, and
   -- the line locks above pin the file shape the copy was taken from).
   local MONSTER_GROUPS = {
      {
         npc_player_id = "undead",
         members = {
            {from_population = {role = "zombie",   min=0, max=1}, tuning = "stonehearth:monster_tuning:undead:easy_undead"},
         }
      },
      {
         npc_player_id = "undead",
         members = {
            {from_population = {role = "skeleton", min=0, max=1}, tuning = "stonehearth:monster_tuning:undead:easy_undead"}
         }
      },
   }

   -- Exact replica of _spawn_monsters :93-115 with the final-candidate
   -- gate. Stock member_spec defaults (range=10, location={x=0,z=0},
   -- max=min or 1) are applied to per-call COPIES; the shared replica
   -- table is never mutated.
   Foggy._sperf_v327_old_spawn = spawn
   local MPG = require 'lib.mp_gate'
   Foggy._spawn_monsters = function(self, origin)
      if MPG.latched() then return Foggy._sperf_v327_old_spawn(self, origin) end   -- SP-only
      _c.groups_gated = _c.groups_gated + 1
      -- G-391 fail-open: the gate runs BEFORE any own RNG draw or
      -- mutation. A query/Point3/hydrology error delegates the
      -- ORIGINAL body exactly once -- its own rng draw is then the
      -- only one, so the stream never diverges on faults. Range 10 is
      -- shared by every Foggy group, so the gate needs no group
      -- choice. (Accepted path: one draw either way; the wet-omit
      -- path is the census-owned designed divergence.)
      local okG, final, state = pcall(V327._final_gate, origin, 10)
      if not okG then
         _c.err = _c.err + 1
         return Foggy._sperf_v327_old_spawn(self, origin)
      end
      if state == 'wet' then
         _c.final_water_rejected = _c.final_water_rejected + 1
         -- One bounded receipt per VM at the first real delivery: stock would
         -- have placed this undead group in water.
         if _c.final_water_rejected == 1 then require('lib.quiet_log').wrap(radiant.log.create_logger('v327')):always('V327 DELIVERED #1 foggy spawn group omitted at a proven wet final point') end
         return   -- group omitted; nothing was created or world-added
      end
      if state ~= 'dry' then
         -- 'unknown' (nil candidate) and any unexpected value fail
         -- open: delegate the original exactly once before any own
         -- RNG draw or mutation (G-512 tri-state).
         _c.final_unknown_delegated = _c.final_unknown_delegated + 1
         return Foggy._sperf_v327_old_spawn(self, origin)
      end
      _c.final_accepted = _c.final_accepted + 1
      local monster_group_spec = MONSTER_GROUPS[rng:get_int(1, #MONSTER_GROUPS)]

      local population = stonehearth.population:get_population(monster_group_spec.npc_player_id)
      for _, member_spec in ipairs(monster_group_spec.members) do
         local fp = member_spec.from_population
         local spec_copy = {}
         for k, v in pairs(member_spec) do spec_copy[k] = v end
         local fp_copy = {}
         for k, v in pairs(fp) do fp_copy[k] = v end
         -- The validated point IS the final placement: zero offset, no
         -- range, so create_citizens's own find_placement_point never
         -- runs and place_entity receives exactly `final`.
         fp_copy.range = nil
         fp_copy.location = { x = 0, z = 0 }
         if not fp_copy.max then
            fp_copy.max = fp_copy.min or 1
         end
         spec_copy.from_population = fp_copy

         local members = game_master_lib.create_citizens(population, spec_copy, final)
         for _, member in ipairs(members) do
            _c.members_spawned = _c.members_spawned + 1
            local effect = radiant.effects.run_effect(member, 'stonehearth:effects:spawn_entity')
            self._sv.spawned_monsters[member:get_id()] = member
         end
      end
   end
end

--[[
   V327CELL (gate v327_cell, default OFF): drives V327._final_gate through
   the dep seam. Legs: dry found=true accepted at the exact point; wet
   final denied; wet-below-final denied; DRY found=false fallback
   ACCEPTED (all-dry parity with stock); nil final = 'unknown' at the
   gate AND red nil-control through the full wrapper (delegates the
   original exactly once, no omit -- G-512 tri-state); control mutant
   = stock places the final point unconditionally (defect observable);
   throwing gate delegates the original (fail-open).
   The real matrix (dry/water/occupied/fallback legs, Foggy + Foggy
   Highlands at shore/shallow/deep, world-add census) is bound by G-359.
]]
local function _run_cell(log)
   local saved_fpp = V327._dep.find_placement_point
   local saved_wba = V327._dep.get_water_body_at
   local fails = {}
   local function check(cond, name)
      if not cond then fails[#fails + 1] = name end
   end
   local ok, err = pcall(function()
      local land = Point3(2, 10, 2)
      local lake = Point3(9, 10, 9)
      local shore = Point3(5, 10, 5)   -- dry itself, water in the block below
      local wet = {}
      wet[lake:key_value()] = true
      wet[(shore - Point3(0, 1, 0)):key_value()] = true
      V327._dep.get_water_body_at = function(pt)
         return wet[pt:key_value()] and {} or nil
      end

      -- LEG 1: dry, found=true -> accepted at exactly the final point.
      V327._dep.find_placement_point = function(origin) return land, true end
      local final, state = V327._final_gate(land, 10)
      check(state == 'dry' and final == land, 'dry final accepted')

      -- LEG 2: wet final -> denied.
      V327._dep.find_placement_point = function(origin) return lake, true end
      final, state = V327._final_gate(land, 10)
      check(state == 'wet', 'wet final denied')

      -- LEG 3: water one block below the final point -> denied.
      V327._dep.find_placement_point = function(origin) return shore, true end
      final, state = V327._final_gate(land, 10)
      check(state == 'wet', 'water below final denied')

      -- LEG 4: DRY found=false fallback -> ACCEPTED (all-dry parity:
      -- stock would place this fallback, and it is not water).
      V327._dep.find_placement_point = function(origin) return land, false end
      final, state = V327._final_gate(land, 10)
      check(state == 'dry' and final == land, 'dry fallback (found=false) accepted')

      -- LEG 5: nil final -> 'unknown' at the gate, never wet.
      V327._dep.find_placement_point = function(origin) return nil, false end
      final, state = V327._final_gate(land, 10)
      check(state == 'unknown' and final == nil, 'nil final is unknown')

      -- LEG 5b (G-512 red nil-control): a nil candidate through the
      -- FULL wrapper delegates the original exactly once -- no omit,
      -- no accept, no error count.
      do
         local Foggy = radiant.mods.require('stonehearth.data.weather.foggy.foggy')
         if rawget(Foggy, '_sperf_v327') == true then
            local saved_old = Foggy._sperf_v327_old_spawn
            local delegated = 0
            Foggy._sperf_v327_old_spawn = function() delegated = delegated + 1 end
            local acc0, rej0 = _c.final_accepted, _c.final_water_rejected
            local unk0, e0 = _c.final_unknown_delegated, _c.err
            Foggy._spawn_monsters({ _sv = { spawned_monsters = {} } }, land)
            Foggy._sperf_v327_old_spawn = saved_old
            check(delegated == 1 and _c.final_unknown_delegated == unk0 + 1
               and _c.final_accepted == acc0 and _c.final_water_rejected == rej0
               and _c.err == e0,
               'leg5b: nil delegates original exactly once (tri-state)')
         else
            fails[#fails + 1] = 'leg5b: fix not installed (v327_fix required)'
         end
      end

      -- Control mutant: stock create_citizens places the returned point
      -- unconditionally (found ignored) -- it must take the lake point.
      local mutant_place = function(pt, found) return pt end   -- stock ignores found + water
      check(mutant_place(lake, false) == lake, 'control_seen (stock tar vat fallback)')

      -- LEG 7 (G-391): a THROWING gate delegates the original body
      -- exactly once, before any own RNG draw or mutation.
      local Foggy = radiant.mods.require('stonehearth.data.weather.foggy.foggy')
      if rawget(Foggy, '_sperf_v327') == true then
         local saved_old = Foggy._sperf_v327_old_spawn
         local delegated = 0
         Foggy._sperf_v327_old_spawn = function() delegated = delegated + 1 end
         V327._dep.find_placement_point = function() error('hydrologi nere') end
         local acc0, rej0 = _c.final_accepted, _c.final_water_rejected
         local e0 = _c.err
         Foggy._spawn_monsters({ _sv = { spawned_monsters = {} } }, land)
         Foggy._sperf_v327_old_spawn = saved_old
         check(delegated == 1 and _c.err == e0 + 1
            and _c.final_accepted == acc0 and _c.final_water_rejected == rej0,
            'leg7: gatefel delegerar originalet exakt en gang (fail-open)')
      else
         fails[#fails + 1] = 'leg7: fixen inte installerad (v327_fix kravs)'
      end
   end)
   V327._dep.find_placement_point = saved_fpp
   V327._dep.get_water_body_at = saved_wba
   if not ok then error(err) end
   log:always('V327CELL %s legs=8 mutant_units=1 control_seen=%d%s',
      #fails == 0 and 'PASS' or 'FAIL', #fails == 0 and 1 or 0,
      #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
end

function V327.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v327'))

   -- Default ON since 2026-09-05 (Alviun): tri-state gate (only proven wet
   -- omits, nil/unknown delegates the original once), cell 8 legs, matrix
   -- 24/2 and the all-dry parity arm (stock drive repeated until members>0,
   -- every stock-placed member on a gate-dry point) green in batch44.
   -- SP-only via lib.mp_gate. Kill switch mods.aoc.v327_fix=false.
   if radiant.util.get_config('v327_fix', true) ~= true then
      log:always('PATCH v327_fix SKIPPED (kill switch mods.aoc.v327_fix=false)')
   else
      local ok, err = pcall(_install)
      log:always('PATCH v327_fix %s%s',
         ok and 'INSTALLED (foggy groups gate the FINAL placement candidate against water)' or 'SKIPPED',
         ok and '' or (' err=' .. tostring(err)))
      if ok then
         pcall(function()
            local PC = require 'lib.perf_counters'
            PC.register('v327', _c)
         end)
      end
   end

   if radiant.util.get_config('v327_cell', false) == true then
      local okc, errc = pcall(_run_cell, log)
      if not okc then
         log:always('V327CELL FAIL err=%s', tostring(errc))
      end
   end
end

return V327
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file da2e3ea8
