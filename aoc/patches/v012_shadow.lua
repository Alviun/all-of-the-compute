-- V-012 has two independent diagnostic modes.
--
-- v012_shadow observes natural cache traffic. A hit is counted only when the
-- entry, B4 argument flag and cache generation already exist before _rate_item
-- runs. Its fresh comparison restores every item-local cache slot afterward.
--
-- v012_owner_fixture runs once against a naturally live Ottoman item. It keeps
-- the same director, item, cache generation and arguments for the whole cell,
-- then restores all touched state before it writes its single result line.
-- Both modes are diagnostic, expensive and disabled by default.

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v012'))

local V012 = {}

local _installed = false
local _shadow_enabled = false
local _owner_enabled = false
local _owner_running = false
local _owner_done = false
local _owner_result_written = false
local _cache_generations = setmetatable({}, { __mode = 'k' })
local _next_cache_generation = 0

local _c = {
   v012_calls = 0,
   v012_hits = 0,
   v012_mismatch = 0,
   v012_err = 0,
}

local function _traceback(err)
   local dbg = rawget(_G, 'debug')
   if dbg and type(dbg.traceback) == 'function' then
      return dbg.traceback(tostring(err), 2)
   end
   return tostring(err)
end

local function _generation(cache)
   local gen = _cache_generations[cache]
   if not gen then
      _next_cache_generation = _next_cache_generation + 1
      gen = _next_cache_generation
      _cache_generations[cache] = gen
   end
   return gen
end

local function _slot(tbl, key)
   assert(type(tbl) == 'table', 'cache slot table is missing')
   local value = rawget(tbl, key)
   return { tbl = tbl, key = key, present = value ~= nil, value = value }
end

local function _slot_matches(s)
   local value = rawget(s.tbl, s.key)
   return (value ~= nil) == s.present and value == s.value
end

local function _restore_slot(s)
   rawset(s.tbl, s.key, s.present and s.value or nil)
end

local function _value_sig(value)
   if value == nil then
      return 'nil'
   end
   return type(value) .. ':' .. tostring(value)
end

local function _safe_sig(fn)
   local ok, value = pcall(fn)
   return ok and _value_sig(value) or 'error'
end

local function _entity_sig(entity)
   if not entity then
      return 'nil'
   end
   return table.concat({
      _value_sig(entity),
      _safe_sig(function() return entity:is_valid() end),
      _safe_sig(function() return entity:get_id() end),
      _safe_sig(function() return entity:get_uri() end),
      _safe_sig(function() return entity:get_player_id() end),
      _safe_sig(function() return radiant.entities.get_player_id(entity) end),
   }, ',')
end

local function _table_slot_sig(tbl, key)
   if type(tbl) ~= 'table' then
      return 'missing'
   end
   local value = rawget(tbl, key)
   return value == nil and 'absent' or ('present:' .. _value_sig(value))
end

