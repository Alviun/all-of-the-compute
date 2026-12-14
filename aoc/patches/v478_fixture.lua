--[[
   V478FIXTURE (gate v478_restore_fixture, default OFF; harness only, never enabled by default). The bounded restore
   fixture granted in G-957 for V-478. It runs only on a DISPOSABLE copy of a save (tools/v478_fixture_prepare.ps1);
   the canonical benchmark save and the player's saves are never loaded or written by it.

   Injection point: Scaffolding:restore (stock scaffolding.lua:40-41, empty), which runs after the saved variables were
   restored and before activate(loading). There, for exactly ONE scaffolding -- the one named by
   mods.aoc.v478_fixture_target, or with no target the first restored one whose two native maps are both present and
   empty -- both _ladders and _ladder_mask are set to nil: the state a save that omitted an empty map restores. Its
   entity id, building and before-counts are logged as synthetic provenance, and a map that is not empty is never
   touched (nothing real is dropped).

   Provenance: the activate wrapper (installed after v478_fix, so it is the outer layer) marks the injected
   instance's activation as a cell window (V478._cell_active), so a heal of it books cell_healed and never the V-478
   product receipt. Every other scaffolding keeps its real maps and handles.

   Expected outcome: with v478_fix the loading-activate heals both maps and the rcs timer (:112-130 ->
   _update_required_ladders) recomputes the ladders into the healed maps with real handles; with v478_fix=false the
   same timer indexes the nil map -- at scaffolding.lua:94 (_clear_ladders) in stock, in v100_wins.lua where AOC's
   default-on V-100 replica owns _update_required_ladders (its first statement iterates the same _ladders map).
   Both legs record the target's maps once after the rcs timer ran (a 2 s realtime snapshot) and again at its
   pre_destroy, so a target that completed before the report is still judged. report() is read through
   aoc:drive_v478 'fixture'.
]]

local V478Fixture = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v478_fixture'))
local _installed = false
local _state = { armed = false, target_cfg = nil, restored = 0, candidates = 0, injected_id = -1, building_id = -1,
   ladders_before = -1, masks_before = -1, activated = 0, heal_ladders_delta = -1, heal_masks_delta = -1,
   cell_healed_delta = -1, delivered_after = -1, destroyed = 0, after_rcs = nil, at_destroy = nil }
V478Fixture.state = _state
local _target = nil   -- the injected component instance

local function _count(map)
   if map == nil then return -1 end
   local ok, n = pcall(function()
      local k = 0
      for _ in map:each() do k = k + 1 end
      return k
   end)
   return ok and n or -2
end

local function _building_id(self)
   local id = -1
   pcall(function()
      local b = self._sv.building or (self._entity and radiant.entities.get_parent(self._entity))
      if b and b.get_id then id = b:get_id() end
   end)
   return id
end

-- Decides and performs the one injection; exposed for the offline suite.
function V478Fixture._maybe_inject(self)
   _state.restored = _state.restored + 1
   local id = -1
   pcall(function() id = self._entity:get_id() end)
   local nl, nm = _count(self._sv._ladders), _count(self._sv._ladder_mask)
   local want = _state.target_cfg
   local eligible = nl == 0 and nm == 0
   if eligible then _state.candidates = _state.candidates + 1 end
   if _target ~= nil then return false end
   if want ~= nil then
      if id ~= want then return false end
      if not eligible then
         log:always('V478FIXTURE TARGET_NOT_EMPTY scaffolding=%d ladders=%d masks=%d (left untouched)', id, nl, nm)
         return false
      end
   elseif not eligible then
      return false
   end
   _target = self
   rawset(self, '_aoc_v478_injected', true)
   _state.injected_id = id
   _state.building_id = _building_id(self)
   _state.ladders_before = nl
   _state.masks_before = nm
   self._sv._ladders = nil
   self._sv._ladder_mask = nil
   log:always('V478FIXTURE INJECT synthetic=true scaffolding=%d building=%d ladders_before=%d masks_before=%d point=Scaffolding:restore',
      id, _state.building_id, nl, nm)
   return true
end

-- The target's maps and handle associations at one moment.
local function _snap(self)
   local s = { taken = 1, ladders_nil = 0, masks_nil = 0, ladders = -1, masks = -1, handles = 0, builders = 0, ladder_entities = 0 }
   local L, M = self._sv._ladders, self._sv._ladder_mask
   s.ladders_nil = L == nil and 1 or 0
   s.masks_nil = M == nil and 1 or 0
   s.ladders = _count(L)
   s.masks = _count(M)
   if L ~= nil and s.ladders > 0 then
      for _, h in L:each() do
         local okh, builder = pcall(function() return h:get_builder() end)
         if okh and h ~= nil then s.handles = s.handles + 1 end
         if okh and builder ~= nil then
            s.builders = s.builders + 1
            local okl, ladder = pcall(function() return builder:get_ladder() end)
            if okl and ladder and ladder.is_valid and ladder:is_valid() then s.ladder_entities = s.ladder_entities + 1 end
         end
      end
   end
   return s
end

-- Both legs: one snapshot after the stock rcs timer ran (it fires on the next realtime tick after activate(loading)),
-- and one at the target's pre_destroy, so a target that completed before the report is still judged.
local function _arm_watch(self)
   local e = self._entity
   pcall(function()
      _state.destroy_listener = radiant.events.listen_once(e, 'radiant:entity:pre_destroy', function()
         _state.destroyed = _state.destroyed + 1
         _state.at_destroy = _snap(self)
      end)
   end)
   pcall(function()
      _state.snap_timer = radiant.set_realtime_timer('v478 fixture after rcs', 2000, function()
         _state.after_rcs = _snap(self)
      end)
   end)
