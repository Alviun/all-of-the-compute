
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v0640cell'))

local V0640Cells = {}

local _installed = false

-- ==== V-188 ================================================================
local function _run_v188(k)
   local V188 = require 'patches.v188_restock'
   local RD = radiant.mods.require('stonehearth.services.server.inventory.restock_director')
   assert(rawget(RD, '_sperf_v188') == true, 'v188_fix ej installerad')
   local stock = V188._stock_fn
   local patched = RD._is_storage_higher_priority_for_item
   assert(type(stock) == 'function' and patched ~= stock, 'orakel saknas')

   local item = { get_id = function() return 42 end }
   local function mk_comp(typ, passed, prio, blow)
      return {
         get_passed_items = function() return passed end,
         get_type = function() return typ end,
         get_input_bin_priority = function()
            if blow then error('v188 injected') end
            return prio
         end,
      }
   end
   local function mk_case(cur_comp, new_comp)
      local n = { count = 0 }
      local cur_storage = cur_comp and {
         get_component = function(self, name)
            n.count = n.count + 1
            return cur_comp
         end,
      } or nil
      local selfF = { _inventory = { container_for = function() return cur_storage end } }
      return selfF, new_comp, n
   end

   local PASSED = { [42] = true }
   local cases = {
      { name = 'no_current', cur = nil, new = mk_comp('crate', {}, 1) },
      { name = 'not_passed', cur = mk_comp('crate', {}, 1), new = mk_comp('crate', {}, 1) },
      { name = 'input_to_noninput', cur = mk_comp('input_crate', PASSED, 1), new = mk_comp('crate', {}, 5) },
      { name = 'noninput_to_input', cur = mk_comp('crate', PASSED, 1), new = mk_comp('input_crate', {}, 5) },
      { name = 'output_to_crate', cur = mk_comp('output_crate', PASSED, 1), new = mk_comp('crate', {}, 5) },
      { name = 'stockpile_to_crate', cur = mk_comp('stockpile', PASSED, 1), new = mk_comp('crate', {}, 5) },
      { name = 'terminal_lt', cur = mk_comp('crate', PASSED, 5), new = mk_comp('crate', {}, 1) },
      { name = 'terminal_eq', cur = mk_comp('crate', PASSED, 3), new = mk_comp('crate', {}, 3) },
      { name = 'terminal_gt', cur = mk_comp('crate', PASSED, 1), new = mk_comp('crate', {}, 5) },
      { name = 'input_to_input_term', cur = mk_comp('input_crate', PASSED, 1), new = mk_comp('input_crate', {}, 5) },
   }
   local all_ok = true
   local terminal_saved_ok = true
   for _, c in ipairs(cases) do
      local sS, nS, cntS = mk_case(c.cur, c.new)
      local okS, rS = pcall(stock, sS, item, nS)
      local sP, nP, cntP = mk_case(c.cur, c.new)
      local okP, rP = pcall(patched, sP, item, nP)
      if okS ~= okP or (okS and rS ~= rP) then
         all_ok = false
         log:always('V188CELL DIFF %s: stock=%s/%s patched=%s/%s', c.name,
            tostring(okS), tostring(rS), tostring(okP), tostring(rP))
      end
      if c.name:find('terminal', 1, true) or c.name:find('_term', 1, true) then
         if cntP.count ~= cntS.count - 1 then
            terminal_saved_ok = false
            log:always('V188CELL LOOKUPDIFF %s: stock=%d patched=%d', c.name, cntS.count, cntP.count)
         end
      elseif cntP.count ~= cntS.count then
         terminal_saved_ok = false
      end
   end
   k.v188_parity = all_ok and 1 or 0
   k.v188_lookups = terminal_saved_ok and 1 or 0

   local blow_cur = mk_comp('crate', PASSED, 1, true)
   local sS2 = mk_case(blow_cur, mk_comp('crate', {}, 5))
   local okS2 = pcall(stock, sS2, item, mk_comp('crate', {}, 5))
   local sP2 = mk_case(blow_cur, mk_comp('crate', {}, 5))
   local okP2 = pcall(patched, sP2, item, mk_comp('crate', {}, 5))
   k.v188_throw = ((not okS2) and (not okP2)) and 1 or 0
end

