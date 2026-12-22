--[[
   Server caches for crafting, item search, and pathfinding.

   Cache keys include every behavior-relevant input. Native search ownership
   remains with the original lifecycle, and ACE replicas are version-locked.
]]

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v130'))

local V130 = {}
-- V-599 (G913/G983): the private subscription-handoff seam. patches/v599_handoff.lua sets 	ake in its transactional
-- install; while it is nil every caller runs the unchanged body below.
local _v599 = { take = nil }
V130._v599 = _v599

local _installed = false
local ACE_VERSION_LOCK = '0.9.6.22/0.9.6.22b'   -- lib/ace_version.lua decides

-- Three-state lease key: stock builds its search_key with
-- tostring(ignore_leases), so nil and false are SEPARATE searches
-- (pathfinder_component.lua:165-188). A plain `or false` merged them,
-- letting a merged search keep the first caller's owner_player_id/
-- exhausted_cb and share callback/teardown lifetime where stock made
-- two. The sentinel keeps nil representable as a table key.
local LEASE_KEY_NIL = {}
local function _lease_key(ignore_leases)
   if ignore_leases == nil then
      return LEASE_KEY_NIL
   end
   return ignore_leases
end
-- Read-only export so the K6 parity cell can address the exact bucket
-- coordinates without duplicating the key rule.
V130._lease_key_for_fixture = _lease_key

-- V-302 adoption: every installer is a transaction body; a mid-body
-- failure rolls all of its slots back to stock before SKIPPED logs.
local TXN = require 'lib.txn_install'
local REG = require 'lib.txn_registry'

local _aoc_pin_name; local function _fix(name, body)   -- _aoc_pin_name: the fix being installed, for its code pins (lib/ace_pins.lua)
   _aoc_pin_name = name; local ok, err = TXN.run(name, body); _aoc_pin_name = nil; require('lib.ace_pins').finish(name)
   if ok then
      log:always('PATCH %s INSTALLED', name)
   elseif type(err) == 'string' and err:find('!= locked', 1, true) then
      log:always('PATCH %s SKIPPED (VERSION_LOCK) err=%s', name, tostring(err))
   else
      log:always('PATCH %s SKIPPED err=%s', name, tostring(err))
   end
end

local function _assert_ace_version()
   assert(rawget(_G, 'stonehearth_ace'), 'ACE not present (vanilla mode)')
   local info = radiant.resources.load_json('/stonehearth_ace/version.json')
   local version = info and tostring(info.version)
   assert(require('lib.ace_version').known(version, _aoc_pin_name),
      string.format('ACE %s != locked %s', tostring(version), ACE_VERSION_LOCK))
end

local function _ace_present()
   return rawget(_G, 'stonehearth_ace') ~= nil
end

-- =========================================================================
-- ACE-only maintain-order memo; the key includes every validity input.
-- This replacement is locked to the ACE implementation.
-- =========================================================================
local _inv_gen = 0
-- V-222 contract: when the inventory router owns the generation it
-- bumps exactly once per inventory MUTATION EVENT; the per-list-call
-- bump below is then suppressed so the shared signal is not inflated.
local _external_gen_owner = false
function V130.bump_inv_gen()
   _inv_gen = _inv_gen + 1
end
function V130.set_external_gen_owner(v)
   _external_gen_owner = (v == true)
end

