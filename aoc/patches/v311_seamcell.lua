--[[
   V-311 seam cell (gate v311_seamcell, default OFF; disposable worlds
   only). G-500/G-503 contract: is native set_source on an ACTIVE
   AStarSearch (progress>0) lossless versus a FRESH RESTART from the
   same new origin? The fresh restart is the ORACLE; the smallest diff
   BOM-closes the takeover form.

   Arms (phase 1):
     A1 single-destination: start search from P0 to D, run until
        progress>0, set_source(P1) on the ACTIVE job, collect solution.
     O1 oracle: fresh search from P1 to D, collect solution.
        Compare: solved-callback count/order, path point sequence,
        arrival point, JID behavior, exhausted-vs-solved outcome.
     A2/O2 shared-destination: same with TWO solved_cbs registered on
        the same destination -- both callbacks must see identical
        results in identical order in both arms.
   Phase 2 (only if phase 1 is clean): disconnected destination
   (exhausted parity), ladder/posture variants.

   The cell uses the town banner as destination and a citizen's
   position offsets as P0/P1 -- read-only against game state except
   for the searches themselves, which are cell-owned and destroyed.
]]

local V311SEAM = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v311'))
local _installed = false

local function _path_sig(path)
   local sig = {}
   pcall(function()
      for _, pt in ipairs(path:get_points()) do
         sig[#sig + 1] = tostring(pt)
      end
   end)
   return table.concat(sig, '|')
end

local function _run()
   local AStarSearch = radiant.mods.require('stonehearth.components.pathfinder.astar_search')
   assert(type(AStarSearch) == 'table', 'AStarSearch saknas')
   local citizens = stonehearth.population:get_population('player_1'):get_citizens()
   local subject = nil
   for _, c in citizens:each() do
      if c and c:is_valid() then subject = c break end
   end
   assert(subject, 'ingen citizen')

   -- v2 (C-466): a NEAR destination solved before the first poll tick,
   -- so progress>0 never happened. Build a cell-owned bare destination
   -- entity placed FAR away (~70 tiles), so the A* accumulates real
   -- steps before set_source fires. Destroyed in the verdict pass.
   local Point3 = _radiant.csg.Point3
   local Region3 = _radiant.csg.Region3
   local Cube3 = _radiant.csg.Cube3
   local p0_pre = radiant.entities.get_world_grid_location(subject)
   assert(p0_pre, 'subjekt saknar position')
   -- v3 (P3 finding): native A* solves even a 70-tile OPEN search
   -- inside one gameloop, so progress>0 is only observable on
   -- multi-tick searches -- exactly the exhaust-heavy class the
   -- restart carrier lives in. The target is therefore placed in the
   -- AIR (no terrain snap): unreachable, so the search exhausts over
   -- the whole reachable set across several ticks, giving a real
   -- progress>0 window for set_source. Receipts compare exhausted
   -- parity instead of solved paths.
   local far = Point3(p0_pre.x + 40, p0_pre.y + 25, p0_pre.z + 40)
   local target = radiant.entities.create_entity('stonehearth:object:transient', { owner = 'player_1' })
   local dst = target:add_component('destination')
   dst:set_region(radiant.alloc_region3())
   dst:get_region():modify(function(cursor)
      cursor:add_cube(Cube3(Point3(0, 0, 0), Point3(1, 1, 1)))
   end)
   radiant.terrain.place_entity_at_exact_location(target, far)
   local banner = target   -- arms below path to the cell-owned target

   local results = { arms = 0, fails = {} }

   -- Arm driver: run one search to completion, returning its receipt.
   local function drive(label, start_loc, use_set_source, mid_loc, n_cbs)
      local receipt = { label = label, solved = {}, exhausted = 0,
                        cb_order = {}, jid = nil, done = false }
      local search = AStarSearch(subject, start_loc, nil, false)
      local moved = false
      for i = 1, (n_cbs or 1) do
         local idx = i
         search:add_destination(banner:get_component('destination') and banner or banner,
            function(path)
               receipt.solved[#receipt.solved + 1] = _path_sig(path)
               receipt.cb_order[#receipt.cb_order + 1] = idx
               receipt.done = true
            end,
            function()
               receipt.exhausted = receipt.exhausted + 1
               receipt.done = true
            end)
      end
      pcall(function()
         receipt.jid = search:get_pathfinder_metadata().job_id
      end)
      -- Poll the search forward on game ticks; apply set_source once
      -- progress > 0 when requested.
      local ticks = 0
      local function step()
         ticks = ticks + 1
         local prog = nil
         pcall(function() prog = search:get_progress() end)
         local steps = prog and tonumber(tostring(prog):match('steps:%s*(%d+)')) or 0
         if use_set_source and not moved and steps > 0 then
            moved = true
            local okM, errM = pcall(function()
               search._pathfinder:set_source(mid_loc)
            end)
            receipt.set_source_ok = okM
            receipt.set_source_err = okM and nil or tostring(errM)
         end
         if receipt.done or ticks > 200 then
            receipt.final_steps = steps
            pcall(function()
               receipt.jid_after = search:get_pathfinder_metadata().job_id
            end)
            pcall(function() search:_stop_pathfinder() end)
            results[label] = receipt
            results.arms = results.arms + 1
            log:always('V311SEAM %s done=%s solved=%d exhausted=%d cbs=%s jid=%s->%s set_source_ok=%s steps=%d',
               label, tostring(receipt.done), #receipt.solved,
               receipt.exhausted, table.concat(receipt.cb_order, ','),
               tostring(receipt.jid), tostring(receipt.jid_after),
               tostring(receipt.set_source_ok), steps)
            return
         end
         radiant.on_game_loop_once('sperf v311 seam ' .. label .. ticks, step)
      end
      radiant.on_game_loop_once('sperf v311 seam ' .. label, step)
   end

   -- v2 geometry: the search runs P0->far target (~70 tiles). P1 (the
   -- mid-search set_source point) is offset 8 from P0 -- close enough
   -- that both starts share most of the corridor, far enough that a
   -- lossy rebase would surface in the path signature.
   local p0 = p0_pre
   local p1 = radiant.terrain.get_point_on_terrain(Point3(p0.x + 8, p0.y, p0.z + 8))
   assert(p1, 'P1 ej pa terräng')

   drive('A1_setsource', p0, true, p1, 1)
   drive('O1_oracle', p1, false, nil, 1)
   drive('A2_shared_setsource', p0, true, p1, 2)
   drive('O2_shared_oracle', p1, false, nil, 2)

   -- Verdict pass once all four arms landed.
   radiant.set_realtime_interval('sperf v311 seam verdict', 5000, function()
      if results.arms < 4 then return end
      results.arms = -1   -- one-shot
      local function cmp(a, o, tag)
         local A, O = results[a], results[o]
         if not A or not O then
            results.fails[#results.fails + 1] = tag .. ':saknad-arm'
            return
         end
         if #A.solved ~= #O.solved then
            results.fails[#results.fails + 1] = tag .. ':solved-antal'
         end
         for i = 1, math.min(#A.solved, #O.solved) do
            if A.solved[i] ~= O.solved[i] then
               results.fails[#results.fails + 1] = tag .. ':path-diff-' .. i
            end
         end
         if table.concat(A.cb_order, ',') ~= table.concat(O.cb_order, ',') then
            results.fails[#results.fails + 1] = tag .. ':cb-ordning'
         end
         if A.exhausted ~= O.exhausted then
            results.fails[#results.fails + 1] = tag .. ':exhausted'
         end
         if A.set_source_ok == false then
            results.fails[#results.fails + 1] = tag .. ':set_source-kast:'
               .. tostring(A.set_source_err)
         end
      end
      cmp('A1_setsource', 'O1_oracle', 'single')
      cmp('A2_shared_setsource', 'O2_shared_oracle', 'shared')
      -- v2 validity gate: the whole point is ACTIVE set_source. Arms
      -- that never reached progress>0 make the run an instrument
      -- rerun, not a verdict.
      for _, lbl in ipairs({ 'A1_setsource', 'A2_shared_setsource' }) do
         local A = results[lbl]
         if A and A.set_source_ok ~= true then
            results.fails[#results.fails + 1] = lbl .. ':set_source-aldrig-applicerad(steps-for-laga)'
         end
      end
      -- Cell-owned target teardown.
      pcall(function() radiant.entities.destroy_entity(target) end)
      log:always('V311SEAM %s fails=%d%s',
         #results.fails == 0 and 'PASS (fas 1: set_source == farsk restart)' or 'FAIL',
         #results.fails,
         #results.fails > 0 and (' [' .. table.concat(results.fails, '; ') .. ']') or '')
   end)
end

function V311SEAM.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v311_seamcell', false) ~= true then
      log:always('PATCH v311_seamcell SKIPPED (gate off; disposable-cell)')
      return
   end
   radiant.set_realtime_timer('sperf v311 seamcell start', 150000, function()
      local ok, err = pcall(_run)
      if not ok then
         log:always('V311SEAM FAIL korfel err=%s', tostring(err))
      end
   end)
   log:always('PATCH v311_seamcell INSTALLED (active set_source vs fresh-restart oracle)')
end

return V311SEAM
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file ca1415cf
