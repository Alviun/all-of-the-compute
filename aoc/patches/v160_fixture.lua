
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v160cell'))

local V160Fixture = {}

local _installed = false

local function _run_on(k)
   local tasks_svc = stonehearth.tasks

   local tg = tasks_svc:instantiate_task_group('aoc:task_groups:v128_cell')
   k.lazy_group = (rawget(tg, '_model') == nil) and 1 or 0
   local t1 = tg:create_task('stonehearth:goto_location', { location = 'x', reason = 'v160 t1' })
   k.lazy_task = (rawget(t1, '_model') == nil) and 1 or 0

   t1:set_source('src_a')
   t1:set_source(nil)
   t1:set_source('src_b')
   k.source_prehydr = (rawget(t1, '_model') == nil
      and t1._sperf_source_set == true and t1._sperf_source == 'src_b') and 1 or 0

   local m1 = t1:get_model()
   local m1b = t1:get_model()
   local d1 = m1:get_data()
   k.task_first = (m1 ~= nil and m1 == m1b
      and rawget(tg, '_model') == nil
      and d1.name == t1:get_name() and d1.source == 'src_b') and 1 or 0

   local gm = tg:get_model()
   local gd = gm:get_data()
   k.group_hydr = (gm ~= nil and gd.tasks ~= nil
      and gd.tasks[t1:get_id()] == m1) and 1 or 0

   local t2 = tg:create_task('stonehearth:goto_location', { location = 'y', reason = 'v160 t2' })
   local gd2 = gm:get_data()
   k.create_after = (rawget(t2, '_model') ~= nil
      and gd2.tasks[t2:get_id()] == t2:get_model()) and 1 or 0

   local id2 = t2:get_id()
   t2:destroy()
   local gd3 = gm:get_data()
   k.destroy_after = (gd3.tasks[id2] == nil) and 1 or 0

   local tg2 = tasks_svc:instantiate_task_group('aoc:task_groups:v128_cell')
   local t3 = tg2:create_task('stonehearth:goto_location', { location = 'z', reason = 'v160 t3' })
   t3:set_source('never_seen')
   local pre_ok = (rawget(tg2, '_model') == nil and rawget(t3, '_model') == nil)
   t3:destroy()
   tg2:destroy()
   k.pre_hydr_destroy = (pre_ok and rawget(tg2, '_model') == nil) and 1 or 0

   -- LEG 8: start a permanent task in the placement replica.
   local ok8, tg3 = pcall(function()
      return tasks_svc:instantiate_task_group('stonehearth:task_groups:placement')
   end)
   if ok8 and tg3 then
      local n, started, lazy_all = 0, 0, true
      for task, _ in pairs(tg3._tasks) do
         n = n + 1
         if task:is_started() then started = started + 1 end
         if rawget(task, '_model') ~= nil then lazy_all = false end
      end
      k.perm_group = (n >= 2 and started == n and lazy_all
         and rawget(tg3, '_model') == nil) and 1 or 0
      pcall(function() tg3:destroy() end)
   else
      k.perm_group = 0
      k.err = k.err + 1
      log:always('V160CELL permanentben: %s', tostring(tg3))
   end

   tg:destroy()
end

local function _run_off(k)
   local tasks_svc = stonehearth.tasks
   local tg = tasks_svc:instantiate_task_group('aoc:task_groups:v128_cell')
   local t1 = tg:create_task('stonehearth:goto_location', { location = 'x', reason = 'v160 off' })
   k.stock_models = (rawget(tg, '_model') ~= nil and rawget(t1, '_model') ~= nil
      and t1:get_model() == rawget(t1, '_model')) and 1 or 0
   t1:destroy()
   tg:destroy()
end

function V160Fixture.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v160_fixture', false) ~= true then
      log:always('PATCH v160_fixture SKIPPED (default off)')
      return
   end
   local nonce = tostring(radiant.util.get_config('v160_nonce', 'none'))
   radiant.set_realtime_timer('v160 cell start', 25000, function()
      local lazy_on = radiant.util.get_config('v160_lazy', true) == true
      local k = {
         mode = lazy_on and 'on' or 'off',
         lazy_group = -1, lazy_task = -1, source_prehydr = -1, task_first = -1,
         group_hydr = -1, create_after = -1, destroy_after = -1,
         pre_hydr_destroy = -1, perm_group = -1, stock_models = -1, err = 0,
      }
      local ok, err = pcall(function()
         if lazy_on then
            _run_on(k)
         else
            _run_off(k)
         end
      end)
      if not ok then
         k.err = k.err + 1
         log:always('V160CELL korfel: %s', tostring(err))
      end
      log:always('V160CELL RESULT nonce=%s schema=1 mode=%s lazy_group=%d lazy_task=%d source_prehydr=%d task_first=%d group_hydr=%d create_after=%d destroy_after=%d pre_hydr_destroy=%d perm_group=%d stock_models=%d err=%d',
         nonce, k.mode, k.lazy_group, k.lazy_task, k.source_prehydr,
         k.task_first, k.group_hydr, k.create_after, k.destroy_after,
         k.pre_hydr_destroy, k.perm_group, k.stock_models, k.err)
   end)
end

return V160Fixture
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 2e8541b9
