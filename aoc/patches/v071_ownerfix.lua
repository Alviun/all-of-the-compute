--[[
   V-071 owner retirement of replaced inventory trackers (gate mods.aoc.v071_owner_fix, default ON since G-1084; kill switch
   mods.aoc.v071_owner_fix=false; SP only, MPGate.latched() -> stock).

   Storage restore (ACE ace_storage_component.lua:40-58) and ACE QuestStorage restore (quest_storage_component.lua:
   32-49) assign a new tracker to _sv.item_tracker and never destroy the deserialized one. Census 213652 (Ottoman):
   522 replaced trackers, none listening at the swap, all 522 activated afterwards by the engine (global
   stonehearth:item_quality_added listener, inventory_tracker.lua:35-37) and still alive 60 s later. Only
   InventoryTracker:destroy (:39-48) removes that listener and the sub-controller.

   Install is all-or-nothing: the effective restore bodies, the InventoryTracker destroy body and the live
   InventoryTracker / BasicInventoryTrackerController classes are pinned first; any mismatch -> SKIPPED, nothing wrapped.

   Binding (positive only): the owner's ORIGINAL restore ran once and returned; the owner component is still attached
   (ACE universal storage removes it and returns early -> stock); old and new values are instances of the live
   InventoryTracker class (metatable + method identity) whose sub-controller is a live BasicInventoryTrackerController (or nil).
   Activation is untouched. After the load (radiant:game_loaded + 5 s) an owned drain keeps a retired tracker on the
   stock path when it is still referenced by a live owner's _sv.item_tracker or an ACE AutoCraft
   _sv.ingredient_tracker/output_tracker, or when its sub-controller is shared with ANY of those trackers. A census
   read that throws makes the whole tick UNKNOWN: nothing is destroyed (5 unknown ticks park every entry as debt).
   Otherwise the stock destroy runs and counts only when confirmed (listener and sub-controller gone). A throw retries
   on the next tick; after 3 throws, or a destroy that returns unconfirmed, the entry is parked in _debt with its
   reason and kept referenced -- never counted released, never retried in a loop. Batches of 64 per tick.

   An owner that goes away: neither Storage:destroy (storage_component.lua:267-315, ACE :166-192) nor QuestStorage:destroy
   (quest_storage_component.lua:64-68) destroys its tracker, so every removed crate and everybody with a backpack who
   dies or leaves (hearthlings, travellers, goblins) left one listening for item qualities until the next load (measured:
   40 for 40 such owners). The tracker is now destroyed after the owner's own cleanup, unless a live AutoCraft holds it.
   The kill switch covers both halves; v071_gone=false turns off this half alone.
]]

local V071F = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v071owner'))
local MPGate = require 'lib.mp_gate'

local BATCH = 64
local MAX_TRIES = 3
local MAX_UNKNOWN = 5
local PINS = {
   storage_restore = { 'monkey_patches/ace_storage_component.lua', 40, 58, 'b6102fca:1188' },
   quest_restore = { 'components/quest_storage/quest_storage_component.lua', 32, 49, '98620572:1162' },
   tracker_destroy = { 'services/server/inventory/inventory_tracker.lua', 39, 48, '6a23f9d5:284' },
}
V071F.PINS = PINS

local _installed = false
local _c = { retired = 0, same = 0, detached = 0, not_tracker = 0, dup = 0, kept_owner = 0, kept_autocraft = 0,
             kept_shared_ctrl = 0, already_gone = 0, destroyed = 0, destroy_throw = 0, failed = 0, unconfirmed = 0,
             unknown_ticks = 0, parked_unknown = 0, drifted = 0, drains = 0, pending = 0, debt = 0, mp = 0, delivered = 0, receipt_err = 0,
             gone = 0, gone_kept = 0, gone_failed = 0, gone_delivered = 0 }
V071F.counters = _c