local function _subject_digest(self, item, id)
   local forms = item:get_component('stonehearth:entity_forms')
   local iconic = item:get_component('stonehearth:iconic_form')
   local linked
   if forms and type(forms.get_iconic_entity) == 'function' then
      linked = forms:get_iconic_entity()
   elseif iconic and type(iconic.get_root_entity) == 'function' then
      linked = iconic:get_root_entity()
   end

   local inventory = rawget(self, '_inventory')
   local container = inventory and type(inventory.container_for) == 'function'
      and inventory:container_for(item) or nil
   local task = item:get_component('stonehearth:task_tracker')
   local task_sv = task and rawget(task, '_sv') or nil
   local forms_sv = forms and rawget(forms, '_sv') or nil

   local cache = rawget(self, '_item_rating_cache')
   local flags = rawget(self, '_sperf_rating_flags')
   local meta = rawget(self, '_sperf_rating_meta')
   local quality = rawget(self, '_item_quality_cache')
   local should_restock = rawget(self, '_item_should_restock_cache')

   return table.concat({
      'entity=' .. _entity_sig(item),
      'location=' .. _safe_sig(function() return radiant.entities.get_world_grid_location(item) end),
      'parent=' .. _safe_sig(function() return radiant.entities.get_parent(item) end),
      'forms=' .. _value_sig(forms),
      'forms_should=' .. _safe_sig(function()
         return forms and forms:get_should_restock() or nil
      end),
      'forms_sv_should=' .. _table_slot_sig(forms_sv, 'should_restock'),
      'linked=' .. _entity_sig(linked),
      'container=' .. _entity_sig(container),
      'task=' .. _value_sig(task),
      'task_player=' .. _safe_sig(function()
         return task and task:get_task_player_id() or nil
      end),
      'task_name=' .. _safe_sig(function()
         return task and type(task.get_current_task) == 'function' and task:get_current_task() or nil
      end),
      'task_effect=' .. _safe_sig(function()
         return task and type(task.get_current_task_effect_name) == 'function'
            and task:get_current_task_effect_name() or nil
      end),
      'task_category=' .. _table_slot_sig(task_sv, 'task_category'),
      'task_cancel_move=' .. _table_slot_sig(task_sv, '_cancelled_if_entity_moves'),
      'director=' .. _value_sig(self),
      'director_player=' .. _value_sig(rawget(self, '_player_id')),
      'director_name=' .. _value_sig(rawget(self, '_director_name')),
      'inventory=' .. _value_sig(inventory),
      'cache=' .. _value_sig(cache),
      'cache_ref=' .. _value_sig(rawget(self, '_sperf_rating_cache_ref')),
      'cache_gen=' .. tostring(_generation(cache)),
      'cache_enabled=' .. _value_sig(rawget(self, '_item_rating_cache_enabled')),
      'rating=' .. _table_slot_sig(cache, id),
      'flag=' .. _table_slot_sig(flags, id),
      'meta=' .. _table_slot_sig(meta, id),
      'quality=' .. _table_slot_sig(quality, id),
      'should_restock=' .. _table_slot_sig(should_restock, id),
      'covered=' .. _table_slot_sig(rawget(self, '_covered_items'), id),
      'failed=' .. _table_slot_sig(rawget(self, '_failed_items'), id),
      'reconsidering=' .. _table_slot_sig(rawget(self, '_reconsidering_items'), id),
      'storage_filter=' .. _table_slot_sig(rawget(self, '_storage_filters'), id),
      'validation=' .. _table_slot_sig(rawget(self, '_errand_last_validated'), id),
      'clear_timer=' .. _value_sig(rawget(self, '_item_rating_cache_clear_interval')),
   }, '|')
end

local function _capture(self, item, include_tracking_rating, is_first_time)
   assert(item and item:is_valid(), 'subject item is invalid')
   local id = item:get_id()
   local cache = rawget(self, '_item_rating_cache')
   local cache_ref = rawget(self, '_sperf_rating_cache_ref')
   local flags = rawget(self, '_sperf_rating_flags')
   local meta = rawget(self, '_sperf_rating_meta')
   local quality = rawget(self, '_item_quality_cache')
   local should_restock = rawget(self, '_item_should_restock_cache')
   assert(type(cache) == 'table', 'rating cache is missing')
   assert(cache_ref == cache, 'B4 cache reference is not the live cache generation')
   assert(type(flags) == 'table' and type(meta) == 'table', 'B4 metadata is missing')
   assert(type(quality) == 'table' and type(should_restock) == 'table',
      'ACE item caches are missing')

   local owner_method = item:get_player_id()
   local owner_api = radiant.entities.get_player_id(item)
   assert(owner_method == owner_api, 'owner getters disagree before fixture')
   local director_player = rawget(self, '_player_id')
   assert(type(director_player) == 'string' and director_player ~= '',
      'director player is missing')

   local snapshot = {
      self = self,
      item = item,
      id = id,
      cache = cache,
      cache_ref = cache_ref,
      generation = _generation(cache),
      flags = flags,
      meta = meta,
      quality = quality,
      should_restock = should_restock,
      include_tracking_rating = include_tracking_rating,
      is_first_time = is_first_time,
      want = include_tracking_rating and true or false,
      owner_method = owner_method,
      owner_api = owner_api,
      director_player = director_player,
      cache_enabled = rawget(self, '_item_rating_cache_enabled'),
   }
   snapshot.rating_slot = _slot(cache, id)
   snapshot.flag_slot = _slot(flags, id)
   snapshot.meta_slot = _slot(meta, id)
   snapshot.quality_slot = _slot(quality, id)
   snapshot.restock_slot = _slot(should_restock, id)
   snapshot.digest = _subject_digest(self, item, id)
   return snapshot
end

