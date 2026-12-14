--[[
   V478CELL (gate v478_cell, default OFF; disposable bench-world cell).
   Lifecycle matrix for v478_fix (G-704/G-707 acceptance gate) on REAL
   Scaffolding components created from the stock prototype
   'stonehearth:build2:entities:scaffolding' (structure + region
   collision shape present, so the stock activate body runs unmodified):

     T1 fresh create      -> maps allocated by create(), heal counters idle
     T2 nil restore       -> activate(true) heals both maps, one log row
     T3 partial restore   -> only the nil mask is healed; ladders identity kept
     T4 nonempty restore  -> activate(true) touches neither map (identity)
     T5 not-loading       -> nil maps + activate(false) are NOT healed
     T6 double teardown   -> second destroy_entity is a no-op, no error
     T7 stock control     -> nil ladders + stock destroy raises the exact
                             'attempt to index' error under pcall (mechanism)

   The restore arms call activate(true) a second time on a live component;
   that re-registers the rcs trace (the first handle is dropped until the
   entity is destroyed). Disposable world only; never registered default.
   Real ladder handles are NOT fabricated here: that arm belongs to a
   loaded building save (R260).

   census (route aoc:drive_v478 via call_handlers/cell_dispatch_handler.lua, gated by mods.aoc.drive_rpc;
   harness only; G-925: the remaining V-478 leg is a REAL non-empty native Point2Map/ladder-handle
   outcome over save/load). Read-only walk of every building's scaffolding set in the loaded world:
   per scaffolding the restored _sv._ladders / _sv._ladder_mask (nil or not, entry counts), per ladder
   handle the association handle -> builder -> ladder entity (valid), plus the fix's heal counters.
   Taken twice by the driver (early and late) so scaffoldings that completed in between are counted
   as clean completion-destroys (no error block).
]]

local V478Cell = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v478_cell'))
local _installed = false

