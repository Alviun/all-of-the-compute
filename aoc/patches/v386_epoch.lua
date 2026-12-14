--[[
   V-386 epoch/state-machine DESIGN UNIT (gate v386_cell, default OFF;
   NO live wiring). G-565 settled the policy WITHOUT a gameplay-GO:

     - REJECT-ONLY: worldgen is a one-shot process transition; a
       second start is never queued. The same semantic owner during
       running/finalizing gets a no-op ack; any other or stale owner
       is rejected before any blueprint/RNG/task mutation. First-wins.
     - STICKY FAILED: the tile body has six yields and mutates
       terrain/water/flora/scenarios with no rollback, so any fault
       leaves the machine terminally 'failed' -- the original error is
       preserved for the rethrow, and every later start/reroll in the
       same service process is rejected. No idle-reset, no retry over
       a half-world.
     - Every yield re-checks its epoch; a stale continuation aborts
       with zero side effects. Finalize is exact-once per owner, and
       any start after a terminal state (complete OR failed) rejects.

   The previous queue variant is deleted as source-false (G-565). The
   live wiring (overview-epoch publication, generate_tiles ownership,
   _run_async fault owning, exact-once completion guard) lands as its
   own module once this machine's cell and the real seam cell are
   green.
]]

local V386 = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v386'))
local _installed = false

function V386._mk_machine()
   local m = {
      state = 'idle', epoch = 0, current = nil, fail_error = nil,
      c = { accepted = 0, duplicate_acks = 0, rejected = 0,
            stale_aborts = 0, faults = 0, finalized = 0,
            finalize_refused = 0, terminal_rejects = 0 },
   }
   function m:request_start(uuid, args)
      if self.state == 'failed' or self.state == 'complete' then
         self.c.terminal_rejects = self.c.terminal_rejects + 1
         return 'rejected_terminal', self.fail_error
      end
      if self.state == 'idle' then
         self.epoch = self.epoch + 1
         self.current = { uuid = uuid, args = args, epoch = self.epoch }
         self.state = 'running'
         self.c.accepted = self.c.accepted + 1
         return 'accepted', self.epoch
      end
      -- running/finalizing: same semantic owner gets a no-op ack;
      -- everything else rejects BEFORE any mutation (first-wins).
      if self.current and self.current.uuid == uuid then
         self.c.duplicate_acks = self.c.duplicate_acks + 1
         return 'duplicate_ack', self.current.epoch
      end
      self.c.rejected = self.c.rejected + 1
      return 'rejected'
   end
   -- Every yield point calls this; false = the continuation is stale
   -- and must return WITHOUT side effects.
   function m:yield_check(epoch)
      local ok = (self.state == 'running' or self.state == 'finalizing')
         and self.current ~= nil and self.current.epoch == epoch
      if not ok then
         self.c.stale_aborts = self.c.stale_aborts + 1
      end
      return ok
   end
   -- A throw at any yield or completion step: terminal, sticky, and
   -- the original error is kept for the caller's exact rethrow.
   function m:fault(epoch, err)
      if self.current == nil or self.current.epoch ~= epoch then
         return false   -- stale fault: no-op
      end
      self.c.faults = self.c.faults + 1
      self.current = nil
      self.state = 'failed'
      self.fail_error = err
      return true
   end
   function m:begin_finalize(epoch)
      if self.state ~= 'running' or self.current == nil
            or self.current.epoch ~= epoch then
         return false
      end
      self.state = 'finalizing'
      return true
   end
   -- Exact-once: only the current uuid, only from finalizing; the
   -- machine then rests terminally in 'complete' (a new world is a
   -- new process).
   function m:finalize(uuid)
      if self.state ~= 'finalizing' or self.current == nil
            or self.current.uuid ~= uuid then
         self.c.finalize_refused = self.c.finalize_refused + 1
         return false
      end
      self.c.finalized = self.c.finalized + 1
      self.current = nil
      self.state = 'complete'
      return true
   end
   return m
end

local function _run_cell()
   local fails = {}
   local function check(cond, name)
      if not cond then fails[#fails + 1] = name end
   end

   -- Happy path: accept, dup-ack, reject-other, finalize exact-once,
   -- terminal thereafter.
   local m = V386._mk_machine()
   local r1, e1 = m:request_start('u1', {})
   check(r1 == 'accepted' and e1 == 1, '1: start accepteras epoch=1')
   local r2, e2 = m:request_start('u1', {})
   check(r2 == 'duplicate_ack' and e2 == 1 and m.epoch == 1,
      '2: samma uuid -> no-op-ack utan ny epoch')
   check(m:request_start('u2', {}) == 'rejected',
      '3: annan uuid avvisas fore mutation (first-wins)')
   check(m:yield_check(1) == true, '4: levande yield fortsatter')
   check(m:begin_finalize(1) == true, '5: finalize kan borja')
   check(m:request_start('u3', {}) == 'rejected',
      '6: annan uuid avvisas aven under finalizing')
   check(m:finalize('u1') == true and m.state == 'complete',
      '7: finalize exakt en gang -> terminal complete')
   check(m:finalize('u1') == false, '8: dubbel finalize vagras')
   check(m:yield_check(1) == false, '9: foraldrad yield avbryts')
   local r10 = m:request_start('u4', {})
   check(r10 == 'rejected_terminal',
      '10: start efter complete avvisas (en varld per process)')

   -- Sticky failure: fault at a yield is terminal; original error is
   -- preserved; reroll/start rejected; stale fault is a no-op.
   local f = V386._mk_machine()
   f:request_start('w1', {})
   check(f:yield_check(1) == true, '11: yield fore fault ok')
   local sentinel = 'tilekast-original'
   check(f:fault(1, sentinel) == true and f.state == 'failed',
      '12: fault -> sticky failed')
   check(f.fail_error == sentinel,
      '13: ursprungsfelet bevarat for exakt rethrow')
   local rf, ef = f:request_start('w2', {})
   check(rf == 'rejected_terminal' and ef == sentinel,
      '14: ny start efter fault avvisas med ursprungsfelet')
   local rr = f:request_start('w1', {})
   check(rr == 'rejected_terminal', '15: aven reroll av samma owner avvisas')
   check(f:yield_check(1) == false, '16: post-fault-yield avbryts (inga writes)')
   check(f:fault(1, 'senare') == false and f.fail_error == sentinel,
      '17: foraldrad fault ar no-op och skriver inte over felet')
   check(f:begin_finalize(1) == false and f:finalize('w1') == false,
      '18: ingen finalize efter fault')

   -- Wrong-uuid finalize refused from a live generation.
   local g = V386._mk_machine()
   g:request_start('x1', {})
   g:begin_finalize(1)
   check(g:finalize('fel-uuid') == false, '19: fel uuid vagras')
   check(g.c.finalize_refused >= 1, '20: vagran bokford')

   log:always('V386CELL %s schema=2 arms=20 (reject-only + sticky failed; ingen ko)%s',
      #fails == 0 and 'PASS' or 'FAIL',
      #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
end

function V386.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v386_cell', false) == true then
      local ok, err = pcall(_run_cell)
      if not ok then
         log:always('V386CELL FAIL korfel=' .. tostring(err))
      end
   end
end

return V386
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 0d3080cf
