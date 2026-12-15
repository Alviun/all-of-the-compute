--[[
   V-591 (gate v591_fix, default ON since 2026-09-11 after the batch157 fix/control cells; kill switch
   mods.aoc.v591_fix=false; blue contract 2026-09-11, G-914): ACE's
   PlantHerbalistPlanterAdjacent:run (ai/actions/herbalist/plant_herbalist_planter_adjacent.lua
   :25-61) takes the seed out of the hearthling's hand BEFORE the interruptible planting effect
   (:36 remove_carrying, :47 the yielding ai:execute), plants after the effect (:49) and destroys
   the seed (:52). stop (:18-23) only stops the planter effect: a cancel, a crop change, a task
   rebuild or any abort during the effect leaves a valid seed that is neither carried nor planted
   -- an orphan in no container -- and a seed-quality fault inside plant_crop (:581) orphans it too.

   Fix: a replica of run on the live class, MPGate.latched() first (shipped body in multiplayer),
   that checks the carried seed WITHOUT detaching it, freezes the run's epoch (actor, planter and
   its component, current crop, required seed, the exact carried iconic and its root), runs the
   shipped turn/status/planter effect and the yielding run_effect unchanged, and after the effect
   revalidates the same actor, planter component, crop, seed requirement, plantability and the
   exact same carried iconic and valid root. Only then a pinned private replica of plant_crop
   (herbalist_planter_component.lua:578-599) commits: the shipped planted_crop / seed_quality
   acceptance (:579-585) first, the commit status set, then -- while the seed is still carried --
   exactly that carrying leaves the hand and exactly that root is destroyed once, then the shipped
   downstream (_load_planted_crop_stats, drop_all, growth, tend, task destroy, undeploy command)
   and the shipped interaction event (:55-60). stop retires the epoch; the seed stays in the
   ordinary CarryBlock and needs no restore. Seedless planting (no required seed) consumes
   nothing and runs the shipped plant_crop. A new or foreign carrying is never consumed. An
   uncertain native detach/destroy is a visible error carrying the exact identities; nothing is
   retried on the current hand, nothing is rolled back and nothing is replanted after commit. The
   run is never pcall-wrapped across the Lua 5.1 yield.

   One bounded `V591 DELIVERED #1` receipt the first time a natural planting commits with the
   seed consumed AFTER the effect where the shipped body had detached it before; cell provenance
   goes to cell_commits.
]]

local MPGate = require 'lib.mp_gate'

local V591 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v591'))
local _installed = false
local _c = {
   runs = 0, seedless = 0, wrong_seed = 0, not_plantable = 0, effects = 0, revalidation_aborts = 0,
   commits = 0, cell_commits = 0, seeds_consumed = 0, uncertain_detach = 0, uncertain_destroy = 0,
   stale_after_effect = 0, stops = 0, delivered = 0, delegated_mp = 0, foreign_helper = 0,
}
V591.counters = _c
V591._cell_active = false
-- Identities of seeds whose detach/destroy threw, kept for inspection; never retried blindly.
local _uncertain = {}
V591._uncertain = _uncertain

local function _basename(short_src)
   local s = tostring(short_src):gsub('\\', '/')
   return s:match('([^/]+)%.lua$') or s
end