local function _run()
   local pass, fail = 0, 0
   local function ok(name, cond, detail)
      if cond then
         pass = pass + 1
         log:always('V478CELL %s PASS', name)
      else
         fail = fail + 1
         log:always('V478CELL %s FAIL %s', name, tostring(detail or ''))
      end
   end

   local fix = require 'patches.v478_fix'
   local c = fix.counters
   local Scaffolding = radiant.mods.require(
      'stonehearth.components.building2.scaffolding.scaffolding')
   ok('T0_fix_installed', rawget(Scaffolding, '_sperf_v478') == true, 'v478_fix not patched')

   local function mk()
      local e = radiant.entities.create_entity('stonehearth:build2:entities:scaffolding',
         { owner = 'player_1' })
      local sc = e:add_component('stonehearth:build2:scaffolding')
      return e, sc
   end
   local function teardown(e)
      return pcall(radiant.entities.destroy_entity, e)
   end

   -- T1: fresh create.
   local h0, m0 = c.healed_ladders, c.healed_masks
   local e1, s1 = mk()
   ok('T1_fresh_create', s1._sv._ladders ~= nil and s1._sv._ladder_mask ~= nil
      and c.healed_ladders == h0 and c.healed_masks == m0,
      string.format('l=%s m=%s dl=%d dm=%d', tostring(s1._sv._ladders ~= nil),
         tostring(s1._sv._ladder_mask ~= nil), c.healed_ladders - h0, c.healed_masks - m0))
   local d1 = teardown(e1)
   ok('T1b_fresh_destroy', d1 == true)

   -- T2: nil restore (both maps omitted by serialization).
   local e2, s2 = mk()
   s2._sv._ladders = nil
   s2._sv._ladder_mask = nil
   h0, m0 = c.healed_ladders, c.healed_masks
   local a2, err2 = pcall(s2.activate, s2, true)
   local iter_ok = false
   if a2 and s2._sv._ladders ~= nil then
      iter_ok = pcall(function() for _ in s2._sv._ladders:each() do end end)
   end
   ok('T2_nil_restore_healed', a2 and s2._sv._ladders ~= nil and s2._sv._ladder_mask ~= nil
      and c.healed_ladders == h0 + 1 and c.healed_masks == m0 + 1 and iter_ok,
      string.format('act=%s err=%s dl=%d dm=%d iter=%s', tostring(a2), tostring(err2),
         c.healed_ladders - h0, c.healed_masks - m0, tostring(iter_ok)))
   ok('T2b_nil_restore_destroy', teardown(e2) == true)

   -- T3: partial restore (only the mask omitted).
   local e3, s3 = mk()
   local L3 = s3._sv._ladders
   s3._sv._ladder_mask = nil
   h0, m0 = c.healed_ladders, c.healed_masks
   local a3 = pcall(s3.activate, s3, true)
   ok('T3_partial_restore', a3 and s3._sv._ladders == L3 and s3._sv._ladder_mask ~= nil
      and c.healed_ladders == h0 and c.healed_masks == m0 + 1,
      string.format('act=%s same_l=%s dl=%d dm=%d', tostring(a3), tostring(s3._sv._ladders == L3),
         c.healed_ladders - h0, c.healed_masks - m0))
   ok('T3b_partial_destroy', teardown(e3) == true)

   -- T4: nonempty restore -- both maps present: identity must be preserved.
   local e4, s4 = mk()
   local L4, M4 = s4._sv._ladders, s4._sv._ladder_mask
   h0, m0 = c.healed_ladders, c.healed_masks
   local a4 = pcall(s4.activate, s4, true)
   ok('T4_nonempty_identity', a4 and s4._sv._ladders == L4 and s4._sv._ladder_mask == M4
      and c.healed_ladders == h0 and c.healed_masks == m0,
      string.format('act=%s same=%s/%s', tostring(a4), tostring(s4._sv._ladders == L4),
         tostring(s4._sv._ladder_mask == M4)))
   ok('T4b_nonempty_destroy', teardown(e4) == true)

   -- T5: not loading -- the heal must never fire outside a loading-activate.
   local e5, s5 = mk()
   s5._sv._ladders = nil
   s5._sv._ladder_mask = nil
   h0, m0 = c.healed_ladders, c.healed_masks
   local a5 = pcall(s5.activate, s5, false)
   ok('T5_not_loading_untouched', a5 and s5._sv._ladders == nil and s5._sv._ladder_mask == nil
      and c.healed_ladders == h0 and c.healed_masks == m0,
      string.format('act=%s l=%s m=%s', tostring(a5), tostring(s5._sv._ladders), tostring(s5._sv._ladder_mask)))

   -- T7 (on the same instance): the stock destroy BODY with nil ladders is
   -- the live crash mechanism -- must raise 'attempt to index' under pcall.
   -- Call the renamed user body directly so unclasslib's __destroyed latch
   -- (class_mt:destroy sets it before dispatching) is not consumed here and
   -- the later real teardown still runs the whole stock body once.
   -- ACE's unclasslib renames the user body to __user_destroy; stock radiant's
   -- unclasslib does not (R264, vanilla: the arm reached a different body and
   -- misreported). The arm is therefore ACE-only and says so in vanilla.
   if rawget(Scaffolding, '__user_destroy') ~= nil then
      local d7, e7 = pcall(Scaffolding.__user_destroy, s5)
      ok('T7_stock_nil_destroy_raises', d7 == false and type(e7) == 'string'
         and e7:find('attempt to index', 1, true) ~= nil, tostring(e7))
   else
      log:always('V478CELL T7_stock_nil_destroy_raises SKIP (vanilla unclasslib has no __user_destroy rename; ACE-only arm)')
   end
   -- Repair the maps so the real teardown runs the full stock body cleanly.
   s5._sv._ladders = _radiant.sim.alloc_point2_map()
   s5._sv._ladder_mask = _radiant.sim.alloc_point2_map()
   s5._listeners = s5._listeners or {}
   ok('T5b_repaired_destroy', teardown(e5) == true)

   -- T6: double teardown.
   local e6 = mk()
   local d6a = teardown(e6)
   local d6b = teardown(e6)
   ok('T6_double_teardown', d6a == true and d6b == true,
      string.format('first=%s second=%s', tostring(d6a), tostring(d6b)))

   log:always('V478CELL FINAL pass=%d fail=%d', pass, fail)