end

function V478Fixture._wrap(Scaffolding, fix)
   assert(type(Scaffolding) == 'table', 'Scaffolding missing')
   assert(rawget(Scaffolding, '_aoc_v478_fixture') == nil, 'already wrapped')
   local restore, activate = Scaffolding.restore, Scaffolding.activate
   assert(type(restore) == 'function' and type(activate) == 'function', 'restore/activate missing')
   local d = debug.getinfo(restore, 'S')
   assert(tostring(d.short_src):gsub('\\', '/'):find('components/building2/scaffolding/scaffolding', 1, true)
      and d.linedefined == 40 and d.lastlinedefined == 41,
      'restore is not stock :40-41: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined))
   Scaffolding._aoc_v478_fixture = true
   Scaffolding.restore = function(self, ...)
      local ok, err = pcall(V478Fixture._maybe_inject, self)
      if not ok then log:always('V478FIXTURE INJECT_ERROR %s', tostring(err)) end
      return restore(self, ...)
   end
   Scaffolding.activate = function(self, loading, ...)
      if rawget(self, '_aoc_v478_injected') ~= true then
         return activate(self, loading, ...)
      end
      _arm_watch(self)
      if fix == nil then
         return activate(self, loading, ...)
      end
      local c = fix.counters
      local l0, m0, h0, d0 = c.healed_ladders, c.healed_masks, c.cell_healed, c.delivered
      local was = fix._cell_active
      fix._cell_active = true
      local results = { pcall(activate, self, loading, ...) }
      fix._cell_active = was
      _state.activated = _state.activated + 1
      _state.heal_ladders_delta = c.healed_ladders - l0
      _state.heal_masks_delta = c.healed_masks - m0
      _state.cell_healed_delta = c.cell_healed - h0
      _state.delivered_after = c.delivered - d0
      log:always('V478FIXTURE ACTIVATE scaffolding=%d loading=%s healed=%d/%d cell_healed_delta=%d receipt_delta=%d',
         _state.injected_id, tostring(loading), _state.heal_ladders_delta, _state.heal_masks_delta, _state.cell_healed_delta, _state.delivered_after)
      if not results[1] then error(results[2], 0) end
      return unpack(results, 2, table.maxn(results))
   end
end

-- The injected scaffolding now: its maps, their counts and every handle -> builder -> ladder association.
function V478Fixture.report()
   local out = { ok_n = 0, armed_n = _state.armed and 1 or 0, target_cfg = _state.target_cfg or -1, restored = _state.restored,
      candidates = _state.candidates, injected_id = _state.injected_id, building_id = _state.building_id,
      ladders_before = _state.ladders_before, masks_before = _state.masks_before, activated = _state.activated,
      heal_ladders_delta = _state.heal_ladders_delta, heal_masks_delta = _state.heal_masks_delta,
      cell_healed_delta = _state.cell_healed_delta, receipt_delta = _state.delivered_after,
      target_valid_n = 0, ladders_nil_n = -1, masks_nil_n = -1, ladders_now = -1, masks_now = -1,
      handles_valid = 0, builders_valid = 0, ladder_entities_valid = 0, destroyed = _state.destroyed }
   for prefix, s in pairs({ after_rcs = _state.after_rcs, at_destroy = _state.at_destroy }) do
      out[prefix .. '_taken'] = s and 1 or 0
      for k, v in pairs(s or {}) do out[prefix .. '_' .. k] = v end
   end
   local ok, err = pcall(function()
      local t = _target
      if t ~= nil then
         local valid = false
         pcall(function() valid = t._entity ~= nil and t._entity:is_valid() end)
         out.target_valid_n = valid and 1 or 0
         local L, M = t._sv._ladders, t._sv._ladder_mask
         out.ladders_nil_n = L == nil and 1 or 0
         out.masks_nil_n = M == nil and 1 or 0
         out.ladders_now = _count(L)
         out.masks_now = _count(M)
         if L ~= nil and out.ladders_now > 0 then
            for _, h in L:each() do
               local okh, builder = pcall(function() return h:get_builder() end)
               if okh and h ~= nil then out.handles_valid = out.handles_valid + 1 end
               if okh and builder ~= nil then
                  out.builders_valid = out.builders_valid + 1
                  local okl, ladder = pcall(function() return builder:get_ladder() end)
                  if okl and ladder and ladder.is_valid and ladder:is_valid() then
                     out.ladder_entities_valid = out.ladder_entities_valid + 1
                  end
               end
            end
         end
      end
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function V478Fixture.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v478_restore_fixture', false) ~= true then
      return
   end
   local want = tonumber(radiant.util.get_config('v478_fixture_target', nil))
   _state.target_cfg = want
   local ok, err = pcall(function()
      local Scaffolding = radiant.mods.require('stonehearth.components.building2.scaffolding.scaffolding')
      local fix = nil
      if rawget(Scaffolding, '_sperf_v478') == true then
         fix = require 'patches.v478_fix'
      end
      V478Fixture._wrap(Scaffolding, fix)
   end)
   if not ok then
      log:always('PATCH v478_restore_fixture SKIPPED err=%s', tostring(err))
      return
   end
   _state.armed = true
   log:always('PATCH v478_restore_fixture INSTALLED (harness only: nil both maps of one empty restored scaffolding at Scaffolding:restore; target %s)', want and tostring(want) or 'first empty')
end

return V478Fixture
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 0797a780
