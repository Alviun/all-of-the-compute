--[[
   V-146 a builder who has to sleep on the ground walks off an unfinished building first (gate v146_fix, default on after
   its fix/control cells; kill switch mods.aoc.v146_fix=false; SP only via lib.mp_gate).

   Defect (sleep_on_ground_action.lua:10-15): the stock sleep-on-ground sequence drops what the citizen carries, yawns,
   lies down and sleeps exactly where it stands. A builder that gets tired on a roof, a wall top or scaffolding of a
   building under construction therefore sleeps up there (2026-10-30 build world, batch ace_asc_t1_a: 7 such sleeps in
   the AOC leg and 6 in the stock leg, 2 to 13 blocks above the ground), in the way of the work and of the support
   removal at completion (V-904).

   Fix. The sleep_on_ground compound factory keeps its stock sequence; its instantiate_action builds the node with one
   added first step, aoc:v146:leave_building, only for an entity whose AI holds both step actions (mixed into
   stonehearth:ai_pack:sleeping); MP and other entities get the stock node. The step has a no-op that is always ready
   (priority 0) and a walk-off action (priority 1) that is ready only with a plan: the citizen stands on a structure or
   scaffolding piece of a building that is not completed, and a terrain cell with no Build2 entity on or under it lies
   within R blocks and is connected to the citizen. The walk-off is the stock find_path_to_location + follow_path; then
   the stock sequence runs at the new spot. Without a plan, or while the plan cannot finish thinking within WAIT_MS, the
   citizen sleeps where it is, as stock. A completed house's upper floor is not "unfinished": sleeping there is stock.
]]

local MPGate = require 'lib.mp_gate'
local Point3 = _radiant.csg.Point3
local Cube3 = _radiant.csg.Cube3
local Region3 = _radiant.csg.Region3

local V146 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v146'))
local _installed = false
local _c = { nodes = 0, nodes_stock = 0, plans = 0, waits = 0, starts = 0, mp = 0, err = 0, delivered = 0,
             no_unlocated = 0, no_building = 0, no_spot = 0, envelope = 0 }
V146.counters = _c
V146._cell_active = false
V146.R = 20
V146.WAIT_MS = 3000
V146.FACTORY = 'stonehearth:actions:sleep_on_ground'
V146.TRIVIAL = 'aoc:actions:v146:leave_building_trivial'
V146.LEAVE = 'aoc:actions:v146:leave_building'
V146.STEP = 'aoc:v146:leave_building'
V146.PACK = 'stonehearth:ai_pack:sleeping'

local _cache, _cache_t = {}, nil   -- entity id -> { x, y, z, plan } of the current tick only

-- the unfinished building whose structure or scaffolding the cell holds, or a ladder (nil for terrain, finished
-- buildings, items). A ladder counts by itself: 2026-10-30 control leg, two builders slept on a ladder 5 blocks up.
local function _unfinished_at(p)
   for _, e in pairs(radiant.terrain.get_entities_at_point(p) or {}) do
      if e:get_component('stonehearth:ladder') then return e end
      local sc = e:get_component('stonehearth:build2:structure')
      if sc then
         local b = sc:get_owning_building()
         local bc = b and b:is_valid() and b:get_component('stonehearth:build2:building')
         if bc and not bc:completed() then return b end
      end
   end
   return nil
end