end

function V478Cell.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v478_cell', false) ~= true then
      return
   end
   radiant.events.listen_once(radiant, 'aoc:benchmark:world_ready', function()
      radiant.on_game_loop_once('v478 cell', function()
         -- the matrix heals FAKE instances: cell provenance so the product receipt is never consumed here
         local fix = require 'patches.v478_fix'
         fix._cell_active = true
         local okr, err = pcall(_run)
         fix._cell_active = false
         if not okr then
            log:always('V478CELL FAIL err=%s', tostring(err))
         end
      end)
   end)
   log:always('PATCH v478_cell INSTALLED (scaffolding lifecycle matrix armed)')
end

local function _map_count(map)
   if map == nil then return -1 end
   local ok, n = pcall(function()
      local k = 0
      for _ in map:each() do k = k + 1 end
      return k
   end)
   return ok and n or -2
end

-- Read-only census of every restored scaffolding's native maps and ladder handles.
function V478Cell.census(arg)
   local out = { ok_n = 0, buildings = 0, scaffoldings = 0, scaffoldings_valid = 0, ladders_nil = 0, masks_nil = 0,
                 ladders_iter_err = 0, ladders_total = 0, handles_valid = 0, builders_valid = 0, ladder_entities_valid = 0,
                 masks_total = 0, nonempty_ladders = 0, nonempty_masks = 0, sample_id = -1, sample_ladders = -1,
                 sample_masks = -1, sample_pin = '' }
   local ok, err = pcall(function()
      local fix = require 'patches.v478_fix'
      out.healed_ladders = fix.counters.healed_ladders
      out.healed_masks = fix.counters.healed_masks
      local Scaffolding = radiant.mods.require('stonehearth.components.building2.scaffolding.scaffolding')
      out.fix_installed_n = rawget(Scaffolding, '_sperf_v478') == true and 1 or 0
      for _, b in stonehearth.building._sv.buildings:each() do
         out.buildings = out.buildings + 1
         local bc = b and b:is_valid() and b:get('stonehearth:build2:building')
         local set = bc and bc:get_scaffolding_set()
         local ents = set and set:get_all_entities() or {}
         for _, e in ipairs(ents) do
            out.scaffoldings = out.scaffoldings + 1
            if e and e:is_valid() then
               out.scaffoldings_valid = out.scaffoldings_valid + 1
               local sc = e:get_component('stonehearth:build2:scaffolding')
               if sc then
                  local L, M = sc._sv._ladders, sc._sv._ladder_mask
                  if L == nil then out.ladders_nil = out.ladders_nil + 1 end
                  if M == nil then out.masks_nil = out.masks_nil + 1 end
                  local nl = _map_count(L)
                  local nm = _map_count(M)
                  if nl == -2 then out.ladders_iter_err = out.ladders_iter_err + 1 end
                  if nl > 0 then
                     out.nonempty_ladders = out.nonempty_ladders + 1
                     out.ladders_total = out.ladders_total + nl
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
                     if out.sample_id == -1 then
                        out.sample_id = e:get_id()
                        out.sample_ladders = nl
                        out.sample_masks = nm
                        out.sample_pin = tostring(b:get_id())
                     end
                  end
                  if nm > 0 then
                     out.nonempty_masks = out.nonempty_masks + 1
                     out.masks_total = out.masks_total + nm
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

function V478Cell.drive(cmd, arg)
   if cmd == 'fixture' then
      -- the G-957 restore fixture's injected scaffolding (patches/v478_fixture.lua)
      local fx = require 'patches.v478_fixture'
      return fx.report()
   end
   assert(cmd == 'census', 'v478_cell: unknown command ' .. tostring(cmd))
   return V478Cell.census(arg)
end

return V478Cell
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file b38af48c
