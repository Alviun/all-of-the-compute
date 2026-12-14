--[[
   V-617 (P7; blue G913 contract 2026-09-11, BUILD/TEST pre-GO for the service-body replica; default on since its
   fix/control cells (C720), kill switch mods.aoc.v617_fix=false; SP-only via lib.mp_gate): ACE WaterSignalService:_on_tick
   (water_signal_service.lua:264-479) re-chunks every changed water and, for each chunk the water LEFT (:352-362),
   schedules the signals whose membership for that water is known -- but never revokes the membership. The signal's
   incremental WaterSignal:_get_water (water_signal.lua:392-448) then keeps the cached component, so water_exists and
   water_surface_level stay positive after the water no longer reaches the signal.

   Fix: a pinned replica of :264-479 with exactly the contract's three edits. `checked` is declared once per changed
   water, right after old_chunks, instead of inside the location branch (the waterfall pass keeps its own). In the
   departed-chunk branch a signal whose membership is known is set to false ONLY when the new-chunk pass did not
   check it: a checked signal was already compared against the whole current water region, so an overlap in another
   current chunk is kept; a nil location leaves `checked` empty and revokes. No query, callback, listener, timer or
   saved field is added; scheduling, waterfalls, reset cadence, change listeners and next-tick callbacks are the
   original's, and every throw propagates where the original throws. MPGate.latched() first -> the captured original.

   V-699 hook (G-1034 narrow phase; owned by v699_nilbucket.lua, gate mods.aoc.v699_fix, default on): the four bucket
   reads (ACE :330/:355/:382/:404) evaluate `pairs(self._signals_by_chunk[chunk_id] or {})` and allocate a new empty
   table for every chunk without a bucket. While the hook is attached, a processed tick whose global `pairs` is still
   the builtin captured below, whose stand-in table is still empty and whose bucket index is a plain table hands a
   nil/false bucket the one private, read-only empty table instead. The same pairs call iterates nothing either way;
   the outer pairs(chunks) walk, every existing bucket, _get_chunks, memberships, revocation, events, callbacks and
   reset are untouched. The tick reports its per-site counts to the hook once, after both chunk passes, when it
   handed out the stand-in or was refused; a tick that throws earlier reports nothing. Without the hook every read is
   `bucket or {}` exactly as before.

   Admission (fail-closed, stock kept): ACE 0.9.6.22; _on_tick, _get_chunks, _update_signal_region (the chunk-bucket
   invariant the departed test relies on) and WaterSignal:_get_water (the consumer of false) at their pinned spans and
   compiled-body hashes; no V-408 census requested or installed (it wraps the same pinned bodies); the live singleton,
   if present, resolves _on_tick to the pinned class slot, is not inside a tick and holds no signal or water-chunk
   state. Memberships learned before install are not swept: a populated service is SKIPPED (restart required).
   Published through lib.txn_install; the sentinel follows the slot.

   Receipt: one bounded `V617 DELIVERED #1` the first time a real (non-cell) tick revokes a true membership the
   original would have kept. Revocations while V617._cell_active is set book cell_revoked.
]]

local MPGate = require 'lib.mp_gate'
local TXN = require 'lib.txn_install'

local V617 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v617'))
-- The replica's own debug row keeps the original's category name.
local wlog = require('lib.quiet_log').wrap(radiant.log.create_logger('water_signal_service'))
local _installed = false
local _c = { calls = 0, revoked = 0, cell_revoked = 0, delegated_mp = 0, delivered = 0, receipt_err = 0, v699_err = 0 }
V617.counters = _c
V617._cell_active = false
V617.orig = nil
V617.fixed = nil

-- V-699 hook state: the builtin pairs as this module saw it at load, the private stand-in for a missing bucket (no
-- write can reach it; the metatable refuses one anyway) and the attached hook, nil while V-699 is off.
local _PAIRS, _NEXT = pairs, next
local _EMPTY = setmetatable({}, { __newindex = function() error('V-699 empty bucket stand-in is read-only', 2) end,
                                  __metatable = false })
