--[[
   V111SHIP (gate v111_shipcheck, default off; harness only) -- the craft delivery cell of V-111's collect seam
   (tools/cells/v111craft.ps1). One real order for the mean bed on the real carpenter's own order list, crafted by
   the village's carpenter, with the seam installed (fix leg) or not (control leg). The cell measures; the PowerShell
   cell judges the FINAL row.

   Fixture. The recipe is read from the carpenter's own JobInfo, so its ingredients are what ACE's mixin makes of
   them: stock asks for one wood, ACE appends one thatch (jobs/carpenter/recipes/not_much_of_a_bed_recipe.json has no
   mixintypes, so the arrays are joined). Every ingredient gets carriers in two qualities next to the carpenter;
   an ingredient without a carrier ends the cell. The order is queued only after the usable-item tracker shows both
   qualities of every carrier, so ACE's ingredient_has_multiple_qualities picks its line-42 rating for them.

   Oracle. The crafter's own stonehearth:crafter:craft_item event gives the product entity: crafting hands out the
   ICONIC form, whose uri is not the root uri, and the inventory tracker keys on the entity's own uri, so the product
   is looked up under the uri it really has (the count under the root uri stays where it was). The order is done
   when the list's has_order says so. The chain from the order to its tasks is bound on the cell's own order object:
   pass-throughs in its instance slots count the crafter's should_execute_order calls and note each ingredient table
   ACE's orchestrator asks ingredient_has_multiple_qualities about (the game VM has no debug.getupvalue to read the
   order out of the rating closure). A pass-through on TaskGroup.create_task records the collect tasks whose rating
   is ACE's line-42 closure and whether their ingredient table is one of those. After the order the function each
   such task holds is called once more, the way a late caller would: the seam's guard answers 0, ACE's own closure
   runs.
]]

local SHIP = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v111ship'))
local _installed = false

SHIP.PLAYER = 'player_1'
SHIP.PRODUCT = 'stonehearth:furniture:not_much_of_a_bed'
SHIP.RECIPE_KEY = 'furniture:mean_bed'
SHIP.RATING_SRC = 'ace_collect_ingredients_orchestrator'
SHIP.RATING_LINE = 42
-- one carrier per material ingredient of the recipe as ACE ships it
SHIP.CARRIERS = {
   ['wood resource'] = 'stonehearth:resources:wood:oak_log',
   ['thatch resource'] = 'stonehearth_ace:resources:thatch_bale',
}
-- polls of 20 game minutes per phase
SHIP.LIMITS = { carpenter = 40, tracker = 40, craft = 90 }

local function _b(v) return v and 1 or 0 end
local function _word(v) return (tostring(v):gsub('[%s%[%]]+', '_')) end

local function _is_line42(fn)
   if type(fn) ~= 'function' then return false end
   -- V301-EXEMPT: a function without debug info is not ACE's rating
   local ok, d = pcall(debug.getinfo, fn, 'S')
   return ok and d ~= nil and type(d.source) == 'string' and d.source:find(SHIP.RATING_SRC, 1, true) ~= nil
      and d.linedefined == SHIP.RATING_LINE
end
SHIP._is_line42 = _is_line42

-- Pass-throughs in the instance slots of the cell's own order; the class and every other order are untouched.
function SHIP.watch_order(order, w)
   local ihm, sx = order.ingredient_has_multiple_qualities, order.should_execute_order
   assert(type(ihm) == 'function' and type(sx) == 'function', 'the order lacks the two methods')
   assert(rawget(order, 'ingredient_has_multiple_qualities') == nil and rawget(order, 'should_execute_order') == nil,
      'the order\'s instance slots are taken')
   w.order, w.asked, w.multi, w.exec_calls, w.exec_true, w.ings = order, 0, 0, 0, 0, {}
   w.ihm = function(self, ing, ...)
      local r = ihm(self, ing, ...)
      w.asked = w.asked + 1
      if r then w.multi = w.multi + 1 end
      if type(ing) == 'table' then w.ings[ing] = true end
      return r
   end
   w.sx = function(self, ...)
      local r = sx(self, ...)
      w.exec_calls = w.exec_calls + 1
      if r then w.exec_true = w.exec_true + 1 end
      return r
   end
   rawset(order, 'ingredient_has_multiple_qualities', w.ihm)
   rawset(order, 'should_execute_order', w.sx)
end

