--[[
   V-442 automatic cell (gate v442_cell, default OFF; DISPOSABLE
   WORLDS ONLY). Covers the automatable arms of G-584's matrix; the
   Building2/LadderBuilder/MiningZone game legs share the next
   natural build run with the V-423 census.

   Probe architecture: this module installs BEFORE v442_nomaterial in
   the server entry, so its body-probe wrap sits UNDER the fix wrap:

     fix wrap (sentinel early-return) -> cell probe -> stock body

   body_reached counts entries into the stock body, which makes both
   polarities decisive in one design:
     fix ON  : sentinel call -> body_reached delta 0, skips delta 1
     fix OFF : sentinel call -> body_reached delta 1 -- the RED
               positive carrier G-584 requires (the sentinel provably
               REACHES the check in stock).

   The requestmap arms drive Town:_update_build_mode_for_entity
   directly with cell-owned fake entity ids; no task is created
   (_update_build_tasks is a separate call in stock) and the fake ids
   resolve to no entity, so the scan branch writes nothing. Cleanup
   untoggles every bit the cell set; the digest arms prove it.

   Foreign-SKIP arm (v442_cell_foreign=true, separate boot): the cell
   replaces the check with a foreign closure before the fix installs;
   the fix's source-shape guard must SKIP loudly and leave no marker.
]]

local V442Cell = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v442cell'))
local _installed = false

local _probe = { body_reached = 0, last_material = nil }
local _foreign_mode = false

local function _sha()
   return tostring(radiant.util.get_config('v442_sha', 'nosha'))
end

-- Phase 1 (install time, before the fix module runs): body probe or
-- the foreign closure for the SKIP arm.
local function _install_probe()
   local Town = radiant.mods.require('stonehearth.services.server.town.town')
   assert(type(Town) == 'table', 'Town saknas')
   local fn = Town._check_inventory_has_building_material
   assert(type(fn) == 'function', 'materialcheck saknas')

   if _foreign_mode then
      -- Foreign body: the fix's shape guard must refuse this.
      Town._check_inventory_has_building_material = function(self, m)
         _probe.body_reached = _probe.body_reached + 1
         _probe.last_material = m
      end
      log:always('V442CELL foreign-kropp installerad (SKIP-armen)')
      return
   end

   local old = fn
   local probe_wrapper = function(self, m, ...)
      _probe.body_reached = _probe.body_reached + 1
      _probe.last_material = m
      return old(self, m, ...)
   end
   Town._check_inventory_has_building_material = probe_wrapper
   -- G-605 cooperation binding: the marker carries the EXACT wrapper
   -- identity and the underlying stock function; the fix verifies
   -- both (and the stock source of under) -- a boolean can never
   -- authorize a foreign body. The foreign arm sets no marker.
   Town._sperf_v442_probe = { wrapper = probe_wrapper, under = old }
   log:always('V442CELL kroppsprobe installerad (under fixwrappen; bunden identitet)')
end