local function _same_live_generation(snapshot)
   return rawget(snapshot.self, '_item_rating_cache') == snapshot.cache
      and rawget(snapshot.self, '_sperf_rating_cache_ref') == snapshot.cache_ref
      and rawget(snapshot.self, '_sperf_rating_flags') == snapshot.flags
      and rawget(snapshot.self, '_sperf_rating_meta') == snapshot.meta
      and rawget(snapshot.self, '_item_quality_cache') == snapshot.quality
      and rawget(snapshot.self, '_item_should_restock_cache') == snapshot.should_restock
      and _generation(snapshot.cache) == snapshot.generation
end

local function _same_item_slots(snapshot)
   return _slot_matches(snapshot.rating_slot)
      and _slot_matches(snapshot.flag_slot)
      and _slot_matches(snapshot.meta_slot)
      and _slot_matches(snapshot.quality_slot)
      and _slot_matches(snapshot.restock_slot)
end

local function _registered_foreign_player(director_player)
   local sh = rawget(_G, 'stonehearth')
   local player_service = sh and rawget(sh, 'player')
   if not player_service or type(player_service.get_players) ~= 'function' then
      return nil
   end
   local players = player_service:get_players()
   local best
   for player_id in pairs(players or {}) do
      if type(player_id) == 'string' and player_id ~= '' and player_id ~= director_player
            and (not best or player_id < best) then
         best = player_id
      end
   end
   return best
end

local function _target_owner(owner, director_player)
   if owner ~= director_player then
      return director_player
   end
   return _registered_foreign_player(director_player)
end

