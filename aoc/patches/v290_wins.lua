--[[
   Shared AI filter mirror and controller lifecycle fixes.

   Mirror hits return the canonical registry function; misses delegate to stock.
   Target and score controllers release owned traces, listeners, and timers
   before their backing state is discarded.
]]

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v290'))

local V290 = {}

local _installed = false
local _c = {
   z4_hits = 0,        -- factory construction skipped
   z4_misses = 0,      -- original method executed
   z4_mirrored = 0,    -- entries in the mirror
   z4_shadow_ok = 0,   -- canonical references matched
   z4_shadow_bad = 0,  -- reference mismatches; must remain zero
   z5_freed = 0,       -- target listeners successfully destroyed
   z5_attempts = 0,    -- cleanup attempts
   z5_failed = 0,      -- failed teardown attempts; must remain zero
   z6_armed = 0,       -- PlayerScoreData instances with owned listener handles
   z6_freed = 0,
   z6_failopen = 0,    -- listener replacement failures; must remain zero
}

local function _fix(name, fn)
   local ok, err = pcall(fn)
   if ok then
      log:always('PATCH %s INSTALLED', name)
   else
      log:always('PATCH %s SKIPPED err=%s', name, tostring(err))
   end
end

-- namespace -> key -> canonical filter_fn
local _mirror = {}
local _shadow_every = 64   -- Verify every 64th hit.

local function _mirror_get(ns, key)
   local t = _mirror[ns]
   if t == nil then return nil end
   return t[key]
end

-- Reverse lookup from function to key within one namespace. The restock
-- namespace has about two entries per player (restock_director.lua:59-60),
-- so this read-only scan is bounded. Return nil rather than guessing a key.
local function _mirror_reverse(ns, fn)
   local t = _mirror[ns]
   if t == nil or fn == nil then return nil end
   for key, f in pairs(t) do
      if rawequal(f, fn) then
         return key
      end
   end
   return nil
end

local function _install_mirror()
   local ai = stonehearth.ai
   assert(type(ai) == 'table', 'stonehearth.ai is missing')
   assert(type(ai.filter_from_key) == 'function', 'filter_from_key is missing')
   assert(rawget(ai, '_sperf_z4_old_ffk') == nil, 'mirror already installed')

   ai._sperf_z4_old_ffk = ai.filter_from_key
   ai.filter_from_key = function(self, namespace, filter_key, filter_impl_fn)
      local fn = self:_sperf_z4_old_ffk(namespace, filter_key, filter_impl_fn)
      if namespace ~= nil and filter_key ~= nil and fn ~= nil then
         local t = _mirror[namespace]
         if t == nil then
            t = {}
            _mirror[namespace] = t
         end
         if t[filter_key] == nil then
            t[filter_key] = fn
            _c.z4_mirrored = _c.z4_mirrored + 1
         end
      end
      return fn
   end
end

-- Replace start_thinking with a mirror-first lookup.
-- build_key/build_desc preserve the action expressions; progress is the
-- original set_debug_progress prefix.
local function _patch_action(mod_path, namespace, progress, build_key, build_desc, label)
   local Action = radiant.mods.require(mod_path)
   assert(type(Action) == 'table', label .. ': class is missing')
   assert(type(Action.start_thinking) == 'function', label .. ': start_thinking is missing')
   assert(rawget(Action, '_sperf_z4') == nil, label .. ': already patched')
   Action._sperf_z4 = true

   local old_start_thinking = Action.start_thinking

   Action.start_thinking = function(self, ai, entity, args)
      -- V301-EXEMPT: Failures are reported through the owning result channel.
      local ok, key = pcall(build_key, args)
      if not ok or type(key) ~= 'string' then
         -- Unknown arguments fall back to the original method.
         _c.z4_misses = _c.z4_misses + 1
         return old_start_thinking(self, ai, entity, args)
      end

      local filter_fn = _mirror_get(namespace, key)
      if filter_fn == nil then
         -- On a miss, the original registers the closure and the wrapper records it.
         _c.z4_misses = _c.z4_misses + 1
         return old_start_thinking(self, ai, entity, args)
      end

      _c.z4_hits = _c.z4_hits + 1

      -- Verify mirror entries against the original registry, not the mirror itself.
      if (_c.z4_hits % _shadow_every) == 0 then
         -- V301-EXEMPT: Failures are reported through the owning result channel.
         local ok2 = pcall(function()
            local ai = stonehearth.ai
            local truth = ai:_sperf_z4_old_ffk(namespace, key, filter_fn)
            if rawequal(truth, filter_fn) then
               _c.z4_shadow_ok = _c.z4_shadow_ok + 1
            else
               _c.z4_shadow_bad = _c.z4_shadow_bad + 1
               log:always('Z4 SHADOW MISMATCH ns=%s key=%s; mirror is stale', tostring(namespace), tostring(key))
            end
         end)
         if not ok2 then
            _c.z4_shadow_bad = _c.z4_shadow_bad + 1
         end
      end

      -- Preserve the original final three statements.
      ai:set_debug_progress(progress .. key)
      ai:set_think_output({
            filter_fn = filter_fn,
            description = build_desc(args),
         })
   end
