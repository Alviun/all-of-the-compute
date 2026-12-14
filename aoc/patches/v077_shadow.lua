--[[
   Server-side shadow for a transient, player-bound crafter summary on each
   JobInfoController. It publishes only the three fields consumed by Team
   Workshop and leaves stock remoting authoritative.

   Saved-variable traces observe each member's current job controller because
   the producer methods are copied into every job class. post_activate also
   enumerates restored members. Every generation includes player and job
   identity. The destroy wrapper releases all traces, member state and the
   owned datastore because stock clear does not call remove_member.

   Relevant sources: job_info_controller.lua:314,330 and
   show_team_workshop.js:1027-1042. Gate v077_shadow, default off.
]]

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v077'))

local V077 = {}

local _installed = false
local _c = {
   member_traces = 0, member_untraces = 0, updates = 0,
   store_sets = 0, no_controller = 0, err = 0, gen = 0, teardowns = 0,
}

-- Returns entry, shape_ok. shape_ok is false when the controller,
-- the level scalar or either map lacks first-party shape; the payload
-- is then published with complete=false so the client never takes over
-- on a partial view. Live _sv tables are never exposed.
local function _summary_entry(jc)
   local sv = jc and jc._sv
   local shape_ok = type(sv) == 'table'
      and sv.last_gained_lv ~= nil
      and type(sv.disabled_crafting_categories) == 'table'
      and type(sv.category_profiencies) == 'table'
   sv = sv or {}
   local disabled = {}
   if type(sv.disabled_crafting_categories) == 'table' then
      for k, v in pairs(sv.disabled_crafting_categories) do
         disabled[k] = v
      end
   end
   local prof = {}
   if type(sv.category_profiencies) == 'table' then
      for k, v in pairs(sv.category_profiencies) do
         prof[k] = v
      end
   end
   return {
      last_gained_lv = sv.last_gained_lv,
      disabled_crafting_categories = disabled,
      category_profiencies = prof,
   }, shape_ok
end

local function _push(ji)
   local store = ji._sperf_v077_store
   if not store then
      return
   end
   -- Per-JobInfo monotonic generation: a shared counter could let a
   -- payload from another controller satisfy a strictly-increasing
   -- client check.
   ji._sperf_v077_gen = (ji._sperf_v077_gen or 0) + 1
   _c.gen = _c.gen + 1
   local complete = true
   local members = {}
   for id, ctx in pairs(ji._sperf_v077_members or {}) do
      local entry, shape_ok = _summary_entry(ctx.jc)
      if not shape_ok then
         complete = false
      end
      members[tostring(id)] = entry
   end
   -- Include binding identity in every generation so a digest cannot be
   -- attributed to the wrong player or job.
   local sv = ji._sv or {}
   store:set_data({
      schema = 1,
      gen = ji._sperf_v077_gen,
      complete = complete,
      player_id = sv.player_id,
      job_alias = sv.alias,
      members = members,
   })
   _c.store_sets = _c.store_sets + 1
end

local function _track(ji, entity)
   local ok = pcall(function()
      local entity_id = entity:get_id()
      local jcomp = entity:get_component('stonehearth:job')
      local jc = jcomp and jcomp:get_curr_job_controller()
      if not jc or not jc.__saved_variables then
         _c.no_controller = _c.no_controller + 1
         return
      end
      ji._sperf_v077_members = ji._sperf_v077_members or {}
      if not ji._sperf_v077_store then
         ji._sperf_v077_store = radiant.create_datastore()
      end
      local existing = ji._sperf_v077_members[entity_id]
      if existing and existing.trace then
         existing.trace:destroy()
      end
      local ctx = { jc = jc }
      ctx.trace = jc.__saved_variables:trace('sperf v077 shadow')
         :on_changed(function()
            _c.updates = _c.updates + 1
            _push(ji)
         end)
      ji._sperf_v077_members[entity_id] = ctx
      _c.member_traces = _c.member_traces + 1
      _push(ji)
   end)
   if not ok then
      _c.err = _c.err + 1
   end
end

local function _untrack(ji, entity_id)
   pcall(function()
      local members = ji._sperf_v077_members
      local ctx = members and members[entity_id]
      if ctx then
         if ctx.trace then
            ctx.trace:destroy()
         end
         members[entity_id] = nil
         _c.member_untraces = _c.member_untraces + 1
         _push(ji)
      end
   end)
end

function V077.get_store(player_id, alias)
   local ok, store = pcall(function()
      local jobs = stonehearth.job:get_jobs_controller(player_id)
      local ji = jobs and jobs:get_job(alias)
      return ji and ji._sperf_v077_store or nil
   end)
   return ok and store or nil
end