local _pending = {}                                        -- { t = tracker, kind = 'storage'|'quest', tries = n }
local _debt = {}                                           -- { t, kind, reason } kept referenced, never counted released
local _seen = setmetatable({}, { __mode = 'k' })           -- tracker -> true (dedupe)
local _owners = setmetatable({}, { __mode = 'k' })         -- live owner component -> true
local _autocraft = setmetatable({}, { __mode = 'k' })      -- live AutoCraft component -> true
V071F._pending = _pending
V071F._debt = _debt
local IT, BIT = nil, nil

function V071F.body_hash(fn)
   if type(fn) ~= 'function' or type(string.dump) ~= 'function' then return nil end
   local ok, d = pcall(require('lib.body_dump').dump, fn)
   if not ok or type(d) ~= 'string' or #d < 21 then return nil end
   local sizet = d:byte(9)
   if sizet ~= 4 and sizet ~= 8 then return nil end
   local len = 0
   for k = sizet, 1, -1 do len = len * 256 + d:byte(12 + k) end
   local body = d:sub(12 + sizet + len + 1)
   if #body == 0 then return nil end
   local h = 5381
   for k = 1, #body do h = (h * 33 + body:byte(k)) % 4294967296 end
   return string.format('%08x:%d', h, #body)
end

local function _matches(fn, pin)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or d.short_src or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   local h = V071F.body_hash(fn)
   if src:sub(-#pin[1]) == pin[1] and d.linedefined == pin[2] and d.lastlinedefined == pin[3] and h == pin[4] then return true end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(h)
end
V071F._matches = _matches

-- a native (C) function: live controller instances carry the datastore's own teardown as an instance destroy
-- (224719: inst_destroy=[C]); a Lua function in that slot is foreign
function V071F._is_native(fn)
   local ok, d = pcall(debug.getinfo, fn, 'S')
   return ok and type(d) == 'table' and d.what == 'C'
end

-- the instance's own destroy slot is absent (class dispatcher) or native; anything else is foreign
local function _own_destroy_ok(x)
   local d = rawget(x, 'destroy')
   return d == nil or (type(d) == 'function' and V071F._is_native(d))
end

local function _is_tracker(t)
   if type(t) ~= 'table' then return false end
   local ok, v = pcall(function()
      -- class identity: the live InventoryTracker metatable, its class methods, and a native/absent instance destroy
      if not (getmetatable(t) == IT and type(t.destroy) == 'function' and _own_destroy_ok(t)
              and rawequal(t.add_item, IT.add_item) and rawequal(t.remove_item, IT.remove_item)
              and rawequal(t._on_item_quality_added, IT._on_item_quality_added)) then return false end
      local ct = t._sv and t._sv.controller
      if ct == nil then return true end
      -- the sub-controller: the live BasicInventoryTrackerController class, native/absent instance destroy
      return type(ct) == 'table' and getmetatable(ct) == BIT and _own_destroy_ok(ct)
         and rawequal(ct.add_entity_to_tracking_data, BIT.add_entity_to_tracking_data)
   end)
   return ok and v == true
end
V071F._is_tracker = _is_tracker

-- one bounded row naming which identity check refused the first non-tracker (diagnostic, no behaviour)
local _diag_done = false
local function _diag(which, t)
   if _diag_done then return end
   _diag_done = true
   pcall(function()
      local function b(v) return v and 1 or 0 end
      local function src(fn)
         if type(fn) ~= 'function' then return type(fn) end
         local d = debug.getinfo(fn, 'S')
         return tostring(d.short_src) .. ':' .. tostring(d.linedefined)
      end
      local ct = type(t) == 'table' and t._sv and t._sv.controller
      log:always('V071FIX NOTTRACKER which=%s type=%s mt_is_IT=%d destroy=%d add=%d remove=%d quality=%d raw_destroy=%d raw_add=%d raw_quality=%d inst_destroy=%s IT_destroy=%s inst_add=%s ctrl=%s ctrl_add=%d ctrl_add_src=%s BIT_add_src=%s own_destroy_ok=%d ctrl_mt_BIT=%d ctrl_own_destroy_ok=%d ctrl_raw_destroy=%s',
         which, type(t), b(getmetatable(t) == IT), b(rawequal(t.destroy, IT.destroy)), b(rawequal(t.add_item, IT.add_item)),
         b(rawequal(t.remove_item, IT.remove_item)), b(rawequal(t._on_item_quality_added, IT._on_item_quality_added)),
         b(rawget(t, 'destroy') ~= nil), b(rawget(t, 'add_item') ~= nil), b(rawget(t, '_on_item_quality_added') ~= nil),
         src(t.destroy), src(IT.destroy), src(t.add_item), type(ct),
         b(type(ct) == 'table' and rawequal(ct.add_entity_to_tracking_data, BIT.add_entity_to_tracking_data)),
         src(type(ct) == 'table' and ct.add_entity_to_tracking_data), src(BIT.add_entity_to_tracking_data),
         b(type(t) == 'table' and _own_destroy_ok(t)), b(type(ct) == 'table' and getmetatable(ct) == BIT),
         b(type(ct) == 'table' and _own_destroy_ok(ct)), src(type(ct) == 'table' and rawget(ct, 'destroy')))
   end)
end
local function _make_restore(old, kind, comp_name)
   return function(self, ...)
      if MPGate.latched() then _c.mp = _c.mp + 1; return old(self, ...) end   -- MP first: stock, nothing read or recorded
      local pre = nil
      pcall(function() pre = self._sv.item_tracker end)
      old(self, ...)   -- the original exactly once; a throw propagates and nothing is recorded
      _owners[self] = true
      local post = nil
      pcall(function() post = self._sv.item_tracker end)
      if pre == nil or rawequal(pre, post) then _c.same = _c.same + 1; return end
      local attached = false
      pcall(function() attached = rawequal(self._entity:get_component(comp_name), self) end)
      if not attached then _c.detached = _c.detached + 1; return end
      if not _is_tracker(pre) then _diag('pre', pre); _c.not_tracker = _c.not_tracker + 1; return end
      if not _is_tracker(post) then _diag('post', post); _c.not_tracker = _c.not_tracker + 1; return end
      if _seen[pre] then _c.dup = _c.dup + 1; return end
      _seen[pre] = true
      _pending[#_pending + 1] = { t = pre, kind = kind, tries = 0 }
      _c.retired = _c.retired + 1
   end
end

-- nil when any read throws (UNKNOWN: the caller destroys nothing this tick)
local function _live_sets()
   local trackers, ac, ctrls = {}, {}, {}
   local function add(set, t)
      if t == nil then return end
      set[t] = true
      local ct = t._sv and t._sv.controller
      if ct ~= nil then ctrls[ct] = true end
   end
   local ok = pcall(function()
      for owner in pairs(_owners) do add(trackers, owner._sv.item_tracker) end
      for comp in pairs(_autocraft) do
         add(ac, comp._sv.ingredient_tracker)
         add(ac, comp._sv.output_tracker)
      end
   end)
   if not ok then return nil end
   return trackers, ac, ctrls
end

local function _confirmed(t)
   local ok, v = pcall(function() return t._item_quality_listener == nil and (t._sv == nil or t._sv.controller == nil) end)
   return ok and v == true
end

local function _gone(t)
   local ok, v = pcall(function() return radiant.is_destroyed_controller(t) == true end)
   return ok and v == true
end

local function _park(e, reason)
   _debt[#_debt + 1] = { t = e.t, kind = e.kind, reason = reason }
   _c.debt = #_debt
end

local function _receipt(kind)
   if _c.delivered ~= 0 then return end
   _c.delivered = 1
   if not pcall(function()
      log:always('V071 DELIVERED #1 a replaced %s inventory tracker was destroyed after its owner swapped it (item quality listener and controller released)', kind)
   end) then _c.receipt_err = _c.receipt_err + 1 end
end

local function _replace_pending(keep)
   for i = #_pending, 1, -1 do _pending[i] = nil end
   for i = 1, #keep do _pending[i] = keep[i] end
   _c.pending = #_pending
end

-- one drain tick: returns true while entries remain
local function _drain()
   if MPGate.latched() then return false end
   _c.drains = _c.drains + 1
   local trackers, ac, ctrls = _live_sets()
   if trackers == nil then
      _c.unknown_ticks = _c.unknown_ticks + 1
      _c.pending = #_pending
      if _c.unknown_ticks >= MAX_UNKNOWN then
         for i = 1, #_pending do _park(_pending[i], 'unknown census'); _c.parked_unknown = _c.parked_unknown + 1 end
         _replace_pending({})
         return false
      end
      return true
   end
   local keep = {}
   local n = 0
   for i = 1, #_pending do
      local e = _pending[i]
      if n >= BATCH then
         keep[#keep + 1] = e
      else
         n = n + 1
         local t = e.t
         local okc, ct = pcall(function() return t._sv and t._sv.controller end)
         if not okc then
            -- unreadable now: no destroy; bounded like the census UNKNOWN, then parked as debt
            e.unknown = (e.unknown or 0) + 1
            if e.unknown >= MAX_UNKNOWN then _c.parked_unknown = _c.parked_unknown + 1; _park(e, 'unreadable') else keep[#keep + 1] = e end
         elseif trackers[t] then _c.kept_owner = _c.kept_owner + 1
         elseif ac[t] then _c.kept_autocraft = _c.kept_autocraft + 1
         elseif ct ~= nil and ctrls[ct] then _c.kept_shared_ctrl = _c.kept_shared_ctrl + 1
         elseif _gone(t) then _c.already_gone = _c.already_gone + 1
         elseif not _is_tracker(t) then
            -- late bind (G-1083): the target changed after enqueue (metatable, controller or own destroy): no destroy
            _c.drifted = _c.drifted + 1
            _park(e, 'identity changed')
         else
            local ok = pcall(function() t:destroy() end)
            if not ok then
               _c.destroy_throw = _c.destroy_throw + 1
               e.tries = e.tries + 1
               if e.tries < MAX_TRIES then keep[#keep + 1] = e else _c.failed = _c.failed + 1; _park(e, 'destroy threw') end
            elseif _confirmed(t) then
               _c.destroyed = _c.destroyed + 1
               _receipt(e.kind)
            else
               _c.unconfirmed = _c.unconfirmed + 1
               _park(e, 'destroy unconfirmed')
            end
         end
      end
   end
   _replace_pending(keep)
   return #_pending > 0
end
V071F._drain = _drain

-- the owner's own destroy exactly once, then its tracker; a throw of the owner's destroy propagates as before
function V071F._make_gone(old, kind)
   return function(self, ...)
      if MPGate.latched() then _c.mp = _c.mp + 1; return old(self, ...) end
      local t = nil
      pcall(function() t = self._sv.item_tracker end)
      old(self, ...)
      if t == nil or _gone(t) then return end
      local held = false
      if not pcall(function()
         for comp in pairs(_autocraft) do
            if rawequal(comp._sv.ingredient_tracker, t) or rawequal(comp._sv.output_tracker, t) then held = true end
         end
      end) then held = true end
      if held or not _is_tracker(t) then _c.gone_kept = _c.gone_kept + 1; return end
      if pcall(function() t:destroy() end) and _confirmed(t) then
         _c.gone = _c.gone + 1
         if _c.gone_delivered == 0 and not V071F._cell_active then
            _c.gone_delivered = 1
            pcall(function() log:always('V071 DELIVERED #2 the inventory tracker of a %s that went away was destroyed with it', kind) end)
         end
      else
         _c.gone_failed = _c.gone_failed + 1
      end
   end
end

-- V-131 (default on since 0.88.0) wraps the InventoryTracker destroy slot with its own listener cleanup and calls the
-- original exactly once, so the stock teardown this module relies on still runs. Accept exactly that wrapper (by
-- identity) and return the original under it for the stock pin; anything else stays foreign.
function V071F._v131_inner(fn)
   -- not pcall(require, ...) nor a tail call: env.lua resolves a relative require from the calling frame
   local okm, V131 = pcall(function() local m = require('patches.v131_membergen'); return m end)
   if not okm or type(V131) ~= 'table' or V131.destroy_wrapper == nil then return nil end
   if not rawequal(fn, V131.destroy_wrapper) or type(V131.prev_destroy) ~= 'function' then return nil end
   return V131.prev_destroy
end

local function _install()
   local SC = radiant.mods.require('stonehearth.components.storage.storage_component')
   local QS = radiant.mods.require('stonehearth_ace.components.quest_storage.quest_storage_component')
   local AC = radiant.mods.require('stonehearth_ace.components.auto_craft.auto_craft_component')
   local ITc = radiant.mods.require('stonehearth.services.server.inventory.inventory_tracker')
   local BITc = radiant.mods.require('stonehearth.services.server.inventory.basic_inventory_tracker_controller')
   assert(type(SC) == 'table' and type(QS) == 'table' and type(AC) == 'table' and type(ITc) == 'table' and type(BITc) == 'table', 'classes missing')
   local qr, ac_activate = rawget(QS, 'restore'), rawget(AC, 'activate')
   -- ACE's storage restore in the slot, or under a listed wrapper (Ethereal Storage) in that wrapper's backup field
   local RS = require 'lib.reseat'
   local sr_field, sr, via = RS.resolve(SC, 'restore', function(f) return (_matches(f, PINS.storage_restore)) end)
   if not sr_field then
      local _, w1 = _matches(rawget(SC, 'restore'), PINS.storage_restore)
      error('storage restore is not the pinned ACE body: ' .. tostring(w1), 0)
   end
   V071F.where = RS.where(sr_field, via)
   local ok2, w2 = _matches(qr, PINS.quest_restore); assert(ok2, 'quest storage restore is not the pinned ACE body: ' .. tostring(w2))
   local it_destroy = rawget(ITc, '__user_destroy') or rawget(ITc, 'destroy')
   local ok3, w3 = _matches(it_destroy, PINS.tracker_destroy)
   if not ok3 then
      local inner = V071F._v131_inner(it_destroy)
      if inner then ok3, w3 = _matches(inner, PINS.tracker_destroy) end
   end
   assert(ok3, 'InventoryTracker destroy is not the pinned stock body: ' .. tostring(w3))
   assert(type(ac_activate) == 'function', 'AutoCraftComponent.activate missing')
   for _, m in ipairs({ 'add_item', 'remove_item', '_on_item_quality_added' }) do assert(type(ITc[m]) == 'function', 'InventoryTracker.' .. m .. ' missing') end
   assert(type(BITc.add_entity_to_tracking_data) == 'function', 'BasicInventoryTrackerController shape')
   -- every check passed. The load listener is registered first (a throw there mutates nothing); the three wrappers
   -- follow; any failure restores exactly the slots that still hold our own wrappers and releases the listener.
   local started = false
   local listener = radiant.events.listen_once(radiant, 'radiant:game_loaded', function()
      if started then return end
      started = true
      V071F._timer = radiant.set_realtime_timer('v071 owner drain start', 5000, function()
         if not _drain() then return end
         V071F._interval = radiant.set_realtime_interval('v071 owner drain', 1000, function()
            if not _drain() and V071F._interval then
               V071F._interval:destroy()
               V071F._interval = nil
            end
         end)
      end)
   end)
   V071F._listener = listener
   local w_sr = _make_restore(sr, 'storage', 'stonehearth:storage')
   local w_qr = _make_restore(qr, 'quest', 'stonehearth_ace:quest_storage')
   local w_ac = function(self, ...)
      if MPGate.latched() then return ac_activate(self, ...) end   -- MP first: stock, no registration
      _autocraft[self] = true
      return ac_activate(self, ...)
   end
   local gone = {}   -- { class, slot, the function there, ours }
   if radiant.util.get_config('v071_gone', true) ~= false then
      for _, e in ipairs({ { SC, 'storage' }, { QS, 'quest storage' } }) do
         local slot = type(rawget(e[1], '__user_destroy')) == 'function' and '__user_destroy' or 'destroy'
         local old = rawget(e[1], slot)
         assert(type(old) == 'function', e[2] .. ' destroy missing')
         gone[#gone + 1] = { e[1], slot, old, V071F._make_gone(old, e[2]) }
      end
   end
   local ok, err = pcall(function()
      IT, BIT = ITc, BITc
      for _, g in ipairs(gone) do g[1][g[2]] = g[4] end
      SC[sr_field] = w_sr
      QS.restore = w_qr
      AC.activate = w_ac
      if V071F._fault_after_wrap then error('injected install fault') end   -- test seam only
   end)
   if not ok then
      for _, g in ipairs(gone) do
         if rawequal(rawget(g[1], g[2]), g[4]) then g[1][g[2]] = g[3] end
      end
      if rawequal(rawget(SC, sr_field), w_sr) then SC[sr_field] = sr end
      if rawequal(rawget(QS, 'restore'), w_qr) then QS.restore = qr end
      if rawequal(rawget(AC, 'activate'), w_ac) then AC.activate = ac_activate end
      started = true   -- a listener that still fires does nothing
      local okd = listener == nil or pcall(function() listener:destroy() end)
      if not okd then V071F._listener_debt = listener end
      V071F._listener = nil
      IT, BIT = nil, nil
      error(err, 0)
   end
   RS.note('v071_owner_fix', SC, 'restore', w_sr)
end

function V071F.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v071_owner_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if rawget(_G, 'stonehearth_ace') == nil then
      log:always('PATCH v071_owner_fix SKIPPED (ACE not present)')
      return
   end
   -- default ON since G-1084 (source/default GO on 107F6DC0); explicit false is the kill switch
   if radiant.util.get_config('v071_owner_fix', true) == false then
      log:always('PATCH v071_owner_fix SKIPPED (kill switch mods.aoc.v071_owner_fix=false)')
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v071_owner_fix %s', ok and ('INSTALLED (Storage/QuestStorage trackers replaced on load, and those of an owner that goes away, are destroyed unless an owner or AutoCraft holds them or their controller; unknown/failed/unconfirmed kept as debt; sp-only' .. tostring(V071F.where or '') .. ')')
      or ('SKIPPED err=' .. tostring(err)))
   if ok then
      pcall(function() require('lib.perf_counters').register('v071_owner_fix', _c) end)
      V071F._row_timer = require('lib.telemetry_gate').enabled() and radiant.set_realtime_interval('v071 owner row', 30000, function()
         log:always('V071FIX retired=%d same=%d detached=%d not_tracker=%d dup=%d kept_owner=%d kept_autocraft=%d kept_shared_ctrl=%d already_gone=%d destroyed=%d destroy_throw=%d failed=%d unconfirmed=%d unknown_ticks=%d parked_unknown=%d drifted=%d debt=%d drains=%d pending=%d delivered=%d gone=%d gone_kept=%d gone_failed=%d',
            _c.retired, _c.same, _c.detached, _c.not_tracker, _c.dup, _c.kept_owner, _c.kept_autocraft, _c.kept_shared_ctrl,
            _c.already_gone, _c.destroyed, _c.destroy_throw, _c.failed, _c.unconfirmed, _c.unknown_ticks, _c.parked_unknown, _c.drifted,
            _c.debt, _c.drains, _c.pending, _c.delivered, _c.gone, _c.gone_kept, _c.gone_failed)
      end) or nil
   end
end

return V071F
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 6e9815ab
