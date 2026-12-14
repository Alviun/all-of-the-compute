--[[
   PERSISTMATRIX -- the shared disposable save-load harness for the four
   persistence greens (V-066/V-071/V-094/V-100), reusing the proven
   V-324 pattern: server state machine + perf_probe JS performs the
   actual client save.

   Gates (all default OFF):
     persist_matrix_mode = seed | load
     persist_matrix_save_id = <id>          (seed saves here)
     persist_matrix_arm_s = <s>             (default 150 seed / 60 load)
     persist_v066_strip = true              (seed only: strip recipe_list
                                             from _sv before saving; the
                                             stripped tree is rebuilt on
                                             every load by activate
                                             :77-123, so the save stays
                                             loadable by construction)

   Arms:
     V-094  seed: add three live stock carriers to citizens --
            hit_by_sandstorm (periodic_health, pulse_immediately=true),
            lonely_increase (periodic_attribute, deadline carrier) and
            cleric minor_muscle_aura (aura script, z39-OUTSIDE).
            load: install-time wraps on the three buff script classes
            count on_buff_added restore-adds and _on_pulse calls fired
            synchronously inside a restore-add (replay carrier). z39
            suppression is read separately from the v510 counters.
     V-071  load: install-time wraps count StorageComponent restores
            that REPLACE a deserialized item_tracker (orphaned
            controller) versus InventoryTracker destroys actually run.
     V-100  seed+load: op-stack census over all buildings (stack size,
            completed flag) -- proves the undo history is saved and
            deserialized for finished buildings.
     V-066  seed(strip): counts stripped JobInfoController recipe_list
            trees and their JSON-encoded controller-side size; the
            PS side diffs the native save bytes stock-vs-strip.
]]

local PersistM = {}

local _json = require 'lib.json_encode'

local _installed = false
local _state = 'off'   -- off|wait|save|done
local _save_id = nil
local _log = nil

local _c = {
   -- V-094 (per family: adds, restore-adds, pulses inside restore-add)
   ph_adds = 0, ph_radds = 0, ph_rpulses = 0,
   pa_adds = 0, pa_radds = 0, pa_rpulses = 0,
   au_adds = 0, au_radds = 0, au_rpulses = 0,
   -- V-071
   st_restores = 0, st_tracker_replaced = 0, tr_destroys = 0,
}
PersistM.counters = _c

function PersistM.get_state()
   return { active = _state ~= 'off', state = _state, save_id = _save_id }
end

function PersistM.on_event(evt)
   if _log then
      _log:always('PERSISTMATRIX event=%s state=%s', tostring(evt), _state)
   end
   if _state == 'save' then
      if evt == 'saved' then
         _state = 'done'
         _log:always('PERSISTMATRIX save_done id=%s', tostring(_save_id))
      elseif type(evt) == 'string' and evt:find('save_failed', 1, true) then
         _state = 'done'
         _log:always('PERSISTMATRIX save_FAILED id=%s err=%s', tostring(_save_id), tostring(evt))
      end
   end
end

-- Wrap one buff script class: count adds, restore-adds and pulses that
-- fire synchronously inside a restore-add (the replay carrier).
local function _wrap_buff_family(path, k_adds, k_radds, k_rpulses)
   local Cls = radiant.mods.require(path)
   assert(type(Cls) == 'table', path .. ' saknas')
   assert(type(Cls.on_buff_added) == 'function' and type(Cls._on_pulse) == 'function',
      path .. ' form driftad')
   assert(rawget(Cls, '_sperf_persistm') == nil, path .. ' already wrapped')
   Cls._sperf_persistm = true
   local old_added = Cls.on_buff_added
   Cls.on_buff_added = function(self, entity, buff, ...)
      _c[k_adds] = _c[k_adds] + 1
      local restoring = buff and buff._is_restore and true or false
      if restoring then
         _c[k_radds] = _c[k_radds] + 1
         self._sperf_persistm_restore = true
      end
      local r = { old_added(self, entity, buff, ...) }
      self._sperf_persistm_restore = nil
      return unpack(r)
   end
   local old_pulse = Cls._on_pulse
   Cls._on_pulse = function(self, ...)
      if self._sperf_persistm_restore then
         _c[k_rpulses] = _c[k_rpulses] + 1
      end
      return old_pulse(self, ...)
   end
end

