--[[
   V-564 (P8; default on since its fix/control cells (C720), kill switch mods.aoc.v564_fix=false; SP-only via lib.mp_gate):
   ACE ExecuteRestockErrand._try_take_errand (execute_restock_errand_action.lua:79-142) and R275's live replica
   (aoc/patches/v275_errand.lua) pass the errand's storage reservation quantity (:116) to fill_backpack_from_items as
   max_items. That quantity is the TOTAL the director reserved (primary + extras, capped by ACE reserve_space), while
   ACE PutAnother._find_path_to_item (ace_put_another...:83-89) reads max_items as the count BEYOND the primary and
   stops only at backpack_count > max_items: a near errand plans one item and one search more than it reserved.

   Fix: inside the existing max_items producer the >= MAX_IGNORE_MAX_ITEMS_DISTANCE branch (MAX_EXTRA_ITEMS) stays, and
   one ELSEIF is added: when both positions are known and the quantity is a positive finite integer, max_items =
   quantity - 1. The downstream > operator, backpack capacity, filters, lease and reservation are untouched; any other
   quantity keeps the original value.

   One producer owner: with R275 installed (default) its replica carries the ELSEIF through one hook bound here once
   (V275._bind_near_cap pins _near_cap's span). With R275 off and ACE's body live, a pinned replica of :79-142 with the
   same ELSEIF and WITHOUT R275's timer change (MPGate first -> the captured ACE original). Any other owner, sequence or
   constant: nothing is installed.

   Receipt: one bounded `V564 DELIVERED #1` the first time the cap stopped a real (non-cell) errand's PutAnother think at
   the reserved total, where the original would have run one more pathfinder search over at least one eligible
   candidate destination. The pending entry is bound to the one produced errand (still live in its director, taken by
   this worker, and the think plans its own cap, storage and extras) and retired by the worker's next take (near or far)
   and once its errand ended or was aborted (G-1022). The observer on the live _find_path_to_item only reads, then
   delegates unchanged.
]]

local MPGate = require 'lib.mp_gate'

local V564 = {}
local _c = { capped = 0, kept = 0, cell_capped = 0, prevented = 0, probe_err = 0, delegated_mp = 0, delivered = 0 }
local _armed = {}   -- worker id -> the one produced errand whose receipt is pending (one record per worker)

-- The ELSEIF body (the caller has already proved both positions); errand == nil is the far branch's retire-only call.
-- Every call first retires the worker's older entry; only a near cap re-arms it, bound to this errand and director.
-- R275 pins this exact span.
local function _near_cap(entity, errand_id, quantity, errand, director)
   if MPGate.latched() then
      if errand ~= nil then _c.delegated_mp = _c.delegated_mp + 1 end
      return quantity
   end
   local ok, wid = pcall(function() return entity:get_id() end)
   if not ok then wid = nil end
   if wid ~= nil then _armed[wid] = nil end
   if errand == nil then
      return quantity
   end
   if type(quantity) ~= 'number' or not (quantity > 0) or quantity == math.huge or quantity % 1 ~= 0 then
      _c.kept = _c.kept + 1
      return quantity
   end
   if V564._cell_active then
      _c.cell_capped = _c.cell_capped + 1
   else
      _c.capped = _c.capped + 1
      if _c.delivered == 0 and wid ~= nil and director ~= nil then
         _armed[wid] = { cap = quantity - 1, total = quantity, errand_id = errand_id, errand = errand, director = director }
      end
   end
   return quantity - 1
end

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v564'))
local _installed = false
V564.counters = _c
V564._cell_active = false
V564.orig = nil
V564.mode = nil
V564._near_cap = _near_cap
V564._armed = _armed

local PINS = {
   ace_take = { 'ai/actions/execute_restock_errand_action.lua', 79, 142, '4e98d099:3303' },
   r275_take = { 'aoc/patches/v275_errand.lua', 111, 202, '16f8714d:5114' },
   ace_find_path = { 'monkey_patches/ace_put_another_restockable_item_into_backpack_action.lua', 70, 218, 'c8307640:5713' },
   f52_find_path = { 'aoc/patches/v090_wins.lua', 44, 72, 'ee59cdf0:1399' },   -- with V-1006's early hand-over
}
V564.PINS = PINS
local EXEC_SEQ = { 'stonehearth:abort_on_event_triggered', 'stonehearth:drop_carrying_now', 'stonehearth:drop_backpack_contents_on_ground',
                   'stonehearth:pickup_item_into_backpack', 'stonehearth:fill_backpack_from_items', 'stonehearth:fill_storage_from_backpack',
                   'stonehearth:call_method' }
local CONSTANTS = { max_extra = 3, ignore_distance = 100, backpack = 8 }

function V564.body_hash(fn)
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

local function _where(fn)
   if type(fn) ~= 'function' then return tostring(fn) end
   local d = debug.getinfo(fn, 'S')
   return tostring(d.source):gsub('^@', ''):gsub('\\', '/'):lower() .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined)
