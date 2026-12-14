--[[
   V-691 (P12, CPU #39; G1016 source-green; default OFF: gate mods.aoc.v691_fix, kill switch mods.aoc.v691_fix=false;
   read-only census gate mods.aoc.v691_census, default OFF; server, SP-only via lib.mp_gate).

   Every InventoryTracker registers on the global stonehearth:item_quality_added at activate (stock
   inventory_tracker.lua:35-37). ACE's callback (ace_inventory_tracker.lua:76-116) checks the entity, asks the native
   tracking map contains(uri) (and get) and only acts when that entry carries item_qualities. T live trackers and Q
   notices cost T x Q native dispatches and callbacks. Three always-on controllers never produce item_qualities: their
   tracking values come only from their own add/remove (stock resource_material_tracker.lua:43-73,
   restocked_item_tracker.lua:21-59 or AOC V-239's add v239_trackers.lua:31-50, workbench_item_tracker.lua:14-24), no
   other code writes item_qualities into a tracker entry (update_item_quality_entry runs only for the basic, usable,
   sellable and placeable controllers and from the callback's own item_qualities branch). For them the callback can
   only read and return.

   Fix (the narrow controller opt-out named by G1016; no broker, no URI memo): a wrapper on the live
   InventoryTracker.activate. When the tracker's controller resolves BOTH add_entity_to_tracking_data and
   remove_entity_from_tracking_data to one certified pinned pair, the instance resolves _on_item_quality_added to the
   pinned ACE callback and no listener exists yet, the listener is not registered; every other tracker runs the
   original activate. Public events, other listeners, add/remove (R591's index), reevaluate, root/iconic handling and
   sync-event order are untouched. destroy needs no change (it skips a nil listener).
   MPGate.latched() at activate -> the original. A later latch registers the original listener on every live opted-out
   tracker (stock state for the rest of the session).

   Census (only when the fix is off): pass-through wrappers on activate and _on_item_quality_added (installed before
   any tracker activates, so the registered callbacks are the wrapper) and one census listener count notices Q, live
   trackers T by kind and callbacks with their wall, certified vs other. The originals always run.

   Receipt: one bounded `V691 DELIVERED #1` the first time a natural (non-cell) tracker activated without the listener.
   Opt-outs while V691._cell_active is set book cell_optout.
]]

local MPGate = require 'lib.mp_gate'

local V691 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v691'))
local _installed = false
local _c = { activations = 0, optout = 0, kept = 0, delegated_mp = 0, restored = 0, restore_skipped = 0, restore_err = 0,
             restore_pending = 0, cell_optout = 0, delivered = 0 }
local _k = { notices = 0, cb_cert = 0, cb_other = 0, cb_cert_us = 0, cb_other_us = 0, act_cert = 0, act_other = 0, mp = 0 }
V691.counters = _c
V691.census = _k
V691._cell_active = false
V691.orig = nil

local IT_PATH = 'stonehearth.services.server.inventory.inventory_tracker'
local INV = 'stonehearth/services/server/inventory/'
local PINS = {
   it_activate = { INV .. 'inventory_tracker.lua', 35, 37, 'f9ad4b54:311' },
   ace_on_quality = { 'stonehearth_ace/monkey_patches/ace_inventory_tracker.lua', 76, 116, '6cb75d90:1362' },
   rmt_add = { INV .. 'resource_material_tracker.lua', 43, 57, '11245caa:353' },
   rmt_remove = { INV .. 'resource_material_tracker.lua', 59, 73, '3919e124:322' },
   rit_add = { INV .. 'restocked_item_tracker.lua', 21, 43, 'a0f15ab0:611' },
   v239_rit_add = { 'aoc/patches/v239_trackers.lua', 31, 50, 'b252c82b:564' },
   rit_remove = { INV .. 'restocked_item_tracker.lua', 45, 59, 'abf21970:322' },
   wbt_add = { INV .. 'workbench_item_tracker.lua', 14, 18, '485e523b:200' },
   wbt_remove = { INV .. 'workbench_item_tracker.lua', 20, 24, '28d34246:248' },
}
V691.PINS = PINS
-- certified controllers: module path, accepted add bodies, remove body
local CERTIFIED = {
   { kind = 'resource_material', path = 'stonehearth.services.server.inventory.resource_material_tracker', add = { 'rmt_add' }, remove = 'rmt_remove' },
   { kind = 'restocked', path = 'stonehearth.services.server.inventory.restocked_item_tracker', add = { 'rit_add', 'v239_rit_add' }, remove = 'rit_remove' },
   { kind = 'workbench', path = 'stonehearth.services.server.inventory.workbench_item_tracker', add = { 'wbt_add' }, remove = 'wbt_remove' },
}
V691.CERTIFIED = CERTIFIED

function V691.body_hash(fn)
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
   if type(fn) ~= 'function' then return type(fn) end
   local d = debug.getinfo(fn, 'S')
   return tostring(d.source):gsub('^@', ''):gsub('\\', '/'):lower() .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined)
end

local function _matches(fn, name)
   local p = PINS[name]
   if type(fn) ~= 'function' then return false end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source):gsub('^@', ''):gsub('\\', '/'):lower()
   local cut = #src - #p[1]
   if src:sub(-#p[1]) ~= p[1] or (cut > 0 and src:sub(cut, cut) ~= '/') then return false end
   if d.linedefined ~= p[2] or d.lastlinedefined ~= p[3] then return false end
   return V691.body_hash(fn) == p[4]
end
V691._matches = _matches

local function _pin(fn, name)
   assert(_matches(fn, name), name .. ' drifted or foreign: ' .. _where(fn) .. ' ' .. tostring(V691.body_hash(fn)))
end

-- add function -> { remove = fn, kind = name }, built from the live classes at install
local _cert = {}
local _optout = setmetatable({}, { __mode = 'k' })   -- live opted-out trackers (weak: the tracker owns its lifetime)

local function _bind_certified()
   local cert = {}
   for _, K in ipairs(CERTIFIED) do
      local C = radiant.mods.require(K.path)
      assert(type(C) == 'table', K.kind .. ' controller class missing')
      local add, remove = rawget(C, 'add_entity_to_tracking_data'), rawget(C, 'remove_entity_from_tracking_data')
      local ok_add = false
      for _, name in ipairs(K.add) do
         if _matches(add, name) then ok_add = true end
      end
      assert(ok_add, K.kind .. ' add_entity_to_tracking_data drifted or foreign: ' .. _where(add) .. ' ' .. tostring(V691.body_hash(add)))
      _pin(remove, K.remove)
      cert[add] = { remove = remove, kind = K.kind }
   end
   return cert
end

-- The certified kind of a tracker's controller, or nil: both methods resolve to one certified pair.
function V691.kind_of(tracker)
   local sv = type(tracker) == 'table' and tracker._sv
   local ctrl = type(sv) == 'table' and sv.controller
   if type(ctrl) ~= 'table' then return nil end
   local add = ctrl.add_entity_to_tracking_data
   local e = add ~= nil and _cert[add] or nil
   if e == nil or not rawequal(ctrl.remove_entity_from_tracking_data, e.remove) then return nil end
   return e.kind
end

local function _book_optout(self, kind)
   _optout[self] = kind
   if V691._cell_active then
      _c.cell_optout = _c.cell_optout + 1
      return
   end
   _c.optout = _c.optout + 1
   if _c.delivered == 0 then
      _c.delivered = 1
      log:always('V691 DELIVERED #1 %s inventory tracker activated without the item_quality_added listener (its tracking data never carries item_qualities)', kind)
   end
end

-- MP latched after activations: every live opted-out tracker gets the original listener. A tracker leaves the opt-out
-- set only on a confirmed restore (the original activate ran and the listener exists), a skip (destroyed, no
-- controller, a listener already present) or its own collection; a failed restore stays owned, is reported, and is
-- retried at the next activation while latched.
local function _restore_all(old)
   local pending = 0
   for t in pairs(_optout) do
      local sv = rawget(t, '_sv')
      if rawget(t, '__destroyed') == true or type(sv) ~= 'table' or sv.controller == nil or t._item_quality_listener ~= nil then
         _optout[t] = nil
         _c.restore_skipped = _c.restore_skipped + 1
      else
         local ok, err = pcall(old, t)
         if ok and t._item_quality_listener ~= nil then
            _optout[t] = nil
            _c.restored = _c.restored + 1
         else
            pending = pending + 1
            _c.restore_err = _c.restore_err + 1
            log:always('V691 listener restore failed on MP latch (kept for a retry): %s', ok and 'no listener after activate' or tostring(err))
         end
      end
   end
   _c.restore_pending = pending
end
V691._restore_all = _restore_all

function V691._make(old, cb)
   return function(self, ...)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         if (_c.restore_pending or 0) > 0 then _restore_all(old) end
         return old(self, ...)
      end
      _c.activations = _c.activations + 1
      local kind = V691.kind_of(self)
      if kind == nil or not rawequal(self._on_item_quality_added, cb) or self._item_quality_listener ~= nil then
         _c.kept = _c.kept + 1
         return old(self, ...)
      end
      _book_optout(self, kind)
   end
end

local function _bind()
   local IT = radiant.mods.require(IT_PATH)
   assert(type(IT) == 'table', 'InventoryTracker missing')
   assert(rawget(IT, '_aoc_v691') == nil, 'already patched')
   local old = rawget(IT, 'activate')
   _pin(old, 'it_activate')
   local cb = rawget(IT, '_on_item_quality_added')
   _pin(cb, 'ace_on_quality')
   _cert = _bind_certified()
   return IT, old, cb
end

local function _install_fix()
   local IT, old, cb = _bind()
   V691.orig = old
   IT._aoc_v691 = 'fix'
   IT.activate = V691._make(old, cb)
   MPGate.subscribe('v691_fix', function() _restore_all(old) end)
end

-- Callback walls come from the certified host clock (V-701); without it they stay -1 and timing_ok is 0.
local Clock = require 'lib.host_clock'
local _census_live = setmetatable({}, { __mode = 'k' })   -- tracker -> 'cert' | 'other'

function V691.census_live()
   local cert, other = 0, 0
   for t, kind in pairs(_census_live) do
      local sv = rawget(t, '_sv')
      if rawget(t, '__destroyed') ~= true and type(sv) == 'table' and sv.controller ~= nil then
         if kind == 'cert' then cert = cert + 1 else other = other + 1 end
      end
   end
   return cert, other
end

local function _install_census()
   local timed = Clock.certify()
   _k.timing_ok = timed and 1 or 0
   _k.clock_res_us = Clock.resolution_us()
   if not timed then
      _k.cb_cert_us, _k.cb_other_us = -1, -1
   end
   local IT, old, cb = _bind()
   V691.orig = old
   IT._aoc_v691 = 'census'
   IT.activate = function(self, ...)
      if not MPGate.latched() then
         local kind = V691.kind_of(self) and 'cert' or 'other'
         _census_live[self] = kind
         _k['act_' .. kind] = _k['act_' .. kind] + 1
      end
      return old(self, ...)
   end
   IT._on_item_quality_added = function(self, e, ...)
      if MPGate.latched() then
         _k.mp = _k.mp + 1
         return cb(self, e, ...)
      end
      local key = _census_live[self] == 'cert' and 'cb_cert' or 'cb_other'
      _k[key] = _k[key] + 1
      if _k.timing_ok ~= 1 then return cb(self, e, ...) end
      -- the clock reads never throw: the original always runs; a failed clock makes every wall -1 for the session
      local t = Clock.now_us()
      cb(self, e, ...)
      local d = Clock.elapsed_us(t)
      if d == nil then
         _k.timing_ok, _k.cb_cert_us, _k.cb_other_us = 0, -1, -1
      else
         _k[key .. '_us'] = _k[key .. '_us'] + d
      end
   end
   V691._census_listener = radiant.events.listen(stonehearth, 'stonehearth:item_quality_added', function()
      if not MPGate.latched() then _k.notices = _k.notices + 1 end
   end)
end

function V691.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v691_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   local fix = radiant.util.get_config('v691_fix', nil)
   local census = radiant.util.get_config('v691_census', false) == true
   if rawget(_G, 'stonehearth_ace') == nil then
      log:always('PATCH v691_fix SKIPPED (ACE not present)')
      return
   end
   if fix ~= true then
      log:always('PATCH v691_fix SKIPPED (%s)', fix == false and 'kill switch mods.aoc.v691_fix=false' or 'default off')
      if census then
         local okc, errc = pcall(_install_census)
         log:always('PATCH v691_census %s', okc and 'INSTALLED (pass-through tracker/notice/callback census; the originals always run)' or ('SKIPPED err=' .. tostring(errc)))
         if okc then
            pcall(function() require('lib.perf_counters').register('v691_census', _k) end)
         end
      end
      return
   end
   if census then
      log:always('PATCH v691_census SKIPPED (the fix owns the seam in this boot)')
   end
   local ok, err = pcall(_install_fix)
   log:always('PATCH v691_fix %s', ok and 'INSTALLED (resource-material, restocked and workbench trackers activate without the item quality listener; MP delegates to stock)' or ('SKIPPED err=' .. tostring(err)))
   if ok then
      pcall(function() require('lib.perf_counters').register('v691', _c) end)
   end
end

return V691
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 7a416985
