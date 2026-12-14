--[[
   V-375 (gate v375_fix, default ON since 2026-09-08; live matrix
   tools/cells/v375live.ps1 + patches/v375_cell.lua): placed storage/stockpile
   ownership changes leave membership in the OLD player's Inventory.

   Storage chain: StorageComponent:_update_player_id (:687-710) swaps
   self._inventory and calls _on_parent_changed (registers in the NEW
   inventory) but never deregisters the numeric storage ID from
   old_inventory. Inventory:remove_storage takes a NUMERIC ID
   (inventory.lua:427-439).

   Stockpile chain: StockpileComponent:_assign_to_player (:368-391)
   calls old_inventory:remove_storage(self._entity) -- wrong method
   AND wrong argument type (stockpiles live in a separate saved map
   with add_stockpile/remove_stockpile taking the ENTITY,
   inventory.lua:526-541). The stale entry survives; A->B->A can hit
   the add_stockpile assert (:527).

   Item chain (batch115 live fixture): the stock transfer removes each
   stored item from old_inventory with keep_in_storage, which leaves the
   old inventory's saved _container_for entry (inventory.lua:623-635);
   the return trip's _add_item_internal then asserts at :587 and leaves
   the item half-registered (no count/trackers, _player_id never
   updated). storage_component.lua:699 is the only keep_in_storage caller.

   Fix: version-locked replicas of both bodies. Storage: deregister
   the numeric ID from old_inventory FIRST (when it differs from the
   new one), then the exact stock body, plus update_item_container(id,
   nil) on old_inventory after each keep_in_storage removal. Stockpile:
   exact stock body with remove_stockpile(self._entity). External calls route through
   V375._dep seams so the cell drives both branches with mock
   inventories. Neither body is ACE-owned (grep-proven). Body drift or
   any error keeps stock (fail-open). MPGate.latched() is the first branch
   of both replicas (stock in MP). A throwing dereg is counted in `err` and
   the stock order continues. One bounded `V375 DELIVERED #1` receipt marks
   the first real retirement; the live cell sets V375._cell_active for its
   fixture window so its traffic lands in the cell_* counters and never in
   the product counters or the receipt (G-849).
]]

local MPGate = require 'lib.mp_gate'

local V375 = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v375'))
local _installed = false
local _c = { storage_updates = 0, storage_deregs = 0, cell_deregs = 0,
             stockpile_reassigns = 0, cell_reassigns = 0, delivered = 0, err = 0 }
V375.counters = _c
V375._cell_active = false

local function _bump(product_key, cell_key)
   if V375._cell_active then
      _c[cell_key] = _c[cell_key] + 1
   else
      _c[product_key] = _c[product_key] + 1
   end
end

local function _receipt(kind, entity, from, to)
   if V375._cell_active or _c.delivered > 0 then
      return
   end
   _c.delivered = 1
   log:always('V375 DELIVERED #1 (%s %s retired from the old inventory on owner change %s->%s)',
      kind, tostring(entity), tostring(from), tostring(to))
end

V375._dep = {
   get_player_id = function(e) return radiant.entities.get_player_id(e) end,
   get_inventory = function(pid) return stonehearth.inventory:get_inventory(pid) end,
   reconsider = function(e, why) return stonehearth.ai:reconsider_entity(e, why) end,
}