end

local function _z4_uri_to_filter_fn()
   _patch_action(
      'stonehearth.ai.actions.uri_to_filter_fn_action',
      'stonehearth:uri_to_filter_fn',
      'uri key: ',
      function(args)   -- Matches line 65 exactly.
         return string.format('uri:%s owner:%s iconic:%s', args.uri, args.owner, tostring(args.iconic_only))
      end,
      function(args)   -- Matches line 73 exactly.
         return string.format('uri is "%s"', args.uri)
      end,
      'UriToFilterFn')
end

local function _z4_material_to_filter_fn()
   _patch_action(
      'stonehearth.ai.actions.material_to_filter_fn_action',
      'stonehearth:material_to_filter_fn',
      'material key: ',
      function(args)   -- Matches line 33 exactly.
         return string.format('material:%s owner:%s', args.material, args.owner)
      end,
      function(args)   -- Matches line 41 exactly.
         return string.format('material is "%s"', args.material)
      end,
      'MaterialToFilterFn')
end

-- =========================================================================
-- TargetTable clear and destroy must release every target pre-destroy trace.
-- V-302 adoption (current manifest z5): resolve and assert the destroy slot
-- during preflight before the first mutation. The flagged throw point at :221
-- previously followed the sentinel and clear mutations. Every slot now uses
-- t:mut so rollback can restore it.
-- =========================================================================
local TXN = require 'lib.txn_install'
local REG = require 'lib.txn_registry'