local function _a2_craft_conditions_memo(t)
   local CraftOrderList = radiant.mods.require('stonehearth.components.workshop.craft_order_list')
   local CraftOrder = radiant.mods.require('stonehearth.components.workshop.craft_order')
   local Storage = radiant.mods.require('stonehearth.components.storage.storage_component')
   t:preflight(function()
      assert(_ace_present(), 'ACE only (memonyckeln haerledd ur ACE-kroppen)')
      _assert_ace_version()
      assert(type(CraftOrderList._on_inventory_changed) == 'function', '_on_inventory_changed missing')
      assert(type(CraftOrder.conditions_fulfilled) == 'function', 'conditions_fulfilled missing')
      assert(type(Storage) == 'table' and type(Storage.set_filter) == 'function', 'StorageComponent.set_filter missing')
      assert(rawget(CraftOrderList, '_sperf_old__on_inventory_changed') == nil, 'already patched')
      assert(rawget(CraftOrder, '_sperf_old_conditions_fulfilled') == nil, 'already patched')
   end)

   -- Share the same invalidation signal as stock's _craftable_orders cache.
   -- A global generation may over-invalidate, but cannot retain stale state.
   t:mut(CraftOrderList, '_sperf_old__on_inventory_changed', CraftOrderList._on_inventory_changed)
   t:mut(CraftOrderList, '_on_inventory_changed', function(self)
      if not _external_gen_owner then
         _inv_gen = _inv_gen + 1
      end
      return self:_sperf_old__on_inventory_changed()
   end)
   t:fault('after_orderlist')

   -- G-1333: a public fuel or storage filter change can change what a maintain order counts (ACE's consumer inputs)
   -- without an inventory change at the same game time: it starts a new generation too, before and after the body.
   -- Not an inventory mutation, so V-222's router (the external owner of the per-mutation bump) does not cover it.
   local old_sf = Storage.set_filter
   t:mut(Storage, '_sperf_a2_set_filter', true)
   t:mut(Storage, 'set_filter', function(self, ...)
      _inv_gen = _inv_gen + 1
      local r = { old_sf(self, ...) }
      _inv_gen = _inv_gen + 1
      return unpack(r)
   end)

   local old_cf = CraftOrder.conditions_fulfilled
   t:mut(CraftOrder, '_sperf_old_conditions_fulfilled', old_cf)
   t:mut(CraftOrder, 'conditions_fulfilled', function(self, crafter)
      local sv = self._sv
      local condition = sv and sv.condition
      if crafter ~= nil or not condition or condition.type ~= 'maintain' then
         -- The make path is cheap; crafter affects num_being_made.
         return old_cf(self, crafter)
      end
      local now = radiant.gamestate.now()
      local ccc = sv.curr_crafter_count or 0
      local at_least = condition.at_least
      local m = self._sperf_cf_memo
      if m and m.now == now and m.gen == _inv_gen and m.ccc == ccc and m.at_least == at_least then
         return m.result
      end
      local result = V130._v1621_ask(self, crafter, old_cf)   -- V-1621's seam, or ACE's body
      if not m then
         m = {}
         self._sperf_cf_memo = m
      end
      m.now, m.gen, m.ccc, m.at_least, m.result = now, _inv_gen, ccc, at_least, result
      return result
   end)
   t:fault('after_order')
end

-- =========================================================================
-- Debounce ACE mechanical-network events.
-- V-540 (gate v540_fix, default ON; kill switch mods.aoc.v540_fix=false;
-- blue contract 2026-09-11, G-913 round 4): the debounce below published
-- _sperf_flush_scheduled BEFORE radiant.on_game_loop_once. When that
-- registration threw without ever running the callback, nothing owned the
-- flag: later events kept accumulating dirty networks while the gate
-- refused every new registration -- the mechanical flush was stuck for the
-- session. Repair (the owner is this installer, no global scheduler patch):
-- one per-service registration token is published before the native
-- registration; the callback claims exactly that token and clears only its
-- own generation before the unchanged flush body; a registration throw
-- invalidates the token, clears `scheduled` only while the token is still
-- current, keeps the dirty debt and rethrows the original error, so the
-- next natural event registers a NEW token. Stale, duplicate or reversed
-- callbacks (an old token) are no-ops; a synchronous callback that already
-- claimed its token neither resurrects completed debt nor clears a newer
-- token. A commit-without-handle (native registered, then threw) is recorded
-- as uncertain, never as freed. Transient fields only; MP runs the shipped
-- _on_entity_changed as before (the v130 master + MPGate composition).
-- =========================================================================
local _v540 = { registrations = 0, flushes = 0, registration_throws = 0, stale_callbacks = 0, uncertain = 0, cell_recovered = 0, recovered = 0, delivered = 0 }
V130._v540 = _v540
V130._v540_cell_active = false
local function _s10a_mechanical_debounce(t)
   local MechanicalService = radiant.mods.require('stonehearth_ace.services.server.mechanical.mechanical_service')
   local token_guarded = radiant.util.get_config('v540_fix', true) == true
   -- G-920: the replaced body and the two bodies the debounce calls are certified against the ACE
   -- source (file + line span) before any mutation; a foreign wrapper or a drifted body is left
   -- untouched (SKIPPED). The transaction only runs this preflight, so the guard lives here.
   local function _pin(fn, name, lo, hi)
      assert(type(fn) == 'function', name .. ' missing')
      local d = debug.getinfo(fn, 'S')
      local src = tostring(d.short_src):gsub('\\', '/')
      assert(src:match('([^/]+)%.lua$') == 'mechanical_service' and d.linedefined == lo and d.lastlinedefined == hi,
         name .. ' is not the ACE body (foreign wrapper or drift): ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   end
   t:preflight(function()
      assert(_ace_present(), 'ACE only (ACE service)')
      _assert_ace_version()
      assert(rawget(MechanicalService, '_sperf_old__on_entity_changed') == nil, 'already patched')
      _pin(MechanicalService._on_entity_changed, '_on_entity_changed', 175, 179)
      _pin(MechanicalService._update_network, '_update_network', 81, 93)
      _pin(MechanicalService._get_networks_by_entity, '_get_networks_by_entity', 62, 69)
   end)

   t:mut(MechanicalService, '_sperf_old__on_entity_changed', MechanicalService._on_entity_changed)
   t:mut(MechanicalService, '_on_entity_changed', function(self, entity)
      local dirty = self._sperf_dirty_networks
      if not dirty then
         dirty = {}
         self._sperf_dirty_networks = dirty
      end
      for id in pairs(self:_get_networks_by_entity(entity:get_id())) do
         dirty[id] = true
      end
      if next(dirty) ~= nil and not self._sperf_flush_scheduled then
         if not token_guarded then
            -- the pre-V-540 body, kept verbatim behind the kill switch
            self._sperf_flush_scheduled = true
            radiant.on_game_loop_once('sperf s10 mechanical flush', function()
               self._sperf_flush_scheduled = nil
               local d = self._sperf_dirty_networks
               self._sperf_dirty_networks = nil
               if d then
                  for id in pairs(d) do
                     self:_update_network(id)
                  end
               end
            end)
            return
         end
         -- V-540: the registration token is published before the native registration
         local token = {}
         self._sperf_flush_token = token
         self._sperf_flush_scheduled = true
         _v540.registrations = _v540.registrations + 1
         local ok, err = pcall(radiant.on_game_loop_once, 'sperf s10 mechanical flush', function()
            if self._sperf_flush_token ~= token then
               _v540.stale_callbacks = _v540.stale_callbacks + 1   -- an old, duplicate or reversed callback: no-op
               return
            end
            self._sperf_flush_token = nil
            self._sperf_flush_scheduled = nil
            _v540.flushes = _v540.flushes + 1
            local d = self._sperf_dirty_networks
            self._sperf_dirty_networks = nil
            if d then
               for id in pairs(d) do
                  self:_update_network(id)
               end
            end
         end)
         if not ok then
            _v540.registration_throws = _v540.registration_throws + 1
            if self._sperf_flush_token == token then
               -- still current: the token dies, the gate opens again, the dirty debt stays
               self._sperf_flush_token = nil
               self._sperf_flush_scheduled = nil
               if V130._v540_cell_active then
                  _v540.cell_recovered = _v540.cell_recovered + 1
               else
                  _v540.recovered = _v540.recovered + 1
                  if _v540.delivered == 0 then
                     _v540.delivered = 1
                     log:always('V540 DELIVERED #1 mechanical flush registration threw; the scheduled gate was released with the dirty networks kept (the shipped debounce would have stayed stuck)')
                  end
               end
            else
               -- the callback already ran synchronously (native committed, then threw): uncertain, never freed
               _v540.uncertain = _v540.uncertain + 1
            end
            error(err, 0)
         end
      end
   end)
   t:fault('after_debounce')
end

-- =========================================================================
-- Gate ACE component-info writes on the seven displayed values.
-- =========================================================================
-- V-541 (P11, G913 blue; default ON since 2026-10-02 after its fix/control cells, kill switch mods.aoc.v541_fix=false): the shipped S10b below
-- stores its memo BEFORE the ACE publication, so a publication that throws leaves an identical retry suppressed. With
-- v541_fix (and the ACE body and ComponentInfo setter pinned) the memo is transactional: only a depth-zero call with
-- the same seven values and the same ComponentInfo owner is suppressed; every other call invalidates the memo, bumps
-- a revision and runs the ACE body once; a throw unwinds the depth, leaves the memo invalid and propagates; a success
-- commits only when no nested publication happened, the depth is back to zero, the values still match and the same
-- non-nil owner existed before and after (a call that created the owner stays uncommitted). MPGate.latched() first ->
-- the shipped S10b. Receipt: one bounded `V541 DELIVERED #1` when an identical retry after a failed publication
-- actually republished (the shipped memo suppressed it); cell traffic (V130._v541_cell_active) books cell_retried.
local _v541 = { calls = 0, deduped = 0, published = 0, committed = 0, uncommitted = 0, faults = 0, retried = 0,
                cell_faults = 0, cell_retried = 0, delegated_mp = 0, delivered = 0 }
V130._v541 = _v541
V130._v541_cell_active = false
V130._v541_pins = {
   update_component_info = { 'mechanical_component', 237, 266, '1a1afd4d:1377' },
   set_component_detail = { 'component_info_component', 14, 26, '3b9ecc13:589' },
}
local function _v541_hash(fn)
   local ok, d = pcall(require('lib.body_dump').dump, fn)
   if not ok or type(d) ~= 'string' or #d < 21 then return nil end
   local sizet = d:byte(9)
   if sizet ~= 4 and sizet ~= 8 then return nil end
   local len = 0
   for k = sizet, 1, -1 do len = len * 256 + d:byte(12 + k) end
   local body = d:sub(12 + sizet + len + 1)
   local h = 5381
   for k = 1, #body do h = (h * 33 + body:byte(k)) % 4294967296 end
   return string.format('%08x:%d', h, #body)
end
local function _v541_pinned(fn, name)
   local p = V130._v541_pins[name]
   if type(fn) ~= 'function' then return false end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.short_src):gsub('\\', '/')
   return src:match('([^/]+)%.lua$') == p[1] and d.linedefined == p[2] and d.lastlinedefined == p[3] and _v541_hash(fn) == p[4]
end

local function _s10b_mechanical_compinfo_gate(t)
   local MechanicalComponent = radiant.mods.require('stonehearth_ace.components.mechanical.mechanical_component')
   t:preflight(function()
      assert(_ace_present(), 'ACE only (ACE-komponent)')
      _assert_ace_version()
      assert(type(MechanicalComponent._update_component_info) == 'function', '_update_component_info missing')
      assert(rawget(MechanicalComponent, '_sperf_old__update_component_info') == nil, 'already patched')
   end)

   local floor = math.floor
   local old_uci = MechanicalComponent._update_component_info
   -- V-541 admission: switch on and both bodies pinned; anything else keeps the shipped S10b (V130.install logs it)
   local v541 = false
   V130._v541_reason = 'kill switch mods.aoc.v541_fix=false'
   if radiant.util.get_config('v541_fix', true) ~= false then
      local okCI, CI = pcall(function() local m = radiant.mods.require('stonehearth_ace.components.component_info.component_info_component'); return m end)
      if not _v541_pinned(old_uci, 'update_component_info') then
         V130._v541_reason = 'ACE _update_component_info drifted or wrapped'
      elseif not (okCI and type(CI) == 'table' and _v541_pinned(CI.set_component_detail, 'set_component_detail')) then
         V130._v541_reason = 'ComponentInfo:set_component_detail drifted or wrapped'
      else
         v541 = true
      end
   else
      V130._v541_reason = 'kill switch mods.aoc.v541_fix=false'
   end
   local pub = (function() local V; pcall(function() V = require 'patches.v537_consumes' end); if type(V) == 'table' and type(V.publication_body) == 'function' then return V.publication_body(old_uci, _v541_pinned(old_uci, 'update_component_info')) end; return old_uci end)(); local function _values(self)   -- pub: V-537's body on R-541's certified original, else ACE's
      local sv = self._sv
      return floor(self._def_produces or 0), floor((sv and sv.produces) or 0), floor(self._def_consumes or 0),
         floor((sv and sv.consumes) or 0), floor(self._def_resistance or 0), floor((sv and sv.resistance) or 0),
         floor(((sv and sv.power_percentage) or 0) * 100)
   end
   t:mut(MechanicalComponent, '_sperf_old__update_component_info', old_uci)
   local shipped = function(self)
      -- These are exactly the seven floored values written at :243-264.
      local sv = self._sv
      local a = floor(self._def_produces or 0)
      local b = floor((sv and sv.produces) or 0)
      local c = floor(self._def_consumes or 0)
      local d = floor((sv and sv.consumes) or 0)
      local e = floor(self._def_resistance or 0)
      local f = floor((sv and sv.resistance) or 0)
      local g = floor(((sv and sv.power_percentage) or 0) * 100)
      local m = self._sperf_ci_cache
      if m and m[1] == a and m[2] == b and m[3] == c and m[4] == d
            and m[5] == e and m[6] == f and m[7] == g then
         return
      end
      if not m then
         m = {}
         self._sperf_ci_cache = m
      end
      m[1], m[2], m[3], m[4], m[5], m[6], m[7] = a, b, c, d, e, f, g
      return pub(self)
   end
   if not v541 then
      t:mut(MechanicalComponent, '_update_component_info', shipped)
      t:fault('after_compinfo')
      return
   end
   local MPGate = require 'lib.mp_gate'
   local function _same(m, a, b, c, d, e, f, g)
      return m and m[1] == a and m[2] == b and m[3] == c and m[4] == d and m[5] == e and m[6] == f and m[7] == g
   end
   t:mut(MechanicalComponent, '_aoc_v541', true)
   t:mut(MechanicalComponent, '_update_component_info', function(self)
      if MPGate.latched() then
         _v541.delegated_mp = _v541.delegated_mp + 1
         return shipped(self)
      end
      _v541.calls = _v541.calls + 1
      local a, b, c, d, e, f, g = _values(self)
      local ent = self._entity
      local owner0 = ent and ent:get_component('stonehearth_ace:component_info')
      local depth = self._aoc_v541_depth or 0
      local m = self._sperf_ci_cache
      if depth == 0 and m and m.ok and owner0 ~= nil and rawequal(m.owner, owner0) and _same(m, a, b, c, d, e, f, g) then
         _v541.deduped = _v541.deduped + 1
         return
      end
      local retry = _same(self._aoc_v541_failed, a, b, c, d, e, f, g)
      self._sperf_ci_cache = nil
      local rev = (self._aoc_v541_rev or 0) + 1
      self._aoc_v541_rev = rev
      self._aoc_v541_depth = depth + 1
      -- V301-EXEMPT: the error is rethrown unchanged after the depth unwinds; the memo stays invalid for a retry.
      local ok, err = pcall(pub, self)
      self._aoc_v541_depth = depth
      if not ok then
         self._aoc_v541_failed = { a, b, c, d, e, f, g }
         if V130._v541_cell_active then _v541.cell_faults = _v541.cell_faults + 1 else _v541.faults = _v541.faults + 1 end
         error(err, 0)
      end
      _v541.published = _v541.published + 1
      if retry then
         self._aoc_v541_failed = nil
         if V130._v541_cell_active then
            _v541.cell_retried = _v541.cell_retried + 1
         else
            _v541.retried = _v541.retried + 1
            if _v541.delivered == 0 then
               _v541.delivered = 1
               log:always('V541 DELIVERED #1 mechanical component info republished on an identical retry after a failed publication (%s); the shipped memo suppressed it', tostring(ent))
            end
         end
      end
      if depth == 0 and self._aoc_v541_rev == rev and owner0 ~= nil then
         local owner1 = ent:get_component('stonehearth_ace:component_info')
         if rawequal(owner1, owner0) then
            local a2, b2, c2, d2, e2, f2, g2 = _values(self)
            if a2 == a and b2 == b and c2 == c and d2 == d and e2 == e and f2 == f and g2 == g then
               self._sperf_ci_cache = { ok = true, owner = owner0, a, b, c, d, e, f, g }
               _v541.committed = _v541.committed + 1
               return
            end
         end
      end
      _v541.uncommitted = _v541.uncommitted + 1
   end)
   t:fault('after_compinfo')
end

-- =========================================================================
-- Structural item-finder cache keys for both stock branches.
-- =========================================================================
local function _k6a_item_finder_keys(t)
   local ItemFinderComponent = radiant.mods.require('stonehearth.components.item_finder.item_finder')
   local ItemSearch = radiant.mods.require('stonehearth.components.item_finder.item_search')
   local SR = require 'lib.search_rest'   -- V-1250's hooks; they do nothing until that module installs
   t:preflight(function()
      assert(type(ItemFinderComponent.find_reachable_entity_type) == 'function', 'find_reachable_entity_type missing')
      assert(type(ItemSearch) == 'table', 'ItemSearch class missing')
      assert(rawget(ItemFinderComponent, '_sperf_old_find_reachable_entity_type') == nil, 'already patched')
   end)

   t:mut(ItemFinderComponent, '_sperf_old_find_reachable_entity_type', ItemFinderComponent.find_reachable_entity_type)
   t:mut(ItemFinderComponent, 'find_reachable_entity_type', function(self, location, filter_fn, found_cb, options)
      if not location then
         return { destroy = function() end }
      end
      local ignore_leases = options.ignore_leases ~= nil and options.ignore_leases or false

      -- Key schema: filter reference, location key, and compact flags.
      local root = self._sperf_searches
      if not root then
         root = {}
         self._sperf_searches = root
      end
      local by_loc = root[filter_fn]
      if not by_loc then
         by_loc = {}
         root[filter_fn] = by_loc
      end
      -- Preserve fractional source coordinates; integer keys merge distinct searches.
      local loc_key = tostring(location)
      local by_flags = by_loc[loc_key]
      if not by_flags then
         by_flags = {}
         by_loc[loc_key] = by_flags
      end
      -- Preserve nil/false/true and nil-distance distinctions from stock.
      local flags = (ignore_leases and 'L' or 'l')
         .. (options.should_sort == nil and 'x' or (options.should_sort and 'S' or 's'))
         .. (options.max_distance or '')

      local search = by_flags[flags]
      if not search then
         local filter_key = tostring(filter_fn)   -- Cold path for a new search only.
         local description = options.description or '(no description)'
         stonehearth.ai:create_spatial_cache(filter_fn, filter_key, description)
         local item_finder = _radiant.sim.create_item_finder(self._entity, 'ifc', description, filter_key)
                                       :set_source(location)
         if options.should_sort ~= nil then
            item_finder:set_should_sort(options.should_sort)
         end
         if options.max_distance ~= nil then
            item_finder:set_max_distance(options.max_distance)
         end

         search = ItemSearch(self._entity, item_finder, description, filter_key, ignore_leases, options.owner_player_id, function()
               by_flags[flags] = nil
               if next(by_flags) == nil then
                  by_loc[loc_key] = nil
                  if next(by_loc) == nil then
                     root[filter_fn] = nil
                  end
               end
            end)

         by_flags[flags] = search
         SR.note(search, location, options)
      end

      -- V-599: a caller holding the handoff capability gets its subscription handle bound BEFORE any callback is
      -- registered, because add_found_cb/add_exhausted_cb replay a cached or exhausted search synchronously
      local take = _v599.take
      if take ~= nil then
         local owned = take(options)
         if owned ~= nil then
            local handle = owned(search, found_cb, options)
            return handle
         end
      end

      search:add_found_cb(found_cb)
      local exhausted_cb = options.exhausted_cb
      if exhausted_cb ~= nil then
         search:add_exhausted_cb(exhausted_cb)
      end
      local reappraise_cb = options.reappraise_cb
      if reappraise_cb ~= nil then
         search:add_reappraise_cb(reappraise_cb)
      end

      return {
         destroy = function()
            if search then
               search:remove_found_cb(found_cb)
               if exhausted_cb ~= nil then
                  search:remove_exhausted_cb(exhausted_cb)
               end
               if reappraise_cb ~= nil then
                  search:remove_reappraise_cb(reappraise_cb)
               end

               if search:empty() then
                  search:destroy()
               end
            end
         end
      }
   end)
   t:fault('after_itemfinder')
end

-- =========================================================================
-- Structural pathfinder keys for both stock branches. The stock destructor
-- classes are file-local, so equivalent local classes are required here.
-- =========================================================================
local SperfAStarDestructor = radiant.class()
radiant.mixin(SperfAStarDestructor, radiant.lib.Destructor)

function SperfAStarDestructor:__init(pathfinder, id, solved_cb, exhausted_cb)
   self._id = id
   self._solved_cb = solved_cb
   self._exhausted_cb = exhausted_cb
   self._pathfinder = pathfinder
end

function SperfAStarDestructor:get_progress()
   if self._pathfinder then
      return self._pathfinder:get_progress()
   end
   return 'astar pathfinder destroyed'
end

function SperfAStarDestructor:get_pathfinder_metadata()
   return self._pathfinder:get_pathfinder_metadata()
end

function SperfAStarDestructor:destroy()
   if self._pathfinder then
      self._pathfinder:remove_destination(self._id, self._solved_cb, self._exhausted_cb)
      self._pathfinder = nil
   end
end

local SperfBfsDestructor = radiant.class()
radiant.mixin(SperfBfsDestructor, radiant.lib.Destructor)

function SperfBfsDestructor:__init(logger, search, solved_cb)
   self._log = logger
   self._search    = search
   self._solved_cb = solved_cb
end

function SperfBfsDestructor:get_progress()
   if self._search then
      return self._search:get_progress()
   end
   return 'bfs search destroyed'
end

function SperfBfsDestructor:get_pathfinder_metadata()
   if self._search then
      return self._search:get_pathfinder_metadata()
   end
   return {}
end

function SperfBfsDestructor:destroy()
   if self._search then
      self._log:info('destroying search')
      self._search:remove_solved_cb(self._solved_cb)
      self._search    = nil
      self._solved_cb = nil
   end
end

local function _k6b_astar_keys(t)
   local PathFinder = radiant.mods.require('stonehearth.components.pathfinder.pathfinder_component')
   local AStarSearch = radiant.mods.require('stonehearth.components.pathfinder.astar_search')
   t:preflight(function()
      assert(type(PathFinder.find_path_to_entity) == 'function', 'find_path_to_entity missing')
      assert(type(AStarSearch) == 'table', 'AStarSearch class missing')
      assert(rawget(PathFinder, '_sperf_old_find_path_to_entity') == nil, 'already patched')
   end)

   t:mut(PathFinder, '_sperf_old_find_path_to_entity', PathFinder.find_path_to_entity)
   t:mut(PathFinder, 'find_path_to_entity', function(self, location, item, solved_cb, exhausted_cb, managed)
      -- Replace formatted strings with a location key and managed flag.
      local root = self._sperf_astar_pf
      if not root then
         root = {}
         self._sperf_astar_pf = root
      end
      -- tostring preserves the original fractional-location identity.
      local loc_key = tostring(location)
      local by_m = root[loc_key]
      if not by_m then
         by_m = {}
         root[loc_key] = by_m
      end
      local mkey = managed or false
      local pf = by_m[mkey]
      if not pf then
         pf = AStarSearch(self._entity, location, function()
                  by_m[mkey] = nil
                  if next(by_m) == nil then
                     root[loc_key] = nil
                  end
               end, managed)
         by_m[mkey] = pf
      end

      local id = item:get_id()
      pf:add_destination(item, solved_cb, exhausted_cb)

      return SperfAStarDestructor(pf, id, solved_cb, exhausted_cb)
   end)
   t:fault('after_astar')
end

local function _k6c_ipf_keys(t)
   local PathFinder = radiant.mods.require('stonehearth.components.pathfinder.pathfinder_component')
   local IpfSearch = radiant.mods.require('stonehearth.components.pathfinder.ipf_search')
   t:preflight(function()
      assert(type(PathFinder._find_path_to_entity_type_ipf) == 'function', '_find_path_to_entity_type_ipf missing')
      assert(type(PathFinder._get_item_path_finder) == 'function', '_get_item_path_finder missing')
      assert(type(PathFinder._reap_dead_item_path_finders) == 'function', '_reap_dead_item_path_finders missing')
      assert(type(IpfSearch) == 'table', 'IpfSearch class missing')
      assert(rawget(PathFinder, '_sperf_old__find_path_to_entity_type_ipf') == nil, 'already patched')
   end)

   t:mut(PathFinder, '_sperf_old__find_path_to_entity_type_ipf', PathFinder._find_path_to_entity_type_ipf)
   t:mut(PathFinder, '_find_path_to_entity_type_ipf', function(self, location, filter_fn, description, solved_cb, ignore_leases, owner_player_id, exhausted_cb)
      -- Preserve the filter, location, and lease dimensions structurally.
      local root = self._sperf_ipf_searches
      if not root then
         root = {}
         self._sperf_ipf_searches = root
      end
      local by_loc = root[filter_fn]
      if not by_loc then
         by_loc = {}
         root[filter_fn] = by_loc
      end
      -- Preserve the original fractional-location identity.
      local loc_key = tostring(location)
      local by_lease = by_loc[loc_key]
      if not by_lease then
         by_lease = {}
         by_loc[loc_key] = by_lease
      end
      local lkey = _lease_key(ignore_leases)
      local search = by_lease[lkey]
      if not search then
         local item_path_finder = self:_get_item_path_finder(location)
         local filter_key = tostring(filter_fn)   -- Cold path for a new search only.
         local cache = stonehearth.ai:create_spatial_cache(filter_fn, filter_key, description)

         search = IpfSearch(self._entity, item_path_finder, description, filter_key, ignore_leases, owner_player_id, function()
               cache:destroy()
               by_lease[lkey] = nil
               if next(by_lease) == nil then
                  by_loc[loc_key] = nil
                  if next(by_loc) == nil then
                     root[filter_fn] = nil
                  end
               end
               self:_reap_dead_item_path_finders(location)
            end,
            exhausted_cb)
         by_lease[lkey] = search
      end
      search:add_solved_cb(solved_cb)
      return SperfBfsDestructor(self._log, search, solved_cb)
   end)
   t:fault('after_ipf')
end

local function _k6d_bfs_keys(t)
   local PathFinder = radiant.mods.require('stonehearth.components.pathfinder.pathfinder_component')
   local BfsSearch = radiant.mods.require('stonehearth.components.pathfinder.bfs_search')
   t:preflight(function()
      assert(type(PathFinder._find_path_to_entity_type_bfs) == 'function', '_find_path_to_entity_type_bfs missing')
      assert(type(PathFinder._get_bfs_pathfinder) == 'function', '_get_bfs_pathfinder missing')
      assert(type(PathFinder._reap_dead_bfs_pathfinders) == 'function', '_reap_dead_bfs_pathfinders missing')
      assert(type(BfsSearch) == 'table', 'BfsSearch class missing')
      assert(rawget(PathFinder, '_sperf_old__find_path_to_entity_type_bfs') == nil, 'already patched')
   end)

   t:mut(PathFinder, '_sperf_old__find_path_to_entity_type_bfs', PathFinder._find_path_to_entity_type_bfs)
   t:mut(PathFinder, '_find_path_to_entity_type_bfs', function(self, location, filter_fn, description, solved_cb, ignore_leases, exhausted_cb, max_range)
      -- max_range is intentionally absent, matching stock's shared first range.
      local root = self._sperf_bfs_searches
      if not root then
         root = {}
         self._sperf_bfs_searches = root
      end
      local by_loc = root[filter_fn]
      if not by_loc then
         by_loc = {}
         root[filter_fn] = by_loc
      end
      -- Preserve the original fractional-location identity.
      local loc_key = tostring(location)
      local by_lease = by_loc[loc_key]
      if not by_lease then
         by_lease = {}
         by_loc[loc_key] = by_lease
      end
      local lkey = _lease_key(ignore_leases)
      local search = by_lease[lkey]
      if not search then
         local pathfinder = self:_get_bfs_pathfinder(location, max_range)
         local frc = stonehearth.ai:create_filter_result_cache(filter_fn, description)

         search = BfsSearch(self._entity, pathfinder, description, frc.cache, ignore_leases, function()
                        frc:destroy()
                        by_lease[lkey] = nil
                        if next(by_lease) == nil then
                           by_loc[loc_key] = nil
                           if next(by_loc) == nil then
                              root[filter_fn] = nil
                           end
                        end
                        self:_reap_dead_bfs_pathfinders(location)
                     end,
                     exhausted_cb)
         by_lease[lkey] = search
      end
      search:add_solved_cb(solved_cb)
      return SperfBfsDestructor(self._log, search, solved_cb)
   end)
   t:fault('after_bfs')
end

-- =========================================================================
-- Defer formatting the heal target until logging is enabled.
-- Preserve ACE _find_target at :104-135.
-- =========================================================================
local function _k6e_healable_lazy_log(t)
   local Obs = radiant.mods.require('stonehearth.ai.observers.find_healable_target_observer')
   t:preflight(function()
      assert(_ace_present(), 'ACE only (ACE-owned method body)')
      _assert_ace_version()
      assert(type(Obs._find_target) == 'function', '_find_target missing')
      assert(rawget(Obs, '_sperf_old__find_target') == nil, 'already patched')
   end)

   t:mut(Obs, '_sperf_old__find_target', Obs._find_target)
   t:mut(Obs, '_find_target', function(self)
      local stance = stonehearth.combat:get_stance(self._entity)
      local target, score

      if stance == 'passive' then
         self._log:info('stance is passive.  returning nil target.')
         return nil, nil
      end

      target = self._highest_scored_target
      score = self._highest_score

      -- Pass target lazily instead of calling tostring before the level check.
      self._log:info('stance is %s.  returning %s as heal target.', stance, target)

      if target ~= nil and target:is_valid() then
         if stonehearth.player:are_entities_friendly(target, self._entity) then
            local percentage = radiant.entities.get_effective_health_percentage(target)
            local guts_percentage = radiant.entities.get_resource_percentage(target, 'guts') or 1

            if percentage < 1 and guts_percentage >= 1 then
               return target, score
            end
         end
      end

      return nil, nil
   end)
   t:fault('after_healable')
end

-- =========================================================================
-- Registry entries: one per installer so the fault matrix can drive
-- inject-throw / verify-stock / retry-install per body. Probes use the
-- first saved-old slot of each body as the liveness witness.
-- =========================================================================
-- G-637 point 4: full-slot probes -- every mutated sentinel AND method
-- slot is snapshotted and compared, so a partial rollback that leaves
-- a later slot wrapped can never read as stock.
local function _reg(name, body, faults, specs)
   local is_stock, is_installed = REG.slot_probes(specs, name)
   REG.add{
      name = name,
      body = body,
      faults = faults,
      is_stock = is_stock,
      is_installed = is_installed,
   }
end

_reg('v130_a2', _a2_craft_conditions_memo, { 'after_orderlist', 'after_order' }, {
   { path = 'stonehearth.components.workshop.craft_order_list',
     sentinels = { '_sperf_old__on_inventory_changed' },
     methods = { '_on_inventory_changed' } },
   { path = 'stonehearth.components.workshop.craft_order',
     sentinels = { '_sperf_old_conditions_fulfilled' },
     methods = { 'conditions_fulfilled' } },
   { path = 'stonehearth.components.storage.storage_component',
     sentinels = { '_sperf_a2_set_filter' },
     methods = { 'set_filter' } },
})
_reg('v130_s10a', _s10a_mechanical_debounce, { 'after_debounce' }, {
   { path = 'stonehearth_ace.services.server.mechanical.mechanical_service',
     sentinels = { '_sperf_old__on_entity_changed' },
     methods = { '_on_entity_changed' } },
})
_reg('v130_s10b', _s10b_mechanical_compinfo_gate, { 'after_compinfo' }, {
   { path = 'stonehearth_ace.components.mechanical.mechanical_component',
     sentinels = { '_sperf_old__update_component_info' },
     methods = { '_update_component_info' } },
})
_reg('v130_k6a', _k6a_item_finder_keys, { 'after_itemfinder' }, {
   { path = 'stonehearth.components.item_finder.item_finder',
     sentinels = { '_sperf_old_find_reachable_entity_type' },
     methods = { 'find_reachable_entity_type' } },
})
_reg('v130_k6b', _k6b_astar_keys, { 'after_astar' }, {
   { path = 'stonehearth.components.pathfinder.pathfinder_component',
     sentinels = { '_sperf_old_find_path_to_entity' },
     methods = { 'find_path_to_entity' } },
})
_reg('v130_k6c', _k6c_ipf_keys, { 'after_ipf' }, {
   { path = 'stonehearth.components.pathfinder.pathfinder_component',
     sentinels = { '_sperf_old__find_path_to_entity_type_ipf' },
     methods = { '_find_path_to_entity_type_ipf' } },
})
_reg('v130_k6d', _k6d_bfs_keys, { 'after_bfs' }, {
   { path = 'stonehearth.components.pathfinder.pathfinder_component',
     sentinels = { '_sperf_old__find_path_to_entity_type_bfs' },
     methods = { '_find_path_to_entity_type_bfs' } },
})
_reg('v130_k6e', _k6e_healable_lazy_log, { 'after_healable' }, {
   { path = 'stonehearth.ai.observers.find_healable_target_observer',
     sentinels = { '_sperf_old__find_target' },
     methods = { '_find_target' } },
})

function V130.install(ctx)
   if ctx ~= 'server' or _installed then
      return
   end
   _installed = true

   -- Master kill switch; matrix legs run with it OFF so the fault
   -- matrix owns every v130 installation in that boot.
   if radiant.util.get_config('v130_fix', true) ~= true then
      log:always('PATCH v130_fix SKIPPED (kill switch)')
      return
   end

   _fix('a2_craft_conditions_memo', _a2_craft_conditions_memo)
   _fix('s10a_mechanical_debounce', _s10a_mechanical_debounce)
   -- V-540 row: the token-guarded registration lives inside the s10a installer above.
   do
      local okm, MS = pcall(radiant.mods.require, 'stonehearth_ace.services.server.mechanical.mechanical_service')
      local live = okm and type(MS) == 'table' and rawget(MS, '_sperf_old__on_entity_changed') ~= nil
      if radiant.util.get_config('v540_fix', true) ~= true then
         log:always('PATCH v540_fix SKIPPED (kill switch mods.aoc.v540_fix=false)')
      elseif live then
         log:always('PATCH v540_fix INSTALLED (mechanical flush registration token: a throwing registration reopens the gate and keeps the dirty debt; stale callbacks are no-ops)')
      else
         log:always('PATCH v540_fix SKIPPED (s10a debounce not installed)')
      end
   end
   _fix('s10b_mechanical_compinfo_gate', _s10b_mechanical_compinfo_gate)
   -- V-541 row: the transactional memo lives inside the s10b installer above (switch + pins decided there).
   do
      local okm, MC = pcall(radiant.mods.require, 'stonehearth_ace.components.mechanical.mechanical_component')
      if okm and type(MC) == 'table' and rawget(MC, '_aoc_v541') == true then
         log:always('PATCH v541_fix INSTALLED (mechanical component-info memo commits only after a successful, unnested publication; a failed one stays eligible for retry; MP delegates to the shipped S10b)')
         pcall(function() require('lib.perf_counters').register('v541', _v541) end)
      else
         log:always('PATCH v541_fix SKIPPED (%s)', tostring(V130._v541_reason or 's10b not installed'))
      end
   end
   -- Test gates (contract B): the a-d group and e are separately
   -- disableable for isolated A/B legs. Release default stays true.
   if radiant.util.get_config('k6ad', true) == true then
      _fix('k6a_item_finder_keys', _k6a_item_finder_keys)
      _fix('k6b_astar_keys', _k6b_astar_keys)
      _fix('k6c_ipf_keys', _k6c_ipf_keys)
      _fix('k6d_bfs_keys', _k6d_bfs_keys)
   else
      log:always('PATCH k6a-d SKIPPED (test gate k6ad=false)')
   end
   if radiant.util.get_config('k6e', true) == true then
      _fix('k6e_healable_lazy_log', _k6e_healable_lazy_log)
   else
      log:always('PATCH k6e SKIPPED (test gate k6e=false)')
   end
end


-- V-1621 (patches/v1621_maintainscan.lua sets V130._v1621): a maintain order's miss asks the seam first; nil from it, or
-- no seam, asks ACE's body as before. Kept at the end of the file so no line above moves (V-599 pins lines of this file).
function V130._v1621_ask(order, crafter, body)
   local f = V130._v1621
   if f then
      local r = f(order, body)
      if r ~= nil then return r end
   end
   return body(order, crafter)
end

return V130
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 83e453d5
