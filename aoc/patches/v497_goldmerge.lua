--[[
   V-497 (gate v497_fix, default ON, SP-only via lib.mp_gate; kill switch
   mods.aoc.v497_fix=false).

   A stockpile that receives gold asks Storage:add_gold_item(entity, true)
   (ACE ace_stockpile_component.lua:30) to combine it into gold already in
   that stockpile; ace_storage_component.lua:566-580 forwards the amount and
   the stockpile entity, and AceInventory:add_gold (ace_inventory.lua:399-488)
   only combines into gold whose PHYSICAL parent is the storage entity
   (:407). Stockpile contents are terrain children -- their membership is the
   inventory's logical `_container_for` (stock inventory.lua:998-1000
   exposes container_for(item)) -- so 250 + 100 stays two piles.

   Form: exact replicas of both ACE bodies whose ONLY changes are
     - add_gold_item records the incoming entity for the duration of its
       add_gold call (and restores the previous marker afterwards), so the
       combine step can never merge the incoming pile into itself and then
       destroy it;
     - add_gold's candidate predicate accepts, for a given storage, gold whose
       logical container OR physical parent is that storage, excluding the
       incoming entity.
   The lease check, stack math, events, creation path and tracker updates
   are unchanged; a nil storage (town default path) is untouched. Every
   storage combines this way, chests and crates too: ACE's own drop code
   means to (ace_drop_carrying_in_storage_adjacent_action.lua:47-50), and
   Alviun kept that behaviour on 2026-11-15. The counter and the receipt
   follow a combine that moved stacks, after the lease check.
]]

local V497 = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v497'))
local _installed = false
local _c = { add_gold_items = 0, combines = 0, merged_by_container = 0, skipped_incoming = 0, cell_merged = 0, err = 0 }
V497.counters = _c
V497._incoming = nil
-- Raised by the cell around its own calls: a merge is then booked in cell_merged and the receipt stays unspent.
V497._in_cell = false

local GOLD_URI = 'stonehearth:loot:gold'

