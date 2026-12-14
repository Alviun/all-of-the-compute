--[[
   V-131 (default on since 0.88.0; kill switch mods.aoc.v131_fix=false; SP only via lib.mp_gate). Correctness and
   teardown legs R48/R49 (G1037); the named inclusive cost pair (G1051: index, audits, listeners, GC against the V-219
   rebuilds) on peaceful Ottoman A/B/B/A, cells_control_20261023_160823 / cells_fix_20261023_161817 /
   cells_fix_20261023_162806 / cells_control_20261023_163819: no measurable net cost (lua bucket +1 %, ai -8 %, frame
   equal, all within the A/A spread), 0 mismatches and 0 false negatives in 1 230 scans.

   Mechanism. FindEquipmentUpgrade scans the player's equipment tracker in full at every start_thinking (stock
   find_equipment_upgrade_action.lua:12-25 / ACE ace_find_equipment_upgrade_action.lua:4-20; the action is step one of
   the stonehearth:work compound at priority 0.93, upgrade_equipment_action.lua:1-15) and on every job_changed,
   level_up and ACE equipment_role_changed wake (:27-29, ACE :14-18). The live composition is V591 (V-071 tracker
   replicas) -> K29 (static prefilter) -> V219 (R-219: ordered survivor arrays per tracker and job signature,
   aoc/patches/v219_survivors.lua:133-204). V219 discards every array of a tracker on each
   InventoryTracker:reevaluate_item (:124-131), and Inventory:update_item_container reevaluates every tracker for
   every item whose container changes (inventory.lua:1011-1044). In a hauling colony the equipment tracker's arrays
   are therefore dropped several times per second although its membership is unchanged, and the next start_thinking
   iterates the whole tracker again, with K29's per-item verdict recomputing the job signature for every entry
   (k29_shadow.lua:79-122). C-268 Ottoman: 1 124 scans, 753 misses, 208 hits, 1 320 generation bumps.

   Fix: V219's scan with two changes.
     1. A tracker's arrays are dropped only by its item_added:sync / item_removed:sync events, which the pinned V-071
        add_item/remove_item emit for every tracking_data mutation (v591_wins.lua:105-108, :129-140); a reevaluate
        that changes no membership keeps them.
     2. The job signature and its parts are read once per scan; K29's static predicate (k29_shadow.lua:52-76, same
        order and tri-state) uses them, cached per signature and item id.
   A hit iterates the stored ids in the stored native order and runs the unchanged _check_equipment_piece on every
   still-valid one, so lease, equipped gear, season, quality and value stay live and the sequence of
   _check_equipment_piece calls is V219's miss sequence. Arrays are stored only after a complete scan whose generation
   did not move. Every Nth scan (v131_audit_n, default 16) is an unfiltered audit: a static false negative closes K29's
   process-wide filter (as V219), and a stored array that differs from the audit's fresh one at the same generation
   (an unannounced membership or order change) closes this module; both then delegate to the V219 body.

   Delegation to the replaced V219 body: MP, a closed filter, no job signature, a tracker whose listeners could not be
   registered. Install pins V219's scan and reevaluate bodies, the V-071 add/remove replicas, the stock
   _check_equipment_piece and the equipment-piece methods the static predicate reads (span + compiled hash); any drift
   leaves every body shipped. Installs after V219Survivors and before V131Census.

   The reevaluate wrapper only counts reevaluates per scanned tracker so the module can tell when V219 would have
   rebuilt. Teardown: a pass-through wrapper on the tracker's live destroy slot (__user_destroy under unclasslib,
   destroy under radiant.class) releases this module's own two listeners of that tracker, then runs the original once
   (Inventory destroy and recompute retire trackers through it). A release that throws keeps its handle owned in
   _pending and is retried at the next tracker destroy; it is never booked as released. A destroyed tracker that an
   action still holds until its next start_thinking never gets new listeners: its scans delegate to the V219 body. Receipt: one bounded `V131 DELIVERED #1` at the first hit outside a cell that V219 would have served as a
   full rescan (a reevaluate since the array was built) and that skipped at least one tracker entry. Scans while
   V131._in_cell is set, or for an entity in V131._cell_ids, book cell_* counters and never the receipt.
]]

