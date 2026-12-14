
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v060cell'))

local V060Fixture = {}

local _installed = false

local function mk_ai()
   return {
      adds = 0, removes = 0,
      add_custom_action = function(self, ctor) self.adds = self.adds + 1 end,
      remove_custom_action = function(self, ctor) self.removes = self.removes + 1 end,
   }
end
local function mk_worker(id)
   local ai = mk_ai()
   return {
      _id = id, _valid = true, _ai = ai, ai = ai,
      get_id = function(self) return self._id end,
      is_valid = function(self) return self._valid end,
      get_component = function(self, n) return self._ai end,
      add_component = function(self, n) return self._ai end,
   }
end
local function mk_task(n)
   return {
      _id = n,
      get_name = function() return 'sperf v060 task ' .. n end,
      get_utility = function() return 0.5 end,
   }
end
local function mk_group(workers)
   return {
      _workers = workers,
      get_dispatcher_activity = function() return 'sperf:v060cell' end,
      get_workers = function(self) return self._workers end,
   }
end

local function _run(k, done_cb)
   local TF = radiant.mods.require('stonehearth.services.server.tasks.task_feeder')

   local wA = mk_worker(9001)
   local tA = mk_task(1)
   local fA = TF(mk_group({ [9001] = wA }), tA)
   TF._unfeed(fA, wA)
   k.never_fed = (wA.ai.removes == 0
      and next(fA._workers_pending_unfeed) == nil) and 1 or 0

   local wB = mk_worker(9002)
   local tB = mk_task(2)
   local fB = TF(mk_group({ [9002] = wB }), tB)
   radiant.events.trigger(tB, 'started')
   local fedB = (wB.ai.adds == 1)

   local wC = mk_worker(9003)
   local tC = mk_task(3)
   local fC = TF(mk_group({ [9003] = wC }), tC)
   radiant.events.trigger(tC, 'started')
   TF._unfeed(fC, wC)
   TF._unfeed(fC, wC)

   local wD = mk_worker(9004)
   local tD = mk_task(4)
   local fD = TF(mk_group({ [9004] = wD }), tD)
   radiant.events.trigger(tD, 'started')
   TF._unfeed(fD, wD)
   TF._feed(fD, wD)

   local wE1 = mk_worker(9005)
   local wE2 = mk_worker(9006)
   local tE = mk_task(5)
   local gE = mk_group({ [9005] = wE1 })
   local fE = TF(gE, tE)
   radiant.events.trigger(tE, 'started')    -- Feeds wE1.
   gE._workers[9006] = wE2
   fE:stop_feeding_and_self_destruct()

   local wF = mk_worker(9007)
   wF._valid = false
   TF._unfeed(fB, wF)

   TF._unfeed(fB, wB)

   radiant.on_game_loop_once('v060 flush 1', function()
      radiant.on_game_loop_once('v060 flush 2', function()
         local ok, err = pcall(function()
            k.fed_parity = (fedB and wB.ai.removes == 1
               and next(fB._workers_pending_unfeed) == nil) and 1 or 0
            k.double_unfeed = (wC.ai.adds == 1 and wC.ai.removes == 1) and 1 or 0
            k.refeed_before_flush = (wD.ai.adds == 1 and wD.ai.removes == 0
               and fD._sperf_fed and fD._sperf_fed[9004] == true) and 1 or 0
            k.destroy_mixed = (wE1.ai.removes == 1 and wE2.ai.removes == 0) and 1 or 0
            k.invalid_worker = (wF.ai.removes == 0) and 1 or 0
            fB:destroy(); fC:destroy(); fD:destroy(); fA:destroy()
         end)
         if not ok then
            k.err = k.err + 1
            log:always('V060CELL domfel: %s', tostring(err))
         end
         done_cb()
      end)
   end)
end

function V060Fixture.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v060_fixture', false) ~= true then
      log:always('PATCH v060_fixture SKIPPED (default off)')
      return
   end
   local nonce = tostring(radiant.util.get_config('v060_nonce', 'none'))
   radiant.set_realtime_timer('v060 cell start', 30000, function()
      local k = {
         never_fed = -1, fed_parity = -1, double_unfeed = -1,
         refeed_before_flush = -1, destroy_mixed = -1, invalid_worker = -1,
         err = 0,
      }
      local emit = function()
         log:always('V060CELL RESULT nonce=%s schema=1 never_fed=%d fed_parity=%d double_unfeed=%d refeed_before_flush=%d destroy_mixed=%d invalid_worker=%d err=%d',
            nonce, k.never_fed, k.fed_parity, k.double_unfeed,
            k.refeed_before_flush, k.destroy_mixed, k.invalid_worker, k.err)
      end
      local ok, err = pcall(_run, k, emit)
      if not ok then
         k.err = k.err + 1
         log:always('V060CELL korfel: %s', tostring(err))
         emit()
      end
   end)
end

return V060Fixture
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file fdc965ef