local function _install_load_census()
   -- V-094: the three families.
   _wrap_buff_family('stonehearth.data.buffs.scripts.periodic_health_modification',
      'ph_adds', 'ph_radds', 'ph_rpulses')
   _wrap_buff_family('stonehearth.data.buffs.scripts.periodic_attribute_modification',
      'pa_adds', 'pa_radds', 'pa_rpulses')
   _wrap_buff_family('stonehearth.data.buffs.scripts.aura_buff',
      'au_adds', 'au_radds', 'au_rpulses')

   -- V-071: storage restore replaces the deserialized tracker
   -- (storage_component.lua:76-82 vanilla; ace_storage_component.lua:39-58
   -- live) and nothing destroys the old controller.
   local ST = radiant.mods.require('stonehearth.components.storage.storage_component')
   assert(type(ST) == 'table' and type(ST.restore) == 'function', 'StorageComponent.restore saknas')
   assert(rawget(ST, '_sperf_persistm') == nil, 'storage already wrapped')
   ST._sperf_persistm = true
   local old_restore = ST.restore
   ST.restore = function(self, ...)
      _c.st_restores = _c.st_restores + 1
      local had = self._sv and self._sv.item_tracker ~= nil
      if had then
         _c.st_tracker_replaced = _c.st_tracker_replaced + 1
      end
      return old_restore(self, ...)
   end

   local IT = radiant.mods.require('stonehearth.services.server.inventory.inventory_tracker')
   assert(type(IT) == 'table', 'InventoryTracker saknas')
   local dname = type(rawget(IT, '__user_destroy')) == 'function' and '__user_destroy' or 'destroy'
   assert(type(IT[dname]) == 'function', 'InventoryTracker destroy saknas')
   local old_dest = IT[dname]
   IT[dname] = function(self, ...)
      _c.tr_destroys = _c.tr_destroys + 1
      return old_dest(self, ...)
   end
end

local function _census_opstacks(log, tag)
   local ok, err = pcall(function()
      local n, total, max, completed_with_stack = 0, 0, 0, 0
      for id, b in stonehearth.building:get_buildings():each() do
         n = n + 1
         pcall(function()
            local bc = b:get('stonehearth:build2:building')
            local ops = bc and bc._sv and bc._sv._op_stack
            local sz = (type(ops) == 'table') and #ops or 0
            total = total + sz
            if sz > max then max = sz end
            if bc and bc:completed() and sz > 0 then
               completed_with_stack = completed_with_stack + 1
            end
         end)
      end
      log:always('PERSIST V100 %s buildings=%d op_total=%d op_max=%d completed_with_stack=%d',
         tag, n, total, max, completed_with_stack)
   end)
   if not ok then
      log:always('PERSIST V100 %s FAIL err=%s', tag, tostring(err))
   end
end