local function _install()
   local Inv = radiant.mods.require('stonehearth.services.server.inventory.inventory')
   local Storage = radiant.mods.require('stonehearth.components.storage.storage_component')
   assert(type(Inv) == 'table' and type(Storage) == 'table', 'Inventory/StorageComponent missing')
   assert(rawget(Inv, '_aoc_v497') == nil and rawget(Storage, '_aoc_v497') == nil, 'already patched')
   local old_add_gold = Inv.add_gold
   local old_add_gold_item = Storage.add_gold_item
   local di = debug.getinfo(old_add_gold, 'S')
   assert(di.short_src:find('ace_inventory', 1, true) and di.linedefined == 399 and di.lastlinedefined == 488,
      'add_gold is not the ACE body: ' .. tostring(di.short_src) .. ':' .. tostring(di.linedefined) .. '-' .. tostring(di.lastlinedefined))
   local ds = debug.getinfo(old_add_gold_item, 'S')
   assert(ds.short_src:find('ace_storage_component', 1, true) and ds.linedefined == 566 and ds.lastlinedefined == 580,
      'add_gold_item is not the ACE body: ' .. tostring(ds.short_src) .. ':' .. tostring(ds.linedefined))
   assert(type(Inv.container_for) == 'function', 'container_for missing')
   local sc = debug.getinfo(Inv.container_for, 'S')
   assert(sc.linedefined == 998 and sc.lastlinedefined == 1000, 'container_for drifted')
   local MPG = require 'lib.mp_gate'
   Inv._aoc_v497 = true
   Storage._aoc_v497 = true
   Inv._aoc_v497_old_add_gold = old_add_gold
   Storage._aoc_v497_old_add_gold_item = old_add_gold_item

   -- Exact replica of ace_storage_component.lua:566-580; the ONLY change is
   -- recording the incoming entity around the combine call.
   Storage.add_gold_item = function(self, item, combine_only)
      if MPG.latched() then return old_add_gold_item(self, item, combine_only) end   -- SP-only
      if item:get_uri() == GOLD_URI then
         _c.add_gold_items = _c.add_gold_items + 1
         local stacks_comp = item:add_component('stonehearth:stacks')
         local stacks = stacks_comp:get_stacks()
         -- the marker is restored, not cleared: a storage that takes newly made gold can call back in here
         local prev_incoming = V497._incoming
         V497._incoming = item
         local okA, result = pcall(self.add_gold, self, stacks, combine_only)
         V497._incoming = prev_incoming
         if not okA then error(result, 0) end
         if radiant.util.is_number(result) then
            stacks_comp:set_stacks(result)
         else
            radiant.entities.destroy_entity(item)
            return result
         end
      end

      return false
   end

   -- Exact replica of ace_inventory.lua:399-488; the ONLY change is the
   -- candidate predicate for a given storage.
   Inv.add_gold = function(self, amount, storage, combine_only)
      if MPG.latched() then return old_add_gold(self, amount, storage, combine_only) end   -- SP-only
      local incoming = V497._incoming
      local gold_items = self:get_items_of_type(GOLD_URI)
      local stacks_to_add = amount

      -- First try to add stacks to existing gold items
      if gold_items ~= nil then
         for id, item in pairs(gold_items.items) do
            -- only consider a gold item that's not currently in use
            local in_storage = true
            local by_container_only = false
            if storage then
               if item == incoming then
                  in_storage = false
                  _c.skipped_incoming = _c.skipped_incoming + 1
               else
                  local by_parent = radiant.entities.get_parent(item) == storage
                  local by_container = self:container_for(item) == storage
                  in_storage = by_parent or by_container
                  by_container_only = in_storage and not by_parent
               end
            end
            if not stonehearth.ai:get_ai_lease_owner(item) and in_storage then
               -- get stacks for the item
               local stacks_component = item:get_component('stonehearth:stacks')
               local item_stacks = stacks_component:get_stacks()

               -- nuke some stacks
               local new_stacks = item_stacks + stacks_to_add
               local max_stacks = stacks_component:get_max_stacks()
               if new_stacks <= max_stacks then
                  -- this item can hold the stacks we need. Add to stacks and we're done
                  stacks_component:set_stacks(item_stacks + stacks_to_add)
                  stacks_to_add = 0
               else
                  local subtracted_stacks = max_stacks - item_stacks
                  stacks_component:set_stacks(max_stacks)
                  stacks_to_add = stacks_to_add - subtracted_stacks
               end
               _c.combines = _c.combines + 1
               -- counted only once stacks have moved into a pile ACE would have skipped (its physical parent is the
               -- terrain); a leased pile moves nothing and books nothing
               if by_container_only then
                  if V497._in_cell then
                     _c.cell_merged = _c.cell_merged + 1
                  else
                     _c.merged_by_container = _c.merged_by_container + 1
                     if _c.merged_by_container == 1 then
                        log:always('V497 DELIVERED #1 stockpile gold combined by logical membership (ACE compared the physical parent and kept two piles)')
                     end
                  end
               end

               radiant.events.trigger(self, 'stonehearth:inventory:item_updated', { item = item })

               if stacks_to_add <= 0 then
                  break
               end
            end
         end
      end

      if stacks_to_add > 0 then
         if combine_only then
            return stacks_to_add
         end

         local items_added = {}
         -- If we got here, then we need to add gold to the town
         -- if a storage entity was specified, use that instead of default storage
         local storage_comp = storage and storage:get_component('stonehearth:storage')
         local town = stonehearth.town:get_town(self._sv.player_id)
         local default_storage = town:get_default_storage()
         local location = town:get_landing_location()
         radiant.assert(storage_comp or location, "Unable to add %s gold because the town doesn't have a location to put the gold!", stacks_to_add)

         local gold_entities_added = false
         while stacks_to_add > 0 do
            local gold = radiant.entities.create_entity(GOLD_URI, { owner = self._sv.player_id })
            local stacks_component = gold:get_component('stonehearth:stacks')
            local stacks = stacks_to_add
            if stacks > stacks_component:get_max_stacks() then
               stacks = stacks_component:get_max_stacks()
            end
            gold:get_component('stonehearth:stacks')
                     :set_stacks(stacks)
            local gold_id = gold:get_id()

            if storage_comp then
               storage_comp:add_item(gold)
            else
               local options = {
                  inputs = default_storage,
                  spill_fail_items = true,
                  require_matching_filter_override = true,
               }
               radiant.entities.output_spawned_items({[gold_id] = gold}, location, 1, 3, options)
            end

            -- if it gets put in default storage, it doesn't need to be added
            if not self._container_for[gold_id] then
               self:_add_item_internal(gold)
            end
            stacks_to_add = stacks_to_add - stacks
            gold_entities_added = true
            items_added[gold_id] = gold
         end

         return items_added
      else
         -- if we didn't need to add gold items, just update the inventory tracker so that the gold count updates.
         self:get_item_tracker('stonehearth:basic_inventory_tracker')
               :mark_changed()
         self:get_item_tracker('stonehearth:usable_item_tracker')
               :mark_changed()
      end
   end