function SHIP.unwatch_order(w)
   if not w or not w.order then return 0 end
   local freed = 0
   if rawget(w.order, 'ingredient_has_multiple_qualities') == w.ihm then
      rawset(w.order, 'ingredient_has_multiple_qualities', nil)
      freed = freed + 1
   end
   if rawget(w.order, 'should_execute_order') == w.sx then
      rawset(w.order, 'should_execute_order', nil)
      freed = freed + 1
   end
   w.order = nil
   return freed
end

-- Pass-through recorder on the live TaskGroup.create_task, outermost; removed only while it is still the slot.
-- is_mine(args) says whether a collect task belongs to the cell's order.
function SHIP.record_start(TG, rec, is_mine)
   assert(type(TG) == 'table' and type(TG.create_task) == 'function', 'TaskGroup.create_task missing')
   rec.TG, rec.inner, rec.tasks, rec.collect = TG, TG.create_task, {}, 0
   rec.fn = function(self, activity, args, ...)
      local task = rec.inner(self, activity, args, ...)
      if activity == 'stonehearth:collect_ingredient' and type(args) == 'table' then
         rec.collect = rec.collect + 1
         if _is_line42(args.rating_fn) then
            local ing = args.ingredient
            rec.tasks[#rec.tasks + 1] = { task = task, ace = args.rating_fn, mine = is_mine ~= nil and is_mine(args) == true,
               material = _word(type(ing) == 'table' and (ing.material or ing.uri) or '') }
         end
      end
      return task
   end
   TG.create_task = rec.fn
end

function SHIP.record_stop(rec)
   if not rec or not rec.fn then return 0 end
   local restored = 0
   if rec.TG.create_task == rec.fn then
      rec.TG.create_task = rec.inner
      restored = 1
   end
   rec.fn = nil
   return restored
end