local function _lock(fn, src, from, to, label)
   local d = debug.getinfo(fn, 'S')
   assert(d.short_src:find(src, 1, true)
      and d.linedefined == from and d.lastlinedefined == to,
      label .. ' driftad/3P: ' .. tostring(d.short_src)
      .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
end

local function _install()
   local SC = radiant.mods.require('stonehearth.components.storage.storage_component')
   local SP = radiant.mods.require('stonehearth.components.stockpile.stockpile_component')
   assert(type(SC) == 'table' and type(SP) == 'table', 'komponentklass saknas')
   assert(rawget(SC, '_sperf_v375') == nil and rawget(SP, '_sperf_v375') == nil,
      'already patched')
   -- ATOMIC PREFLIGHT: both bodies verified before any mutation.
   _lock(SC._update_player_id, 'components/storage/storage_component', 687, 710,
      'StorageComponent._update_player_id')
   _lock(SP._assign_to_player, 'components/stockpile/stockpile_component', 368, 391,
      'StockpileComponent._assign_to_player')

   -- COMMIT: assignments only.
   SC._sperf_v375 = true
   SP._sperf_v375 = true
   SC._sperf_v375_old_update = SC._update_player_id
   SP._sperf_v375_old_assign = SP._assign_to_player

   -- Exact stock body :687-710 plus the old-registration deregister
   -- (numeric ID) BEFORE the new registration.
   SC._update_player_id = function(self)
      if MPGate.latched() then
         return SC._sperf_v375_old_update(self)
      end
      _c.storage_updates = _c.storage_updates + 1
      local player_id = V375._dep.get_player_id(self._entity)
      local old_inventory = self._inventory
      self._inventory = V375._dep.get_inventory(player_id)
      -- V-375: retire the numeric storage ID from the old inventory
      -- before _on_parent_changed registers it in the new one. Same-
      -- inventory updates are untouched; a throwing dereg is counted and
      -- the stock order below still runs.
      if old_inventory and old_inventory ~= self._inventory then
         local okd, ed = pcall(old_inventory.remove_storage, old_inventory, self._entity:get_id())
         if okd then
            _bump('storage_deregs', 'cell_deregs')
            _receipt('storage', self._entity, self._player_id, player_id)
         else
            _c.err = _c.err + 1
            if _c.err == 1 then
               log:always('V375 dereg failed, stock order kept: %s', tostring(ed))
            end
         end
      end
      self:_on_parent_changed() --This will cause us to re-evaluate whether to add or remove from new inventory

      local old_player_id = self._player_id
      local is_reassigning_to_player = player_id ~= old_player_id and old_player_id ~= '' and player_id ~= ''
      if is_reassigning_to_player then
         for id, item in pairs(self._sv.items) do
            if old_inventory then
               old_inventory:remove_item(id, { keep_in_storage = true })
               -- V-375: keep_in_storage skips the old inventory's container
               -- ledger (inventory.lua:623-635), so a later return trip hits
               -- the :587 assert. Clear it through the public API; the item is
               -- already out of _items, so :1024 returns before any tracker.
               old_inventory:update_item_container(id, nil)
            end
            if self._inventory then
               self._inventory:add_item(item, self._entity)
            end
         end

         self:_on_contents_changed()
      end

      self._player_id = player_id
   end
   V375._live_update = SC._update_player_id

   -- Exact stock body :368-391 with remove_stockpile (entity arg) on
   -- the OLD inventory instead of the impossible remove_storage(entity).
   SP._assign_to_player = function(self)
      if MPGate.latched() then
         return SP._sperf_v375_old_assign(self)
      end
      local player_id = V375._dep.get_player_id(self._entity)

      local old_player_id = self._sv.player_id or ""
      if player_id ~= old_player_id then
         _bump('stockpile_reassigns', 'cell_reassigns')
         self._sv.player_id = player_id
         self.__saved_variables:mark_changed()

         if #old_player_id > 0 then
            -- unregister from the current inventory service
            local inventory = V375._dep.get_inventory(old_player_id)
            if inventory then
               -- V-375: stockpiles live in the stockpile map; the
               -- stock remove_storage(entity) call can never retire
               -- the numeric-keyed entry.
               inventory:remove_stockpile(self._entity)
               _receipt('stockpile', self._entity, old_player_id, player_id)
            end
         end

         -- register with the inventory service for this player_id
         if player_id then
            V375._dep.get_inventory(player_id)
                                    :add_stockpile(self._entity)
            V375._dep.reconsider(self._entity, 'stockpile player id changed')
         end
      end
   end
   V375._live_assign = SP._assign_to_player
end

local function _run_cell()
   local fails = {}
   local function check(cond, name)
      if not cond then fails[#fails + 1] = name end
   end
   local SC = radiant.mods.require('stonehearth.components.storage.storage_component')
   local SP = radiant.mods.require('stonehearth.components.stockpile.stockpile_component')
   if rawget(SC, '_sperf_v375') == nil then
      log:always('V375CELL FAIL fails=[fixen inte installerad (v375_fix=true kravs)]')
      return
   end

   -- Mock inventories with the REAL registration semantics: numeric-
   -- keyed storage map, separate stockpile map with the stock assert.
   local function mk_inv(name)
      local inv
      inv = {
         name = name,
         storage = {},
         stockpiles = {},
         seq = {},
         add_storage = function(self2, e)
            inv.storage[e:get_id()] = e
            inv.seq[#inv.seq + 1] = 'add_storage'
         end,
         remove_storage = function(self2, id)
            inv.seq[#inv.seq + 1] = 'remove_storage:' .. tostring(id)
            if inv.storage[id] then inv.storage[id] = nil end
         end,
         add_stockpile = function(self2, e)
            assert(not inv.stockpiles[e:get_id()])   -- stock :527
            inv.stockpiles[e:get_id()] = e
            inv.seq[#inv.seq + 1] = 'add_stockpile'
         end,
         remove_stockpile = function(self2, e)
            inv.seq[#inv.seq + 1] = 'remove_stockpile'
            inv.stockpiles[e:get_id()] = nil
         end,
         remove_item = function() end,
         add_item = function() end,
         update_item_container = function() end,
      }
      return inv
   end
   local invA, invB = mk_inv('A'), mk_inv('B')
   local invs = { a = invA, b = invB }
   local cur_pid = 'a'
   -- Mock traffic is cell traffic: counted in cell_*, never in the receipt.
   local was_active = V375._cell_active
   V375._cell_active = true
   local saved = { V375._dep.get_player_id, V375._dep.get_inventory, V375._dep.reconsider }
   V375._dep.get_player_id = function() return cur_pid end
   V375._dep.get_inventory = function(pid) return invs[pid] end
   local recon = 0
   V375._dep.reconsider = function() recon = recon + 1 end

   local ok, err = pcall(function()
      -- Arm 1: storage A->B -- numeric dereg from A happens BEFORE
      -- _on_parent_changed's new registration.
      local ent = { get_id = function() return 4711 end }
      local order = {}
      local st = {
         _entity = ent,
         _inventory = invA,
         _player_id = 'a',
         _sv = { items = {} },
         _on_parent_changed = function() order[#order + 1] = 'parent_changed' end,
         _on_contents_changed = function() end,
      }
      invA.storage[4711] = ent   -- registered in A today
      cur_pid = 'b'
      V375._live_update(st)
      check(invA.storage[4711] == nil, 'arm1: numeriska ID:t pensionerat ur A')
      check(invA.seq[1] == 'remove_storage:4711' and order[1] == 'parent_changed',
         'arm1b: dereg fore ny registrering')
      check(st._player_id == 'b' and st._inventory == invB, 'arm1c: player/inventory bytta')

      -- Arm 2: same-owner update (A->A) -> NO deregistration.
      local d0 = _c.cell_deregs
      st._inventory = invB
      cur_pid = 'b'
      V375._live_update(st)
      check(_c.cell_deregs == d0, 'arm2: samma inventory -> ingen dereg')

      -- Arm 3: stockpile A->B -- remove_stockpile on A, add on B,
      -- reconsider, and NEVER remove_storage.
      local sent = { get_id = function() return 99 end }
      local sp = { _entity = sent, _sv = { player_id = 'a' },
                   __saved_variables = { mark_changed = function() end } }
      invA.stockpiles[99] = sent
      invA.seq = {}
      cur_pid = 'b'
      V375._live_assign(sp)
      check(invA.stockpiles[99] == nil and invB.stockpiles[99] == sent
         and recon == 1, 'arm3: stockpile flyttad A->B + reconsider')
      check(invA.seq[1] == 'remove_stockpile', 'arm3b: remove_stockpile, inte remove_storage')

      -- Arm 4: round trip B->A works (no stale entry, no assert).
      cur_pid = 'a'
      local ok4 = pcall(function() V375._live_assign(sp) end)
      check(ok4 and invB.stockpiles[99] == nil and invA.stockpiles[99] == sent,
         'arm4: A->B->A utan assert (kartan ren)')

      -- Arm 5 (must-alarm): the STOCK body leaves the stale entry --
      -- remove_storage(entity) cannot retire the numeric key -- and
      -- the return trip hits the add_stockpile assert.
      local stock_assign = rawget(SP, '_sperf_v375_old_assign')
      local sent5 = { get_id = function() return 55 end }
      local sp5 = { _entity = sent5, _sv = { player_id = 'a' },
                    __saved_variables = { mark_changed = function() end } }
      invA.stockpiles[55] = sent5
      -- Stock body reads the real globals -- seam them via a wrapped
      -- environment is not possible; instead drive the exact defect
      -- mechanics directly: remove_storage(entity) against the mock.
      invA:remove_storage(sent5)   -- stock's actual call shape
      check(invA.stockpiles[55] == sent5, 'arm5: stockformen kan INTE pensionera posten (LARMAR)')
      local ok5 = pcall(function() invA:add_stockpile(sent5) end)
      check(not ok5, 'arm5b: A->B->A traffar add_stockpile-asserten i stock (LARMAR)')
      check(type(stock_assign) == 'function', 'arm5c: stockkroppen bevarad for referens')
   end)
   V375._dep.get_player_id, V375._dep.get_inventory, V375._dep.reconsider =
      saved[1], saved[2], saved[3]
   V375._cell_active = was_active
   if not ok then
      log:always('V375CELL FAIL err=%s', tostring(err))
      return
   end
   log:always('V375CELL %s arms=5%s',
      #fails == 0 and 'PASS' or 'FAIL',
      #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
end

function V375.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   -- Default ON since 2026-09-08 (batch115 fix+control and batch117 fix leg on the
   -- live two-inventory fixture, 0 error blocks); kill switch mods.aoc.v375_fix=false.
   local want_fix = radiant.util.get_config('v375_fix', true) == true
   local want_cell = radiant.util.get_config('v375_cell', false) == true
   if not want_fix and not want_cell then
      log:always('PATCH v375_fix SKIPPED (disabled via config)')
      return
   end
   if want_fix then
      local ok, err = pcall(_install)
      log:always('PATCH v375_fix %s%s',
         ok and 'INSTALLED (ownership dereg: numeric storage-ID + remove_stockpile; MP delegates to stock)' or 'SKIPPED',
         ok and '' or (' err=' .. tostring(err)))
      if ok then
         pcall(function()
            local PC = require 'lib.perf_counters'
            PC.register('v375', _c)
         end)
      end
   end
   if want_cell then
      radiant.set_realtime_timer('sperf v375 cell', 35000, function()
         local okc, errc = pcall(_run_cell)
         if not okc then
            log:always('V375CELL FAIL err=%s', tostring(errc))
         end
      end)
   end
end

return V375
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 967382d9