local _v699 = nil
V617.V699_HOOK = 1

local ACE_VERSION_LOCK = '0.9.6.22/0.9.6.22b'   -- lib/ace_version.lua decides
local SERVICE = 'stonehearth_ace.services.server.water_signal.water_signal_service'
local SIGNAL = 'stonehearth_ace.components.signals.water_signal'
local WS_FILE = 'stonehearth_ace/services/server/water_signal/water_signal_service.lua'
local W_FILE = 'stonehearth_ace/components/signals/water_signal.lua'
local PINS = {
   on_tick = { WS_FILE, 264, 479, '900c2ebf:8198' },
   get_chunks = { WS_FILE, 483, 500, '395c769b:977' },
   update_signal_region = { WS_FILE, 138, 167, '9dadff87:1066' },
   get_water = { W_FILE, 392, 448, '497ab7d4:1955' },
}
V617.PINS = PINS

function V617.body_hash(fn)
   if type(fn) ~= 'function' or type(string.dump) ~= 'function' then return nil, 'no dump' end
   local ok, d = pcall(require('lib.body_dump').dump, fn)
   if not ok or type(d) ~= 'string' or #d < 21 then return nil, 'dump failed' end
   local sizet = d:byte(9)
   if sizet ~= 4 and sizet ~= 8 then return nil, 'unexpected size_t ' .. tostring(sizet) end
   local len = 0
   for k = sizet, 1, -1 do len = len * 256 + d:byte(12 + k) end
   local body = d:sub(12 + sizet + len + 1)
   if #body == 0 then return nil, 'empty body' end
   local h = 5381
   for k = 1, #body do
      h = (h * 33 + body:byte(k)) % 4294967296
   end
   return string.format('%08x:%d', h, #body)
end

local function _ends_with_path(src, suffix)
   if src == suffix then return true end
   local n = #suffix
   return #src > n and src:sub(-n) == suffix and src:sub(-n - 1, -n - 1) == '/'
end

local function _pin(fn, name)
   local p = PINS[name]
   assert(type(fn) == 'function', name .. ' missing')
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or d.short_src or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   assert(_ends_with_path(src, p[1]) and d.linedefined == p[2] and d.lastlinedefined == p[3],
      name .. ' drifted: ' .. src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   local h, why = V617.body_hash(fn)
   assert(h == p[4], name .. ' body differs: read ' .. tostring(h or why) .. ' pinned ' .. p[4])
end

local function _revoked(signal_id, water_id)
   if V617._cell_active then
      _c.cell_revoked = _c.cell_revoked + 1
      return
   end
   _c.revoked = _c.revoked + 1
   if _c.delivered == 0 then
      _c.delivered = 1
      log:always('V617 DELIVERED #1 signal %s dropped water %s after the water left every chunk the signal is in (the original kept the membership)',
         tostring(signal_id), tostring(water_id))
   end
end

-- ACE water_signal_service.lua:264-479 with the three V-617 edits and the V-699 stand-in marked below.
local function _make_tick(old)
   return function(self, ...)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return old(self, ...)
      end
      _c.calls = _c.calls + 1

      self._processing_on_tick = true

      self._current_tick = (self._current_tick + 1) % self._update_tick_mod

      if self._current_tick % self._update_frequency > 0 then
         self._processing_on_tick = false
         return
      end

      local signals_to_signal = {}
      local next_tick_callbacks
      if next(self._next_tick_callbacks) then
         next_tick_callbacks = self._next_tick_callbacks
         self._next_tick_callbacks = {}
      end

      -- V-699: admitted only while the hook is attached, `pairs` is the captured builtin, the stand-in is empty and the
      -- bucket index is a plain table; a refused tick keeps `or {}` at every read
      local v699 = _v699
      local stand_in = false
      if v699 ~= nil then
         local index = self._signals_by_chunk
         stand_in = pairs == _PAIRS and _NEXT(_EMPTY) == nil and type(index) == 'table' and getmetatable(index) == nil
      end
      local miss_new, miss_left, miss_wf_new, miss_wf_left = 0, 0, 0, 0

      -- first check the volume only changes to see if they should be upgraded to real changes (i.e., volume change was significant)
      for water_id, water in pairs(self._changed_water_volumes) do
         if not self._changed_waters[water_id] and water:was_changed_since_signal() then
            self._changed_waters[water_id] = water
         end
         self._changed_water_volumes[water_id] = nil
      end
      for waterfall_id, waterfall in pairs(self._changed_waterfall_volumes) do
         if not self._changed_waterfalls[waterfall_id] and waterfall:was_changed_since_signal() then
            self._changed_waterfalls[waterfall_id] = waterfall
         end
         self._changed_waterfall_volumes[waterfall_id] = nil
      end

      for water_id, water in pairs(self._changed_waters) do
         radiant.events.trigger_async(radiant.entities.get_entity(water_id), 'stonehearth_ace:water:level_changed', water:get_water_level())

         local old_chunks = self._water_chunks[water_id]
         -- V-617 edit 1: one `checked` per changed water, shared with the departed-chunk pass below
         local checked = {}

         local location = water:get_location()
         if location then
            local water_region = water:get_region():get():translated(location)
            local chunks = self:_get_chunks(water_region)
            -- V-617 edit 2: the original's inner `local checked = {}` is removed here
            self._water_chunks[water_id] = chunks

            for chunk_id, _ in pairs(chunks) do
               local bucket = self._signals_by_chunk[chunk_id]
               if stand_in and not bucket then
                  bucket = _EMPTY   -- V-699 (ACE :330)
                  miss_new = miss_new + 1
               end
               for id, _ in pairs(bucket or {}) do
                  -- only need to check each signal once for each water region, even if it's in multiple chunks
                  if not checked[id] then
                     checked[id] = true
                     local signal = self._signals[id]
                     -- we're just checking water right now, not waterfalls, so only care about those that monitor water
                     if signal.region and signal.monitors_water then
                        local intersects = water._entity:is_valid() and water_region:intersects_region(signal.region)
                        -- if it intersects now, or if it used to intersect and no longer does, signal it
                        if intersects or signal.waters[water_id] then
                           signals_to_signal[id] = signal
                           wlog:debug('signal %s: water %s intersection from %s => %s', signal.id, water_id, tostring(signal.waters[water_id]), intersects)
                           signal.waters[water_id] = intersects
                        end
                     end
                  end
               end
            end
         else
            self._water_chunks[water_id] = nil
         end

         local new_chunks = self._water_chunks[water_id] or {}
         for chunk_id, _ in pairs(old_chunks or {}) do
            if not new_chunks[chunk_id] then
               local bucket = self._signals_by_chunk[chunk_id]
               if stand_in and not bucket then
                  bucket = _EMPTY   -- V-699 (ACE :355)
                  miss_left = miss_left + 1
               end
               for id, _ in pairs(bucket or {}) do
                  local signal = self._signals[id]
                  if signal.waters[water_id] ~= nil then
                     -- V-617 edit 3: unchecked means no current chunk of this water holds the signal
                     if not checked[id] then
                        if signal.waters[water_id] then
                           if not pcall(_revoked, id, water_id) then _c.receipt_err = _c.receipt_err + 1 end
                        end
                        signal.waters[water_id] = false
                     end
                     signals_to_signal[id] = signal
                  end
               end
            end
         end
      end

      for waterfall_id, waterfall in pairs(self._changed_waterfalls) do
         local old_chunks = self._waterfall_chunks[waterfall_id]

         local location = waterfall:get_location()
         if location then
            local waterfall_region = waterfall:get_region():get():translated(location)
            -- waterfalls are 1x1 x/z, and we no longer care about y dimension for chunks
            -- since waterfalls never get moved and their size doesn't change, once their chunks are determined, they don't need to be redetermined
            local chunks = self._waterfall_chunks[waterfall_id]
            if not chunks then
               chunks = self:_get_chunks(waterfall_region)
               self._waterfall_chunks[waterfall_id] = chunks
            end
            local checked = {}

            for chunk_id, _ in pairs(chunks) do
               local bucket = self._signals_by_chunk[chunk_id]
               if stand_in and not bucket then
                  bucket = _EMPTY   -- V-699 (ACE :382)
                  miss_wf_new = miss_wf_new + 1
               end
               for id, _ in pairs(bucket or {}) do
                  if not checked[id] then
                     checked[id] = true
                     local signal = self._signals[id]
                     if signal.region and signal.monitors_waterfall then
                        local intersects = waterfall._entity:is_valid() and waterfall_region:intersects_region(signal.region)
                        -- if it intersects now, or if it used to intersect and no longer does, signal it
                        if intersects or signal.waterfalls[waterfall_id] then
                           signals_to_signal[id] = signal
                           signal.waterfalls[waterfall_id] = intersects
                        end
                     end
                  end
               end
            end
         else
            self._waterfall_chunks[waterfall_id] = nil
         end

         local new_chunks = self._waterfall_chunks[waterfall_id] or {}
         for chunk_id, _ in pairs(old_chunks or {}) do
            if not new_chunks[chunk_id] then
               local bucket = self._signals_by_chunk[chunk_id]
               if stand_in and not bucket then
                  bucket = _EMPTY   -- V-699 (ACE :404)
                  miss_wf_left = miss_wf_left + 1
               end
               for id, _ in pairs(bucket or {}) do
                  local signal = self._signals[id]
                  if signal.waterfalls[waterfall_id] ~= nil then
                     signals_to_signal[id] = signal
                  end
               end
            end
         end
      end

      -- V-699 bookkeeping, once per tick that handed out the stand-in or was refused; it never raises into the tick
      if v699 ~= nil and (not stand_in or miss_new + miss_left + miss_wf_new + miss_wf_left > 0) then
         if not pcall(v699.flush, stand_in, miss_new, miss_left, miss_wf_new, miss_wf_left) then _c.v699_err = _c.v699_err + 1 end
      end

      for _, signal in pairs(signals_to_signal) do
         local entity = signal.entity or radiant.entities.get_entity(signal.entity_id)
         if entity and entity:is_valid() then
            signal.entity = entity
            signal.signal:_on_tick_water_signal(signal.waters, signal.waterfalls)
         end

         for water_id, intersects in pairs(signal.waters) do
            if not intersects then
               signal.waters[water_id] = nil
            end
         end
         for waterfall_id, intersects in pairs(signal.waterfalls) do
            if not intersects then
               signal.waterfalls[waterfall_id] = nil
            end
         end
      end

      if next_tick_callbacks then
         for _, cb_struct in ipairs(next_tick_callbacks) do
            cb_struct.cb(cb_struct.args)
         end
      end

      for water_id, water in pairs(self._changed_waters) do
         water:reset_changed_since_signal()
         self._changed_waters[water_id] = nil
         local listeners = self._water_change_listeners[water_id]
         if listeners then
            local trigger_event = false
            for entity_id, callback_fn in pairs(listeners) do
               if callback_fn == true then
                  trigger_event = true
               else
                  callback_fn(water)
               end
            end
            if trigger_event then
               radiant.events.trigger_async(water, 'stonehearth_ace:water_component:changed')
            end
         end
      end

      for waterfall_id, waterfall in pairs(self._changed_waterfalls) do
         waterfall:reset_changed_since_signal()
         self._changed_waterfalls[waterfall_id] = nil
         local listeners = self._waterfall_change_listeners[waterfall_id]
         if listeners then
            local trigger_event = false
            for entity_id, callback_fn in pairs(listeners) do
               if callback_fn == true then
                  trigger_event = true
               else
                  callback_fn(waterfall)
               end
            end
            if trigger_event then
               radiant.events.trigger_async(waterfall, 'stonehearth_ace:waterfall_component:changed')
            end
         end
      end

      self._processing_on_tick = false
   end
end
V617._make_tick = _make_tick

-- V-699 hook: at most one owner; `hook.flush(admitted, miss_new, miss_left, miss_wf_new, miss_wf_left)`.
function V617.v699_attach(hook)
   assert(type(hook) == 'table' and type(hook.flush) == 'function', 'V-699 hook malformed')
   assert(_v699 == nil, 'V-699 hook already attached')
   _v699 = hook
end

-- Owner-exact: only the attached hook detaches itself.
function V617.v699_detach(hook)
   if _v699 ~= nil and rawequal(_v699, hook) then
      _v699 = nil
      return true
   end
   return false
end

-- The attached hook (or nil), the captured builtin pairs and whether the stand-in is still empty.
function V617.v699_state()
   return _v699, _PAIRS, _NEXT(_EMPTY) == nil
end

-- deps = { service_class, signal_class, version, service (live singleton or nil), fault_arm }
function V617.arm(deps)
   return TXN.run('v617_fix', function(t)
      local C, S = deps.service_class, deps.service
      t:preflight(function()
         assert(require('lib.ace_version').known(deps.version, 'v617_departed'), 'ACE ' .. tostring(deps.version) .. ' != locked ' .. ACE_VERSION_LOCK)
         assert(type(C) == 'table', 'WaterSignalService class missing')
         assert(type(deps.signal_class) == 'table', 'WaterSignal class missing')
         assert(rawget(C, '_sperf_v408') == nil, 'V-408 census wrapper present on the signal service')
         assert(rawget(C, '_aoc_v617') == nil, 'already patched')
         _pin(rawget(C, '_on_tick'), 'on_tick')
         _pin(rawget(C, '_get_chunks'), 'get_chunks')
         _pin(rawget(C, '_update_signal_region'), 'update_signal_region')
         _pin(rawget(deps.signal_class, '_get_water'), 'get_water')
         if S ~= nil then
            assert(type(S) == 'table', 'live water_signal service is not a table')
            assert(rawget(S, '_on_tick') == nil and S._on_tick == rawget(C, '_on_tick'),
               'live water_signal service does not resolve _on_tick to the pinned class slot')
            assert(not S._processing_on_tick, 'live water_signal service is inside a tick')
            assert(type(S._signals) == 'table' and type(S._water_chunks) == 'table', 'live water_signal service is not initialized')
            assert(next(S._signals) == nil and next(S._water_chunks) == nil,
               'live water_signal service already holds signal/water-chunk state (restart required)')
         end
      end)
      local old = rawget(C, '_on_tick')
      local fixed = _make_tick(old)
      t:mut(C, '_on_tick', fixed)
      t:fault('after_on_tick')
      if S ~= nil then
         assert(S._on_tick == fixed, 'live water_signal service does not resolve the published tick')
      end
      t:sentinel(C, '_aoc_v617', true)
      t:commit()
      V617.orig = old
      V617.fixed = fixed
   end, deps.fault_arm)
end

function V617.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v617_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v617_fix', true) == false then
      log:always('PATCH v617_fix SKIPPED (kill switch mods.aoc.v617_fix=false)')
      return
   end
   if radiant.util.get_config('v408_census', false) == true then
      log:always('PATCH v617_fix SKIPPED (v408_census requested: the census wraps the same pinned tick)')
      return
   end
   local ok, err = pcall(function()
      local ace = rawget(_G, 'stonehearth_ace')
      assert(ace, 'ACE not present (vanilla mode)')
      local info = radiant.resources.load_json('/stonehearth_ace/version.json')
      local okA, errA = V617.arm({
         service_class = radiant.mods.require(SERVICE),
         signal_class = radiant.mods.require(SIGNAL),
         version = info and tostring(info.version),
         service = rawget(ace, 'water_signal'),
      })
      assert(okA, errA)
   end)
   log:always('PATCH v617_fix %s', ok and 'INSTALLED (a water that leaves every chunk of a signal revokes its membership; overlap in a current chunk kept; MP delegates to stock)' or ('SKIPPED err=' .. tostring(err)))
   if ok then
      pcall(function() require('lib.perf_counters').register('v617', _c) end)
   end
end

return V617
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 62d6fed2