-- V-919 (kill switch v919_fix=false): the cell under the citizen lies in a building's envelope and is not terrain.
-- Build2 creates the envelope entity when a building starts and destroys it when the building stops or is done
-- (building2/building.lua:869-874, :203, :704, :936), so it marks a building under construction whatever holds the
-- citizen up there (2026-10-31, cells_fix_20261031_182314 case 2: a builder slept 5 blocks up at the carpenter's house
-- on a cell that held only the envelope and ACE's resource delivery marker, no structure, scaffolding or ladder).
-- The ground floor inside a building's footprint stands on terrain and stays stock.
V146.ENVELOPE = 'stonehearth:build2:entities:envelope'
V146.envelope_rule = false   -- set at install
local function _raised_in_envelope(under)
   if not V146.envelope_rule or radiant.terrain.is_terrain(under) then return nil end
   for _, e in pairs(radiant.terrain.get_entities_at_point(under) or {}) do
      if e:get_uri() == V146.ENVELOPE then return e end
   end
   return nil
end

local function _clear_ground(p)
   for _, q in ipairs({ p, p - Point3(0, 1, 0) }) do
      for _, e in pairs(radiant.terrain.get_entities_at_point(q) or {}) do
         if e:get_component('stonehearth:build2:structure') or e:get_uri():find('build2', 1, true) then return false end
      end
   end
   return true
end

-- the nearest connected clear terrain cell, in rings of growing radius around loc (every second cell of each ring)
local function _spot(loc)
   for r = 2, V146.R, 2 do
      for d = -r, r - 1, 2 do
         for _, o in ipairs({ { d, -r }, { r, d }, { -d, r }, { -r, -d } }) do
            local g = radiant.terrain.get_point_on_terrain(Point3(loc.x + o[1], 0, loc.z + o[2]))
            if g and _clear_ground(g) and _radiant.sim.topology.are_connected(loc, Region3(Cube3(g, g + Point3(1, 1, 1))), 0) then
               return g
            end
         end
      end
   end
   return nil
end

local function _decide(ai, entity)
   local loc = ai.CURRENT and ai.CURRENT.location
   if not loc then return nil, 'unlocated' end
   local under = loc - Point3(0, 1, 0)
   if not _unfinished_at(under) and not _unfinished_at(loc) then
      if not _raised_in_envelope(under) then return nil, 'building' end
      _c.envelope = _c.envelope + 1
   end
   local g = _spot(loc)
   if not g then return nil, 'spot' end
   return { location = g }
end

-- one decision per citizen, think time and location: the no-op and the walk-off of the same step agree
function V146.plan(ai, entity)
   if MPGate.latched() then
      _c.mp = _c.mp + 1
      return nil
   end
   local loc = ai.CURRENT and ai.CURRENT.location
   local now = radiant.gamestate.now()
   if _cache_t ~= now then _cache, _cache_t = {}, now end
   local id = entity:get_id()
   local e = _cache[id]
   if e and loc and e.x == loc.x and e.y == loc.y and e.z == loc.z then return e.plan or nil end
   local ok, plan, why = pcall(_decide, ai, entity)
   if not ok then
      _c.err = _c.err + 1
      plan = nil
   elseif plan then
      _c.plans = _c.plans + 1
   else
      local k = 'no_' .. tostring(why)
      if _c[k] then _c[k] = _c[k] + 1 end
   end
   _cache[id] = { x = loc and loc.x, y = loc and loc.y, z = loc and loc.z, plan = plan or false }
   return plan or nil
end

-- the no-op's wait in ms: WAIT_MS while the walk-off has a plan, else 0
function V146.trivial_wait_ms(ai, entity)
   if V146.plan(ai, entity) then
      _c.waits = _c.waits + 1
      return V146.WAIT_MS
   end
   return 0
end

function V146.on_start(entity)
   _c.starts = _c.starts + 1
   if V146._cell_active or _c.delivered ~= 0 then return end
   _c.delivered = 1
   pcall(function()
      log:always('V146 DELIVERED #1 a builder who had to sleep on the ground walked off an unfinished building first')
   end)
end

local function _has_step(entity)
   local aic = entity and entity:get_component('stonehearth:ai')
   local rc = aic and rawget(aic, '_ref_counts')
   return rc ~= nil and rc:get_ref_count(V146.TRIVIAL) > 0 and rc:get_ref_count(V146.LEAVE) > 0
end
V146._has_step = _has_step

local function _keys(t)
   local k = {}
   for name in pairs(t or {}) do k[#k + 1] = name end
   table.sort(k)
   return table.concat(k, ',')
end

-- the exact stock sequence (sleep_on_ground_action.lua:10-15)
local function _check(seq)
   assert(#seq == 5, 'sleep_on_ground sequence has ' .. tostring(#seq) .. ' steps')
   local want = { 'stonehearth:drop_carrying_now', 'stonehearth:run_effect', 'stonehearth:run_effect', 'stonehearth:set_posture',
                  'stonehearth:sleep_on_ground_adjacent' }
   for i, name in ipairs(want) do
      assert(seq[i].name == name, 'sleep_on_ground step ' .. i .. ' is ' .. tostring(seq[i].name))
   end
   assert(_keys(seq[1].args) == '' and _keys(seq[5].args) == '', 'sleep_on_ground arguments changed')
end

local function _install()
   local svc = stonehearth.ai
   assert(type(svc) == 'table' and type(svc.create_activity) == 'function' and type(svc.create_compound_action_node) == 'function',
      'AiService surface missing')
   local f = radiant.mods.load_script(V146.FACTORY)
   assert(type(f) == 'table' and type(rawget(f, '_activity_sequence')) == 'table', V146.FACTORY .. ' is not a compound factory')
   local base = rawget(f, '_base_action')
   assert(type(base) == 'table' and base.does == 'stonehearth:sleep_exhausted', V146.FACTORY .. ' does ' .. tostring(base and base.does))
   assert(rawget(f, 'instantiate_action') == nil and rawget(f, '_aoc_v146') == nil, V146.FACTORY .. ' already patched')
   local d = debug.getinfo(f.instantiate_action, 'S')
   assert(tostring(d.short_src):find('compound_action_factory', 1, true) and d.linedefined == 68 and d.lastlinedefined == 76,
      'instantiate_action is not the stock body: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined))
   local seq = rawget(f, '_activity_sequence')
   _check(seq)
   local pack = radiant.resources.load_json(V146.PACK)
   local have = {}
   for _, a in ipairs(type(pack) == 'table' and pack.actions or {}) do have[a] = true end
   assert(have[V146.TRIVIAL] and have[V146.LEAVE], 'step actions not in ' .. V146.PACK .. ' (mixinto missing)')
   local trivial = radiant.mods.load_script(V146.TRIVIAL)
   local leave = radiant.mods.load_script(V146.LEAVE)
   local leave_base = type(leave) == 'table' and rawget(leave, '_base_action')
   assert(type(trivial) == 'table' and trivial.does == V146.STEP and type(leave_base) == 'table' and leave_base.does == V146.STEP,
      'step actions missing')
   local seq2 = { svc:create_activity(V146.STEP, {}) }
   for i = 1, #seq do seq2[#seq2 + 1] = seq[i] end
   rawset(trivial, '_aoc_v146', V146)
   rawset(leave_base, '_aoc_v146', V146)
   local orig = f.instantiate_action
   rawset(f, '_aoc_v146', true)
   rawset(f, 'instantiate_action', function(self, entity, debug_route, parent_node)
      if MPGate.latched() or not _has_step(entity) then
         _c.nodes_stock = _c.nodes_stock + 1
         return orig(self, entity, debug_route, parent_node)
      end
      _c.nodes = _c.nodes + 1
      return stonehearth.ai.create_compound_action_node(entity, debug_route, rawget(self, '_base_action'), seq2,
         rawget(self, '_think_output_placeholders'), parent_node, rawget(self, '_disable_preemption'))
   end)
end

function V146.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v146_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v146_fix', true) == false then
      log:always('PATCH v146_fix SKIPPED (kill switch mods.aoc.v146_fix=false)')
      return
   end
   local ok, err = pcall(_install)
   if not ok then
      log:always('PATCH v146_fix SKIPPED (fault: %s)', tostring(err))
      return
   end
   pcall(function() require('lib.perf_counters').register('v146', _c) end)
   log:always('PATCH v146_fix INSTALLED (a citizen who must sleep on the ground on an unfinished building first walks to clear ground within %d blocks; MP keeps stock)', V146.R)
   -- V-919 rides V-146's step: without it there is nothing to extend
   if radiant.util.get_config('v919_fix', true) == false then
      log:always('PATCH v919_fix SKIPPED (kill switch mods.aoc.v919_fix=false)')
   else
      V146.envelope_rule = true
      log:always('PATCH v919_fix INSTALLED (a citizen above the ground inside the envelope of a building under construction walks off before sleeping, whatever it stands on; V-146\'s step, MP keeps stock)')
   end
end

return V146
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 199dbd43
