--[[
   Low-risk Lua hot-path optimizations.

   Empty reconsider batches return before allocation, while non-empty batches
   preserve callback order and payloads. ACE-owned replicas are version-locked.
]]

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('luaopt'))

local LuaOptimizations = {}

local _installed = false

local ACE_VERSION_LOCK = '0.9.6.22/0.9.6.22b'   -- lib/ace_version.lua decides

-- V-421 is retired: since ACE 0.9.6.22 reconsider_entity asks for 'stonehearth:stockpile' itself
-- (ace_ai_service.lua:26), so the replica below carries ACE's literal and no switch can bring the old typo back.

local _aoc_pin_name; local function _fix(name, fn)   -- _aoc_pin_name: the fix being installed, for its code pins (lib/ace_pins.lua)
   _aoc_pin_name = name; local ok, err = pcall(fn); _aoc_pin_name = nil; require('lib.ace_pins').finish(name)
   if ok then
      log:always('PATCH %s INSTALLED', name)
      return true
   else
      log:always('PATCH %s SKIPPED err=%s', name, tostring(err))
   end
end

--[[
   V-1071 (kill switch mods.aoc.v1071_fix=false, default on; MPGate first). Stock AiService:_call_reconsider_callbacks
   (ai_service.lua:130-163) copies every registered callback into a new array on each non-empty round (:137-140) so
   that a callback may register or unregister during the round. Under o1's early-out the pinned stock body is
   replaced by a replica that differs only there: it keeps the array it built and uses it again while the registry
   provably holds the same entries in the same order, and builds a new one otherwise. An array is never changed after
   it is built, so a round keeps its own snapshot exactly as stock's copy does.

   Why the registry is known to be the same: its only writers are on_reconsider_entity (:460-471: the insert, and the
   removal in the Destructor it returns) and the initialisation (:82). The pinned on_reconsider_entity is replaced by
   a replica whose insert and removal drop the kept array. Entries the replica did not register (made before the
   install, or by the original in a latched session) are watched by identity before every reuse; a registration that
   passed the replica by shows in stock's own id counter and makes every entry watched again. radiant's Destructor
   is bound by behaviour at install to run its callback once, so a watched entry's removal is a single write, and an
   unchanged Lua table iterates in the same order. A registry table swapped for another while entries the replica
   did not make are outstanding ends the reuse for that service (stock's copy every round from then on). Not
   covered: code that writes into the registry table directly (nothing in stock or ACE does; after :82 they do not
   replace it either).

   Inputs the replicas do not model (a registry, pending set or id counter of another type) go to the original
   before any write, so their errors are the original's. An error raised later by one of the replicas' own
   expressions names this file. Counters v1071_reused / v1071_built; one bounded `V1071 DELIVERED #1`.

   Addendum 2026-12-09 (under v1071_fix): o1's empty round no longer forwards the empty set to
   _radiant.sim.reconsider_entities. The engine's body (FUN_18077d950, read in the native library) walks every
   receiver it holds and, per receiver, copies a shared handle and builds a table iterator that yields nothing (FUN_180748da0)
   before releasing both; with no entry nothing reaches a receiver and no state changes. The sampled empty rounds were
   27 samples in 12 minutes on Ottoman (2026-12-09), about 0.4 % of the server's work. MP latched and v1071_fix=false
   forward the set as before. Counter v1071_empty_skipped; one bounded `V1071 DELIVERED #2` outside cells.
]]
local MPGate = require 'lib.mp_gate'

local AIF = 'stonehearth/services/server/ai/ai_service.lua'
local V1071 = {
   -- { file suffix, first line, last line, compiled-body hash (patches.thought_icon_guard.body_hash) }
   PINS = {
      call = { AIF, 130, 163, '87e21f8c:1565' },
      register = { AIF, 460, 471, '5306d0df:570' },
   },
   counters = { reused = 0, built = 0, rewatched = 0, copy_only = 0, mp = 0, shape = 0, delivered = 0, thunked = 0,
                empty_skipped = 0, empty_delivered = 0 },
   _cell_active = false,
}
LuaOptimizations.v1071 = V1071

local _c1071 = V1071.counters
local ORIG_CALL, ORIG_REG = nil, nil
local _reuse_seen = false
-- V-1072 (mods.aoc.v1072_fix, default on, inside this replica): one call-local thunk per round instead of a new
-- protected closure per delivery
local _thunk_on = false
-- AiService instance -> { registry, next_id, ids, entries, snap, copy_only }: `snap` is the kept array (nil: build
-- one), `ids` and `entries` the watched entries, `next_id` the id counter as the replica last left it
local _states = setmetatable({}, { __mode = 'k' })

local function _reuse_receipt(count)
   if V1071._cell_active then return end
   _reuse_seen = true
   _c1071.delivered = 1
   pcall(function() log:always('V1071 DELIVERED #1 a reconsider round used the callback array of an earlier round (%d callbacks) instead of copying the registry', count) end)
end

-- A state in which every entry the registry holds now is watched: none of them is known to be the replica's.
-- `prev` is the state it replaces. A registry table that was swapped for another leaves the Destructors of its
-- entries behind; one the replica did not make would later write a key the new table does not hold, which can
-- reorder that table unseen. With such an entry outstanding every later round copies, as stock does (copy_only).
local function _watch_all(self, registry, prev)
   local ids, entries, count = {}, {}, 0
   for id, entry in pairs(registry) do
      count = count + 1
      ids[count], entries[count] = id, entry
   end
   local copy_only = prev ~= nil and (prev.copy_only or (prev.registry ~= registry and #prev.ids > 0)) or false
   local st = { registry = registry, next_id = self._next_reconsider_callback_id, ids = ids, entries = entries, snap = nil,
                copy_only = copy_only }
   _states[self] = st
   _c1071.rewatched = _c1071.rewatched + 1
   if copy_only then _c1071.copy_only = 1 end
   return st
end

-- The round's callback array: the kept one while nothing can have changed, else stock's own copy (:137-140).
local function _snapshot(self, registry)
   local st = _states[self]
   if st == nil or st.registry ~= registry or st.next_id ~= self._next_reconsider_callback_id then
      -- nothing known yet, a swapped registry, or a registration that passed the replica by
      st = _watch_all(self, registry, st)
   else
      local ids, entries = st.ids, st.entries
      local watched = #ids
      local kept = st.snap
      if kept ~= nil then
         local same = true
         for k = 1, watched do
            if registry[ids[k]] ~= entries[k] then
               same = false
               break
            end
         end
         if same then
            _c1071.reused = _c1071.reused + 1
            if not _reuse_seen then _reuse_receipt(#kept) end
            return kept
         end
      end
      if not st.copy_only then
         -- watched entries that are gone need no more watching (the two lists are packed in place)
         local count = 0
         for k = 1, watched do
            local id, entry = ids[k], entries[k]
            if registry[id] == entry then
               count = count + 1
               ids[count], entries[count] = id, entry
            end
         end
         for k = watched, count + 1, -1 do
            ids[k], entries[k] = nil, nil
         end
      end
   end
   local reconsider_callbacks = {}
   for _, entry in pairs(registry) do
      table.insert(reconsider_callbacks, entry.callback)
   end
   if not st.copy_only then st.snap = reconsider_callbacks end
   _c1071.built = _c1071.built + 1
   return reconsider_callbacks
end

-- Replica of ai_service.lua:130-163; only the callback array (:137-140) comes from _snapshot.
local function _call_reconsider_callbacks(self)
   if MPGate.latched() then
      _c1071.mp = _c1071.mp + 1
      return ORIG_CALL(self)
   end
   local registry = self._reconsider_callbacks
   if type(registry) ~= 'table' or type(self._reconsidered_entities) ~= 'table'
      or type(self._single_entity_reconsider_callbacks) ~= 'table' then
      _c1071.shape = _c1071.shape + 1
      return ORIG_CALL(self)
   end

   -- fire all the reconsider callbacks
   local reconsidered = self._reconsidered_entities
   self._reconsidered_entities = {}

   local reconsider_callbacks = _snapshot(self, registry)

   -- V-1072: Lua 5.1's xpcall takes no arguments, so stock makes a closure for every protected delivery; one thunk per
   -- call reads the delivery's callback and message set just before its xpcall (a nested round has its own locals, so
   -- the same xpcall count, order and error path)
   local cur_cb, cur_msg = nil, nil
   local thunk = _thunk_on and function() cur_cb(cur_msg) end or nil
   for id, msg in pairs(reconsidered) do
      -- All-entity callbacks
      if msg.entity and msg.entity:is_valid() then
         for i = 1, #reconsider_callbacks do
            if thunk then
               cur_cb, cur_msg = reconsider_callbacks[i], msg
               _c1071.thunked = _c1071.thunked + 1
               radiant.xpcall(thunk)
            else
               radiant.xpcall(function()
                     reconsider_callbacks[i](msg)
                  end)
            end
         end
      end
      -- Specific entity callbacks.
      local entity_callbacks = self._single_entity_reconsider_callbacks[id]
      if entity_callbacks ~= nil then
         for fn in pairs(entity_callbacks) do
            fn()
         end
      end
   end

   _radiant.sim.reconsider_entities(reconsidered)
end
V1071._call = _call_reconsider_callbacks

-- Replica of ai_service.lua:460-471; the insert and the removal also drop the kept array.
local function _on_reconsider_entity(self, reason, callback)
   if MPGate.latched() then
      return ORIG_REG(self, reason, callback)
   end
   local registry = self._reconsider_callbacks
   if type(registry) ~= 'table' or type(self._next_reconsider_callback_id) ~= 'number' then
      _c1071.shape = _c1071.shape + 1
      return ORIG_REG(self, reason, callback)
   end
   -- before the insert, so that only entries the replica did not make are watched
   local st = _states[self]
   if st == nil or st.registry ~= registry then
      st = _watch_all(self, registry, st)
   end

   local id = self._next_reconsider_callback_id
   self._next_reconsider_callback_id = self._next_reconsider_callback_id + 1

   self._reconsider_callbacks[id] = {
      reason = reason,
      callback = callback,
   }
   st.snap = nil
   -- an id counter someone else moved stays behind, and the next round then watches every entry again
   if st.next_id == id then st.next_id = id + 1 end
   return radiant.lib.Destructor(function()
         self._reconsider_callbacks[id] = nil
         local now = _states[self]
         if now ~= nil then now.snap = nil end
      end)
end
V1071._register = _on_reconsider_entity

local function _pinned(fn, pin, body_hash)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   local h = body_hash(fn)
   if src:sub(-#pin[1]) == pin[1] and d.linedefined == pin[2] and d.lastlinedefined == pin[3] and h == pin[4] then return true end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(h)
end

-- numbers for tests and the cell: watched entries, whether an array is kept and its length
function V1071.state(self)
   local st = _states[self]
   if st == nil then return { has_state = 0, watched = 0, kept = 0, size = 0 } end
   return { has_state = 1, watched = #st.ids, kept = st.snap ~= nil and 1 or 0, size = st.snap ~= nil and #st.snap or 0 }
end

-- Called by o1 before it wraps: returns the replica o1 should run for a non-empty round, or nil (the body found).
function V1071.install(AiService)
   if radiant.util.get_config('v1071_fix', true) == false then
      log:always('PATCH v1071_fix SKIPPED (kill switch mods.aoc.v1071_fix=false)')
      return nil
   end
   local ok, err = pcall(function()
      assert(rawget(AiService, '_aoc_v1071') == nil, 'already installed')
      local TIG = require 'patches.thought_icon_guard'
      local call, register = rawget(AiService, '_call_reconsider_callbacks'), rawget(AiService, 'on_reconsider_entity')
      local ok1, why1 = _pinned(call, V1071.PINS.call, TIG.body_hash)
      assert(ok1, '_call_reconsider_callbacks is not the pinned stock body: ' .. tostring(why1))
      local ok2, why2 = _pinned(register, V1071.PINS.register, TIG.body_hash)
      assert(ok2, 'on_reconsider_entity is not the pinned stock body: ' .. tostring(why2))
      -- a Destructor destroyed twice must run its callback once (the watch on entries the replica did not make)
      local runs = 0
      local probe = radiant.lib.Destructor(function() runs = runs + 1 end)
      probe:destroy()
      probe:destroy()
      assert(runs == 1, 'radiant.lib.Destructor ran its callback ' .. tostring(runs) .. ' times for two destroys')
      -- every check above precedes the first write to the class
      ORIG_CALL, ORIG_REG = call, register
      rawset(AiService, '_aoc_v1071', true)
      AiService.on_reconsider_entity = _on_reconsider_entity
   end)
   if not ok then
      log:always('PATCH v1071_fix SKIPPED err=%s', tostring(err))
      return nil
   end
   -- the live service's entries of this moment are the ones the replica did not make; without the service here the
   -- same state is made at the replicas' first call
   pcall(function()
      local sh = rawget(_G, 'stonehearth')
      local svc = type(sh) == 'table' and sh.ai or nil
      if type(svc) == 'table' and svc.on_reconsider_entity == _on_reconsider_entity and type(svc._reconsider_callbacks) == 'table' then
         _watch_all(svc, svc._reconsider_callbacks, nil)
      end
   end)
   pcall(function() require('lib.perf_counters').register('v1071', _c1071) end)
   if radiant.util.get_config('v1072_fix', true) == false then
      log:always('PATCH v1072_fix SKIPPED (kill switch mods.aoc.v1072_fix=false)')
   else
      _thunk_on = true
      log:always('PATCH v1072_fix INSTALLED (a reconsider round hands its deliveries to one thunk instead of a new protected closure each; inside the V-1071 replica; MP runs stock)')
   end
   log:always('PATCH v1071_fix INSTALLED (a reconsider round uses its callback array again while the registry is unchanged; replicas of the pinned AiService._call_reconsider_callbacks and on_reconsider_entity under o1; MP runs stock)')
   return _call_reconsider_callbacks
end

local function _o1_reconsider_early_out()
   local AiService = require 'stonehearth.services.server.ai.ai_service'
   assert(type(AiService._call_reconsider_callbacks) == 'function', '_call_reconsider_callbacks missing')
   -- V-1071: over the pinned stock bodies a non-empty round goes to the replica; otherwise to the body found here
   local old_call = V1071.install(AiService) or AiService._call_reconsider_callbacks
   -- V-1071 addendum (header): the engine changes nothing for an empty set
   local skip_empty = radiant.util.get_config('v1071_fix', true) ~= false
   AiService._call_reconsider_callbacks = function(self)
      if next(self._reconsidered_entities) == nil then
         -- nothing reconsidered this loop: skip the callback-array rebuild
         if skip_empty and not MPGate.latched() then
            _c1071.empty_skipped = _c1071.empty_skipped + 1
            if _c1071.empty_delivered == 0 and not V1071._cell_active then
               _c1071.empty_delivered = 1
               pcall(function() log:always('V1071 DELIVERED #2 a reconsider round with nothing reconsidered did not call the engine') end)
            end
            return
         end
         _radiant.sim.reconsider_entities(self._reconsidered_entities)
         return
      end
      return old_call(self)
   end
end

local function _o2_reconsider_entity_no_eager_log()
   local ace = rawget(_G, 'stonehearth_ace')
   assert(ace, 'ACE missing')

   assert(rawget(_G, 'stonehearth_ace'), 'ACE not present (vanilla mode)')
   local info = radiant.resources.load_json('/stonehearth_ace/version.json')
   local version = info and tostring(info.version)
   assert(require('lib.ace_version').known(version, _aoc_pin_name),
      string.format('ACE version %s != locked %s -- replica may be stale, refusing', version, ACE_VERSION_LOCK))

   local AiService = require 'stonehearth.services.server.ai.ai_service'
   assert(type(AiService.reconsider_entity) == 'function', 'reconsider_entity missing')
   assert(type(AiService._add_reconsidered_entity) == 'function', '_add_reconsidered_entity missing')

   -- Byte-faithful replica of ace_ai_service.lua:5-44 without the eager
   -- tostring log (ACE 0.9.6.22's body, with its corrected stockpile literal).
   AiService.reconsider_entity = function(self, entity, reason, reconsider_parent)
      if not entity or not entity:is_valid() then
         return
      end

      self:_add_reconsidered_entity(entity, reason)

      local player_id = radiant.entities.get_player_id(entity)
      if player_id and player_id ~= '' then
         local inventory = stonehearth.inventory:get_inventory(player_id)
         if inventory and inventory:is_initialized() then
            local container = inventory:container_for(entity)
            if container then
               local is_stockpile = container:get_component('stonehearth:stockpile')
               if not is_stockpile then
                  local storage_comp = container:get_component('stonehearth:storage')
                  if storage_comp then
                     storage_comp:reconsider_entity_in_filter_caches(entity:get_id(), entity)
                  end
                  self:_add_reconsidered_entity(container, reason .. '(also triggering container)')
               end
            end
         end
      end

      if reconsider_parent then
         local parent = radiant.entities.get_parent(entity)
         if parent and parent:get_id() ~= radiant._root_entity_id then
            self:_add_reconsidered_entity(parent, reason .. '(reconsider_parent)')
         end
      end
   end
end

function LuaOptimizations.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true

   log:always('lua-optimization bundle installing (%s)', tostring(ctx))
   _fix('o1_reconsider_early_out', _o1_reconsider_early_out)
   if rawget(_G, 'stonehearth_ace') then
      local o2_ok = _fix('o2_reconsider_no_eager_log', _o2_reconsider_entity_no_eager_log)

      -- V-421: read the gate once, after the body is in place. An
      -- unknown ACE version or a foreign wrapper already sent o2 to
      -- SKIPPED above, and then the stock typo stands untouched.
      -- G-678 p2 DEFAULT-GO: default ON (80/80 dropped-only carriers
      -- over fresh+loaded worlds, F5x3); explicit false still disables.
      -- G-679 p1: BOTH the component switch and the INSTALLED row are
      -- gated on o2_ok -- when the replica failed, the fix owns no
      -- live body and must say so instead of reporting success.
      -- V-421 is retired with ACE 0.9.6.22: the replica carries ACE's corrected literal, no row and no switch.

      -- V-421 natural-event ledger (gate v421_natural, default OFF).
      -- Read-only wrapper over the o2 body just installed above; it
      -- pre-reads the same container/component surfaces the branch will
      -- see and counts them, then forwards verbatim. It answers the
      -- open natural axes: do real add/remove/move events reach the
      -- branch, and how often is the container an actual stockpile
      -- (the case the fixed literal exempts). Only wraps our own o2
      -- body -- a foreign reconsider_entity is left untouched.
      if o2_ok and radiant.util.get_config('v421_natural', false) == true then
         local AiService = require 'stonehearth.services.server.ai.ai_service'
         local inner = AiService.reconsider_entity
         local n = { calls = 0, container = 0, stockpile = 0, nonstock = 0,
                     r_add = 0, r_remove = 0, r_move = 0, r_other = 0 }
         local samples, sample_n = {}, 0
         AiService.reconsider_entity = function(self, entity, reason, reconsider_parent)
            n.calls = n.calls + 1
            local rs = tostring(reason or ''):lower()
            if rs:find('remov', 1, true) then n.r_remove = n.r_remove + 1
            elseif rs:find('add', 1, true) then n.r_add = n.r_add + 1
            elseif rs:find('mov', 1, true) then n.r_move = n.r_move + 1
            else
               n.r_other = n.r_other + 1
               if sample_n < 8 and not samples[rs] then
                  samples[rs] = true
                  sample_n = sample_n + 1
                  log:always('V421NATURAL reason-sample #%d %s', sample_n, rs)
               end
            end
            pcall(function()
               if entity and entity:is_valid() then
                  local player_id = radiant.entities.get_player_id(entity)
                  if player_id and player_id ~= '' then
                     local inventory = stonehearth.inventory:get_inventory(player_id)
                     if inventory and inventory:is_initialized() then
                        local container = inventory:container_for(entity)
                        if container then
                           n.container = n.container + 1
                           if container:get_component('stonehearth:stockpile') then
                              n.stockpile = n.stockpile + 1
                           else
                              n.nonstock = n.nonstock + 1
                           end
                        end
                     end
                  end
               end
            end)
            return inner(self, entity, reason, reconsider_parent)
         end
         local function row(tag)
            log:always('V421NATURAL %s calls=%d container=%d stockpile=%d nonstock=%d add=%d remove=%d move=%d other=%d component=%s',
               tag, n.calls, n.container, n.stockpile, n.nonstock,
               n.r_add, n.r_remove, n.r_move, n.r_other, 'stonehearth:stockpile')
         end
         log:always('PATCH v421_natural INSTALLED (record-only reconsider ledger)')
         row('BASELINE')
         radiant.events.listen_once(radiant, 'aoc:benchmark:complete', function()
            row('FINAL')
         end)
      end
   end
end

return LuaOptimizations
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 09c2670a
