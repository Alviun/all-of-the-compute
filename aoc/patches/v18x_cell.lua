
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v18xcell'))

local V18XCell = {}

local _installed = false

local function _run(k)
   local V18X = require 'patches.v18x_build2'
   local BPD = radiant.mods.require('stonehearth.components.building2.plan.jobs.building_piece_dependencies_job')
   assert(rawget(BPD, '_sperf_v185') == true, 'v185_fix ej installerad')
   assert(rawget(BPD, '_sperf_v184') == true, 'v184_fix ej installerad')
   local C = V18X.counters

   local function mk_self()
      return setmetatable({}, { __index = BPD })
   end
   local A, B, DEP = { name = 'A' }, { name = 'B' }, { name = 'DEP' }

   -- LEG 1: a new edge returns true and writes both directions.
   local s = mk_self()
   local fwd = { p1 = {}, d1 = {} }
   local inv = { p1 = {}, d1 = {} }
   local r1 = BPD._add_dependency(s, fwd, inv, 'd1', DEP, 'p1', A)
   k.new_edge = (r1 == true and fwd.p1.d1 == DEP and inv.d1.p1 == A) and 1 or 0

   local fwd2 = { a = {}, b = {} }
   local inv2 = { a = { b = B }, b = {} }
   local r2 = BPD._add_dependency(mk_self(), fwd2, inv2, 'b', B, 'a', A)
   k.cycle_block = (r2 == false and fwd2.a.b == nil and inv2.b.a == nil) and 1 or 0

   local d0, g0 = C.v185_dupe_hits, C.v185_delegated
   local r3 = BPD._add_dependency(s, fwd, inv, 'd1', DEP, 'p1', A)
   k.dupe_fast = (r3 == false and C.v185_dupe_hits == d0 + 1
      and C.v185_delegated == g0) and 1 or 0

   inv.p1.d1 = DEP
   local d1 = C.v185_dupe_hits
   local r4 = BPD._add_dependency(s, fwd, inv, 'd1', DEP, 'p1', A)
   k.dupe_cyclic = (r4 == false and C.v185_dupe_hits == d1 + 1) and 1 or 0
   inv.p1.d1 = nil

   local fwd5 = { p = { d = DEP } }
   local inv5 = { d = { p = 'FEL' }, p = {} }
   local a0, g5 = C.v185_asym, C.v185_delegated
   local r5 = BPD._add_dependency(mk_self(), fwd5, inv5, 'd', DEP, 'p', A)
   k.asym_path = (r5 == false and C.v185_asym == a0 + 1
      and C.v185_delegated == g5 + 1) and 1 or 0

   local calls = 0
   local saved = BPD._contains_cycle
   BPD._contains_cycle = function(self, ...)
      calls = calls + 1
      return saved(self, ...)
   end
   local ok6, r6 = pcall(function()
      return BPD._add_dependency(s, fwd, inv, 'd1', DEP, 'p1', A)   -- duplicate
   end)
   BPD._contains_cycle = saved
   k.foreign_path = (ok6 and r6 == false and calls == 1) and 1 or 0

   local ok7 = pcall(function()
      BPD._add_dependency(mk_self(), nil, nil, 'd', DEP, 'p', A)
   end)
   k.bad_table = (not ok7) and 1 or 0

   BPD._contains_cycle = function() error('v18x injected') end
   local ok8, err8 = pcall(function()
      BPD._add_dependency(mk_self(), { x = {} }, { y = {} }, 'y', DEP, 'x', A)
   end)
   BPD._contains_cycle = saved
   k.throw_path = ((not ok8) and tostring(err8):find('v18x injected', 1, true) ~= nil) and 1 or 0

   -- ==== V-184-legs ====
   local pop = stonehearth.population:get_population('player_1')
   local ent = nil
   for _, cz in pop:get_citizens():each() do ent = cz break end
   assert(ent, 'ingen medborgare')
   local orig_gwb = radiant.entities.get_world_bounds

   -- LEG 9: preserve cache identity during the pass and restore afterward.
   local c0, h0 = C.v184_calls, C.v184_hits
   local b1, b2
   V18X._with_bounds_cache(function()
      b1 = radiant.entities.get_world_bounds(ent)
      b2 = radiant.entities.get_world_bounds(ent)
   end)
   k.b_cache = (b1 ~= nil and b1 == b2 and C.v184_calls == c0 + 1
      and C.v184_hits == h0 + 1
      and radiant.entities.get_world_bounds == orig_gwb) and 1 or 0

   -- LEG 10: restore state after an error.
   local okA = pcall(function()
      V18X._with_bounds_cache(function() error('boom') end)
   end)
   k.b_restore_err = ((not okA)
      and radiant.entities.get_world_bounds == orig_gwb) and 1 or 0

   -- LEG 11: recursion guard.
   local rec0 = C.v184_recursion
   V18X._with_bounds_cache(function()
      V18X._with_bounds_cache(function() end)
   end)
   k.b_recursion = (C.v184_recursion == rec0 + 1
      and radiant.entities.get_world_bounds == orig_gwb) and 1 or 0
end

function V18XCell.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v18x_cell', false) ~= true then
      log:always('PATCH v18x_cell SKIPPED (default off)')
      return
   end
   local nonce = tostring(radiant.util.get_config('v18x_nonce', 'none'))
   radiant.set_realtime_timer('v18x cell start', 30000, function()
      local k = {
         new_edge = -1, cycle_block = -1, dupe_fast = -1, dupe_cyclic = -1,
         asym_path = -1, foreign_path = -1, bad_table = -1, throw_path = -1,
         b_cache = -1, b_restore_err = -1, b_recursion = -1, err = 0,
      }
      local ok, err = pcall(_run, k)
      if not ok then
         k.err = k.err + 1
         log:always('V18XCELL korfel: %s', tostring(err))
      end
      log:always('V18XCELL RESULT nonce=%s schema=1 new_edge=%d cycle_block=%d dupe_fast=%d dupe_cyclic=%d asym_path=%d foreign_path=%d bad_table=%d throw_path=%d b_cache=%d b_restore_err=%d b_recursion=%d err=%d',
         nonce, k.new_edge, k.cycle_block, k.dupe_fast, k.dupe_cyclic,
         k.asym_path, k.foreign_path, k.bad_table, k.throw_path,
         k.b_cache, k.b_restore_err, k.b_recursion, k.err)
   end)
end

return V18XCell
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file e78e7d99