end

-- V497CELL (gate v497_cell), in either leg; the fix leg runs the installed replica, the control leg (kill switch)
-- ACE's own bodies through the same class slots.
--   V497CELL  synthetic inventory/stockpile through the live Inventory.add_gold (combine_only path only; no entity
--             creation). radiant.entities.get_parent and the AI lease lookup are stood in for the call.
--   V497REAL  a real stockpile from Inventory:create_stockpile and two real gold entities placed on it; the
--             stockpile's own terrain trace drives ACE's _add_item_to_stock -> Storage:add_gold_item.
local PLAYER = 'player_1'
local INV_PATH = 'stonehearth.services.server.inventory.inventory'
local STORAGE_PATH = 'stonehearth.components.storage.storage_component'

local function _pinned(fn, file, lo, hi)
   if type(fn) ~= 'function' then return false end
   local d = debug.getinfo(fn, 'S')
   return d.short_src:find(file, 1, true) ~= nil and d.linedefined == lo and d.lastlinedefined == hi
end

-- Runs the cell's own calls with the cell flag up and puts the product counters back afterwards; the calls are
-- synchronous, so no real traffic is booked in between. Returns what the cell itself moved.
local function _with_cell(fn)
   local snap = {}
   for k, v in pairs(_c) do snap[k] = v end
   V497._in_cell = true
   local ok, err = pcall(fn)
   V497._in_cell = false
   V497._incoming = nil
   local moved = { receipt = _c.merged_by_container - snap.merged_by_container, cell_merged = _c.cell_merged - snap.cell_merged }
   for k, v in pairs(snap) do
      if k ~= 'cell_merged' then _c[k] = v end
   end
   return ok, err, moved
end

