
local V076 = {}

local RF = require 'lib.runtime_fault'
local RH = require 'lib.retired_handles'
local _installed = false
local HARVEST_ACTION = 'stonehearth:harvest_resource'
-- V-770 (v770_fix): detach each handle before its destroy and keep a handle whose destroy threw in lib.retired_handles.
V076.v770 = false

local function _assert_ace()
   assert(rawget(_G, 'stonehearth_ace'), 'ACE not present')
   local info = radiant.resources.load_json('/stonehearth_ace/version.json')
   assert(info and require('lib.ace_version').known(info.version, 'v076_pasture'), require('lib.ace_version').why('v076_pasture'))
end

-- ==== Pasture: transient cancellation-listener table ======================
local function _ensure(self, id)
   local t = self._sperf_v076_cancel
   if not t then
      t = {}
      self._sperf_v076_cancel = t
   end
   if t[id] then
      return   -- Do not install the listener twice.
   end
   local data = self._sv.tracked_critters and self._sv.tracked_critters[id]
   if not (data and data.entity and data.entity:is_valid()) then
      return
   end
   if data.canceled_slaughter_listener ~= nil then
      if V076.v770 then
         local h = data.canceled_slaughter_listener
         data.canceled_slaughter_listener = nil
         RH.release(h, 'v076.legacy')
      else
         pcall(function() data.canceled_slaughter_listener:destroy() end)
         data.canceled_slaughter_listener = nil
      end
   end
   t[id] = radiant.events.listen(data.entity, 'stonehearth:resource_node:canceled_harvest', function()
      self._sv._queued_slaughters[id] = nil
   end)
end
V076._ensure = _ensure

local function _remove(self, id)
   local t = self._sperf_v076_cancel
   if t and t[id] then
      if V076.v770 then
         local h = t[id]
         t[id] = nil
         RH.release(h, 'v076.cancel')
      else
         pcall(function() t[id]:destroy() end)
         t[id] = nil
      end
   end
end
V076._remove = _remove

