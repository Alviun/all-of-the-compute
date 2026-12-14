--[[
   V-025 fault matrix v2 (release contract): every registration class is
   faulted INDIVIDUALLY through a selective listen stub that throws only
   for one event name at a time, so each helper's transactional behavior
   is proven separately:

   craft_fail    -- craft listener throws: no handles added, citizen not
                    marked subscribed.
   harvest_fail  -- harvest listener throws: the already created craft
                    handle is ROLLED BACK (listener count unchanged).
   pop_fail      -- missing population: install broken, never healthy.
   building_fail -- building_complete listener throws: no entry
                    published before its listener exists.
   roster_fail   -- after a healthy install, a forced roster pass with a
                    failing subscribe drops BOTH healthy and installed.
   retry_healthy -- a plain retry fills only the gap; duplicate_handles
                    proves idempotence (no growth on re-install).
   baselines_preserved -- mining/building baselines survive the partial
                    failures untouched.
   teardown_empty + reinstall_healthy -- uninstall clears every owned
                    handle/counter/state and a fresh install is healthy.

   Verification boots only (gate v025_fixture): the cell legitimately
   cycles the live singleton and must never run in a measurement pair.
]]

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v025cell'))

local V025Fixture = {}

local _installed = false

local function _run(k, done_cb)
   local WC = require 'lib.work_counters'

   local player_id = nil
   local the_pop = nil
   local pops = stonehearth.population:get_non_npc_populations()
   for pid, pop in pairs(pops) do
      local c = pop:get_citizens()
      if c and c:get_size() > 0 then
         player_id = pid
         the_pop = pop
         break
      end
   end
   assert(player_id, 'ingen befolkad spelare')

   local real_listen = radiant.events.listen
   local fail_event = nil
   local function stub_on(event_name)
      fail_event = event_name
      radiant.events.listen = function(obj, event, ...)
         if event == fail_event then
            error('v025 injected failure for ' .. tostring(event))
         end
         return real_listen(obj, event, ...)
      end
   end
   local function stub_off()
      radiant.events.listen = real_listen
      fail_event = nil
   end

   local function guarded(fn)
      local ok, err = pcall(fn)
      stub_off()
      if not ok then
         k.err = k.err + 1
         log:always('V025CELL delfel: %s', tostring(err))
      end
   end

   WC.uninstall()

   -- pop_fail
   guarded(function()
      WC.install('sperf_no_such_player')
      k.pop_fail = (not WC.is_healthy()) and 1 or 0
   end)

   -- craft_fail: no handles, no subscription mark.
   guarded(function()
      local s0 = WC.debug_state()
      stub_on('stonehearth:crafter:craft_item')
      WC.install(player_id)
      stub_off()
      local s1 = WC.debug_state()
      k.craft_fail = ((not WC.is_healthy())
         and s1.subscribed == s0.subscribed) and 1 or 0
   end)

   WC.uninstall()

   -- harvest_fail: first craft handle rolled back -> zero net handles.
   guarded(function()
      local s0 = WC.debug_state()
      stub_on('stonehearth:harvest_one_crop')
      WC.install(player_id)
      stub_off()
      local s1 = WC.debug_state()
      -- Expected handles after the faulted install: exactly one pop
      -- listener plus one per successfully registered building; the
      -- rolled-back craft handles must contribute ZERO (and no citizen
      -- may be marked subscribed).
      local expected = s0.listeners + 1 + (s1.buildings - s0.buildings)
      k.harvest_fail = ((not WC.is_healthy())
         and s1.listeners == expected
         and s1.subscribed == s0.subscribed) and 1 or 0
   end)

   WC.uninstall()

   -- building_fail: no entry published before its listener exists.
   guarded(function()
      local s0 = WC.debug_state()
      stub_on('stonehearth:build2:building_complete')
      WC.install(player_id)
      stub_off()
      local s1 = WC.debug_state()
      k.building_fail = ((not WC.is_healthy())
         and s1.buildings == s0.buildings) and 1 or 0
   end)

   -- retry with everything restored: fills only the gap.
   guarded(function()
      WC.install(player_id)
      k.retry_healthy = WC.is_healthy() and 1 or 0
      local s1 = WC.debug_state()
      WC.install(player_id)   -- idempotent re-install
      local s2 = WC.debug_state()
      k.duplicate_handles = (s2.listeners - s1.listeners)
      k.baselines_preserved = (s2.mining == s1.mining
         and s2.buildings == s1.buildings) and 1 or 0
   end)

   -- roster_fail: forced roster pass under injected subscribe failure
   -- must drop BOTH flags. Async event -> judged one loop later.
   local ok_r = pcall(function()
      local citizens = the_pop:get_citizens()
      local victim = nil
      for _, cz in citizens:each() do
         victim = cz
         break
      end
      assert(victim, 'ingen medborgare')
      WC.test_forget_subscription(victim:get_id())
      stub_on('stonehearth:crafter:craft_item')
      radiant.events.trigger_async(the_pop, 'stonehearth:population:citizen_count_changed')
   end)
   if not ok_r then
      stub_off()
      k.err = k.err + 1
   end

   radiant.on_game_loop_once('v025 roster judge', function()
      radiant.on_game_loop_once('v025 roster judge 2', function()
         local ok2, err2 = pcall(function()
            stub_off()
            local st = WC.debug_state()
            k.roster_fail = ((not st.healthy) and (not st.installed)) and 1 or 0

            -- teardown + reinstall
            WC.uninstall()
            local g2 = WC.get()
            local s3 = WC.debug_state()
            k.teardown_empty = (s3.listeners == 0 and s3.subscribed == 0
               and g2.crafts == 0 and g2.harvests == 0
               and g2.buildings_completed == 0
               and not s3.healthy and not s3.installed) and 1 or 0
            WC.install(player_id)
            k.reinstall_healthy = WC.is_healthy() and 1 or 0
         end)
         if not ok2 then
            k.err = k.err + 1
            log:always('V025CELL rosterfel: %s', tostring(err2))
         end
         done_cb()
      end)
   end)
end

function V025Fixture.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v025_fixture', false) ~= true then
      log:always('PATCH v025_fixture SKIPPED (default off)')
      return
   end
   local nonce = tostring(radiant.util.get_config('v025_nonce', 'none'))
   log:always('PATCH v025_fixture ARMED nonce=%s', nonce)

   radiant.set_realtime_timer('v025 cell start', 30000, function()
      local k = {
         nonce = nonce,
         craft_fail = -1, harvest_fail = -1, pop_fail = -1,
         building_fail = -1, roster_fail = -1,
         retry_healthy = -1, duplicate_handles = -1,
         baselines_preserved = -1, teardown_empty = -1,
         reinstall_healthy = -1, err = 0,
      }
      local emit = function()
         log:always('V025CELL RESULT nonce=%s schema=2 craft_fail=%d harvest_fail=%d pop_fail=%d building_fail=%d roster_fail=%d retry_healthy=%d duplicate_handles=%d baselines_preserved=%d teardown_empty=%d reinstall_healthy=%d err=%d',
            k.nonce, k.craft_fail, k.harvest_fail, k.pop_fail,
            k.building_fail, k.roster_fail, k.retry_healthy,
            k.duplicate_handles, k.baselines_preserved,
            k.teardown_empty, k.reinstall_healthy, k.err)
      end
      local ok, err = pcall(_run, k, emit)
      if not ok then
         k.err = k.err + 1
         log:always('V025CELL korfel: %s', tostring(err))
         emit()
      end
   end)
end

return V025Fixture
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 867c089e