local function _run_cell(fix)
   local Inv = radiant.mods.require(INV_PATH)
   local Storage = radiant.mods.require(STORAGE_PATH)
   if fix then
      assert(rawget(Inv, '_aoc_v497') == true, 'cell requires the fix installed')
   end
   local fails = {}
   local function check(cond, name) if not cond then fails[#fails + 1] = name end end
   local storage = { id = 77 }
   local terrain = { id = 1 }
   local saved_parent, saved_lease = radiant.entities.get_parent, stonehearth.ai.get_ai_lease_owner
   local function mk_gold(id, stacks, parent, container)
      local g = { id = id, parent = parent, container = container, updated = 0 }
      local sc = { n = stacks, max = 1000 }
      sc.get_stacks = function() return sc.n end
      sc.set_stacks = function(_, v) sc.n = v end
      sc.get_max_stacks = function() return sc.max end
      g.sc = sc
      function g:get_id() return self.id end
      function g:get_component(name) if name == 'stonehearth:stacks' then return sc end end
      return g
   end
   local ok, err, moved = _with_cell(function()
      radiant.entities.get_parent = function(item) return item.parent end
      stonehearth.ai.get_ai_lease_owner = function(_, item) return item.leased end
      local pile = mk_gold(10, 250, terrain, storage)
      local incoming = mk_gold(11, 100, terrain, nil)
      local items = { [10] = pile, [11] = incoming }
      local inv = setmetatable({ _sv = { player_id = PLAYER }, _container_for = { [10] = storage } }, { __index = Inv })
      inv.get_items_of_type = function() return { items = items } end
      inv.get_item_tracker = function() return { mark_changed = function() end } end
      if not fix then
         -- Control: the same fixture through ACE's body (ace_inventory.lua:407 compares the physical parent).
         check(rawget(Inv, '_aoc_v497') == nil and rawget(Storage, '_aoc_v497') == nil
            and _pinned(Inv.add_gold, 'ace_inventory', 399, 488) and _pinned(Storage.add_gold_item, 'ace_storage_component', 566, 580),
            'c0: the class slots are ACE bodies, no replica')
         local rest = inv:add_gold(100, storage, true)
         check(rest == 100 and pile.sc.n == 250 and incoming.sc.n == 100,
            string.format('c1: a stockpile member with terrain as parent stays a second pile (pile=%d rest=%s) -- the defect', pile.sc.n, tostring(rest)))
         -- Positive control: the same pile as a physical child (a crate's shape) does combine.
         pile.parent = storage
         local rest2 = inv:add_gold(100, storage, true)
         check(rest2 == nil and pile.sc.n == 350, string.format('c2: a physical child combines (pile=%d rest=%s)', pile.sc.n, tostring(rest2)))
         pile.sc.n = 250; pile.leased = true
         local rest3 = inv:add_gold(100, storage, true)
         check(rest3 == 100 and pile.sc.n == 250, 'c3: a leased pile is left alone')
         pile.leased = nil
         pile.sc.n = 950
         local rest4 = inv:add_gold(100, storage, true)
         check(rest4 == 50 and pile.sc.n == 1000, 'c4: overflow returns the remainder (50)')
         pile.parent = terrain; pile.sc.n = 250
         local rest5 = inv:add_gold(100, nil, true)
         check(rest5 == nil and (pile.sc.n == 350 or incoming.sc.n == 200), 'c5: without a storage any unleased gold takes it')
         return
      end
      -- Arm 1: stockpile pile (terrain child, logical member) absorbs the incoming 100 -> 350, nothing left.
      V497._incoming = incoming
      local rest = inv:add_gold(100, storage, true)
      V497._incoming = nil
      check(rest == nil and pile.sc.n == 350 and incoming.sc.n == 100, string.format('arm1: 250+100 -> en hog om 350 (pile=%d rest=%s)', pile.sc.n, tostring(rest)))
      -- Arm 2 (control): the ACE body sees terrain as parent and keeps two piles.
      pile.sc.n = 250
      local rest2 = Inv._aoc_v497_old_add_gold(inv, 100, storage, true)
      check(rest2 == 100 and pile.sc.n == 250, 'arm2: ACE-kroppen lamnar tva hogar (parent=terrain) -- defekten')
      -- Arm 3: the incoming entity never merges into itself even when registered to the container.
      inv._container_for[11] = storage
      pile.sc.n = 250
      V497._incoming = incoming
      local rest3 = inv:add_gold(100, storage, true)
      V497._incoming = nil
      check(rest3 == nil and pile.sc.n == 350 and incoming.sc.n == 100, 'arm3: inkommande entity exkluderad, hogen far allt')
      -- Arms 4-6 run without an incoming entity: drop its container membership
      -- again so the 100-stack pile cannot act as a second candidate.
      inv._container_for[11] = nil
      -- Arm 4: a leased pile is skipped (lease gate unchanged).
      pile.sc.n = 250; pile.leased = true
      local rest4 = inv:add_gold(100, storage, true)
      check(rest4 == 100 and pile.sc.n == 250, 'arm4: leasad hog rors inte')
      pile.leased = nil
      -- Arm 5: another storage's pile is not a candidate.
      inv._container_for[10] = { id = 78 }
      pile.parent = terrain
      local rest5 = inv:add_gold(100, storage, true)
      check(rest5 == 100 and pile.sc.n == 250, 'arm5: annan stockpiles hog kombineras inte')
      -- Arm 6: overflow spills to the remainder exactly like ACE.
      inv._container_for[10] = storage
      pile.sc.n = 950
      local rest6 = inv:add_gold(100, storage, true)
      check(rest6 == 50 and pile.sc.n == 1000, 'arm6: max_stacks-spill som ACE (50 kvar)')
      -- Arm 7: nil storage keeps ACE's predicate (any unleased gold).
      pile.sc.n = 250
      local rest7 = inv:add_gold(100, nil, true)
      check(rest7 == nil and (pile.sc.n == 350 or incoming.sc.n == 200), 'arm7: utan storage ar predikatet ACE:s')
   end)
   radiant.entities.get_parent = saved_parent
   stonehearth.ai.get_ai_lease_owner = saved_lease
   if not ok then fails[#fails + 1] = 'kast: ' .. tostring(err) end
   if fix then
      -- Arm 8: the cell's merges are booked as its own; the bounded receipt stays unspent.
      check(moved.receipt == 0 and moved.cell_merged >= 1,
         string.format('arm8: cell traffic off the product receipt (receipt=+%d cell_merged=+%d)', moved.receipt, moved.cell_merged))
   end
   log:always('V497CELL %s arms=%d mode=%s%s', #fails == 0 and 'PASS' or 'FAIL', fix and 8 or 6, fix and 'fix' or 'control',
      #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
end

local function _real_origin()
   local o
   pcall(function()
      local town = stonehearth.town:get_town(PLAYER)
      o = town and town:get_landing_location()
   end)
   if not o then
      pcall(function()
         for _, citizen in stonehearth.population:get_population(PLAYER):get_citizens():each() do
            o = radiant.entities.get_world_grid_location(citizen)
            if o then break end
         end
      end)
   end
   return o
end

-- Three terrain cells in a row at one height with nothing on them, searched outwards from the town.
local function _free_strip(o)
   local Point3, Cube3 = _radiant.csg.Point3, _radiant.csg.Cube3
   local root_id = radiant.entities.get_root_entity():get_id()
   local dirs = { { 1, 0 }, { 0, 1 }, { -1, 0 }, { 0, -1 }, { 1, 1 }, { -1, 1 }, { 1, -1 }, { -1, -1 } }
   for r = 8, 48, 4 do
      for _, d in ipairs(dirs) do
         local ok, base = pcall(function()
            local b = radiant.terrain.get_point_on_terrain(Point3(o.x + d[1] * r, o.y, o.z + d[2] * r))
            if not b then return nil end
            for i = 1, 2 do
               local p = radiant.terrain.get_point_on_terrain(Point3(b.x + i, b.y, b.z))
               if not p or p.y ~= b.y then return nil end
            end
            local found = radiant.terrain.get_entities_in_cube(Cube3(Point3(b.x, b.y, b.z), Point3(b.x + 3, b.y + 1, b.z + 1)))
            for _, e in pairs(found) do
               if e and e:is_valid() and e:get_id() ~= root_id then return nil end
            end
            return b
         end)
         if ok and base then return base end
      end
   end
   return nil
end

local function _count(t)
   local n = 0
   for _ in pairs(t or {}) do n = n + 1 end
   return n
end

local function _run_real(fix)
   local Point3 = _radiant.csg.Point3
   local f = { replica = -1, ace_stockpile = -1, pile = -1, incoming_valid = -1, incoming = -1, stocked = -1, spots = -1,
               member_a = -1, member_b = -1 }
   local made, sp = {}, nil
   local ok, err, moved = _with_cell(function()
      local Inv = radiant.mods.require(INV_PATH)
      local SPC = radiant.mods.require('stonehearth.components.stockpile.stockpile_component')
      f.replica = rawget(Inv, '_aoc_v497') == true and 1 or 0
      f.ace_stockpile = debug.getinfo(SPC._add_item_to_stock, 'S').short_src:find('ace_stockpile_component', 1, true) and 1 or 0
      local inv = stonehearth.inventory:get_inventory(PLAYER)
      assert(inv, 'no inventory for ' .. PLAYER)
      local o = _real_origin()
      assert(o, 'no origin (landing location or citizen)')
      local base = _free_strip(o)
      assert(base, 'no free 3x1 strip of level ground near the town')
      sp = inv:create_stockpile(base, { x = 3, y = 1 })
      assert(sp and sp:is_valid(), 'create_stockpile gave nothing')
      local spc = sp:get_component('stonehearth:stockpile')
      local at = radiant.entities.get_world_grid_location(sp)
      assert(spc and at, 'the stockpile has no component or no place in the world')
      local sp_id = sp:get_id()
      local function member(g)
         local c = g:is_valid() and inv:container_for(g)
         return (c and c:get_id() == sp_id) and 1 or 0
      end
      -- A real gold pile put on a stockpile cell: the stockpile's own terrain trace takes it from there.
      local function gold(stacks, dx)
         local g = radiant.entities.create_entity(GOLD_URI, { owner = PLAYER })
         made[#made + 1] = g
         g:add_component('stonehearth:stacks'):set_stacks(stacks)
         radiant.terrain.place_entity_at_exact_location(g, Point3(at.x + dx, at.y, at.z))
         return g
      end
      local a = gold(250, 0)
      assert(a:is_valid() and member(a) == 1, 'the first pile was not taken into the stockpile')
      local b = gold(100, 1)
      f.pile = a:is_valid() and a:get_component('stonehearth:stacks'):get_stacks() or -1
      f.incoming_valid = b:is_valid() and 1 or 0
      f.incoming = b:is_valid() and b:get_component('stonehearth:stacks'):get_stacks() or 0
      f.stocked = _count(spc:get_items())
      f.spots = _count(spc._sv._item_locations)
      f.member_a = member(a)
      f.member_b = member(b)
   end)
   for _, g in ipairs(made) do
      pcall(function() if g:is_valid() then radiant.entities.destroy_entity(g) end end)
   end
   if sp then
      pcall(function() if sp:is_valid() then radiant.entities.destroy_entity(sp) end end)
   end
   local pass
   if not ok then
      pass = false
   elseif fix then
      -- one pile of 350, the delivered entity gone, one occupied cell, and the cell's merge off the receipt
      pass = f.replica == 1 and f.pile == 350 and f.incoming_valid == 0 and f.stocked == 1 and f.spots == 1
         and f.member_a == 1 and moved.receipt == 0 and moved.cell_merged >= 1
   else
      -- ACE's own bodies: both piles stay, both are members, two cells are occupied -- the defect
      pass = f.replica == 0 and f.pile == 250 and f.incoming_valid == 1 and f.incoming == 100 and f.stocked == 2
         and f.spots == 2 and f.member_a == 1 and f.member_b == 1
   end
   log:always('V497REAL %s mode=%s pile=%d incoming_valid=%d incoming=%d stocked=%d spots=%d total=%d member_a=%d member_b=%d replica=%d ace_stockpile=%d receipt=+%d cell_merged=+%d err=[%s]',
      pass and 'PASS' or 'FAIL', fix and 'fix' or 'control', f.pile, f.incoming_valid, f.incoming, f.stocked, f.spots,
      math.max(f.pile, 0) + math.max(f.incoming, 0), f.member_a, f.member_b, f.replica, f.ace_stockpile,
      moved.receipt, moved.cell_merged, ok and '' or tostring(err))
end

-- Exposed for the offline test.
V497._cell = { run = _run_cell, real = _run_real }

local function _arm_cell(fix)
   local fired = false
   local function arm()
      if fired then return end
      fired = true
      local okc, errc = pcall(_run_cell, fix)
      if not okc then log:always('V497CELL FAIL err=%s', tostring(errc)) end
      -- world_ready is dispatched at trigger depth 2, where new listens wait in the side table (events.lua:242-265).
      -- The real stockpile registers its own listeners, so the real arm runs from the next game loop (depth 1).
      radiant.events.listen_once(radiant, 'radiant:gameloop', function()
         local okr, errr = pcall(_run_real, fix)
         if not okr then log:always('V497REAL FAIL mode=%s err=[%s]', fix and 'fix' or 'control', tostring(errr)) end
      end)
   end
   radiant.events.listen_once(radiant, 'aoc:benchmark:world_ready', arm)
   radiant.events.listen_once(radiant, 'radiant:new_game', arm)
   radiant.events.listen_once(radiant, 'radiant:game_loaded', arm)
end

local function _want_cell()
   local want_cell = radiant.util.get_config('v497_cell', false)
   return want_cell == true or want_cell == 'true'
end

function V497.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v497_fix', true) ~= true then
      log:always('PATCH v497_fix SKIPPED (kill switch mods.aoc.v497_fix=false)')
      -- Control leg: the same cell against ACE's own bodies.
      if _want_cell() then
         if rawget(_G, 'stonehearth_ace') ~= nil then
            _arm_cell(false)
         else
            log:always('V497CELL SKIPPED (ACE not present; stock has no gold combine path)')
         end
      end
      return
   end
   if rawget(_G, 'stonehearth_ace') == nil then
      log:always('PATCH v497_fix SKIPPED (ACE not present; stock has no gold combine path)')
      return
   end
   local ok, err = pcall(_install)
   if not ok then
      log:always('PATCH v497_fix SKIPPED err=%s', tostring(err))
      return
   end
   log:always('PATCH v497_fix INSTALLED (stockpile gold combines by logical container membership; incoming pile never merges into itself)')
   pcall(function() require('lib.perf_counters').register('v497', _c) end)
   if _want_cell() then
      _arm_cell(true)
   end
end

return V497
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 73b550da