local function _z5_body(t)
   local TargetTable = radiant.mods.require('stonehearth.components.target_tables.target_table')
   -- unclasslib may expose destroy as __user_destroy.
   local dname = 'destroy'
   if type(rawget(TargetTable, 'destroy')) ~= 'function' and type(TargetTable.__user_destroy) == 'function' then
      dname = '__user_destroy'
   end
   t:preflight(function()
      assert(type(TargetTable) == 'table', 'TargetTable class is missing')
      assert(type(TargetTable.clear) == 'function', 'clear is missing')
      assert(type(TargetTable._untrace_target) == 'function', '_untrace_target is missing')
      assert(rawget(TargetTable, '_sperf_z5') == nil, 'already patched')
      assert(type(TargetTable[dname]) == 'function', 'destroy and __user_destroy are both missing')
   end)
   t:mut(TargetTable, '_sperf_z5', true)

   -- Count only successful teardown and retain failed handles for retry.
   local function drain(self)
      local traces = rawget(self, '_destroy_traces')
      if type(traces) ~= 'table' then
         return 0
      end
      -- Collect IDs first because _untrace_target mutates the table.
      local ids = {}
      for id in pairs(traces) do
         ids[#ids + 1] = id
      end
      local freed = 0
      for i = 1, #ids do
         local id = ids[i]
         _c.z5_attempts = _c.z5_attempts + 1
         -- V301-EXEMPT: Failures are reported through the owning result channel.
         local ok = pcall(function() self:_untrace_target(id) end)
         if ok and rawget(traces, id) == nil then
            freed = freed + 1
         else
            _c.z5_failed = _c.z5_failed + 1
            log:always('Z5 UNTRACE FAILED id=%s; retaining the handle', tostring(id))
         end
      end
      return freed
   end

   local old_clear = TargetTable.clear
   t:mut(TargetTable, 'clear', function(self, ...)
      -- Drain before clear() discards the target IDs.
      _c.z5_freed = _c.z5_freed + drain(self)
      return old_clear(self, ...)
   end)

   local old_destroy = TargetTable[dname]
   t:mut(TargetTable, dname, function(self, ...)
      _c.z5_freed = _c.z5_freed + drain(self)
      return old_destroy(self, ...)
   end)
   t:fault('after_z5')
end

local _z5_ddname = 'destroy'
pcall(function()
   local TT = radiant.mods.require('stonehearth.components.target_tables.target_table')
   if type(rawget(TT, 'destroy')) ~= 'function' and type(TT.__user_destroy) == 'function' then
      _z5_ddname = '__user_destroy'
   end
end)
local _z5_is_stock, _z5_is_installed = REG.slot_probes({
   { path = 'stonehearth.components.target_tables.target_table',
     sentinels = { '_sperf_z5' },
     methods = { 'clear', _z5_ddname } },
}, 'v290_z5')
REG.add{
   name = 'v290_z5',
   body = _z5_body,
   faults = { 'after_z5' },
   is_stock = _z5_is_stock,
   is_installed = _z5_is_installed,
}

-- =========================================================================
-- Retain PlayerScoreData's two global listener handles and destroy them with
-- the controller. Instance-method listener calling convention is preserved.
-- =========================================================================
-- V-302 adoption note: z6 itself is ATOMIC (every assert precedes the
-- sentinel), so it is adopted for the MATRIX DEPENDENCY only --
-- v330._z15 wraps the destroy wrapper z6 installs and its preflight
-- requires _sperf_z6 live, so the shared fault matrix needs z6 as a
-- registry entry installed in the same VM.
local function _z6_body(t)
   local PSD = radiant.mods.require('stonehearth.services.server.score.player_score_data')
   local dname = 'destroy'
   if type(rawget(PSD, 'destroy')) ~= 'function' and type(PSD.__user_destroy) == 'function' then
      dname = '__user_destroy'
   end
   t:preflight(function()
      assert(type(PSD) == 'table', 'PlayerScoreData class is missing')
      assert(type(PSD.activate) == 'function', 'activate is missing')
      assert(type(PSD._on_player_id_changed) == 'function', '_on_player_id_changed is missing')
      assert(type(PSD._on_destroy) == 'function', '_on_destroy is missing')
      assert(rawget(PSD, '_sperf_z6') == nil, 'already patched')
   end)
   t:mut(PSD, '_sperf_z6', true)

   -- Replace the two-line activate body so listener handles are retained;
   -- calling the original as well would create duplicates.
   t:mut(PSD, 'activate', function(self)
      local h = {}
      h[1] = radiant.events.listen(radiant, 'radiant:entity:player_id_changed', self, self._on_player_id_changed)
      h[2] = radiant.events.listen(radiant, 'radiant:entity:pre_destroy', self, self._on_destroy)
      rawset(self, '_sperf_z6_handles', h)
      _c.z6_armed = _c.z6_armed + 1
   end)

   local old_destroy = PSD[dname]
   t:mut(PSD, dname, function(self, ...)
      local h = rawget(self, '_sperf_z6_handles')
      if type(h) == 'table' then
         for i = 1, #h do
            if h[i] then
               pcall(function() h[i]:destroy() end)
               _c.z6_freed = _c.z6_freed + 1
            end
         end
         rawset(self, '_sperf_z6_handles', nil)
      end
      if type(old_destroy) == 'function' then
         return old_destroy(self, ...)
      end
   end)
   t:fault('after_z6')
end

local _z6_ddname = 'destroy'
pcall(function()
   local PSD = radiant.mods.require('stonehearth.services.server.score.player_score_data')
   if type(rawget(PSD, 'destroy')) ~= 'function' and type(PSD.__user_destroy) == 'function' then
      _z6_ddname = '__user_destroy'
   end
end)
local _z6_is_stock, _z6_is_installed = REG.slot_probes({
   { path = 'stonehearth.services.server.score.player_score_data',
     sentinels = { '_sperf_z6' },
     methods = { 'activate', _z6_ddname } },
}, 'v290_z6')
REG.add{
   name = 'v290_z6',
   body = _z6_body,
   faults = { 'after_z6' },
   is_stock = _z6_is_stock,
   is_installed = _z6_is_installed,
}

function V290.install(ctx)
   if ctx ~= 'server' or _installed then
      return
   end
   _installed = true

   log:always('v0.29.0 bundle installing (%s)', tostring(ctx))
   -- Install the mirror before action wrappers so the first lookup can hit.
   _fix('z4_filter_mirror', _install_mirror)
   _fix('z4_uri_to_filter_fn', _z4_uri_to_filter_fn)
   _fix('z4_material_to_filter_fn', _z4_material_to_filter_fn)
   do
      local okZ5, errZ5 = false, 'matrisen ager installen (v302_matrix pa)'
      if REG.owner_installs_enabled() then okZ5, errZ5 = TXN.run('v290_z5', _z5_body) end
      if okZ5 then
         log:always('PATCH z5_target_table_traces INSTALLED')
      else
         log:always('PATCH z5_target_table_traces SKIPPED err=%s', tostring(errZ5))
      end
   end
   do
      local okZ6, errZ6 = false, 'matrisen ager installen (v302_matrix pa)'
      if REG.owner_installs_enabled() then okZ6, errZ6 = TXN.run('v290_z6', _z6_body) end
      if okZ6 then
         log:always('PATCH z6_player_score_data_listeners INSTALLED')
      else
         log:always('PATCH z6_player_score_data_listeners SKIPPED err=%s', tostring(errZ6))
      end
   end

   pcall(function()
      local PC = require 'lib.perf_counters'
      PC.register('v290', _c)
   end)
end

function V290.mirror_get(ns, key)
   return _mirror_get(ns, key)
end

-- V-305 cell seam: seed one mirror entry in a dedicated test namespace.
-- Never used outside cells; production writes stay in the ffk wrapper.
function V290._test_mirror_put(ns, key, fn)
   assert(type(ns) == 'string' and ns:find('aoc:cell', 1, true) == 1,
      'test seeding is limited to aoc:cell namespaces')
   local t = _mirror[ns]
   if not t then
      t = {}
      _mirror[ns] = t
   end
   t[key] = fn
end

function V290.mirror_reverse(ns, fn)
   return _mirror_reverse(ns, fn)
end

return V290
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file f7ee7109