-- ==== V-186 ================================================================
local function _run_v186(k)
   local V186 = require 'patches.v186_water'
   local WC = radiant.mods.require('stonehearth.components.water.water_component')
   assert(rawget(WC, '_sperf_v186') == true, 'v186_fix ej installerad')
   local C = V186.counters
   local Region3 = _radiant.csg.Region3
   local Cube3 = _radiant.csg.Cube3
   local Point3 = _radiant.csg.Point3

   local function reg(...)
      local r = Region3()
      for _, c in ipairs({...}) do
         r:add_cube(c)
      end
      return r
   end
   local top = reg(Cube3(Point3(0, 10, 0), Point3(4, 11, 4)))
   local ent = radiant.entities.create_entity('stonehearth:object:transient')
   ent:add_component('destination'):set_region(_radiant.sim.alloc_region3())
   local fake = { _sv = { _top_layer = { get = function() return top end } }, _entity = ent }
   local upd = WC._update_destination

   local m0 = C.modified
   upd(fake)
   local dc = ent:add_component('destination')
   local cand1 = top:extruded('y', 0, 1)
   k.v186_first = (C.modified == m0 + 1 and dc:get_region():get():equals(cand1)) and 1 or 0

   local s0 = C.skipped
   upd(fake)
   k.v186_equal_skip = (C.skipped == s0 + 1 and C.modified == m0 + 1
      and dc:get_region():get():equals(cand1)) and 1 or 0

   local shapes = {
      reg(Cube3(Point3(0, 10, 0), Point3(6, 11, 6))),          -- grow
      reg(Cube3(Point3(0, 10, 0), Point3(2, 11, 2))),          -- shrink
      reg(Cube3(Point3(3, 10, 3), Point3(5, 11, 5))),          -- translate
   }
   local ok35 = true
   for _, shape in ipairs(shapes) do
      top = shape
      local mBefore = C.modified
      upd(fake)
      if C.modified ~= mBefore + 1
            or not dc:get_region():get():equals(shape:extruded('y', 0, 1)) then
         ok35 = false
      end
      local sBefore = C.skipped
      upd(fake)
      if C.skipped ~= sBefore + 1 then
         ok35 = false
      end
   end
   k.v186_reshape = ok35 and 1 or 0

   top = reg(Cube3(Point3(0, 10, 0), Point3(1, 11, 1)), Cube3(Point3(2, 10, 2), Point3(3, 11, 3)))
   upd(fake)
   local mv = C.modified
   top = reg(Cube3(Point3(0, 10, 2), Point3(1, 11, 3)), Cube3(Point3(2, 10, 0), Point3(3, 11, 1)))
   upd(fake)
   k.v186_voxeldiff = (C.modified == mv + 1) and 1 or 0

   top = Region3()
   upd(fake)
   local sE = C.skipped
   upd(fake)
   k.v186_empty = (C.skipped == sE + 1 and dc:get_region():get():empty()) and 1 or 0

   local ent2 = radiant.entities.create_entity('stonehearth:object:transient')
   local fake2 = { _sv = { _top_layer = { get = function() return reg(Cube3(Point3(0, 0, 0), Point3(1, 1, 1))) end } }, _entity = ent2 }
   local ok8 = pcall(upd, fake2)
   k.v186_noregion = (not ok8) and 1 or 0

   radiant.entities.destroy_entity(ent)
   radiant.entities.destroy_entity(ent2)
end

