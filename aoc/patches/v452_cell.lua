--[[
   V452CELL (gate v452_cell, default OFF -- G-677 p5 deterministic
   terminal-order cell). Drives the LIVE replica (`_start_pathfinder`
   as installed by v452_fix) on a synthetic action instance whose fake
   pathfinder component CAPTURES the terminal closures, so the cell can
   invoke solved/exhausted in forced stale orders. Requirements proven:
   stale terminals leave the current handle, destination, backoff and
   output untouched; the fresh terminal delivers exactly once; a
   stopped instance never fires late; a foreign AI identity is dropped.
   The destination is a REAL citizen entity (is_valid must hold).
]]

local V452Cell = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v452cell'))
local _installed = false

function V452Cell.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v452_cell', false) ~= true then
      return
   end
   radiant.events.listen_once(radiant, 'aoc:benchmark:world_ready', function()
    radiant.on_game_loop_once('v452 cell deferred', function()
      local pass, fail = 0, 0
      local function ok(name, cond, detail)
         if cond then pass = pass + 1; log:always('V452CELL %s PASS', name)
         else fail = fail + 1; log:always('V452CELL %s FAIL %s', name, tostring(detail or '')) end
      end
      local okRun, errRun = pcall(function()
         local V452 = require 'patches.v452_fix'
         local M = radiant.mods.require('stonehearth.ai.actions.find_path_to_entity')
         local A = M._base_action or M
         assert(rawget(A, '_sperf_v452') == true, 'v452_fix ej installerad')
         local c = V452.counters

         local pop = stonehearth.population:get_population('player_1')
         local dest = nil
         for _, p in pop:get_citizens():each() do dest = p break end
         assert(dest and dest:is_valid(), 'ingen medborgare som destination')

         -- Capturing fakes ------------------------------------------
         local captured = {}
         local function mkPF()
            local pf = { destroyed = false }
            function pf:destroy() self.destroyed = true end
            return pf
         end
         local fakeComp = {
            find_path_to_entity = function(_, loc, d, on_s, on_e)
               local pf = mkPF()
               table.insert(captured, { s = on_s, e = on_e, pf = pf })
               return pf
            end
         }
         local fakeEntity = { add_component = function() return fakeComp end }
         local function mkAI()
            local ai = { outputs = 0, clears = 0, rejects = 0 }
            function ai:set_debug_progress() end
            function ai:set_think_output() self.outputs = self.outputs + 1 end
            function ai:clear_think_output() self.clears = self.clears + 1 end
            function ai:reject() self.rejects = self.rejects + 1 end
            return ai
         end
         local fakePath = { get_start_point = function() return 'p0' end }
         local function mkInst(ai)
            local inst = setmetatable({}, { __index = A })
            inst._location = 'loc'
            inst._destination = dest
            inst._entity = fakeEntity
            inst._ai = ai
            inst._log = log
            inst._thinking = true
            inst._ready = false
            inst._is_future = true      -- skip the position trace
            inst._search_exhausted_count = 0
            return inst
         end

         -- B1: fresh solved delivers exactly once + cleanup.
         local ai1 = mkAI()
         local i1 = mkInst(ai1)
         i1:_start_pathfinder(ai1)
         local a1 = captured[#captured]
         a1.s(fakePath)
         ok('B1_farsk_leverans', ai1.outputs == 1 and a1.pf.destroyed == true
            and i1._destination == nil, 'outputs=' .. ai1.outputs)

         -- B2: A->B, stale A solved dropped; B:s handle/destination/
         -- output/backoff untouched; fresh B delivers once.
         local ai2 = mkAI()
         local i2 = mkInst(ai2)
         i2:_start_pathfinder(ai2)
         local aA = captured[#captured]
         i2:_start_pathfinder(ai2)          -- supersedes A (token++)
         local aB = captured[#captured]
         local baseStale = c.stale_success
         aA.s(fakePath)                      -- stale solved
         ok('B2_stale_solved_droppad',
            c.stale_success == baseStale + 1 and ai2.outputs == 0
               and aB.pf.destroyed == false and i2._destination ~= nil
               and i2._search_exhausted_count == 0,
            'outputs=' .. ai2.outputs .. ' stale=+' .. (c.stale_success - baseStale))
         aB.s(fakePath)                      -- fresh solved
         ok('B2b_farsk_efter_stale', ai2.outputs == 1 and aB.pf.destroyed == true, '')

         -- B3: A->B->C, stale exhausted must not bump backoff/reject.
         local ai3 = mkAI()
         local i3 = mkInst(ai3)
         i3:_start_pathfinder(ai3); local xA = captured[#captured]
         i3:_start_pathfinder(ai3); local xB = captured[#captured]
         i3:_start_pathfinder(ai3); local xC = captured[#captured]
         local baseEx = c.stale_exhausted
         xA.e(); xB.e()                      -- two stale exhausted
         ok('B3_stale_exhausted_droppade',
            c.stale_exhausted == baseEx + 2 and i3._search_exhausted_count == 0
               and ai3.rejects == 0, 'backoff=' .. i3._search_exhausted_count)
         xC.s(fakePath)                      -- fresh C solved once
         ok('B3b_farsk_C', ai3.outputs == 1, 'outputs=' .. ai3.outputs)

         -- B4: stop_thinking -> timer destroyed, late solved silent.
         local ai4 = mkAI()
         local i4 = mkInst(ai4)
         i4:_start_pathfinder(ai4)
         local a4 = captured[#captured]
         local ft = { destroyed = false }
         function ft:destroy() self.destroyed = true end
         i4._timer = ft
         i4:stop_thinking(ai4, fakeEntity, {})
         a4.s(fakePath)                      -- late terminal after stop
         ok('B4_stop_utan_sen_terminal',
            ft.destroyed == true and i4._timer == nil and ai4.outputs == 0,
            'timer=' .. tostring(ft.destroyed) .. ' outputs=' .. ai4.outputs)

         -- B5: foreign AI identity dropped even with current token.
         local ai5 = mkAI()
         local i5 = mkInst(ai5)
         i5:_start_pathfinder(ai5)
         local a5 = captured[#captured]
         i5._ai = mkAI()                     -- AI identity swapped
         local base5 = c.stale_success
         a5.s(fakePath)
         ok('B5_frammande_ai_droppad',
            c.stale_success == base5 + 1 and ai5.outputs == 0, 'outputs=' .. ai5.outputs)

         -- B6 (G-679 p3): LATE EXHAUSTED after stop_thinking must not
         -- touch backoff or reject -- the hole the first cell missed.
         local ai6 = mkAI()
         local i6 = mkInst(ai6)
         i6:_start_pathfinder(ai6)
         local a6 = captured[#captured]
         i6:stop_thinking(ai6, fakeEntity, {})
         local b6 = { stopped = c.stopped_exhausted }
         a6.e()
         ok('B6_sen_exhausted_efter_stop',
            i6._search_exhausted_count == 0 and ai6.rejects == 0
               and c.stopped_exhausted == b6.stopped + 1,
            'backoff=' .. i6._search_exhausted_count .. ' rejects=' .. ai6.rejects)

         -- B7: fresh exhausted POSITIVE control -- backoff +1, one
         -- reject, attempt consumed.
         local ai7 = mkAI()
         local i7 = mkInst(ai7)
         i7:_start_pathfinder(ai7)
         local a7 = captured[#captured]
         a7.e()
         ok('B7_farsk_exhausted', i7._search_exhausted_count == 1
            and ai7.rejects == 1, 'backoff=' .. i7._search_exhausted_count)

         -- B8: dual terminals SAME attempt -- second is consumed-drop
         -- in both orders (solved->exhausted and exhausted->solved).
         local ai8 = mkAI()
         local i8 = mkInst(ai8)
         i8:_start_pathfinder(ai8)
         local a8 = captured[#captured]
         local b8 = { dual = c.dual_terminal }
         a8.s(fakePath)
         a8.e()
         ok('B8_dubbelterminal_s_sen_e',
            ai8.outputs == 1 and ai8.rejects == 0
               and i8._search_exhausted_count == 0
               and c.dual_terminal == b8.dual + 1,
            'rejects=' .. ai8.rejects .. ' dual=+' .. (c.dual_terminal - b8.dual))
         local ai9 = mkAI()
         local i9 = mkInst(ai9)
         i9:_start_pathfinder(ai9)
         local a9 = captured[#captured]
         local b9 = { dual = c.dual_terminal }
         a9.e()
         a9.s(fakePath)
         ok('B8b_dubbelterminal_e_sen_s',
            ai9.rejects == 1 and ai9.outputs == 0
               and c.dual_terminal == b9.dual + 1,
            'outputs=' .. ai9.outputs .. ' dual=+' .. (c.dual_terminal - b9.dual))
      end)
      if not okRun then
         fail = fail + 1
         log:always('V452CELL korfel=%s', tostring(errRun))
      end
      log:always('V452CELL FINAL pass=%d fail=%d', pass, fail)
    end)
   end)
end

return V452Cell
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file ef5e190a