local function _digest(t, depth)
   -- Deterministic deep digest over the sparse request maps.
   if depth > 6 or type(t) ~= 'table' then
      return tostring(t)
   end
   local keys = {}
   for k in pairs(t) do keys[#keys + 1] = tostring(k) end
   table.sort(keys)
   local parts = {}
   for _, ks in ipairs(keys) do
      local v
      for k, vv in pairs(t) do
         if tostring(k) == ks then v = vv break end
      end
      parts[#parts + 1] = ks .. '=' .. _digest(v, depth + 1)
   end
   return '{' .. table.concat(parts, ',') .. '}'
end

-- Phase 2 (world-ready, run inline): the arms.
local function _run_arms()
   local pass, fail = 0, 0
   local function arm(name, fn)
      local ok, err = pcall(fn)
      if ok then
         pass = pass + 1
         log:always('V442CELL ARM PASS %s', name)
      else
         fail = fail + 1
         log:always('V442CELL ARM FAIL %s err=%s', name, tostring(err))
      end
   end

   local town = stonehearth.town:get_town('player_1')
   assert(town, 'player_1-town saknas')
   local Town = radiant.mods.require('stonehearth.services.server.town.town')
   local sentinel = stonehearth.constants.construction.NO_MATERIAL
   local fix_on = radiant.util.get_config('v442_fix', false) == true

   if _foreign_mode then
      arm('F1_foreign_skip', function()
         assert(rawget(Town, '_sperf_v442') == nil,
            'fixen installerade over foreign kropp')
         local b0 = _probe.body_reached
         town:_check_inventory_has_building_material(sentinel)
         assert(_probe.body_reached == b0 + 1, 'foreign kropp ej nadd')
      end)
   else
      -- C1: sentinel polarity (decisive in both fix states).
      arm(fix_on and 'C1_sentinel_skipped' or 'C1_sentinel_carrier_RED', function()
         local b0 = _probe.body_reached
         local s0 = 0
         if fix_on then
            local F = require 'patches.v442_nomaterial'
            s0 = F.counters.sentinel_skips
         end
         town:_check_inventory_has_building_material(sentinel)
         if fix_on then
            assert(_probe.body_reached == b0, 'sentinel nadde kroppen trots fix')
            local F = require 'patches.v442_nomaterial'
            assert(F.counters.sentinel_skips == s0 + 1, 'skip ej raknad')
         else
            assert(_probe.body_reached == b0 + 1,
               'sentinel nadde INTE kroppen i stock -- carriern ar dod')
         end
      end)

      -- C2: real material passes through verbatim in both states.
      arm('C2_real_material_passthrough', function()
         local b0 = _probe.body_reached
         town:_check_inventory_has_building_material('aoc_cell_fake_material')
         assert(_probe.body_reached == b0 + 1, 'riktigt material nadde ej kroppen')
         assert(_probe.last_material == 'aoc_cell_fake_material', 'fel material sett')
      end)

      -- C3: requestmap digest -- toggle writes exact bits, fix never
      -- touches the maps.
      local FAKE_ID = 910001
      arm('C3_requestmap_digest', function()
         local d0f = _digest(town._build_task_requests, 0)
         local d0b = _digest(town._build_task_request_backmap, 0)
         town:_update_build_mode_for_entity(FAKE_ID, 'fabricate_structure',
            { sentinel, 'aoc_cell_fake_material' })
         local cur = town._build_task_request_backmap[FAKE_ID]
         assert(cur and cur.mode == 'fabricate_structure', 'backmap saknas')
         assert(#cur.materials == 2, 'backmap materialantal fel')
         assert(town._build_task_requests['fabricate_structure'][sentinel][FAKE_ID] == true,
            'forwardbit sentinel saknas')
         assert(town._build_task_requests['fabricate_structure']['aoc_cell_fake_material'][FAKE_ID] == true,
            'forwardbit material saknas')
         -- Untoggle via non-build mode: exact restoration.
         town:_update_build_mode_for_entity(FAKE_ID, 'aoc_cell_no_such_mode', {})
         assert(town._build_task_request_backmap[FAKE_ID] == nil, 'backmap kvar')
         assert(_digest(town._build_task_requests, 0) == d0f, 'forwardmap ej aterstalld')
         assert(_digest(town._build_task_request_backmap, 0) == d0b, 'backmap ej aterstalld')
      end)

      -- C4: no sentinel residue in stuck materials after the arms.
      arm('C4_no_sentinel_stuck', function()
         for _, data in pairs(town._buildings_with_stuck_materials) do
            assert(not (data.materials and data.materials[sentinel]),
               'sentinel-stuckpost funnen')
         end
      end)

      -- C5: no alarm was ever created for the sentinel.
      arm('C5_no_sentinel_alarm', function()
         assert(town._inventory_material_alarms[sentinel] == nil,
            'sentinelalarm funnet')
      end)
   end

   log:always('V442CELL RESULT sha=%s schema=1 foreign=%s fix_on=%s pass=%d fail=%d',
      _sha(), tostring(_foreign_mode), tostring(fix_on), pass, fail)
end

function V442Cell.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v442_cell', false) ~= true then
      return
   end
   _foreign_mode = radiant.util.get_config('v442_cell_foreign', false) == true
   local ok, err = pcall(_install_probe)
   if not ok then
      log:always('PATCH v442_cell SKIPPED err=' .. tostring(err))
      return
   end
   -- R24 boot 1 negative: in the data-driven bench microworld the
   -- radiant world events never reached a required_loaded listener
   -- (the known side-table class), so the POSITIVELY CONTROLLED
   -- carrier here is aoc:benchmark:complete; the world events stay
   -- armed for real saves/new games with a single-run guard.
   local ran = false
   local function once()
      if ran then return end
      ran = true
      local okr, errr = pcall(_run_arms)
      if not okr then
         log:always('V442CELL RESULT sha=%s schema=1 pass=0 fail=1 err=%s',
            _sha(), tostring(errr))
      end
   end
   radiant.events.listen_once(radiant, 'aoc:benchmark:complete', once)
   radiant.events.listen_once(radiant, 'radiant:game_loaded', once)
   radiant.events.listen_once(radiant, 'radiant:new_game', once)
end

return V442Cell
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 0c7a25fc