function V077.get_crafter_aliases(player_id)
   local out = {}
   pcall(function()
      local jobs = stonehearth.job:get_jobs_controller(player_id)
      if jobs and jobs._sv and jobs._sv.jobs then
         for alias, ji in pairs(jobs._sv.jobs) do
            if ji.has_members and ji:has_members() and ji:get_order_list() then
               out[#out + 1] = alias
            end
         end
      end
   end)
   table.sort(out)
   return out
end

local function _shadow()
   local JIC = require 'stonehearth.services.server.job.job_info_controller'
   assert(type(JIC) == 'table', 'JobInfoController missing')
   assert(rawget(JIC, '_sperf_v077') == nil, 'already installed')
   for name, want in pairs({ add_member = 314, remove_member = 330 }) do
      local di = debug.getinfo(JIC[name], 'S')
      assert(di.short_src:find('job_info_controller', 1, true)
         and di.linedefined == want,
         name .. ' moved: ' .. tostring(di.short_src) .. '@' .. tostring(di.linedefined))
   end
   -- post_activate is ACE-owned (ace_job_info_controller.lua:18: verifies
   -- order recipes, then calls the stock body via _ace_old_post_activate).
   -- Our wrapper wraps ACE's -- the member enumeration runs after both.
   local dp = debug.getinfo(JIC.post_activate, 'S')
   assert((dp.short_src:find('ace_job_info_controller', 1, true) and dp.linedefined == 18)
      or (dp.short_src:find('job_info_controller', 1, true) and dp.linedefined == 128),
      'post_activate moved: ' .. tostring(dp.short_src) .. '@' .. tostring(dp.linedefined))
   -- destroy: vanilla-owned (job_info_controller.lua:136, ACE has no
   -- destroy patch); use the alternate name because unclasslib may own the slot.
   local dname = '__user_destroy'
   if type(rawget(JIC, dname)) ~= 'function' then
      dname = 'destroy'
   end
   local dd = debug.getinfo(JIC[dname], 'S')
   -- AOC's own v066_oracle (default on) may already own the destroy slot: its
   -- wrapper releases the oracle stores and delegates to the previous destroy
   -- exactly once (v066_oracle.lua:324-341), so wrapping it keeps the stock
   -- body in the chain. Any other owner or drift still skips.
   local stock_destroy = dd.short_src:find('job_info_controller', 1, true) and dd.linedefined == 136
   local oracle_destroy = dd.short_src:find('v066_oracle', 1, true) and rawget(JIC, '_sperf_v066o') ~= nil
   assert(stock_destroy or oracle_destroy,
      'destroy moved: ' .. tostring(dd.short_src) .. '@' .. tostring(dd.linedefined))
   JIC._sperf_v077 = true

   local old_add = JIC.add_member
   JIC.add_member = function(self, entity, ...)
      local rets = { old_add(self, entity, ...) }
      _track(self, entity)
      return unpack(rets)
   end

   local old_remove = JIC.remove_member
   JIC.remove_member = function(self, entity_id, ...)
      local rets = { old_remove(self, entity_id, ...) }
      _untrack(self, entity_id)
      return unpack(rets)
   end

   -- Controllers restored from a save already have members and do not receive
   -- corresponding add_member calls.
   -- Enumerate _sv.members at post_activate and idempotently track each
   -- member's current controller before the first full generation.
   local old_post = JIC.post_activate
   JIC.post_activate = function(self, ...)
      local rets = { old_post(self, ...) }
      pcall(function()
         if self._sv and self._sv.members then
            for _, entity in pairs(self._sv.members) do
               if entity and entity.is_valid and entity:is_valid() then
                  local id = entity:get_id()
                  local already = self._sperf_v077_members
                     and self._sperf_v077_members[id]
                  if not already then
                     _track(self, entity)
                  end
               end
            end
         end
      end)
      return unpack(rets)
   end

   -- Teardown is idempotent: destroy every owned member trace, clear the
   -- context map and destroy the owned datastore before the
   -- stock body runs (it only clears job state, never our resources).
   local old_destroy = JIC[dname]
   JIC[dname] = function(self, ...)
      pcall(function()
         local members = self._sperf_v077_members
         if members then
            for id, mctx in pairs(members) do
               if mctx.trace then
                  pcall(function() mctx.trace:destroy() end)
               end
               members[id] = nil
            end
            self._sperf_v077_members = nil
            _c.teardowns = _c.teardowns + 1
         end
         if self._sperf_v077_store then
            pcall(function() self._sperf_v077_store:destroy() end)
            self._sperf_v077_store = nil
         end
      end)
      return old_destroy(self, ...)
   end
end

function V077.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   -- Separate flags: the fix installs the producer WITHOUT any hidden
   -- measurement views; shadow keeps its old harness semantics.
   local shadow_on = radiant.util.get_config('v077_shadow', false) == true
   local fix_on = radiant.util.get_config('v077_fix', false) == true
   if not shadow_on and not fix_on then
      log:always('PATCH v077_shadow SKIPPED (gate off)')
      return
   end

   local ok, err = pcall(_shadow)
   log:always('PATCH v077_shadow %s (mode=%s)%s',
      ok and 'INSTALLED (crafter_ui_summary producer)' or 'SKIPPED',
      fix_on and (shadow_on and 'fix+shadow' or 'fix') or 'shadow',
      ok and '' or (' err=' .. tostring(err)))
   if not ok then
      return
   end

   -- Fix mode carries no five-second reporter: counters arm only
   if not require('lib.telemetry_gate').enabled() then
      return
   end

   local ticks = 0
   local done = false
   local interval = nil
   interval = radiant.set_realtime_interval('sperf v077 summary', 5000, function()
      if done then
         return
      end
      ticks = ticks + 1
      local sp = rawget(_G, 'aoc')
      local finished = sp and sp.benchmark_done == true
      if finished or ticks == 1 or ticks % 12 == 0 then
         log:always('V077SHADOW %s traces=%d untraces=%d updates=%d store_sets=%d teardowns=%d no_ctrl=%d err=%d',
            finished and 'FINAL' or 'SUMMARY',
            _c.member_traces, _c.member_untraces, _c.updates,
            _c.store_sets, _c.teardowns, _c.no_controller, _c.err)
      end
      if finished then
         done = true
         if interval then
            interval:destroy()
            interval = nil
         end
      end
   end)
end

return V077
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 980ff4f1
