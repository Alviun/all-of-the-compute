--[[
   V-1712 Khan's camp goes when the whole town has been knocked out (gate v1712_fix, default on; kill switch
   mods.aoc.v1712_fix=false; server; MPGate first; ACE only).

   ACE lets Khan's war start its stage over when every hearthling is down: wait_for_town_wipe has the edges
   clear_active_chain and clear_camps. The first ends in clear_quest, whose destroy_tree takes away the branch it stands
   in. That is wait_for_town_wipe itself: the step that started the stage (wait_for_first_*_token) has removed itself and
   moved its children up to the generator, so the camp is a neighbour and stays, with its boss, its raids and its own end
   of stage. The second edge then starts from a step without a context: assert at node.lua:363. The stage counts as over,
   the generator starts it again, and the town gets a second camp; when the old boss falls later the war moves back.

   Fix, for exactly that step below that generator: the stage's own branch goes (its waits, dialogs, raids and searches)
   together with what its steps have put on the map, then the first edge runs as today. The second edge is not run, its
   work is done. The raiders are in the list because the step that sends them home is in the branch. Left alone are
   things that belong to a player by now (loot already taken), what a raider carries (put down first) and what was
   registered above the generator. A camp whose boss is already dead is a won stage that waits for its last dialog: then
   only the check goes away and the stage ends by itself.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1712'))
local _installed = false
local _c = { wipes = 0, branches = 0, things = 0, kept = 0, won = 0, mp = 0, faults = 0, delivered = 0 }
V.counters = _c
V._cell_active = false
V.ROOT, V.WIPE, V.FIRST, V.SECOND = 'orc_war_colors_generator', 'wait_for_town_wipe', 'clear_active_chain', 'clear_camps'
-- the first step of each stage's branch -> the step that makes its camp
V.CHAIN = { create_green_tier_camp = 'create_green_tier_camp', create_blue_tier_camp = 'create_blue_tier_camp', create_red_tier_camp = 'create_red_tier_camp',
   create_purple_tier_camp = 'create_purple_tier_camp', warchief_boss_dialog = 'create_warchief_boss_camp' }

-- the generator above ACE's step and the generator's own child that holds the step; nil for everything else
function V._generator(ctx)
   if type(ctx) ~= 'table' or ctx.encounter_name ~= V.WIPE then return nil end
   local edge = ctx.encounter:get_out_edge()
   if type(edge) ~= 'table' or edge.type ~= 'trigger_many' or type(edge.out_edges) ~= 'table' or #edge.out_edges ~= 2
      or edge.out_edges[1] ~= V.FIRST or edge.out_edges[2] ~= V.SECOND then return nil end
   local top, node = ctx._sv.node, ctx._sv.parent_node
   for _ = 1, 8 do
      local nctx = node and node._sv and node._sv.ctx
      if not nctx then return nil end
      if nctx.encounter_name == V.ROOT then return node, top end
      top, node = node, nctx._sv.parent_node
   end
   return nil
end

local function _find(node, test)
   if node._sv.ctx and test(node._sv.node_name) then return node end
   for _, child in ipairs(node._sv.child_nodes or {}) do
      local found = _find(child, test)
      if found then return found end
   end
   return nil
end

local function _collect(value, Entity, seen, out)
   if radiant.util.is_a(value, Entity) then
      if value:is_valid() then
         local id = value:get_id()
         if not seen[id] then
            seen[id] = true
            if out then out[#out + 1] = value end
         end
      end
   elseif type(value) == 'table' then
      for _, v in pairs(value) do _collect(v, Entity, seen, out) end
   end
end

-- everything a step has registered in its context, and with deep also the steps below it
local function _registered(node, deep, Entity, seen, out)
   local ctx = node._sv.ctx
   local paths = ctx and ctx.entity_registration_paths
   if type(paths) == 'table' then
      for _, path in pairs(paths) do _collect(ctx:get(path), Entity, seen, out) end
   end
   if deep then
      for _, child in ipairs(node._sv.child_nodes or {}) do _registered(child, true, Entity, seen, out) end
   end
end

-- reads only: which branches and things go
function V._plan(ctx, Entity)
   local gen, own = V._generator(ctx)
   if not gen then return nil end
   local plan, seen = { branches = {}, things = {}, won = false }, {}
   _registered(gen, false, Entity, seen, nil)      -- older than the war's stages: stays
   for _, child in ipairs(gen._sv.child_nodes) do
      local first = _find(child, function(n) return V.CHAIN[n] ~= nil end)
      if first then
         local camp = V.CHAIN[first._sv.node_name]
         local maker = _find(first, function(n) return n == camp end)
         local made = maker and maker._sv.ctx:get(camp)
         if made and not (made.boss and made.boss:is_valid()) then
            plan.won = true
         else
            if child ~= own then plan.branches[#plan.branches + 1] = child end
            _registered(child, true, Entity, seen, plan.things)
         end
      end
   end
   return plan
end

local function _step(fn)
   local ok = radiant.xpcall(fn)      -- reported as the game reports its own; the rest of the clean-up goes on
   if not ok then _c.faults = _c.faults + 1 end
end

local function _remove(thing)
   if not thing:is_valid() then return end
   local owner = radiant.entities.get_player_id(thing)
   if owner and owner ~= '' and not stonehearth.player:is_player_npc(owner) then
      _c.kept = _c.kept + 1
      return
   end
   if radiant.entities.is_carrying(thing) and radiant.entities.exists_in_world(thing) then radiant.entities.drop_carrying_on_ground(thing) end
   radiant.entities.destroy_entity(thing)
   _c.things = _c.things + 1
end

function V._install(Arc, lib, Entity)
   assert(type(Arc) == 'table' and rawget(Arc, '_aoc_v1712') == nil, 'Arc missing or already patched')
   assert(type(lib) == 'table' and type(lib.destroy_tree) == 'function', 'game_master_lib.destroy_tree missing')
   local orig = Arc.trigger_next_encounter
   assert(type(orig) == 'function' and type(Arc._trigger_out_edge) == 'function' and type(Arc._stop_encounter) == 'function', 'the arc has another shape')
   rawset(Arc, '_aoc_v1712', true)
   Arc.trigger_next_encounter = function(self, ctx, ...)
      if ctx == nil or ctx.encounter_name ~= V.WIPE then return orig(self, ctx, ...) end
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return orig(self, ctx, ...)
      end
      local ok, plan = pcall(V._plan, ctx, Entity)
      if not ok then
         _c.faults = _c.faults + 1
         log:error('V1712: the stage could not be read, the game goes on as before: %s', tostring(plan))
      end
      if not ok or not plan then return orig(self, ctx, ...) end
      _c.wipes = _c.wipes + 1
      self:_stop_encounter(ctx.encounter_name, ctx.encounter)
      if plan.won then
         _c.won = _c.won + 1
         return
      end
      for _, child in ipairs(plan.branches) do
         _step(function() lib.destroy_tree(V.ROOT, false, child._sv.ctx) end)
         _c.branches = _c.branches + 1
      end
      self:_trigger_out_edge(ctx, V.FIRST)      -- the stage is no longer active; clear_quest takes this step's own branch
      local before = _c.things
      for _, thing in ipairs(plan.things) do _step(function() _remove(thing) end) end
      if _c.delivered == 0 and not V._cell_active then
         _c.delivered = 1
         pcall(function() log:always('V1712 DELIVERED #1 the whole town was down: %d of the war\'s orcs and things went with their part of the war', _c.things - before) end)
      end
   end
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1712_fix', true) == false then
      log:always('PATCH v1712_fix SKIPPED (kill switch mods.aoc.v1712_fix=false)')
      return
   end
   local ok, err = pcall(function()
      V._install(radiant.mods.require('stonehearth.services.server.game_master.controllers.arc'),
         require('stonehearth.lib.game_master.game_master_lib'), _radiant.om.Entity)
   end)
   if ok then pcall(function() require('lib.perf_counters').register('v1712', _c) end) end
   log:always('PATCH v1712_fix %s', ok and 'INSTALLED (when the whole town is down, Khan\'s camp goes with its part of the war)' or ('SKIPPED err=' .. tostring(err)))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 019af44b
