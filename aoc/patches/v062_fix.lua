--[[
   Keep PathfinderRenderer lazy while both path-visualization flags are off.
   Lazy instances retain only render_entity and datastore references in a
   weak-key registry; they create no nodes, traces or listeners.

   Enabling hearthling paths runs the original initializer, restores the latest
   current_path and draws within one render turn. Disabling them runs stock
   teardown while keeping the instance registered for a later re-enable. Each
   transition advances an epoch so stale queued work cannot apply. Unknown
   state falls back to stock behavior.

   Stock updates only show_hearthling_paths at runtime, so show_npc_paths still
   requires a restart. This patch supersedes the disabled v062_gate experiment
   and declines installation if that experiment is active.
]]

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v062'))

local V062 = {}

local RF = require 'lib.runtime_fault'
local _installed = false
local _c = {
   lazy_registered = 0, full_inits = 0, npc_bails = 0,
   enables = 0, disables = 0, rehydrates = 0,
   transition_err = 0, epoch = 0,
}

-- Weak keys: renderer instances die with their render entities and must
-- never be pinned by the registry.
local _registry = setmetatable({}, { __mode = 'k' })

local function _flags_on()
   local hearthling = radiant.util.get_global_config('mods.stonehearth.show_hearthling_paths', false)
   local npc = radiant.util.get_global_config('mods.stonehearth.show_npc_paths', false)
   return hearthling or npc
end

local function _fix()
   -- Same class object the settings apply path patches state on
   -- (settings_call_handler.lua:2,5 calls on_config_changed here).
   local PR = require 'stonehearth.renderers.pathfinder.pathfinder_renderer'
   assert(type(PR) == 'table', 'PathfinderRenderer missing')
   assert(rawget(PR, '_sperf_v062') == nil, 'already installed')
   -- unclasslib renames destroy to __user_destroy and owns the
   -- 'destroy' slot -- guard and wrap the USER body, never 'destroy'.
   local dname = '__user_destroy'
   if type(rawget(PR, '__user_destroy')) ~= 'function' then
      dname = 'destroy'
   end
   for name, want in pairs({ initialize = 18, [dname] = 56,
                             on_config_changed = 14, _update_shape = 96 }) do
      local fn = PR[name]
      assert(type(fn) == 'function', name .. ' missing')
      local di = debug.getinfo(fn, 'S')
      assert(di.short_src:find('pathfinder_renderer', 1, true)
         and di.linedefined == want,
         name .. ' moved/wrapped: ' .. tostring(di.short_src)
            .. '@' .. tostring(di.linedefined) .. ' (v062_gate active?)')
   end
   PR._sperf_v062 = true

   local old_initialize = PR.initialize
   local old_destroy = PR[dname]
   local old_occ = PR.on_config_changed

   PR.initialize = function(self, render_entity, datastore, ...)
      local lazy_ok = false
      local lazy_err = nil
      if not _flags_on() then
         lazy_ok, lazy_err = pcall(function()
            -- Replicate only the classification exit at :23-32. Entities
            -- without can_visualize_paths are ignored when NPC paths are
            -- off, exactly as stock.
            local entity = render_entity:get_entity()
            local renderer = radiant.entities.get_entity_data(entity, 'stonehearth:renderer')
            if not renderer or not renderer.can_visualize_paths then
               _c.npc_bails = _c.npc_bails + 1
               return
            end
            _registry[self] = {
               render_entity = render_entity,
               datastore = datastore,
               live = false,
            }
            _c.lazy_registered = _c.lazy_registered + 1
         end)
         if lazy_ok then
            return
         end
         -- Classification failed: fall open to the original body.
         RF.once('v062.lazy_classify', lazy_err)
      end
      _c.full_inits = _c.full_inits + 1
      local rets = { old_initialize(self, render_entity, datastore, ...) }
      local okReg, regErr = pcall(function()
         _registry[self] = {
            render_entity = render_entity,
            datastore = datastore,
            live = true,
         }
      end)
      if not okReg then
         RF.once('v062.registry', regErr)
      end
      return unpack(rets)
   end

   -- Drop the registry entry while preserving unclasslib's lifecycle wrapper.
   PR[dname] = function(self, ...)
      _registry[self] = nil
      return old_destroy(self, ...)
   end

   PR.on_config_changed = function(...)
      local rets = { old_occ(...) }
      local ok, terr = pcall(function()
         local on = _flags_on() and true or false
         _c.epoch = _c.epoch + 1
         for inst, ctx in pairs(_registry) do
            if on and not ctx.live then
               -- Enable transition: original initialize creates every
               -- resource, then rehydrate the newest path so the draw
               -- lands within one render turn (the path trace has no
               -- push_object_state in stock).
               old_initialize(inst, ctx.render_entity, ctx.datastore)
               ctx.live = true
               _c.enables = _c.enables + 1
               local ok_r, rerr = pcall(function()
                  inst._current_path = ctx.datastore:get_data().current_path
                  inst:_update_shape()
               end)
               if ok_r then
                  _c.rehydrates = _c.rehydrates + 1
               else
                  RF.once('v062.rehydrate', rerr)
               end
            elseif not on and ctx.live then
               -- Disable transition: the original teardown strips every
               -- resource and nils the fields; the instance stays lazily
               -- registered for a later enable.
               old_destroy(inst)
               ctx.live = false
               _c.disables = _c.disables + 1
            end
         end
      end)
      if not ok then
         _c.transition_err = _c.transition_err + 1
         RF.once('v062.transition', terr)
      end
      return unpack(rets)
   end
end

-- Read-only exports for the V-171 regression fixture (v171_fixture.lua):
V062.counters = _c
function V062.registry_census()
   local live, lazy = 0, 0
   for _, ctx in pairs(_registry) do
      if ctx.live then
         live = live + 1
      else
         lazy = lazy + 1
      end
   end
   return live, lazy
end

function V062.install(ctx)
   if _installed or ctx ~= 'client' then
      return
   end
   _installed = true
   local enabled = radiant.util.get_config('v062_fix', true)
   if enabled ~= true then
      log:always('PATCH v062_fix SKIPPED (kill switch)')
      return
   end

   local ok, err = pcall(_fix)
   log:always('PATCH v062_fix %s%s',
      ok and 'INSTALLED (lazy pathfinder debug pipe; weak registry + config transitions)' or 'SKIPPED',
      ok and '' or (' err=' .. tostring(err)))
   if not ok then
      return
   end

   local ticks = 0
   local done = false
   local interval = nil
   interval = require('lib.telemetry_gate').enabled() and radiant.set_realtime_interval('sperf v062 summary', 5000, function()
      if done then
         return
      end
      ticks = ticks + 1
      local sp = rawget(_G, 'aoc')
      local finished = sp and sp.benchmark_done == true
      if finished or ticks % 12 == 0 then
         log:always('V062FIX %s lazy=%d full=%d npc_bails=%d enables=%d disables=%d rehydrates=%d terr=%d hpaths=%s npaths=%s',
            finished and 'FINAL' or 'SUMMARY',
            _c.lazy_registered, _c.full_inits, _c.npc_bails,
            _c.enables, _c.disables, _c.rehydrates, _c.transition_err,
            tostring(radiant.util.get_global_config('mods.stonehearth.show_hearthling_paths', false)),
            tostring(radiant.util.get_global_config('mods.stonehearth.show_npc_paths', false)))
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

return V062
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 6bf59924