local MPGate = require 'lib.mp_gate'
local TXN = require 'lib.txn_install'
local K29 = require 'patches.k29_shadow'

local V131 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v131fix'))
local _installed = false
local _c = {
   scans = 0, hits = 0, misses = 0, audits = 0, partial = 0, saved_outer = 0, reeval_survived = 0,
   cell_scans = 0, cell_hits = 0, cell_misses = 0, cell_saved_outer = 0, cell_reeval_survived = 0,
   static_skips = 0, unknown = 0, bumps = 0, false_neg = 0, mismatch = 0, vc_resets = 0,
   delegated_mp = 0, delegated_closed = 0, delegated_shape = 0, listen_err = 0, release_err = 0,
   retired = 0, delivered = 0, receipt_err = 0,
}
V131.counters = _c
V131._in_cell = false
V131._cell_ids = {}
V131._force_audit = false
V131.prev = nil          -- the replaced scan body (V219's)
V131.prev_reeval = nil   -- the replaced reevaluate_item (V219's wrapper)

local ACE_VERSION_LOCK = '0.9.6.22/0.9.6.22b'   -- lib/ace_version.lua decides
local FEU_SRC = 'stonehearth/ai/actions/upgrade_equipment/find_equipment_upgrade_action.lua'
local EP_SRC = 'stonehearth/components/equipment_piece/equipment_piece_component.lua'
local ACE_EP_SRC = 'stonehearth_ace/monkey_patches/ace_equipment_piece_component.lua'
local V219_SRC = 'aoc/patches/v219_survivors.lua'
local V591_SRC = 'aoc/patches/v591_wins.lua'
local PINS = {
   v219_scan = { V219_SRC, 133, 216, 'b363eca9:3292' },   -- V-1305: K29 judges items against the scan's signature parts
   v219_reeval = { V219_SRC, 127, 130, 'd69e3210:182' },
   add_item = { V591_SRC, 89, 116, '5a827a8d:1426' },
   remove_item = { V591_SRC, 119, 148, '95468c3a:1445' },
   check_piece = { FEU_SRC, 54, 82, '4f019aae:721' },
   stock_scan = { FEU_SRC, 31, 41, '40e80f8e:489' },   -- the pristine body K29 keeps as _sperf_old__check_all (cells)
   is_upgrade_for = { ACE_EP_SRC, 12, 57, '6fe101c8:1186' },
   get_required_job_level = { ACE_EP_SRC, 8, 10, '5bc19f75:302' },
   get_slot = { EP_SRC, 48, 50, '49a084e3:118' },
   suitable_for_roles = { EP_SRC, 95, 103, 'cb900275:401' },
   get_roles = { EP_SRC, 78, 92, 'f75c4088:658' },
}
V131.PINS = PINS

local _open = true                                -- closes on an audit mismatch; never reopens in a session
local _seq = 0                                    -- audit cadence over every scan this body serves
local _audit_n = 16
local _state = setmetatable({}, { __mode = 'k' }) -- tracker -> { gen, caches, reevals, h_add, h_rem }
V131._state = _state
local _pending = {}                               -- tracker -> state whose release failed; owned until a retry succeeds
V131._pending = _pending
local _dead = setmetatable({}, { __mode = 'k' })  -- destroyed trackers: never get new listeners (a scan delegates)
V131._dead = _dead
local _vc, _vc_n = {}, 0                          -- sig -> { [item id] = static verdict }
local VC_CAP = 20000

function V131.body_hash(fn)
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

local function _matches(fn, p)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or d.short_src or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   if not (_ends_with_path(src, p[1]) and d.linedefined == p[2] and d.lastlinedefined == p[3]) then
      return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined)
   end
   local h, why = V131.body_hash(fn)
   if h ~= p[4] then return false, 'body ' .. tostring(h or why) .. ' pinned ' .. p[4] end
   return true
end
V131._matches = _matches

local function _roles_key(roles)
   local keys = {}
   for r in pairs(roles or {}) do
      keys[#keys + 1] = tostring(r)
   end
   table.sort(keys)
   return table.concat(keys, ',')
end

-- V219's _sig_of (v219_survivors.lua:26-42) returning its parts as well.
local function _sig_parts(self)
   local entity = self._entity
   if not entity or not entity:is_valid() then
      return nil
   end
   local job = entity:get_component('stonehearth:job')
   if not job then
      return nil
   end
   local job_uri = job:get_job_uri()
   local level = job:get_current_job_level()
   local roles = job:get_roles()
   if not job_uri or not roles then
      return nil
   end
   return tostring(job_uri) .. '|' .. tostring(level) .. '|' .. _roles_key(roles), job_uri, level, roles
end

-- K29's _static_candidate (k29_shadow.lua:52-76): false only where stock rejects at the same point, nil when unknown.
local function _static(item, job_uri, level, roles)
   local pip = item:get_component('stonehearth:iconic_form')
   if not pip then
      return false
   end
   local root = pip:get_root_entity()
   if not root or not root:is_valid() then
      return nil
   end
   local ep = root:get_component('stonehearth:equipment_piece')
   if not ep then
      return false
   end
   if not ep:get_slot() then
      return false
   end
   if not ep:suitable_for_roles(roles) then
      return false
   end
   if ep:get_required_job_level(job_uri) > level then
      return false
   end
   return true
end

local function _verdict(item, sig, job_uri, level, roles)
   local bucket = _vc[sig]
   if not bucket then
      bucket = {}
      _vc[sig] = bucket
   end
   local id = item:get_id()
   local v = bucket[id]
   if v ~= nil then
      return v
   end
   v = _static(item, job_uri, level, roles)
   if v == nil then
      return nil   -- unknown is never cached
   end
   if _vc_n >= VC_CAP then
      _vc = {}
      _vc_n = 0
      _c.vc_resets = _c.vc_resets + 1
      bucket = {}
      _vc[sig] = bucket
   end
   bucket[id] = v
   _vc_n = _vc_n + 1
   return v
end

local function _bump(st)
   st.gen = st.gen + 1
   st.caches = {}
   _c.bumps = _c.bumps + 1
end

local function _release_handles(st)
   local ok = true
   for _, k in ipairs({ 'h_add', 'h_rem' }) do
      local h = st[k]
      if h then
         if pcall(function() h:destroy() end) then
            st[k] = nil
         else
            ok = false   -- the handle stays owned for a later retry
            _c.release_err = _c.release_err + 1
         end
      end
   end
   return ok
end

-- The tracker's state with both membership listeners registered, or nil (the scan then delegates).
local function _state_for(tracker)
   if _dead[tracker] then return nil end
   local st = _state[tracker]
   if st then
      if st.broken then return nil end
      return st
   end
   st = { gen = 0, caches = {}, reevals = 0 }
   _state[tracker] = st
   local ok = pcall(function()
      st.h_add = radiant.events.listen(tracker, 'stonehearth:inventory_tracker:item_added:sync', function() _bump(st) end)
      st.h_rem = radiant.events.listen(tracker, 'stonehearth:inventory_tracker:item_removed:sync', function() _bump(st) end)
   end)
   if not ok or not st.h_add or not st.h_rem then
      st.broken = true
      _c.listen_err = _c.listen_err + 1
      _release_handles(st)
      return nil
   end
   return st
end

-- Drops a tracker's state after releasing its listeners; a failed release keeps the state (broken) owned in _pending.
local function _retire(tracker)
   local st = _state[tracker] or _pending[tracker]
   if not st then return true end
   st.broken = true
   if _release_handles(st) then
      _state[tracker] = nil
      _pending[tracker] = nil
      _c.retired = _c.retired + 1
      return true
   end
   _pending[tracker] = st
   return false
end

-- Cells and the control leg.
function V131._release(tracker)
   return _retire(tracker)
end

local function _destroy_slot(C)
   return (type(rawget(C, '__user_destroy')) == 'function') and '__user_destroy' or 'destroy'
end

-- Owner cleanup of this module's listeners runs in every mode (MP included); the original runs exactly once.
local function _make_destroy(orig)
   return function(self, ...)
      _dead[self] = true
      if next(_pending) ~= nil then
         for tr in pairs(_pending) do
            if tr ~= self and not pcall(_retire, tr) then _c.release_err = _c.release_err + 1 end
         end
      end
      if (_state[self] or _pending[self]) and not pcall(_retire, self) then
         _c.release_err = _c.release_err + 1
      end
      return orig(self, ...)
   end
end
V131._make_destroy = _make_destroy

local function _is_cell(self)
   if V131._in_cell then return true end
   if next(V131._cell_ids) == nil then return false end
   local ok, id = pcall(function() return self._entity:get_id() end)
   return ok and V131._cell_ids[id] == true
end

local function _receipt(self, kept, full, reevals)
   log:always('V131 DELIVERED #1 equipment upgrade scan for %s (id %s) served %d of %d tracker entries from its membership-bound survivor list after %d reevaluate(s); V-219 would have discarded the list and iterated all %d',
      tostring(self._entity), tostring(self._entity:get_id()), kept, full, reevals, full)
end

local function _book_hit(self, cell, st, entry)
   local saved = entry.full - #entry.arr
   local reevals = st.reevals - entry.reevals
   if cell then
      _c.cell_hits = _c.cell_hits + 1
      _c.cell_saved_outer = _c.cell_saved_outer + saved
      if reevals > 0 then _c.cell_reeval_survived = _c.cell_reeval_survived + 1 end
      return
   end
   _c.hits = _c.hits + 1
   _c.saved_outer = _c.saved_outer + saved
   if reevals > 0 then
      _c.reeval_survived = _c.reeval_survived + 1
      if _c.delivered == 0 and saved > 0 then
         _c.delivered = 1
         if not pcall(_receipt, self, #entry.arr, entry.full, reevals) then _c.receipt_err = _c.receipt_err + 1 end
      end
   end
end

-- The stored list, read as a hit reads it, against the audit's fresh list (its prefix when the audit stopped at a hit).
local function _same_order(entry, fresh, td, prefix)
   local j = 0
   for i = 1, #entry.arr do
      if prefix and j == #fresh then return true end
      local id = entry.arr[i]
      local piece = td:contains(id) and td:get(id)
      if piece and piece:is_valid() then
         j = j + 1
         if fresh[j] ~= id then return false end
      end
   end
   return j == #fresh
end

local function _close(why, self)
   _open = false
   _c.mismatch = _c.mismatch + 1
   pcall(function()
      log:always('V131 SHADOWFAIL AUDIT survivor list differs from the tracker at an unchanged generation (%s) for %s -- module closed, V-219 serves every later scan',
         tostring(why), tostring(self._entity))
   end)
end

-- v219_survivors.lua:133-204 with the membership-bound arrays and the per-scan job signature.
local function _scan(self)
   if MPGate.latched() then
      _c.delegated_mp = _c.delegated_mp + 1
      return V131.prev(self)
   end
   if not _open or not K29.is_filter_open() then
      _c.delegated_closed = _c.delegated_closed + 1
      return V131.prev(self)
   end
   local tracker = self._tracker
   local okS, sig, job_uri, level, roles = pcall(_sig_parts, self)
   local st = okS and sig and tracker ~= nil and _state_for(tracker) or nil
   if not st then
      _c.delegated_shape = _c.delegated_shape + 1
      return V131.prev(self)
   end

   local cell = _is_cell(self)
   if cell then _c.cell_scans = _c.cell_scans + 1 else _c.scans = _c.scans + 1 end
   _seq = _seq + 1
   local audit = V131._force_audit or (_seq % _audit_n == 0)
   V131._force_audit = false
   local entry = st.caches[sig]

   if entry and not audit then
      _book_hit(self, cell, st, entry)
      local td = tracker:get_tracking_data()
      local arr = entry.arr
      for i = 1, #arr do
         local id = arr[i]
         local piece = td:contains(id) and td:get(id)
         if piece and piece:is_valid() then
            self:_check_equipment_piece(piece)
         end
         if self._ready then
            return
         end
      end
      return
   end

   if audit then
      _c.audits = _c.audits + 1
   elseif cell then
      _c.cell_misses = _c.cell_misses + 1
   else
      _c.misses = _c.misses + 1
   end
   local gen0 = st.gen
   local td = tracker:get_tracking_data()
   local fresh = {}
   local full = 0
   for id, piece in td:each() do
      if piece and piece:is_valid() then
         full = full + 1
         local okV, verdict = pcall(_verdict, piece, sig, job_uri, level, roles)
         if not okV then
            verdict = nil
         end
         if verdict == nil then
            _c.unknown = _c.unknown + 1
         end
         if verdict == false and not audit then
            _c.static_skips = _c.static_skips + 1
         else
            if verdict ~= false then
               fresh[#fresh + 1] = id
            end
            local was_ready = self._ready and true or false
            self:_check_equipment_piece(piece)
            if audit and verdict == false and not was_ready and self._ready then
               -- First false negative closes the shared K-029 filter for the process (as V219).
               K29.close_filter()
               _c.false_neg = _c.false_neg + 1
               pcall(function()
                  log:always('V131 SHADOWFAIL AUDIT false negative: item=%s -- K-029 filter closed for this process', tostring(piece))
               end)
            end
         end
      end
      if self._ready then
         _c.partial = _c.partial + 1
         if audit and entry and st.gen == gen0 and not _same_order(entry, fresh, td, true) then
            _close('ids/order before the chosen item', self)
         end
         return
      end
   end
   if st.gen ~= gen0 then
      return
   end
   if audit and entry and not _same_order(entry, fresh, td, false) then
      _close('ids/order', self)
      return
   end
   if _open and K29.is_filter_open() then
      st.caches[sig] = { arr = fresh, full = full, reevals = st.reevals }
   end
end
V131.scan = _scan

local function _make_reeval(orig)
   return function(self, ...)
      if not MPGate.latched() then
         local st = _state[self]
         if st then
            st.reevals = st.reevals + 1
         end
      end
      return orig(self, ...)
   end
end
V131._make_reeval = _make_reeval

local function _resolve()
   local FEU = radiant.mods.require('stonehearth.ai.actions.upgrade_equipment.find_equipment_upgrade_action')
   assert(type(FEU) == 'table', 'FindEquipmentUpgrade missing')
   local IT = radiant.mods.require('stonehearth.services.server.inventory.inventory_tracker')
   assert(type(IT) == 'table', 'InventoryTracker missing')
   local EP = radiant.mods.require('stonehearth.components.equipment_piece.equipment_piece_component')
   assert(type(EP) == 'table', 'EquipmentPieceComponent missing')
   assert(rawget(FEU, '_sperf_v219') == true, 'V-219 survivors not installed (this module composes on V219Survivors)')
   assert(rawget(IT, '_sperf_v071') == true and rawget(IT, '_sperf_v219_reeval') == true, 'V-071/V-219 tracker bodies missing')
   for _, ch in ipairs({
      { rawget(FEU, '_check_all_tracker_equipment'), PINS.v219_scan, 'FindEquipmentUpgrade._check_all_tracker_equipment (V219)' },
      { FEU._check_equipment_piece, PINS.check_piece, 'FindEquipmentUpgrade._check_equipment_piece' },
      { rawget(IT, 'reevaluate_item'), PINS.v219_reeval, 'InventoryTracker.reevaluate_item (V219)' },
      { IT.add_item, PINS.add_item, 'InventoryTracker.add_item (V-071)' },
      { IT.remove_item, PINS.remove_item, 'InventoryTracker.remove_item (V-071)' },
      { EP.is_upgrade_for, PINS.is_upgrade_for, 'EquipmentPieceComponent.is_upgrade_for' },
      { EP.get_required_job_level, PINS.get_required_job_level, 'EquipmentPieceComponent.get_required_job_level' },
      { EP.get_slot, PINS.get_slot, 'EquipmentPieceComponent.get_slot' },
      { EP.suitable_for_roles, PINS.suitable_for_roles, 'EquipmentPieceComponent.suitable_for_roles' },
      { EP._get_roles, PINS.get_roles, 'EquipmentPieceComponent._get_roles' },
   }) do
      local ok, why = _matches(ch[1], ch[2])
      assert(ok, ch[3] .. ' is not the pinned body: ' .. tostring(why))
   end
   assert(type(K29.is_filter_open) == 'function' and type(K29.close_filter) == 'function', 'K-029 filter gate missing')
   return FEU, IT
end

local function _read_audit_n()
   local n = radiant.util.get_config('v131_audit_n', 16)
   if type(n) ~= 'number' or n < 2 then
      n = 16
   end
   return math.floor(n)
end

-- Cells in a leg without the install: binds the replaced body read-only so the scan can be compared.
function V131.bind()
   local FEU = _resolve()
   if V131.prev == nil then V131.prev = rawget(FEU, '_check_all_tracker_equipment') end
   _audit_n = _read_audit_n()
   return true
end

function V131.is_open()
   return _open
end

-- deps = { version = ACE version string, fault_arm = string|nil }
function V131.arm(deps)
   return TXN.run('v131_fix', function(t)
      local FEU, IT
      t:preflight(function()
         assert(require('lib.ace_version').known(deps.version, 'v131_membergen'), 'ACE ' .. tostring(deps.version) .. ' != locked ' .. ACE_VERSION_LOCK)
         FEU, IT = _resolve()
         assert(rawget(FEU, '_aoc_v131') == nil, 'already patched')
         assert(K29.is_filter_open(), 'K-029 filter already closed in this session')
         assert(type(rawget(IT, _destroy_slot(IT))) == 'function', 'InventoryTracker destroy slot missing')
      end)
      _audit_n = _read_audit_n()
      V131.prev = rawget(FEU, '_check_all_tracker_equipment')
      V131.prev_reeval = rawget(IT, 'reevaluate_item')
      V131.destroy_slot = _destroy_slot(IT)
      V131.prev_destroy = rawget(IT, V131.destroy_slot)
      t:mut(FEU, '_check_all_tracker_equipment', _scan)
      t:fault('after_scan')
      t:mut(IT, 'reevaluate_item', _make_reeval(V131.prev_reeval))
      t:fault('after_reeval')
      -- kept by identity: V-071's owner fix accepts exactly this wrapper over its pinned stock destroy
      V131.destroy_wrapper = _make_destroy(V131.prev_destroy)
      t:mut(IT, V131.destroy_slot, V131.destroy_wrapper)
      t:fault('after_destroy')
      t:sentinel(FEU, '_aoc_v131', true)
      t:commit()
   end, deps.fault_arm)
end

function V131.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v131_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   local gate = radiant.util.get_config('v131_fix', 'unset')
   if gate == false then
      log:always('PATCH v131_fix SKIPPED (kill switch mods.aoc.v131_fix=false)')
      return
   end
   local ok, err = pcall(function()
      assert(rawget(_G, 'stonehearth_ace'), 'ACE not present (vanilla mode)')
      local info = radiant.resources.load_json('/stonehearth_ace/version.json')
      local okA, errA = V131.arm({ version = info and tostring(info.version) })
      assert(okA, errA)
   end)
   log:always('PATCH v131_fix %s', ok and ('INSTALLED (V-219 scan replaced: survivor lists bound to tracker membership, per-scan job signature, audit every ' .. _audit_n .. '; MP delegates to V-219)')
      or ('SKIPPED err=' .. tostring(err)))
   if ok then
      pcall(function() require('lib.perf_counters').register('v131fix', _c) end)
   end
end

return V131
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file a635edd9
