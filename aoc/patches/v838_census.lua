--[[
   V-838 census (investigate; gate mods.aoc.v838_census, default off; observation only). Alviun 2026-10-27, also a
   player report: restock crickets (and haulers) put items into a chest and then drop some of the same material on the
   ground, even with space available. Almost every player has two restock crickets.

   Two pass-through wrappers, both delegating unchanged:
     RestockDirector.finish_errand  before the original: what is still in the worker's ACE backpack (or carried) when
                                    an errand finishes, whether the errand's storage is full, and whether each leftover
                                    passes the errand's storage filter
     DropBackpackContentsOnGround.run  before the original: a non-empty backpack about to be emptied on the ground;
                                    who (restocker job or not), whether the worker is inside a restock errand (status
                                    key restock; ExecuteRestockErrand starts with this drop), and the distance to the
                                    nearest public storage
     LooperAction._finish_building_loops  the 'empty backpack' loop of fill_storage_from_backpack (break_timeout
                                    2000 ms real per planned iteration after the first, loop_action.lua:112-115,
                                    277-287): a finish while the think timer is still set is the timeout path; counted
                                    with the iterations planned and the items still in the planned backpack
   V838SUM once a minute. Nothing is changed.
]]

local V838 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v838'))
local _installed = false
local _c = { finishes = 0, finish_left = 0, finish_left_restocker = 0, items_left = 0, left_storage_full = 0,
             left_filter_miss = 0, left_carrying = 0,
             drops = 0, items_dropped = 0, drops_restocker = 0, drops_in_restock = 0, drops_at_storage = 0, err = 0,
             loops = 0, loop_timeouts = 0, loop_timeout_left = 0, loop_iters = 0,
             it_lt05 = 0, it_lt2 = 0, it_lt5 = 0, it_lt15 = 0, it_lt30 = 0, it_more = 0,
             drops_in_combat = 0, items_dropped_combat = 0, drops_prevented = 0 }
V838.counters = _c

local function _is_restocker(e)
   local jc = e:get_component('stonehearth:job')
   local uri = jc and jc:get_job_uri()
   return uri ~= nil and tostring(uri):find('restocker', 1, true) ~= nil
end

local function _storage_dist(e)
   local inv = stonehearth.inventory:get_inventory(radiant.entities.get_work_player_id(e) or radiant.entities.get_player_id(e))
   local loc = radiant.entities.get_world_grid_location(e)
   if not (inv and loc) then return nil end
   local best = nil
   for _, s in pairs(inv:get_all_public_storage() or {}) do
      local p = s:is_valid() and radiant.entities.get_world_grid_location(s)
      if p then
         local d2 = (p.x - loc.x) ^ 2 + (p.y - loc.y) ^ 2 + (p.z - loc.z) ^ 2
         if not best or d2 < best then best = d2 end
      end
   end
   return best and math.sqrt(best)
end

local function _on_finish(self, entity, errand_id)
   _c.finishes = _c.finishes + 1
   local errand = self._errands and self._errands[errand_id]
   local bp = entity and entity:is_valid() and entity:get_component('stonehearth:storage')
   local n = bp and bp:num_items() or 0
   local cb = entity and entity:is_valid() and entity:get_component('stonehearth:carry_block')
   local carrying = cb and cb:is_carrying()
   if carrying then _c.left_carrying = _c.left_carrying + 1 end
   if n == 0 then return end
   _c.finish_left = _c.finish_left + 1
   _c.items_left = _c.items_left + n
   if _is_restocker(entity) then _c.finish_left_restocker = _c.finish_left_restocker + 1 end
   local sc = errand and errand.storage and errand.storage:is_valid() and errand.storage:get_component('stonehearth:storage')
   if sc and sc:is_full() then _c.left_storage_full = _c.left_storage_full + 1 end
   if errand and type(errand.filter_fn) == 'function' then
      for _, item in pairs(bp:get_items() or {}) do
         local ok, pass = pcall(errand.filter_fn, item)
         if ok and not pass then _c.left_filter_miss = _c.left_filter_miss + 1 end
      end
   end
end