local function _seed_buffs(log)
   local BUFFS = {
      'stonehearth:buffs:weather:hit_by_sandstorm',
      'stonehearth:buffs:lonely_increase',
      'stonehearth:buffs:cleric:minor_muscle_aura',
   }
   local ok, err = pcall(function()
      local pop = stonehearth.population:get_population('player_1')
      local cits = {}
      for id, c in pop:get_citizens():each() do
         cits[#cits + 1] = c
         if #cits >= 2 then break end
      end
      assert(#cits >= 1, 'inga medborgare')
      local added = 0
      for i, uri in ipairs(BUFFS) do
         local cit = cits[1 + (i % #cits)]
         radiant.entities.add_buff(cit, uri)
         if radiant.entities.has_buff(cit, uri) then
            added = added + 1
         else
            log:always('PERSIST V094 seed buff_MISSING uri=%s', uri)
         end
      end
      log:always('PERSIST V094 seed citizens=%d buffs_added=%d/3', #cits, added)
   end)
   if not ok then
      log:always('PERSIST V094 seed FAIL err=%s', tostring(err))
   end
end

local function _strip_recipes(log)
   local ok, err = pcall(function()
      local stripped, bytes = 0, 0
      for _, player_id in ipairs({ 'player_1' }) do
         local jobs = stonehearth.job:get_jobs_controller(player_id)
         local map = jobs and jobs:get_jobs()
         if map then
            for alias, ji in pairs(map) do
               pcall(function()
                  if ji._sv and ji._sv.recipe_list ~= nil then
                     pcall(function()
                        bytes = bytes + #_json.encode(ji._sv.recipe_list)
                     end)
                     ji._sv.recipe_list = nil
                     ji.__saved_variables:mark_changed()
                     stripped = stripped + 1
                  end
               end)
            end
         end
      end
      log:always('PERSIST V066 strip jobinfos=%d controller_bytes=%d', stripped, bytes)
   end)
   if not ok then
      log:always('PERSIST V066 strip FAIL err=%s', tostring(err))
   end
end

local function _report_load(log)
   log:always('PERSIST V094 load ph adds=%d radds=%d rpulses=%d | pa adds=%d radds=%d rpulses=%d | aura adds=%d radds=%d rpulses=%d',
      _c.ph_adds, _c.ph_radds, _c.ph_rpulses,
      _c.pa_adds, _c.pa_radds, _c.pa_rpulses,
      _c.au_adds, _c.au_radds, _c.au_rpulses)
   log:always('PERSIST V071 load storage_restores=%d tracker_replaced=%d tracker_destroys=%d',
      _c.st_restores, _c.st_tracker_replaced, _c.tr_destroys)
   -- Buff survival: which probe carriers exist after load?
   pcall(function()
      local present = {}
      local pop = stonehearth.population:get_population('player_1')
      for id, c in pop:get_citizens():each() do
         for _, uri in ipairs({ 'stonehearth:buffs:weather:hit_by_sandstorm',
                                'stonehearth:buffs:lonely_increase',
                                'stonehearth:buffs:cleric:minor_muscle_aura' }) do
            if radiant.entities.has_buff(c, uri) then
               present[#present + 1] = uri
            end
         end
      end
      log:always('PERSIST V094 load buffs_present=%d [%s]', #present, table.concat(present, ' '))
   end)
end

function PersistM.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   local log = require('lib.quiet_log').wrap(radiant.log.create_logger('persistm'))
   _log = log

   local mode = radiant.util.get_config('persist_matrix_mode', '')
   if mode ~= 'seed' and mode ~= 'load' then
      return
   end

   if mode == 'load' then
      -- Wraps must exist BEFORE component/buff restore runs.
      local ok, err = pcall(_install_load_census)
      log:always('PATCH persist_matrix load-census %s%s',
         ok and 'INSTALLED' or 'SKIPPED',
         ok and '' or (' err=' .. tostring(err)))
   end

   if mode == 'seed' then
      _save_id = radiant.util.get_config('persist_matrix_save_id', nil)
      if type(_save_id) ~= 'string' or _save_id == '' then
         log:always('PERSISTMATRIX SKIPPED (persist_matrix_save_id saknas)')
         return
      end
   end
   _state = 'wait'
   local def_arm = mode == 'seed' and 150 or 60
   local arm_s = tonumber(radiant.util.get_config('persist_matrix_arm_s', def_arm)) or def_arm
   log:always('PERSISTMATRIX armed mode=%s save_id=%s arm_s=%d', mode, tostring(_save_id), arm_s)

   radiant.set_realtime_timer('persist matrix arm', arm_s * 1000, function()
      local ok, err = pcall(function()
         if mode == 'seed' then
            _seed_buffs(log)
            _census_opstacks(log, 'seed')
            -- V-297 save-side probe: a disposable lantern carrying our
            -- own registered component with 3 pub + 3 underscore
            -- fields; its restore() logs the definitive save-survival
            -- verdict on the load leg.
            if radiant.util.get_config('persist_v297', false) == true then
               pcall(function()
                  local e = radiant.entities.create_entity('stonehearth:decoration:wooden_wall_lantern', { owner = 'player_1' })
                  radiant.terrain.place_entity(e,
                     radiant.terrain.get_point_on_terrain(_radiant.csg.Point3(20, 0, 20)))
                  e:add_component('aoc:v297_probe')
               end)
            end
            if radiant.util.get_config('persist_v066_strip', false) == true then
               _strip_recipes(log)
            end
            _state = 'save'
            log:always('PERSISTMATRIX state=save id=%s', tostring(_save_id))
         else
            _census_opstacks(log, 'load')
            _report_load(log)
            _state = 'done'
            log:always('PERSISTMATRIX load_done')
         end
      end)
      if not ok then
         log:always('PERSISTMATRIX arm_FAILED err=%s', tostring(err))
         _state = 'done'
      end
   end)
end

return PersistM
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 9df838a4
