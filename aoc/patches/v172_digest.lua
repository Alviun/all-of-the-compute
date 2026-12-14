--[[
   V-172 passive run digests for the A/A + A/B matrix (G-334/G-335).
   Emits one V172DIGEST FINAL line at benchmark end with order-
   independent FNV-1a digests over:
     - jobs: every player_1 citizen's job uri + level
     - activities: every citizen's active AI activity stack + status key
       (ai_component.lua:109-127 -- the reachable proxy for the
       utility/action choice; the action index itself is C++-owned and
       not inspectable from the mod sandbox)
     - taskgroups: every town task group's worker/task/disabled counts
       (town.lua:232-241,404-405)
     - handle balance: v172_fix's armed - fired - cancels must equal its
       active_pending gauge (net-zero requirement)
   Completion/work digests are carried by BENCH RESULT (work_*/dig_*)
   and are not duplicated here. Read-only; gate v172_digest, default
   off. The A/A pair determines which digests are stable enough to bind
   the A/B parity verdict.
]]

local V172D = {}

local _installed = false

-- Lua 5.1 has no integer/bit ops in the sandbox: use a deterministic
-- 32-bit polynomial hash (h*31+byte mod 2^32) instead of true FNV.
local function _fnv(str)
   local h = 17
   for i = 1, #str do
      h = (h * 31 + str:byte(i)) % 4294967296
   end
   return string.format('%08x', h)
end
V172D._fnv = _fnv

local function _digest_lines(lines)
   table.sort(lines)
   return _fnv(table.concat(lines, '\n'))
end
V172D._digest_lines = _digest_lines

local function _collect()
   local out = { jobs = '-', n_cits = 0, activities = '-',
                 taskgroups = '-', tg_n = 0,
                 handle_netto = nil, pending = nil, err = 0 }

   local ok1 = pcall(function()
      local pop = stonehearth.population:get_population('player_1')
      if pop == nil then
         return
      end
      local job_lines = {}
      local act_lines = {}
      for id, cit in pop:get_citizens():each() do
         if cit and cit:is_valid() then
            out.n_cits = out.n_cits + 1
            local jc = cit:get_component('stonehearth:job')
            if jc then
               job_lines[#job_lines + 1] = tostring(jc:get_job_uri())
                  .. ':' .. tostring(jc:get_current_job_level())
            end
            local aic = cit:get_component('stonehearth:ai')
            if aic then
               local acts = {}
               local oka = pcall(function()
                  for _, a in ipairs(aic:get_active_activities() or {}) do
                     acts[#acts + 1] = tostring(a)
                  end
               end)
               if not oka then
                  out.err = out.err + 1
               end
               table.sort(acts)
               act_lines[#act_lines + 1] = table.concat(acts, ',')
                  .. '|' .. tostring(aic:get_status_text_key())
            end
         end
      end
      out.jobs = _digest_lines(job_lines)
      out.activities = _digest_lines(act_lines)
   end)
   if not ok1 then
      out.err = out.err + 1
   end

   local ok2 = pcall(function()
      local town = stonehearth.town:get_town('player_1')
      local groups = town and town._task_groups
      if type(groups) ~= 'table' then
         return
      end
      local tg_lines = {}
      for uri, g in pairs(groups) do
         local workers = 0
         local tasks = 0
         local disabled = 0
         if type(g._workers) == 'table' then
            for _ in pairs(g._workers) do workers = workers + 1 end
         end
         if type(g._tasks) == 'table' then
            for _ in pairs(g._tasks) do tasks = tasks + 1 end
         end
         if type(g._disabled_workers) == 'table' then
            for _ in pairs(g._disabled_workers) do disabled = disabled + 1 end
         end
         out.tg_n = out.tg_n + 1
         tg_lines[#tg_lines + 1] = tostring(uri) .. ':w=' .. workers
            .. ':t=' .. tasks .. ':d=' .. disabled
      end
      out.taskgroups = _digest_lines(tg_lines)
   end)
   if not ok2 then
      out.err = out.err + 1
   end

   -- V301-EXEMPT: failure is observable as handle_netto=nil in FINAL.
   pcall(function()
      local V172 = require 'patches.v172_fix'
      local c = V172.counters
      if type(c) == 'table' and type(c.v172_armed) == 'number' then
         local netto = c.v172_armed - c.v172_fired
            - c.v172_stop_armed_cancels - c.v172_destroy_armed_cancels
            - c.v172_restart_cancels
         out.handle_netto = netto
         out.pending = c.v172_active_pending
      end
   end)

   return out
end

-- FINDINGS section 54 control: the digest must provably CHANGE when one
-- element changes (a hash that cannot alarm is decoration) and must be
-- order-independent (same set in another order = same digest).
local function _run_control(log)
   local a = _digest_lines({ 'x:1', 'y:2', 'z:3' })
   local b = _digest_lines({ 'z:3', 'x:1', 'y:2' })
   local c = _digest_lines({ 'x:1', 'y:2', 'z:4' })
   local ok = (a == b) and (a ~= c)
   log:always('V172DIGEST CONTROL %s order_independent=%s mutant_differs=%s',
      ok and 'PASS' or 'FAIL', tostring(a == b), tostring(a ~= c))
   return ok
end

local function _start_telemetry(log)
   -- 5 s tick; a single FINAL when the benchmark completes.
   local done = false
   local interval = nil
   interval = radiant.set_realtime_interval('v172 digest', 5000, function()
      if done then
         return
      end
      local sp = rawget(_G, 'aoc')
      if not (sp and sp.benchmark_done == true) then
         return
      end
      done = true
      local d = _collect()
      log:always('V172DIGEST FINAL jobs=%s n_cits=%d activities=%s taskgroups=%s tg_n=%d handle_netto=%s pending=%s err=%d',
         d.jobs, d.n_cits, d.activities, d.taskgroups, d.tg_n,
         tostring(d.handle_netto), tostring(d.pending), d.err)
      if interval then
         interval:destroy()
         interval = nil
      end
   end)
end

function V172D.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v172d'))

   if radiant.util.get_config('v172_digest', false) ~= true then
      log:always('PATCH v172_digest SKIPPED (gate off)')
      return
   end
   local okc = pcall(_run_control, log)
   if not okc then
      log:always('V172DIGEST CONTROL FAIL err=pcall')
   end
   log:always('PATCH v172_digest INSTALLED (passive end-of-run digests)')
   _start_telemetry(log)
end

return V172D
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 495cc415