end

local function _matches(fn, p)
   if type(fn) ~= 'function' then return false end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source):gsub('^@', ''):gsub('\\', '/'):lower()
   return src:sub(-#p[1]) == p[1] and d.linedefined == p[2] and d.lastlinedefined == p[3] and V564.body_hash(fn) == p[4]
end

-- ACE execute_restock_errand_action.lua:11-45 (file-local there, needed by the replica below)
local _no_fill_backpack_predicate = function() return true end

local function make_fill_backpack_predicate(player_id, bin)
   if not radiant.entities.exists(bin) then
      return _no_fill_backpack_predicate
   end

   local storage = bin:get_component('stonehearth:storage')
   if storage:get_type() == 'input_crate' then
      local content_valid_function = storage:get_filter_function()
      local inventory = stonehearth.inventory:get_inventory(player_id)
      local exists = radiant.entities.exists
      local priority = storage:get_input_bin_priority()
      return stonehearth.ai:filter_from_key('item_for_input_bin', player_id .. ';' .. priority .. ';' .. storage:get_filter_key(), function(item)
         if not exists(item) then  -- TODO: Why is this even happening?
            return false
         end

         local source = inventory:container_for(item)
         if source then
            local source_storage = source:get_component('stonehearth:storage')
            if source_storage:get_type() == 'input_crate' and source_storage:get_input_bin_priority() >= priority then
               -- if the filter was changed/removed, we do want to move its items to other input bins
               if source_storage:passes(item) then
                  return false
               end
            end
         end

         return content_valid_function(item)
      end)
   end

   return _no_fill_backpack_predicate
end

-- ACE execute_restock_errand_action.lua:79-142 with the V-564 ELSEIF; R275's timer change is deliberately absent.
function V564._ace_take(self, ai, entity, restock_director, work_player_id, maybe_errand_id)
   local errand_id, errand, score = restock_director:take_errand_to_consider(entity, maybe_errand_id)
   if not errand_id then
      return false
   end

   self._started = false
   self._restock_director = restock_director
   self._errand_id = errand_id

   if self._errand_created_listener then
      self._errand_created_listener:destroy()
      self._errand_created_listener = nil
   end

   self._errand_canceled_reject_listener = radiant.events.listen(restock_director, 'stonehearth:restock:errand_canceled', function(errand_id)
         if self._errand_id == errand_id then
            ai:reject()
         end
      end)
   self._errand_started_reject_listener = radiant.events.listen(restock_director, 'stonehearth:restock:errand_started', function(errand_id, starting_entity)
         if self._errand_id == errand_id and starting_entity ~= entity then
            -- Someone else successfully started it.
            ai:reject()
         end
      end)

   -- Errands fail if they are valid but thinking doesn't finish in some time.
   -- Ideally, this would never happen, but this should catch unexpected issues with reachability or races.
   self._errand_timeout_timer = stonehearth.calendar:set_timer('errand consider timeout', stonehearth.constants.inventory.restock_director.MAX_CONSIDER_DURATION_MS, function()
         restock_director:mark_errand_failed(errand_id)  -- The ensuing cancel event will cause a reject().
      end)

   -- if the main item is pretty far away from the storage, don't cap the max items
   -- they may be getting brought from far out of town, and it's better they drop them in town to get restocked further
   -- also, by the time they bring them into town, there might be extra space in the destination storage
   -- nearby items (e.g., fuel or input bins getting stocked from containers) will still be capped to avoid excessive hauling
   local max_items = errand.storage_space_lease.quantity
   local inventory = stonehearth.inventory:get_inventory(errand.main_item)
   local container = inventory and inventory:container_for(errand.main_item)
   local main_item_location = container and radiant.entities.get_world_grid_location(container) or radiant.entities.get_world_grid_location(errand.main_item)
   local storage_location = radiant.entities.get_world_grid_location(errand.storage)
   local min_distance_sq = stonehearth.constants.inventory.MAX_IGNORE_MAX_ITEMS_DISTANCE * stonehearth.constants.inventory.MAX_IGNORE_MAX_ITEMS_DISTANCE
   if main_item_location and storage_location and main_item_location:distance_to_squared(storage_location) >= min_distance_sq then
      max_items = stonehearth.constants.inventory.restock_director.MAX_EXTRA_ITEMS
      _near_cap(entity, errand_id, nil)   -- V-564: a far errand retires the worker's armed receipt
   elseif main_item_location and storage_location then
      max_items = _near_cap(entity, errand_id, max_items, errand, restock_director)   -- V-564
   end

   ai:set_utility(score)
   ai:set_think_output({
      errand_id = errand_id,
      restock_director = restock_director,
      filter_fn = errand.filter_fn,
      storage = errand.storage,
      main_item = errand.main_item,
      extra_items = errand.extra_items,
      max_items = max_items,
      owner_player_id = work_player_id,
      fill_backpack_filter_fn = make_fill_backpack_predicate(work_player_id, errand.storage),
   })

   ai:set_debug_progress('executing errand ' .. errand_id)

   return true
end

-- Read-only mirror of ACE ok_to_pickup and destination selection (ace_put_another...:102-164): how many destinations
-- the original's pathfinder would have been given. Receipt evidence only; never changes what the action does.
local function _destinations(ai, entity, args)
   local ai_service = stonehearth.ai
   local self_reserved = ai.CURRENT.self_reserved
   local inventory = stonehearth.inventory:get_inventory(entity:get_player_id())
   local n = 0
   for _, entry in ipairs(args.candidates) do
      local item = entry.entity or entry
      if ai_service:can_acquire_ai_lease(item, entity, args.owner_player_id) and not self_reserved[item:get_id()] then
         local efc = item:get_component('stonehearth:entity_forms')
         if not (efc and not efc:get_should_restock()) and (not args.filter_fn or args.filter_fn(item)) then
            if radiant.entities.exists_in_world(item) then
               n = n + 1
            else
               local container = inventory and inventory:container_for(item)
               if container and radiant.entities.exists_in_world(container) then
                  n = n + 1
               end
            end
         end
      end
      if n >= 4 then
         break
      end
   end
   return n
end

-- The entry is live while its errand is still in its director and taken by this worker (a given-up, finished or
-- failed errand is not).
local function _live(rec, wid)
   local e = rec.errand
   if not rawequal(rec.director._errands[rec.errand_id], e) then return false end
   local ex = e.executor
   return ex ~= nil and ex:get_id() == wid
end

-- This think plans the armed errand itself: its cap, its storage and its extra items in order.
local function _bound(rec, args)
   local e = rec.errand
   if args.max_items ~= rec.cap or args.storage == nil or args.storage:get_id() ~= e.storage:get_id() then return false end
   local c, n = args.candidates, 0
   if type(c) ~= 'table' then return false end
   for i, item in ipairs(e.extra_items) do
      local a = c[i]
      a = a and (a.entity or a)
      if a == nil or a:get_id() ~= item:get_id() then return false end
      n = i
   end
   return c[n + 1] == nil
end

-- Before the original runs: did the V-564 cap stop this think of the armed errand where the original would have searched?
local function _probe(ai, entity, args)
   local id = entity:get_id()
   local rec = _armed[id]
   if rec == nil then
      return
   end
   if not _live(rec, id) then
      _armed[id] = nil   -- its errand ended or was aborted: retired
      return
   end
   if not _bound(rec, args) then
      return   -- another think of this worker; the entry waits for its own errand
   end
   local storage = ai.CURRENT.storage
   if not storage or storage.full or args.reserve_space then
      return
   end
   if radiant.size(storage.items) ~= rec.total then
      return   -- the cap is not what stops this think (still below it, or the original would stop too)
   end
   _armed[id] = nil
   local n = _destinations(ai, entity, args)
   if n > 0 then
      _c.prevented = _c.prevented + 1
      if _c.delivered == 0 then
         _c.delivered = 1
         for k in pairs(_armed) do _armed[k] = nil end
         log:always('V564 DELIVERED #1 restock errand %s stopped at its reserved total of %d items; the original would have run one more search over %d candidate destination(s)', tostring(rec.errand_id), rec.total, n)
      end
   end
end

function V564._wrap(cls)
   local old = rawget(cls, '_try_take_errand')
   V564.orig = old
   cls._try_take_errand = function(self, ai, entity, restock_director, work_player_id, maybe_errand_id)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return old(self, ai, entity, restock_director, work_player_id, maybe_errand_id)
      end
      return V564._ace_take(self, ai, entity, restock_director, work_player_id, maybe_errand_id)
   end
end

function V564._observe(PA)
   local old = rawget(PA, '_find_path_to_item')
   PA._aoc_v564 = true
   PA._find_path_to_item = function(self, ai, entity, args)
      if MPGate.latched() then
         return old(self, ai, entity, args)
      end
      if _c.delivered == 0 and next(_armed) ~= nil then
         local ok = pcall(_probe, ai, entity, args)
         if not ok then
            _c.probe_err = _c.probe_err + 1
         end
      end
      return old(self, ai, entity, args)
   end
end

local function _check_sequence(factory, names)
   local seq = type(factory) == 'table' and rawget(factory, '_activity_sequence')
   assert(type(seq) == 'table' and #seq == #names, 'compound sequence changed')
   for i, name in ipairs(names) do
      assert(type(seq[i]) == 'table' and seq[i].name == name, 'compound step ' .. i .. ' is not ' .. name)
   end
   return seq
end

local function _whole(v, lo, hi)
   return type(v) == 'number' and v >= lo and v <= hi and v % 1 == 0
end

local function _install()
   local consts = stonehearth.constants
   local inv = consts and consts.inventory
   local rd = inv and inv.restock_director
   local max_extra = rd and rd.MAX_EXTRA_ITEMS
   local ignore = inv and inv.MAX_IGNORE_MAX_ITEMS_DISTANCE
   local capacity = consts and consts.backpack and consts.backpack.MAX_CAPACITY
   -- V-1270 (mods.aoc.v1270_fix, default on; false = only the game's own three values, as before). The cap is the
   -- reserved total minus the primary whatever these constants are: the errand's quantity, the far branch and the
   -- compound's put-another steps all read them live, and the ELSEIF reads none of them. A mod that only gives them
   -- other values (Big Backpacks: 25 extra items and capacity 25; the fix was off at 26 % of the players' installs for
   -- this alone) no longer switches the fix off. They must be whole numbers in a sane range, and the fill compound
   -- must still hold capacity - 1 put-another steps that forward max_items (checked below against the live value).
   V564.live_constants = radiant.util.get_config('v1270_fix', true) ~= false
   if V564.live_constants then
      assert(_whole(max_extra, 1, 500) and type(ignore) == 'number' and ignore > 0 and ignore < math.huge and _whole(capacity, 2, 500),
         'restock cap constants are not usable: ' .. tostring(max_extra) .. ', ' .. tostring(ignore) .. ', ' .. tostring(capacity))
   else
      assert(max_extra == CONSTANTS.max_extra and ignore == CONSTANTS.ignore_distance and capacity == CONSTANTS.backpack,
         'restock cap constants changed')
   end
   V564.constants = { max_extra = max_extra, ignore_distance = ignore, backpack = capacity }

   local factory = radiant.mods.require('stonehearth.ai.actions.execute_restock_errand_action')
   assert(type(factory) == 'table', 'errand factory missing')
   local cls = rawget(factory, '_base_action')
   assert(type(cls) == 'table', 'errand class missing')
   assert(rawget(cls, '_aoc_v564') == nil, 'already patched')
   local seq = _check_sequence(factory, EXEC_SEQ)
   local fill_args = seq[5].args
   assert(type(fill_args) == 'table' and fill_args.max_items ~= nil and fill_args.candidates ~= nil and fill_args.reserve_space == false,
      'fill_backpack_from_items arguments changed')
   local fill = radiant.mods.require('stonehearth.ai.actions.fill_backpack_from_items_action')
   local put_seq = {}
   for i = 1, capacity - 1 do put_seq[i] = 'stonehearth:put_another_restockable_item_into_backpack' end
   for _, step in ipairs(_check_sequence(fill, put_seq)) do
      assert(type(step.args) == 'table' and step.args.max_items ~= nil, 'put_another max_items not forwarded')
   end

   local PA = radiant.mods.require('stonehearth.ai.actions.put_another_restockable_item_into_backpack_action')
   assert(type(PA) == 'table', 'PutAnother missing')
   assert(rawget(PA, '_aoc_v564') == nil, 'PutAnother already observed')
   local live_find = rawget(PA, '_find_path_to_item')
   assert(_matches(live_find, PINS.ace_find_path)
      or (_matches(live_find, PINS.f52_find_path) and _matches(rawget(PA, '_sperf_old__find_path_to_item'), PINS.ace_find_path)),
      'unknown _find_path_to_item owner: ' .. _where(live_find))

   local live_take = rawget(cls, '_try_take_errand')
   local mode, V275 = nil, nil
   if _matches(live_take, PINS.ace_take) then
      mode = 'ace'
   elseif _matches(live_take, PINS.r275_take) then
      mode = 'r275'
      V275 = require('patches.v275_errand')
      assert(type(V275) == 'table' and type(V275._bind_near_cap) == 'function', 'R275 near-cap seam missing')
   else
      error('unknown _try_take_errand owner: ' .. _where(live_take) .. ' hash ' .. tostring(V564.body_hash(live_take)))
   end

   -- Everything is checked. R275's binding is its single atomic write; the class writes cannot fail.
   if mode == 'r275' then
      V275._bind_near_cap(_near_cap)
      V564.orig = live_take
   else
      V564._wrap(cls)
   end
   cls._aoc_v564 = mode
   V564._observe(PA)
   V564.mode = mode
end

function V564.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v564_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v564_fix', true) == false then
      log:always('PATCH v564_fix SKIPPED (kill switch mods.aoc.v564_fix=false)')
      return
   end
   if rawget(_G, 'stonehearth_ace') == nil then
      log:always('PATCH v564_fix SKIPPED (ACE not present)')
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v564_fix %s', ok and ('INSTALLED (near restock errands cap their extra pickups at the reserved total minus the primary; producer=' .. tostring(V564.mode) .. '; MP delegates to stock)') or ('SKIPPED err=' .. tostring(err)))
   local k = V564.constants
   if radiant.util.get_config('v1270_fix', true) == false then
      log:always('PATCH v1270_fix SKIPPED (kill switch mods.aoc.v1270_fix=false: V-564 installs only with the game\'s own restock constants)')
   elseif ok and k then
      log:always('PATCH v1270_fix INSTALLED (V-564 reads the restock constants as they are: %s extra items, capacity %s%s)', tostring(k.max_extra),
         tostring(k.backpack), (k.max_extra == CONSTANTS.max_extra and k.backpack == CONSTANTS.backpack and k.ignore_distance == CONSTANTS.ignore_distance)
            and ', the game\'s own values' or ', changed by a mod')
   else
      log:always('PATCH v1270_fix SKIPPED (it runs inside v564_fix, which did not install)')
   end
   if ok then
      pcall(function() require('lib.perf_counters').register('v564', _c) end)
   end
end

return V564
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 58d0c12f