local function _remove_all(self)
   local t = self._sperf_v076_cancel
   if t then
      if V076.v770 then
         -- Detach the whole table first: a re-entrant _ensure during a destroy starts a new table that stays.
         self._sperf_v076_cancel = nil
         local hs = {}
         for _, h in pairs(t) do hs[#hs + 1] = h end
         for i = 1, #hs do RH.release(hs[i], 'v076.cancel') end
         return
      end
      for id in pairs(t) do
         _remove(self, id)
      end
      self._sperf_v076_cancel = nil
   end
end
V076._remove_all = _remove_all

local function _ensure_all(self)
   if self._sv.tracked_critters then
      for id in pairs(self._sv.tracked_critters) do
         _ensure(self, id)
      end
   end
end

-- V-302 adoption (current manifest, two-class case 1): the entire
-- install is one transaction body -- every assert for BOTH classes
-- runs in preflight BEFORE the first mutation, so a throw on the
-- pasture side can no longer strand the task-tracker sentinel (the
-- 12-throw window the manifest flagged), and any residual failure
-- rolls back to stock.
local TXN = require 'lib.txn_install'
local REG = require 'lib.txn_registry'

local function _v076_body(t)
   local TT = radiant.mods.require('stonehearth.components.task_tracker.task_tracker_component')
   local SP = radiant.mods.require('stonehearth.components.shepherd_pasture.shepherd_pasture_component')
   local ddname = type(rawget(SP, '__user_destroy')) == 'function' and '__user_destroy' or 'destroy'
   local cancel_field
   t:preflight(function()
      _assert_ace()
      assert(type(TT) == 'table', 'TaskTracker saknas')
      assert(rawget(TT, '_sperf_v076') == nil, 'already patched')
      -- ACE's body in the slot, or under a listed wrapper (Autoharvest, which calls it and then announces the cancel)
      -- in that wrapper's backup field. The V-302 matrix's slot probes read the slot itself; it runs without that mod.
      local RS = require 'lib.reseat'
      local field, _, via = RS.resolve(TT, 'cancel_current_task', function(f)
         local d = debug.getinfo(f, 'S')
         return d.short_src:find('ace_task_tracker_component', 1, true) ~= nil and d.linedefined == 51 and d.lastlinedefined == 62
      end)
      local dc = debug.getinfo(TT.cancel_current_task, 'S')
      assert(field, 'cancel_current_task moved/wrapped: ' .. tostring(dc.short_src)
         .. '@' .. tostring(dc.linedefined) .. '-' .. tostring(dc.lastlinedefined))
      cancel_field = field
      V076.where = RS.where(field, via)
      assert(type(TT._ace_old_cancel_current_task) == 'function',
         '_ace_old_cancel_current_task saknas')

      assert(type(SP) == 'table', 'ShepherdPasture saknas')
      assert(rawget(SP, '_sperf_v076') == nil, 'pasture already patched')
      local dl = debug.getinfo(SP._create_animal_listeners, 'S')
      assert(dl.short_src:find('ace_shepherd_pasture_component', 1, true)
         and dl.linedefined == 305 and dl.lastlinedefined == 315,
         '_create_animal_listeners moved: ' .. tostring(dl.short_src)
         .. '@' .. tostring(dl.linedefined))
      assert(type(SP._ace_old__create_animal_listeners) == 'function',
         '_ace_old__create_animal_listeners saknas')
      local da = debug.getinfo(SP.add_animal, 'S')
      assert(da.short_src:find('ace_shepherd_pasture_component', 1, true)
         and da.linedefined == 242, 'add_animal moved: ' .. tostring(da.linedefined))
      local dv = debug.getinfo(SP.convert_and_add_animals, 'S')
      if rawget(SP, '_aoc_v493') == true then
         -- V-493/V-494 (default on since 0.79.0) wrap convert_and_add_animals
         -- first and export the ACE body they captured: accept exactly that
         -- wrapper and pin the captured body instead of the live slot.
         assert(tostring(dv.short_src):find('v493_pasturecapture', 1, true),
            'convert_and_add_animals owned by an unknown wrapper: ' .. tostring(dv.short_src))
         assert(type(SP._aoc_v493_old) == 'function', '_aoc_v493_old saknas')
         dv = debug.getinfo(SP._aoc_v493_old, 'S')
      end
      assert(dv.short_src:find('ace_shepherd_pasture_component', 1, true)
         and dv.linedefined == 253, 'convert_and_add_animals moved: ' .. tostring(dv.linedefined))
      local drm = debug.getinfo(SP.remove_animal, 'S')
      assert(drm.short_src:find('ace_shepherd_pasture_component', 1, true)
         and drm.linedefined == 285, 'remove_animal moved: ' .. tostring(drm.linedefined))
      assert(type(SP[ddname]) == 'function', 'destroy/__user_destroy saknas')
   end)

   t:mut(TT, '_sperf_v076', true)
   local cancel_fix = function(self, should_reconsider_ai)
      local current_task = self._sv.task_activity_name
      local should_destroy = self._destroy_if_task_canceled and self._destroy_if_task_canceled[current_task]
      local result = self:_ace_old_cancel_current_task(should_reconsider_ai)

      radiant.events.trigger(self._entity, 'stonehearth_ace:task_tracker:task_canceled', current_task)

      if current_task == HARVEST_ACTION
            and self._entity:is_valid()
            and self._entity:get_component('stonehearth:resource_node') then
         radiant.events.trigger(self._entity, 'stonehearth:resource_node:canceled_harvest')
      end

      if should_destroy and self._entity:is_valid() then
         radiant.entities.destroy_entity(self._entity)
      end
      return result
   end
   t:mut(TT, cancel_field, cancel_fix)
   V076._reach = { TT, cancel_fix }
   t:fault('after_tasktracker')

   -- Pasture: transient listener lifecycle (all asserts already in
   -- preflight above).
   t:mut(SP, '_sperf_v076', true)
   t:mut(SP, '_create_animal_listeners', function(self)
      self:_ace_old__create_animal_listeners()
      _ensure_all(self)
   end)

   local old_add = SP.add_animal
   t:mut(SP, 'add_animal', function(self, animal)
      local rets = { old_add(self, animal) }
      local okEns, ensErr = pcall(_ensure, self, animal:get_id())
      if not okEns then
         RF.once('v076.ensure', ensErr)
      end
      return unpack(rets)
   end)

   local old_convert = SP.convert_and_add_animals
   t:mut(SP, 'convert_and_add_animals', function(self, ...)
      local rets = { old_convert(self, ...) }
      local okEA, eaErr = pcall(_ensure_all, self)
      if not okEA then
         RF.once('v076.ensure_all', eaErr)
      end
      return unpack(rets)
   end)

   local old_remove = SP.remove_animal
   t:mut(SP, 'remove_animal', function(self, animal_id)
      _remove(self, animal_id)
      return old_remove(self, animal_id)
   end)

   local old_destroy = SP[ddname]
   t:mut(SP, ddname, function(self, ...)
      _remove_all(self)
      return old_destroy(self, ...)
   end)
   t:fault('after_pasture')
end

-- Full-slot probes: the pasture destroy slot name is resolved at
-- module load (unclasslib exposes __user_destroy when the user body
-- exists); vanilla load failures leave the ACE default and the probes
-- throw loudly only if the matrix ever runs them there.
local _sp_ddname = 'destroy'
pcall(function()
   local SP = radiant.mods.require('stonehearth.components.shepherd_pasture.shepherd_pasture_component')
   if type(rawget(SP, '__user_destroy')) == 'function' then
      _sp_ddname = '__user_destroy'
   end
end)
local _v076_is_stock, _v076_is_installed = REG.slot_probes({
   { path = 'stonehearth.components.task_tracker.task_tracker_component',
     sentinels = { '_sperf_v076' },
     methods = { 'cancel_current_task' } },
   { path = 'stonehearth.components.shepherd_pasture.shepherd_pasture_component',
     sentinels = { '_sperf_v076' },
     methods = { '_create_animal_listeners', 'add_animal',
                 'convert_and_add_animals', 'remove_animal', _sp_ddname } },
}, 'v076_fix')
REG.add{
   name = 'v076_fix',
   body = _v076_body,
   faults = { 'after_tasktracker', 'after_pasture' },
   is_stock = _v076_is_stock,
   is_installed = _v076_is_installed,
}

-- ==== Exact-body-cell =====================================================
local function _run_cell(k)
   local TT = radiant.mods.require('stonehearth.components.task_tracker.task_tracker_component')
   local SP = radiant.mods.require('stonehearth.components.shepherd_pasture.shepherd_pasture_component')
   assert(rawget(TT, '_sperf_v076') == true and rawget(SP, '_sperf_v076') == true,
      'v076_fix ej installerad')

   local function mk_tt(entity, task)
      return setmetatable({
         _sv = { task_activity_name = task },
         _entity = entity,
         _ace_old_cancel_current_task = function() return true end,
      }, { __index = TT })
   end

   local tree = radiant.entities.create_entity('stonehearth:trees:oak:small', { owner = '' })
   local fires, valid_at_fire = 0, false
   local h1 = radiant.events.listen(tree, 'stonehearth:resource_node:canceled_harvest', function()
      fires = fires + 1
      valid_at_fire = tree:is_valid()
   end)
   TT.cancel_current_task(mk_tt(tree, HARVEST_ACTION), false)
   k.relay_fire = (fires == 1) and 1 or 0

   TT.cancel_current_task(mk_tt(tree, 'stonehearth:eat'), false)
   k.relay_gate_task = (fires == 1) and 1 or 0
   h1:destroy()

   local tree2 = radiant.entities.create_entity('stonehearth:trees:oak:small', { owner = '' })
   local fires2, valid2 = 0, false
   radiant.events.listen(tree2, 'stonehearth:resource_node:canceled_harvest', function()
      fires2 = fires2 + 1
      valid2 = tree2:is_valid()
   end)
   local t3 = mk_tt(tree2, HARVEST_ACTION)
   t3._destroy_if_task_canceled = { [HARVEST_ACTION] = true }
   TT.cancel_current_task(t3, false)
   k.relay_before_destroy = (fires2 == 1 and valid2 == true and not tree2:is_valid()) and 1 or 0

   local plain = radiant.entities.create_entity('stonehearth:object:transient', { owner = '' })
   local fires4 = 0
   local h4 = radiant.events.listen(plain, 'stonehearth:resource_node:canceled_harvest', function()
      fires4 = fires4 + 1
   end)
   TT.cancel_current_task(mk_tt(plain, HARVEST_ACTION), false)
   k.relay_gate_component = (fires4 == 0) and 1 or 0
   h4:destroy()

   local a1 = radiant.entities.create_entity('stonehearth:object:transient', { owner = '' })
   local id1 = a1:get_id()
   local stale_destroyed = false
   local past = setmetatable({
      _sv = {
         tracked_critters = { [id1] = {
            entity = a1,
            canceled_slaughter_listener = { destroy = function() stale_destroyed = true end },
         } },
         _queued_slaughters = { [id1] = true },
      },
      __saved_variables = { mark_changed = function() end },
   }, { __index = SP })

   SP._create_animal_listeners(past)
   local installed = past._sperf_v076_cancel and past._sperf_v076_cancel[id1] ~= nil
   local sv_clean = past._sv.tracked_critters[id1].canceled_slaughter_listener == nil
   radiant.events.trigger(a1, 'stonehearth:resource_node:canceled_harvest')
   k.ensure_consume = (installed and stale_destroyed and sv_clean
      and past._sv._queued_slaughters[id1] == nil) and 1 or 0

   -- LEG 6: duplicate installation retains one handle and its identity.
   local before = past._sperf_v076_cancel[id1]
   V076._ensure(past, id1)
   k.double_guard = (past._sperf_v076_cancel[id1] == before) and 1 or 0

   V076._remove(past, id1)
   past._sv._queued_slaughters[id1] = true
   radiant.events.trigger(a1, 'stonehearth:resource_node:canceled_harvest')
   k.remove_detach = (past._sperf_v076_cancel[id1] == nil
      and past._sv._queued_slaughters[id1] == true) and 1 or 0

   V076._ensure(past, id1)
   V076._remove_all(past)
   k.destroy_clear = (past._sperf_v076_cancel == nil) and 1 or 0

   radiant.entities.destroy_entity(a1)
   radiant.entities.destroy_entity(plain)
   if tree:is_valid() then
      radiant.entities.destroy_entity(tree)
   end
end

function V076.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v076'))
   if radiant.util.get_config('v076_fix', true) ~= true then
      log:always('PATCH v076_fix SKIPPED (kill switch mods.aoc.v076_fix=false)')
      return
   end
   local ok, err = false, 'matrisen ager installen (v302_matrix pa)'
   if REG.owner_installs_enabled() then ok, err = TXN.run('v076_fix', _v076_body) end
   log:always('PATCH v076_fix %s%s',
      ok and ('INSTALLED (restored cancel relay + transient pasture listeners, txn' .. tostring(V076.where or '') .. ')') or 'SKIPPED',
      ok and '' or (' err=' .. tostring(err)))
   if not ok then
      return
   end
   if V076._reach then require('lib.reseat').note('v076_fix', V076._reach[1], 'cancel_current_task', V076._reach[2]) end
   V076.v770 = radiant.util.get_config('v770_fix', true) ~= false
   log:always('PATCH v770_fix %s', V076.v770 and 'INSTALLED (pasture: a listener whose destroy threw is kept for retry)'
      or 'SKIPPED (kill switch mods.aoc.v770_fix=false)')

   if radiant.util.get_config('v076_cell', false) == true then
      local nonce = tostring(radiant.util.get_config('v076_nonce', 'none'))
      radiant.set_realtime_timer('v076 cell start', 25000, function()
         local k = { relay_fire = -1, relay_gate_task = -1, relay_before_destroy = -1,
                     relay_gate_component = -1, ensure_consume = -1, double_guard = -1,
                     remove_detach = -1, destroy_clear = -1, err = 0 }
         local okc, errc = pcall(_run_cell, k)
         if not okc then
            k.err = k.err + 1
            log:always('V076CELL korfel: %s', tostring(errc))
         end
         log:always('V076CELL RESULT nonce=%s schema=1 relay_fire=%d relay_gate_task=%d relay_before_destroy=%d relay_gate_component=%d ensure_consume=%d double_guard=%d remove_detach=%d destroy_clear=%d err=%d',
            nonce, k.relay_fire, k.relay_gate_task, k.relay_before_destroy,
            k.relay_gate_component, k.ensure_consume, k.double_guard,
            k.remove_detach, k.destroy_clear, k.err)
      end)
   end
end

return V076
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 3b479c07