-- What the recorded tasks of the cell's order hold once the order is over, and what a late call of it gives.
function SHIP.late(rec)
   local out = { line42 = #rec.tasks, mine = 0, held_guard = 0, held_ace = 0, ended = 0, late_zero = 0, late_raised = 0,
                 late_other = 0, err = '', materials = '' }
   local mats = {}
   for _, e in ipairs(rec.tasks) do
      if e.mine then
         out.mine = out.mine + 1
         mats[#mats + 1] = e.material
         local held = type(e.task) == 'table' and type(e.task.get_args) == 'function' and e.task:get_args().rating_fn or nil
         if rawequal(held, e.ace) then
            out.held_ace = out.held_ace + 1
         elseif type(held) == 'function' then
            out.held_guard = out.held_guard + 1
         end
         if type(e.task) == 'table' and e.task:is_active() == false then out.ended = out.ended + 1 end
         if type(held) == 'function' then
            -- V301-EXEMPT: whether this call raises is the measurement
            local _, seam = pcall(function() local m = require('patches.v111_collect_seam'); return m end)   -- the game's require (package.loaded stays empty in the game)
            if type(seam) == 'table' then seam._cell_active = true end
            local ok, r = pcall(held, nil, nil, nil, nil)
            if type(seam) == 'table' then seam._cell_active = false end
            if ok and r == 0 and type(r) == 'number' then
               out.late_zero = out.late_zero + 1
            elseif not ok then
               out.late_raised = out.late_raised + 1
               out.err = _word(r):sub(-90)
            else
               out.late_other = out.late_other + 1
            end
         end
      end
   end
   out.materials = table.concat(mats, '+')
   return out
end

-- Is `entity` in the inventory tracker's entry for `uri` (1/0), and that entry's count.
function SHIP.tracked(inv, uri, entity)
   local d = inv:get_items_of_type(uri)
   local held = entity ~= nil and d ~= nil and type(d.items) == 'table' and d.items[entity:get_id()] ~= nil
   return _b(held), (d and d.count) or 0
end

local function _find_carpenter()
   local pop = stonehearth.population:get_population(SHIP.PLAYER)
   local citizens = pop and pop:get_citizens()
   if not citizens then return nil end
   for _, c in citizens:each() do
      if c and c:is_valid() then
         local jc = c:get_component('stonehearth:job')
         if jc and jc:get_job_uri() == 'stonehearth:jobs:carpenter' then return c, jc end
      end
   end
end

local function _qualities(inv, uri)
   local td = inv:get_item_tracker('stonehearth:usable_item_tracker'):get_tracking_data()
   if not td:contains(uri) then return 0 end
   local c = 0
   for _ in pairs(td:get(uri).item_qualities or {}) do c = c + 1 end
   return c
end

local function _spawn(st, uri, quality, near)
   local iq_lib = require 'stonehearth_ace.lib.item_quality.item_quality_lib'
   local e = radiant.entities.create_entity(uri, { owner = SHIP.PLAYER })
   local forms = e:get_component('stonehearth:entity_forms')
   local item = forms and forms:get_iconic_entity() or e
   if quality > 1 then iq_lib.apply_quality(item, quality) end
   local p = radiant.terrain.find_placement_point(near, 1, 8)
   radiant.terrain.place_entity(item, p)
   st.inv:add_item(item)
   st.spawned[#st.spawned + 1] = item
end

local function _run()
   local st = { phase = 'carpenter', checks = 0, phase_checks = 0, spawned = {}, rec = {}, watch = {}, crafted = {}, events = 0, fields = {} }
   local F = st.fields
   st.inv = stonehearth.inventory:get_inventory(SHIP.PLAYER)
   local iv

   local function finish(fail_at)
      if st.done then return end
      st.done = true
      local removed, kept = 0, 0
      -- V301-EXEMPT: teardown; a fault in it is the FINAL row's teardown_err
      local torn, terr = pcall(function()
         F.recorder_restored = SHIP.record_stop(st.rec)
         F.order_slots_freed = SHIP.unwatch_order(st.watch)
         if st.listener then st.listener:destroy(); st.listener = nil end
         -- carriers nobody has reserved go; one a worker is about to take stays (the harness world is never saved)
         for _, item in ipairs(st.spawned) do
            if item and item:is_valid() then
               -- V301-EXEMPT: teardown; what was removed and kept is in the FINAL row
               local ok, owner = pcall(function() return stonehearth.ai:get_ai_lease_owner(item, SHIP.PLAYER) end)
               if ok and owner == nil then
                  pcall(radiant.entities.destroy_entity, item)
                  removed = removed + 1
               else
                  kept = kept + 1
               end
            end
         end
         -- an order that never ran must not stay on the village's list
         F.order_removed = 0
         if st.order_list and st.order_id and st.order_list:has_order(st.order_id) then
            st.order_list:remove_order(st.order_id)
            F.order_removed = 1
         end
      end)
      if not torn then F.teardown_err = '[' .. _word(terr):sub(-100) .. ']' end
      F.carriers_removed, F.carriers_kept, F.checks, F.fail_at = removed, kept, st.checks, fail_at or 'none'
      local keys, parts = {}, {}
      for k in pairs(F) do keys[#keys + 1] = k end
      table.sort(keys)
      for _, k in ipairs(keys) do parts[#parts + 1] = k .. '=' .. tostring(F[k]) end
      log:always('V111SHIP FINAL %s', table.concat(parts, ' '))
      if iv then iv:destroy(); iv = nil end
   end

   local steps = {}

   function steps.carpenter()
      local c, jc = _find_carpenter()
      if not c then
         if st.checks >= SHIP.LIMITS.carpenter then finish('no_carpenter') end
         return
      end
      st.carpenter = c
      local job_info = jc:get_job_info()
      st.order_list = assert(job_info and job_info:get_order_list(), 'the carpenter has no order list')
      st.recipe = assert(job_info:get_recipe(SHIP.RECIPE_KEY), 'recipe missing in the JobInfo: ' .. SHIP.RECIPE_KEY)
      local near = assert(radiant.entities.get_world_grid_location(c), 'the carpenter is not in the world')
      st.uris = {}
      local names = {}
      for _, ing in ipairs(st.recipe.ingredients) do
         local uri = ing.uri or SHIP.CARRIERS[ing.material]
         names[#names + 1] = _word(ing.material or ing.uri) .. 'x' .. tostring(ing.count)
         assert(uri, 'no carrier for ingredient ' .. tostring(ing.material or ing.uri))
         st.uris[#st.uris + 1] = uri
         -- three of each quality per unit: the village's own bed order may take some before this one runs
         for _ = 1, 3 * (tonumber(ing.count) or 1) do
            _spawn(st, uri, 1, near)
            _spawn(st, uri, 2, near)
         end
      end
      F.carpenter, F.ingredients, F.recipe, F.carriers = 1, #st.recipe.ingredients, table.concat(names, '+'), #st.spawned
      st.phase, st.phase_checks = 'tracker', 0
   end

   function steps.tracker()
      local ready = 0
      for _, uri in ipairs(st.uris) do
         if _qualities(st.inv, uri) >= 2 then ready = ready + 1 end
      end
      F.two_qualities = ready
      if ready < #st.uris then
         if st.phase_checks >= SHIP.LIMITS.tracker then finish('tracker') end
         return
      end
      local TG = radiant.mods.require('stonehearth.services.server.tasks.task_group')
      F.seam = _b(rawget(TG, '_sperf_v111c') == true)
      F.root_count_before = select(2, SHIP.tracked(st.inv, SHIP.PRODUCT, nil))
      SHIP.record_start(TG, st.rec, function(args) return st.watch.ings ~= nil and st.watch.ings[args.ingredient] == true end)
      st.listener = radiant.events.listen(st.carpenter, 'stonehearth:crafter:craft_item', function(e)
         if type(e) == 'table' and e.product_uri == SHIP.PRODUCT then
            st.events = st.events + 1
            st.crafted[#st.crafted + 1] = e.product
         end
      end)
      local order = st.order_list:add_order(SHIP.PLAYER, st.recipe, { type = 'make', amount = 1, order_index = 1 })
      assert(type(order) == 'table', 'add_order gave no order: ' .. tostring(order))
      st.order, st.order_id = order, order:get_id()
      SHIP.watch_order(order, st.watch)
      local sv = rawget(order, '_sv')
      F.same_list = _b(sv ~= nil and rawequal(rawget(sv, 'order_list'), st.order_list))
      -- stock's order ids start at 0 (craft_order_list.lua:14)
      F.order_id = tostring(st.order_id)
      F.on_list = _b(st.order_list:has_order(st.order_id))
      F.has_ingredients = _b(order:has_ingredients() == true)
      st.phase, st.phase_checks = 'craft', 0
   end

   function steps.craft()
      local product = st.crafted[1]
      local drained = not st.order_list:has_order(st.order_id)
      if not (product and drained) and st.phase_checks < SHIP.LIMITS.craft then return end
      F.crafted, F.craft_events, F.drained = #st.crafted, st.events, _b(drained)
      if product and product:is_valid() then
         local actual = product:get_uri()
         F.product_valid, F.actual_is_root, F.actual_uri = 1, _b(actual == SHIP.PRODUCT), _word(actual)
         F.tracked_actual = SHIP.tracked(st.inv, actual, product)
         F.tracked_root, F.root_count_after = SHIP.tracked(st.inv, SHIP.PRODUCT, product)
      else
         F.product_valid = 0
      end
      local w = st.watch
      F.exec_calls, F.exec_true, F.asked, F.asked_multi = w.exec_calls or 0, w.exec_true or 0, w.asked or 0, w.multi or 0
      local l = SHIP.late(st.rec)
      F.collect_tasks, F.line42_tasks, F.line42_mine, F.line42_materials = st.rec.collect, l.line42, l.mine, '[' .. l.materials .. ']'
      F.held_guard, F.held_ace, F.tasks_ended = l.held_guard, l.held_ace, l.ended
      F.late_zero, F.late_raised, F.late_other, F.late_err = l.late_zero, l.late_raised, l.late_other, '[' .. l.err .. ']'
      finish((product and drained) and 'none' or 'craft')
   end

   iv = stonehearth.calendar:set_interval('v111ship poll', '20m', function()
      if st.done then return end
      st.checks = st.checks + 1
      st.phase_checks = st.phase_checks + 1
      local phase = st.phase
      -- V301-EXEMPT: a failed step ends the cell with fail_at and err in the FINAL row
      local ok, err = pcall(steps[phase])
      if not ok then
         F.err = '[' .. _word(err):sub(-120) .. ']'
         finish(phase)
      end
   end)
end

function SHIP.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v111_shipcheck', false) ~= true then return end
   radiant.events.listen_once(radiant, 'aoc:benchmark:world_ready', function()
      -- V301-EXEMPT: a failed start is the FINAL row
      local ok, err = pcall(_run)
      if not ok then log:always('V111SHIP FINAL fail_at=start err=[%s]', _word(err)) end
   end)
   log:always('PATCH v111_shipcheck ARMED (world_ready route; waiting for the real carpenter)')
end

return SHIP
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file f4124a43