-- ==== V-187 ================================================================
local function _run_v187(k)
   local AS = radiant.mods.require('stonehearth.components.pathfinder.astar_search')
   assert(rawget(AS, '_sperf_v187') == true, 'v187_fix ej installerad')

   local removes = 0
   local s = AS({ get_id = function() return 7 end }, 'CELLSTART', nil, false)
   local nat = 0
   s._start_pathfinder = function(self, dst)
      nat = nat + 1
      self._pathfinder = self._pathfinder or {
         remove_destination = function() removes = removes + 1 end,
         destroy = function() end,
         get_id = function() return 1 end,
         get_name = function() return 'cell' end,
      }
      return 100 + nat
   end
   -- The stub covers _stop_pathfinder calling _pathfinder:destroy.
   local dstA = { get_id = function() return 1 end }
   local dstB = { get_id = function() return 2 end }
   local cbA = function() end
   local cbB = function() end

   -- new -> native.
   s:add_destination(dstA, cbA)
   local ok1 = (nat == 1 and s._destinations[1].pathfinder_dst_id == 101)
   s:add_destination(dstA, cbB)
   local ok2 = (nat == 1 and s._destinations[1].pathfinder_dst_id == 101)
   s:add_destination(dstA, cbA)
   local ok3 = (nat == 1)
   k.v187_join = (ok1 and ok2 and ok3) and 1 or 0

   s._sperf_dispatching_solved_id = 1
   s:add_destination(dstA, cbA)
   local ok4 = (nat == 2)
   -- A different ID inside solved uses the ordinary path.
   s._sperf_dispatching_solved_id = 999
   s:add_destination(dstA, cbB)
   local ok5 = (nat == 2)
   s._sperf_dispatching_solved_id = nil
   k.v187_solved_readd = (ok4 and ok5) and 1 or 0

   -- Exhausted: call native code and clear the flag.
   s._sperf_exhausted = true
   s:add_destination(dstA, cbA)
   local ok6 = (nat == 3 and s._sperf_exhausted == false)
   s:add_destination(dstA, cbB)
   local ok7 = (nat == 3)
   k.v187_exhausted_readd = (ok6 and ok7) and 1 or 0

   -- A different destination uses the native path.
   s:add_destination(dstB, cbA)
   k.v187_new_dst = (nat == 4) and 1 or 0

   s:remove_destination(1, cbA)
   s:remove_destination(1, cbB)
   local okR1 = (s._destinations[1] == nil and removes == 1)
   s:add_destination(dstA, cbB)
   s:add_destination(dstA, cbA)      -- join
   s:remove_destination(1, cbB)
   s:remove_destination(1, cbA)
   local okR2 = (s._destinations[1] == nil and removes == 2)
   k.v187_removes = (okR1 and okR2) and 1 or 0

   -- Restore the solved ID even when the callback throws.
   local thrower = function() error('v187 injected') end
   s:add_destination(dstA, thrower)
   local fakePath = {
      get_destination = function() return dstA end,
   }
   local okS = pcall(function() s:_on_solved(fakePath) end)
   k.v187_solved_restore = ((not okS) and s._sperf_dispatching_solved_id == nil) and 1 or 0
   -- Remove the injected throwing callback.
   pcall(function() s:remove_destination(1, thrower) end)

   local sawFlag = false
   s:add_destination(dstB, cbB, function()
      sawFlag = (s._sperf_exhausted == true)
   end)
   s._sperf_exhausted = false
   s:_on_exhausted()
   k.v187_exhausted_order = sawFlag and 1 or 0
end

function V0640Cells.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v0640_cells', false) ~= true then
      log:always('PATCH v0640_cells SKIPPED (default off)')
      return
   end
   local nonce = tostring(radiant.util.get_config('v0640_nonce', 'none'))
   radiant.set_realtime_timer('v0640 cells start', 25000, function()
      local k = {
         v188_parity = -1, v188_lookups = -1, v188_throw = -1,
         v186_first = -1, v186_equal_skip = -1, v186_reshape = -1,
         v186_voxeldiff = -1, v186_empty = -1, v186_noregion = -1,
         v187_join = -1, v187_solved_readd = -1, v187_exhausted_readd = -1,
         v187_new_dst = -1, v187_removes = -1, v187_solved_restore = -1,
         v187_exhausted_order = -1,
         err188 = 0, err186 = 0, err187 = 0,
      }
      local ok1, e1 = pcall(_run_v188, k)
      if not ok1 then k.err188 = 1; log:always('V188CELL korfel: %s', tostring(e1)) end
      local ok2, e2 = pcall(_run_v186, k)
      if not ok2 then k.err186 = 1; log:always('V186CELL korfel: %s', tostring(e2)) end
      local ok3, e3 = pcall(_run_v187, k)
      if not ok3 then k.err187 = 1; log:always('V187CELL korfel: %s', tostring(e3)) end
      log:always('V188CELL RESULT nonce=%s schema=1 parity=%d lookups=%d throw=%d err=%d',
         nonce, k.v188_parity, k.v188_lookups, k.v188_throw, k.err188)
      log:always('V186CELL RESULT nonce=%s schema=1 first=%d equal_skip=%d reshape=%d voxeldiff=%d empty=%d noregion=%d err=%d',
         nonce, k.v186_first, k.v186_equal_skip, k.v186_reshape,
         k.v186_voxeldiff, k.v186_empty, k.v186_noregion, k.err186)
      log:always('V187CELL RESULT nonce=%s schema=1 join=%d solved_readd=%d exhausted_readd=%d new_dst=%d removes=%d solved_restore=%d exhausted_order=%d err=%d',
         nonce, k.v187_join, k.v187_solved_readd, k.v187_exhausted_readd,
         k.v187_new_dst, k.v187_removes, k.v187_solved_restore,
         k.v187_exhausted_order, k.err187)
   end)
end

return V0640Cells
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 6c87b0ec