local function _on_drop(entity)
   local bp = entity:get_component('stonehearth:storage')
   local n = bp and bp:num_items() or 0
   if n == 0 then return end
   -- installed after V-839's wrapper (which pins the stock body): a call it will refuse drops nothing
   if V838._v839 == nil then
      -- the mod's require from this frame (env.lua resolves a relative require from the calling module; no pcall form)
      local okm = pcall(function()
         local m = require 'patches.v839_combatdrop'
         V838._v839 = type(m) == 'table' and m or false
      end)
      if not okm then V838._v839 = false end
   end
   local V839 = V838._v839
   if V839 and V839.would_skip and V839.would_skip(entity) then
      _c.drops_prevented = _c.drops_prevented + 1
      return
   end
   _c.drops = _c.drops + 1
   _c.items_dropped = _c.items_dropped + n
   if _is_restocker(entity) then _c.drops_restocker = _c.drops_restocker + 1 end
   -- V-839: a fighter with a live target emptying its backpack mid-battle (DropCarryingWhenIdle, priority 1 over idle)
   local cs = entity:get_component('stonehearth:combat_state')
   local tgt = cs and cs:get_primary_target()
   if tgt and tgt:is_valid() then
      _c.drops_in_combat = _c.drops_in_combat + 1
      _c.items_dropped_combat = _c.items_dropped_combat + n
      if _c.drops_in_combat <= 6 then
         -- which activity chain emptied the backpack (the AI's run stack, outermost first)
         local acts = {}
         pcall(function()
            local st = entity:get_component('stonehearth:ai')._run_stack
            for i = 0, (st and st:get_size() or 0) - 1 do acts[#acts + 1] = tostring(st:get(i):get_activity()) end
         end)
         log:always('V838COMBATDROP id=%s items=%d stack=[%s]', tostring(entity:get_id()), n, table.concat(acts, ' > '))
      end
   end
   local ai = entity:get_component('stonehearth:ai')
   local key = tostring(ai and ai:get_status_text_key() or '')
   if key:find('status_text.restock', 1, true) then _c.drops_in_restock = _c.drops_in_restock + 1 end
   local d = _storage_dist(entity)
   if d and d < 8 then _c.drops_at_storage = _c.drops_at_storage + 1 end
end

local function _on_loop_finish(self)
   local args = rawget(self, '_args')
   if not (args and args.name == 'empty backpack') then return end
   _c.loops = _c.loops + 1
   _c.loop_iters = _c.loop_iters + (rawget(self, '_loop_count') or 0)
   if rawget(self, '_think_timer') ~= nil then
      _c.loop_timeouts = _c.loop_timeouts + 1
      local ai = rawget(self, '_action_ai')
      local cur = ai and ai.CURRENT
      local st = cur and cur.storage
      local n = 0
      for _ in pairs(st and st.items or {}) do n = n + 1 end
      _c.loop_timeout_left = _c.loop_timeout_left + n
   end
end

local function _install()
   local RD = radiant.mods.require('stonehearth.services.server.inventory.restock_director')
   local DB = radiant.mods.require('stonehearth.ai.actions.drop_backpack_contents_on_ground_action')
   local LA = radiant.mods.require('stonehearth.ai.actions.loop_action')
   assert(type(LA) == 'table' and type(LA._finish_building_loops) == 'function', 'LooperAction._finish_building_loops missing')
   local o_fbl = LA._finish_building_loops
   LA._finish_building_loops = function(self, ...)
      if not pcall(_on_loop_finish, self) then _c.err = _c.err + 1 end
      return o_fbl(self, ...)
   end
   -- real seconds each planned iteration of the loop took to think, iterations after the first (the timed ones)
   local o_next, o_out = LA._start_next_loop, LA._loop_set_think_output
   assert(type(o_next) == 'function' and type(o_out) == 'function', 'LooperAction loop seams missing')
   LA._start_next_loop = function(self, ...)
      pcall(function()
         local args = rawget(self, '_args')
         if args and args.name == 'empty backpack' then rawset(self, '_aoc_v838_t0', radiant.get_realtime()) end
      end)
      return o_next(self, ...)
   end
   LA._loop_set_think_output = function(self, ...)
      pcall(function()
         local t0 = rawget(self, '_aoc_v838_t0')
         if t0 and (rawget(self, '_loop_count') or 0) > 1 then
            local dt = radiant.get_realtime() - t0
            local k = (dt < 0.5 and 'it_lt05') or (dt < 2 and 'it_lt2') or (dt < 5 and 'it_lt5') or (dt < 15 and 'it_lt15') or (dt < 30 and 'it_lt30') or 'it_more'
            _c[k] = _c[k] + 1
         end
      end)
      return o_out(self, ...)
   end
   assert(type(RD) == 'table' and type(RD.finish_errand) == 'function', 'RestockDirector.finish_errand missing')
   assert(type(DB) == 'table' and type(DB.run) == 'function', 'DropBackpackContentsOnGround.run missing')
   local o_finish, o_run = RD.finish_errand, DB.run
   RD.finish_errand = function(self, entity, errand_id, ...)
      if not pcall(_on_finish, self, entity, errand_id) then _c.err = _c.err + 1 end
      return o_finish(self, entity, errand_id, ...)
   end
   DB.run = function(self, ai, entity, ...)
      if not pcall(_on_drop, entity) then _c.err = _c.err + 1 end
      return o_run(self, ai, entity, ...)
   end
end

function V838.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v838_census', false) ~= true then return end   -- no row when off
   local ok, err = pcall(_install)
   log:always('PATCH v838_census %s', ok and 'INSTALLED (backpack leftovers at restock errand finish, backpack contents dropped on the ground; observation only)'
      or ('SKIPPED err=' .. tostring(err)))
   if not ok then return end
   radiant.set_realtime_interval('v838 census summary', 60000, function()
      pcall(function()
         log:always('V838SUM finishes=%d finish_left=%d (restocker %d) items_left=%d left_storage_full=%d left_filter_miss=%d left_carrying=%d drops=%d items_dropped=%d drops_restocker=%d drops_in_restock=%d drops_at_storage=%d loops=%d loop_iters=%d loop_timeouts=%d loop_timeout_left=%d iter_think_s[<0.5=%d <2=%d <5=%d <15=%d <30=%d more=%d] drops_in_combat=%d items_dropped_combat=%d drops_prevented=%d err=%d',
            _c.finishes, _c.finish_left, _c.finish_left_restocker, _c.items_left, _c.left_storage_full, _c.left_filter_miss, _c.left_carrying,
            _c.drops, _c.items_dropped, _c.drops_restocker, _c.drops_in_restock, _c.drops_at_storage, _c.loops, _c.loop_iters,
            _c.loop_timeouts, _c.loop_timeout_left, _c.it_lt05, _c.it_lt2, _c.it_lt5, _c.it_lt15, _c.it_lt30, _c.it_more, _c.drops_in_combat, _c.items_dropped_combat, _c.drops_prevented, _c.err)
      end)
   end)
end

return V838
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file a0147e21