local function _restore(snapshot)
   local errors = {}
   local function attempt(label, fn)
      local ok, err = pcall(fn)
      if not ok then
         errors[#errors + 1] = label .. ':' .. tostring(err)
      end
   end

   attempt('owner', function()
      assert(snapshot.item and snapshot.item:is_valid(), 'subject item is invalid')
      radiant.entities.set_player_id(snapshot.item, snapshot.owner_api)
   end)
   attempt('quality', function() _restore_slot(snapshot.quality_slot) end)
   attempt('should_restock', function() _restore_slot(snapshot.restock_slot) end)
   attempt('flag', function() _restore_slot(snapshot.flag_slot) end)
   attempt('meta', function() _restore_slot(snapshot.meta_slot) end)
   attempt('rating', function() _restore_slot(snapshot.rating_slot) end)

   attempt('references', function()
      assert(_same_live_generation(snapshot), 'director cache generation changed')
      assert(rawget(snapshot.self, '_item_rating_cache_enabled') == snapshot.cache_enabled,
         'cache enabled state changed')
   end)
   attempt('owner_getters', function()
      assert(snapshot.item:get_player_id() == snapshot.owner_method,
         'entity owner getter was not restored')
      assert(radiant.entities.get_player_id(snapshot.item) == snapshot.owner_api,
         'radiant owner getter was not restored')
   end)
   attempt('slots', function()
      assert(_same_item_slots(snapshot), 'one or more item cache slots were not restored')
   end)

   local digest_ok = false
   attempt('digest', function()
      digest_ok = _subject_digest(snapshot.self, snapshot.item, snapshot.id) == snapshot.digest
      assert(digest_ok, 'entity, forms, container, task or director digest changed')
   end)
   return #errors == 0, digest_ok, table.concat(errors, ';')
end

local function _write_owner_result(result)
   if _owner_result_written then
      return
   end
   _owner_result_written = true
   log:always(
      'V012OWNER RESULT prereq=%d hit=%d ref=%d gen=%d args=%d flip=%d no_evict=%d evict_only=%d positive=%d stale=%d restore=%d digest=%d err=%d id=%d cache_gen=%d delta=%s cached=%s observed=%s fresh=%s',
      result.prereq or 0, result.hit or 0, result.ref or 0,
      result.gen or 0, result.args or 0, result.flip or 0,
      result.no_evict or 0, result.evict_only or 0, result.positive or 0,
      result.stale or 0, result.restore or 0, result.digest or 0,
      result.err or 0, result.id or 0, result.cache_gen or 0,
      tostring(result.delta), tostring(result.cached), tostring(result.observed),
      tostring(result.fresh))
end

local function _run_owner_fixture(old_rate, self, item, include_tracking_rating, is_first_time)
   if _owner_running or _owner_done then
      return false
   end

   local id = item:get_id()
   local cache = rawget(self, '_item_rating_cache')
   local flags = rawget(self, '_sperf_rating_flags')
   local quality = rawget(self, '_item_quality_cache')
   local should_restock = rawget(self, '_item_should_restock_cache')
   local want = include_tracking_rating and true or false

   -- Selection is read only. Keep looking until Ottoman supplies a subject on
   -- the unconditional owner branch with a proven live B4 entry.
   if type(cache) ~= 'table' or rawget(cache, id) == nil
         or rawget(self, '_item_rating_cache_enabled') ~= true
         or rawget(self, '_sperf_rating_cache_ref') ~= cache
         or type(flags) ~= 'table' or rawget(flags, id) ~= want
         or type(quality) ~= 'table' or rawget(quality, id) ~= nil
         or type(should_restock) ~= 'table' or rawget(should_restock, id) then
      return false
   end

   local forms = item:get_component('stonehearth:entity_forms')
   if forms and forms:get_should_restock() then
      return false
   end
   local normal_quality = rawget(self, '_normal_item_quality')
   local ok_quality, item_quality = pcall(radiant.entities.get_item_quality, item)
   if not ok_quality or type(item_quality) ~= 'number' or type(normal_quality) ~= 'number'
         or item_quality > normal_quality then
      return false
   end

   local owner_a = item:get_player_id()
   local owner_b = radiant.entities.get_player_id(item)
   local director_player = rawget(self, '_player_id')
   if owner_a ~= owner_b or type(director_player) ~= 'string' or director_player == '' then
      return false
   end
   local target = _target_owner(owner_a, director_player)
   if not target or target == owner_a then
      return false
   end

   _owner_running = true
   _owner_done = true
   local result = { id = id }
   local snapshot
   local ok, err = xpcall(function()
      snapshot = _capture(self, item, include_tracking_rating, is_first_time)
      result.cache_gen = snapshot.generation
      result.args = (snapshot.include_tracking_rating == include_tracking_rating
         and snapshot.is_first_time == is_first_time) and 1 or 0
      assert(result.args == 1, 'argument snapshot failed')
      result.prereq = 1
      result.ref = _same_live_generation(snapshot) and 1 or 0
      result.gen = result.ref
      assert(result.ref == 1, 'cache reference changed before hit proof')
      assert(snapshot.rating_slot.present, 'live cache entry is missing')
      assert(snapshot.flag_slot.present and snapshot.flag_slot.value == snapshot.want,
         'B4 argument flag does not match the call')

      local first = old_rate(self, item, include_tracking_rating, is_first_time)
      assert(_same_live_generation(snapshot) and _same_item_slots(snapshot),
         'first identical call was not a stable cache hit')
      assert(first == snapshot.rating_slot.value, 'first hit did not return the live entry')

      local second = old_rate(self, item, include_tracking_rating, is_first_time)
      assert(_same_live_generation(snapshot) and _same_item_slots(snapshot),
         'second identical call was not a stable cache hit')
      assert(second == first, 'identical cache hits returned different ratings')
      result.hit = 1
      result.cached = second

      local loot_before = owner_a ~= director_player
      local loot_after = target ~= director_player
      assert(loot_before ~= loot_after, 'owner change does not flip the loot branch')
      radiant.entities.set_player_id(item, target)
      assert(item:is_valid(), 'subject item became invalid during owner change')
      assert(item:get_player_id() == target
         and radiant.entities.get_player_id(item) == target,
         'owner getters do not confirm the temporary owner')
      assert(_same_live_generation(snapshot), 'cache generation changed during owner change')
      result.flip = 1

      local observed = old_rate(self, item, include_tracking_rating, is_first_time)
      assert(_same_live_generation(snapshot), 'cache generation changed during observed call')
      result.no_evict = 1
      result.observed = observed

      -- Only the subject's rating post is evicted for the fresh oracle.
      rawset(snapshot.cache, id, nil)
      result.evict_only = 1
      local fresh = old_rate(self, item, include_tracking_rating, is_first_time)
      assert(_same_live_generation(snapshot), 'cache generation changed during fresh call')
      result.fresh = fresh

      local expected_delta = loot_after and 0.5 or -0.5
      local delta = fresh - second
      result.delta = delta
      result.positive = delta == expected_delta and 1 or 0
      assert(result.positive == 1, 'owner positive control is not exactly +/-0.5')

      if observed == fresh then
         result.stale = 0
      elseif observed == second and observed ~= fresh then
         result.stale = 1
      else
         error('observed rating is neither the cached value nor the fresh oracle')
      end
   end, _traceback)

   local restore_ok, digest_ok, restore_err = false, false, 'snapshot missing'
   if snapshot then
      restore_ok, digest_ok, restore_err = _restore(snapshot)
   end
   result.restore = restore_ok and 1 or 0
   result.digest = digest_ok and 1 or 0
   result.err = (ok and restore_ok and digest_ok) and 0 or 1

   if not ok then
      log:always('V012OWNER ERROR phase=fixture detail=%s', tostring(err))
   end
   if not restore_ok then
      log:always('V012OWNER ERROR phase=restore detail=%s', tostring(restore_err))
   end
   _write_owner_result(result)
   _owner_running = false
   return true
end

local function _run_natural_shadow(old_rate, snapshot, cached_score)
   local ok, fresh_or_err = xpcall(function()
      assert(_same_live_generation(snapshot) and _same_item_slots(snapshot),
         'natural hit changed item state before the oracle')
      rawset(snapshot.cache, snapshot.id, nil)
      return old_rate(snapshot.self, snapshot.item,
         snapshot.include_tracking_rating, snapshot.is_first_time)
   end, _traceback)
   local restore_ok = _restore(snapshot)
   if not ok or not restore_ok then
      _c.v012_err = _c.v012_err + 1
      return
   end
   if fresh_or_err ~= cached_score then
      _c.v012_mismatch = _c.v012_mismatch + 1
      log:always('V012SHADOW MISMATCH id=%d cached=%s fresh=%s uri=%s',
         snapshot.id, tostring(cached_score), tostring(fresh_or_err),
         tostring(snapshot.item:get_uri()))
   end
end

local function _install_wrapper()
   local RestockDirector = require 'stonehearth.services.server.inventory.restock_director'
   assert(type(RestockDirector._rate_item) == 'function', '_rate_item is missing')
   assert(type(RestockDirector._sperf_old__rate_item) == 'function',
      'B4 rating cache is not installed')
   assert(rawget(RestockDirector, '_sperf_v012') == nil, 'already probed')
   RestockDirector._sperf_v012 = true

   local old_rate = RestockDirector._rate_item
   RestockDirector._rate_item = function(self, item, include_tracking_rating, is_first_time)
      _c.v012_calls = _c.v012_calls + 1
      local owner_ran = false
      if _owner_enabled and item and item:is_valid() then
         local ok, ran = pcall(_run_owner_fixture, old_rate, self, item,
            include_tracking_rating, is_first_time)
         owner_ran = ok and ran or false
         if not ok then
            _c.v012_err = _c.v012_err + 1
         end
      end

      local shadow_snapshot
      if _shadow_enabled and not owner_ran and item and item:is_valid() then
         local ok, captured = pcall(_capture, self, item,
            include_tracking_rating, is_first_time)
         if ok and captured.rating_slot.present and captured.flag_slot.present
               and captured.flag_slot.value == captured.want
               and captured.cache_enabled == true then
            shadow_snapshot = captured
         end
      end

      local score = old_rate(self, item, include_tracking_rating, is_first_time)
      if shadow_snapshot then
         _c.v012_hits = _c.v012_hits + 1
         _run_natural_shadow(old_rate, shadow_snapshot, score)
      end
      return score
   end
end

function V012.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   _shadow_enabled = radiant.util.get_config('v012_shadow', false) == true
   _owner_enabled = radiant.util.get_config('v012_owner_fixture', false) == true
   if not _shadow_enabled and not _owner_enabled then
      log:always('PATCH v012 diagnostics SKIPPED (gate off: v012_shadow and v012_cell both off)')
      return
   end

   local ok, err = pcall(_install_wrapper)
   log:always('PATCH v012 diagnostics %s shadow=%s owner_fixture=%s%s',
      ok and 'INSTALLED' or 'SKIPPED', tostring(_shadow_enabled),
      tostring(_owner_enabled), ok and '' or (' err=' .. tostring(err)))
   if not ok then
      return
   end

   if _shadow_enabled then
      radiant.set_realtime_interval('v012 shadow summary', 60000, function()
         log:always('V012SHADOW %s calls=%d hits=%d mismatch=%d err=%d',
            (rawget(_G, 'aoc') and aoc.benchmark_done) and 'FINAL' or 'SUMMARY',
            _c.v012_calls, _c.v012_hits, _c.v012_mismatch, _c.v012_err)
      end)
      pcall(function()
         local PC = require 'lib.perf_counters'
         PC.register('v012', _c)
      end)
   end
end

return V012
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 59fee692