local function _pin(fn, name, src, lo, hi, lo2, hi2)   -- lo2/hi2: ACE 0.9.6.23b's span of the same text
   assert(type(fn) == 'function', name .. ' missing')
   local d = debug.getinfo(fn, 'S')
   assert(_basename(d.short_src) == src and ((d.linedefined == lo and d.lastlinedefined == hi) or (d.linedefined == lo2 and d.lastlinedefined == hi2)),
      name .. ' drifted: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   return fn
end

local entity_forms = nil        -- bound at wrap: the same lib the shipped action requires
local entity_forms_get_root = nil   -- the pinned stock get_root_entity captured at wrap (G-931: never the live slot)

local function _root_of(iconic)
   if not iconic then
      return nil
   end
   local root = entity_forms_get_root and entity_forms_get_root(iconic) or nil
   return root or iconic
end

-- A foreign helper installed on the lib after the wrap: the shipped body runs instead of the replica.
local function _helper_foreign()
   return entity_forms == nil or entity_forms.get_root_entity ~= entity_forms_get_root
end

V591._helper_foreign = _helper_foreign

-- Replica of HerbalistPlanterComponent:plant_crop (:578-599) with the seed consumption placed
-- right after the shipped acceptance (:579-585) and before the downstream. `pc` is the live
-- planter component, `seed` the root entity, `iconic` the exact carried entity (both nil when
-- seedless), `actor` the hearthling -- the shipped body's `planter` parameter IS the hearthling
-- (plant_herbalist_planter_adjacent.lua:49 passes `entity`): its location takes the dropped bonus
-- products and it is the tender whose job level sets the quality table (batch154: the planter
-- entity here made item_quality_lib:158 index a nil job component).
function V591._commit(pc, actor, seed, iconic, epoch)
   local planter = actor
   if pc._sv.current_crop then
      pc._sv.planted_crop = pc._sv.current_crop
      -- a quality getter fault leaves planted_crop set as shipped, but the seed is still in hand
      pc._sv.seed_quality = seed and radiant.entities.get_item_quality(seed) or 1
   else
      pc._sv.planted_crop = nil
      pc._sv.seed_quality = nil
   end
   pc.__saved_variables:mark_changed()
   epoch.committed = true   -- before any reentrant downstream work

   if seed then
      local carry = actor:get_component('stonehearth:carry_block')
      local carried = carry and carry:get_carrying() or nil
      if carried ~= iconic then
         -- the hand changed between the revalidation and the commit: never consume a foreign carrying
         _uncertain[#_uncertain + 1] = { kind = 'hand changed at commit', iconic = tostring(iconic), carried = tostring(carried), seed = tostring(seed) }
         error('V591: carrying changed at commit (expected ' .. tostring(iconic) .. ', found ' .. tostring(carried) .. ')', 0)
      end
      local okd, errd = pcall(function() carry:set_carrying(nil) end)
      if not okd then
         _c.uncertain_detach = _c.uncertain_detach + 1
         _uncertain[#_uncertain + 1] = { kind = 'detach', iconic = tostring(iconic), seed = tostring(seed), err = tostring(errd) }
         log:always('V591 uncertain detach of %s (root %s): %s', tostring(iconic), tostring(seed), tostring(errd))
         error(errd, 0)
      end
      local okx, errx = pcall(radiant.entities.destroy_entity, seed)
      if not okx then
         _c.uncertain_destroy = _c.uncertain_destroy + 1
         _uncertain[#_uncertain + 1] = { kind = 'destroy', iconic = tostring(iconic), seed = tostring(seed), err = tostring(errx) }
         log:always('V591 uncertain destroy of seed %s (iconic %s): %s', tostring(seed), tostring(iconic), tostring(errx))
         error(errx, 0)
      end
      _c.seeds_consumed = _c.seeds_consumed + 1
   end

   pc:_load_planted_crop_stats()

   -- dump out all bonus products in storage; should they just get destroyed instead? this is nicer
   if pc._storage then
      pc._storage:drop_all(planter and radiant.entities.get_world_grid_location(planter))
   end

   pc:_reset_growth()
   pc:_reset_tend_quality()
   pc:tend_to_crop(planter, 0)
   pc:_destroy_planter_tasks()

   pc:_update_undeploy_command()
end

-- Replica of run (:25-61) with the epoch, the detach moved after the effect and the commit.
function V591._run(self, ai, entity, args)
   local previous = self._aoc_v591_epoch
   if previous then
      previous.active = false
   end
   local epoch = { active = true }
   self._aoc_v591_epoch = epoch
   _c.runs = _c.runs + 1

   local planter = args.planter
   local planter_comp = planter:get_component('stonehearth_ace:herbalist_planter')
   if not planter_comp:is_plantable() then
      _c.not_plantable = _c.not_plantable + 1
      ai:abort('planter is not currently plantable')
      return
   end

   local seed, iconic
   local req_seed = planter_comp:get_seed_uri()
   local crop = planter_comp._sv.current_crop
   if req_seed then
      -- the shipped :36 detached here; the seed stays in the hand until the commit
      local carry = entity:get_component('stonehearth:carry_block')
      iconic = carry and carry:get_carrying() or nil
      seed = _root_of(iconic)
      if not seed or not seed:is_valid() or seed:get_uri() ~= req_seed then
         _c.wrong_seed = _c.wrong_seed + 1
         ai:abort('not carrying the right seed!')
         return
      end
   else
      _c.seedless = _c.seedless + 1
   end

   radiant.entities.turn_to_face(entity, planter)
   local effect = planter_comp:get_planter_effect()
   planter_comp:run_planter_plant_effect()
   _c.effects = _c.effects + 1
   ai:execute('stonehearth:run_effect', { effect = effect })

   -- After the yield: only this epoch, the same planter component and crop, still plantable, the
   -- same seed requirement and exactly the same carrying with a valid root may commit.
   if not epoch.active or self._aoc_v591_epoch ~= epoch then
      _c.stale_after_effect = _c.stale_after_effect + 1
      return
   end
   local same_component = planter:is_valid() and planter:get_component('stonehearth_ace:herbalist_planter') == planter_comp
   if not same_component or not planter_comp:is_plantable() or planter_comp._sv.current_crop ~= crop or planter_comp:get_seed_uri() ~= req_seed then
      _c.revalidation_aborts = _c.revalidation_aborts + 1
      ai:abort('planter changed while planting')
      return
   end
   if req_seed then
      local carry = entity:get_component('stonehearth:carry_block')
      local carried = carry and carry:get_carrying() or nil
      if carried ~= iconic or not seed:is_valid() or _root_of(carried) ~= seed then
         _c.revalidation_aborts = _c.revalidation_aborts + 1
         ai:abort('seed changed while planting')   -- whatever is carried stays carried
         return
      end
      -- Identities for the receipt are read BEFORE the commit destroys the seed (batch225 2026-09-18 printed
      -- "(invalid entity reference)" for the seed); the receipt itself is still bounded to the first natural commit.
      local seed_s, planter_s = tostring(seed), tostring(planter)
      V591._commit(planter_comp, entity, seed, iconic, epoch)
      _c.commits = _c.commits + 1
      -- Cell provenance: the action-instance flag and the RPC-window flag are transient; a fixture planter
      -- restored from a save carries the marker in its component _sv (v591_cell.lua real_setup), so a commit
      -- on a restored fixture still books cell_commits and never consumes the product receipt (2026-09-18).
      local cell_planter = (type(planter_comp._sv) == 'table' and planter_comp._sv._aoc_v591_cell == true)
      if self._aoc_v591_cell or V591._cell_active or cell_planter then
         _c.cell_commits = _c.cell_commits + 1
      elseif _c.delivered == 0 then
         _c.delivered = 1
         log:always('V591 DELIVERED #1 planter seed %s consumed after the planting effect for %s (the shipped body had taken it out of the hand before the interruptible effect)', seed_s, planter_s)
      end
   else
      planter_comp:plant_crop(entity, nil)   -- seedless: the shipped body, nothing consumed
   end

   radiant.events.trigger(entity, 'stonehearth_ace:interact_herbalist_planter', {
      type = 'plant_planter',
      planter = planter,
      level = planter_comp:get_planted_crop_level(),
      category = planter_comp:get_planted_crop_category(),
   })
end

-- Wraps run and stop on the live action class and pins the planter bodies the commit replicates;
-- exposed for the offline test. `forms` is the entity_forms lib the shipped action requires.
function V591._wrap(A, P, forms)
   assert(type(A) == 'table', 'PlantHerbalistPlanterAdjacent missing')
   assert(type(P) == 'table', 'HerbalistPlanterComponent missing')
   assert(type(forms) == 'table' and type(forms.get_root_entity) == 'function', 'entity_forms missing')
   local get_root = _pin(forms.get_root_entity, 'get_root_entity', 'entity_forms_lib', 37, 47)
   assert(rawget(A, '_aoc_v591') == nil, 'already patched')
   local SRC_A, SRC_P = 'plant_herbalist_planter_adjacent', 'herbalist_planter_component'
   local old_run = _pin(A.run, 'run', SRC_A, 25, 61)
   local old_stop = _pin(A.stop, 'stop', SRC_A, 18, 23)
   _pin(A.start, 'start', SRC_A, 12, 16)
   _pin(P.plant_crop, 'plant_crop', SRC_P, 578, 599, 581, 602)
   _pin(P.is_plantable, 'is_plantable', SRC_P, 296, 298)
   _pin(P.get_seed_uri, 'get_seed_uri', SRC_P, 326, 330)
   _pin(P.get_planter_effect, 'get_planter_effect', SRC_P, 369, 371)
   _pin(P.run_planter_plant_effect, 'run_planter_plant_effect', SRC_P, 377, 379)
   _pin(P.stop_active_effect, 'stop_active_effect', SRC_P, 381, 383)
   _pin(P._load_planted_crop_stats, '_load_planted_crop_stats', SRC_P, 235, 258)
   _pin(P._destroy_planter_tasks, '_destroy_planter_tasks', SRC_P, 176, 183)
   _pin(P._reset_growth, '_reset_growth', SRC_P, 385, 392)
   _pin(P._reset_tend_quality, '_reset_tend_quality', SRC_P, 394, 407)
   _pin(P.tend_to_crop, 'tend_to_crop', SRC_P, 613, 641, 616, 644)
   _pin(P._update_undeploy_command, '_update_undeploy_command', SRC_P, 601, 606, 604, 609)
   _pin(radiant.entities.remove_carrying, 'remove_carrying', 'entities', 1140, 1151)
   entity_forms = forms
   entity_forms_get_root = get_root
   A._aoc_v591 = true
   A.run = function(self, ai, entity, args)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return old_run(self, ai, entity, args)
      end
      if _helper_foreign() then
         _c.foreign_helper = _c.foreign_helper + 1
         return old_run(self, ai, entity, args)
      end
      return V591._run(self, ai, entity, args)
   end
   A.stop = function(self, ai, entity, args)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return old_stop(self, ai, entity, args)
      end
      _c.stops = _c.stops + 1
      local epoch = self._aoc_v591_epoch
      if epoch then
         epoch.active = false   -- the seed, if any, stays in the ordinary CarryBlock
      end
      return old_stop(self, ai, entity, args)
   end
end

local function _install()
   local A = radiant.mods.require('stonehearth_ace.ai.actions.herbalist.plant_herbalist_planter_adjacent')
   local P = radiant.mods.require('stonehearth_ace.components.herbalist_planter.herbalist_planter_component')
   local forms = radiant.mods.require('stonehearth.lib.entity_forms.entity_forms_lib')
   -- the effective CarryBlock bodies the commit relies on (ACE set_carrying, stock get_carrying)
   local CB = radiant.mods.require('stonehearth.components.carry_block.carry_block_component')
   _pin(CB.get_carrying, 'get_carrying', 'carry_block_component', 36, 41)
   _pin(CB.set_carrying, 'set_carrying', 'ace_carry_block_component', 7, 63)
   V591._wrap(A, P, forms)
end

function V591.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v591_fix', true) ~= true then
      log:always('PATCH v591_fix SKIPPED (kill switch mods.aoc.v591_fix=false)')
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v591_fix %s', ok and 'INSTALLED (planter seed stays in hand through the planting effect and is consumed at the commit; MP delegates to stock)' or ('SKIPPED err=' .. tostring(err)))
   if ok then
      pcall(function() require('lib.perf_counters').register('v591', _c) end)
   end
end

return V591
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file bd7e999b
