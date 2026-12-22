--[[
   Static prefilter for equipment-upgrade scans. The cached predicate covers
   only slot, role suitability, and required level. Lease state, equipped
   gear, season, quality, and value comparison always run live
   (ace_equipment_piece_component.lua:15-53).

   Shadow mode measures false negatives without changing behavior. Active
   mode skips only proven-false items and periodically runs an unfiltered
   audit. The first false negative disables filtering for the process.
]]

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('k29shadow'))

local K29Shadow = {}

local ACE_VERSION_LOCK = '0.9.6.22/0.9.6.22b'   -- lib/ace_version.lua decides

local _installed = false
local _c = {
   evals = 0,        -- Items evaluated by the shadow predicate.
   would_skip = 0,   -- Items rejected by the static predicate.
   cache_hits = 0,   -- Predicate results served from the cache.
   false_neg = 0,    -- Stock accepted an item rejected by the predicate.
   sig_fail = 0,     -- Predicate failure; stock remains authoritative.
   scans = 0,        -- Active mode: scan invocations.
   skipped = 0,      -- Active mode: items actually skipped.
   audits = 0,       -- Active mode: full-scan audits (no skips).
   filter_closed = 0,-- 1 after the atomic close (false negative seen).
   lean_items = 0,   -- V-1305: items judged against a scan's signature built once.
}

-- Active-mode safety gate; closes atomically on the first false negative.
local _filter_open = true

-- sig -> { [item_id] = true/false }; bounded to avoid retaining dead item IDs.
local _idx = {}
local _idx_entries = 0
local IDX_CAP = 20000

local function _roles_key(roles)
   -- get_roles returns a set, so the signature requires sorted keys.
   local keys = {}
   for r in pairs(roles or {}) do
      keys[#keys + 1] = tostring(r)
   end
   table.sort(keys)
   return table.concat(keys, ',')
end

-- Static prefix of is_upgrade_for. Live upgrade inputs do not belong here.
-- Returns nil (unknown -> stock) when the root cannot be inspected; only
-- source-equivalent rejections (stock returns at the same point) are false.
local function _static_candidate(item, job_uri, job_level, roles)
   local pip = item:get_component('stonehearth:iconic_form')
   if not pip then
      return false
   end
   local root = pip:get_root_entity()
   if not root or not root:is_valid() then
      -- Missing or invalid roots are unknown and must use the stock path.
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
   if ep:get_required_job_level(job_uri) > job_level then
      return false
   end
   return true
end

-- The scanning entity's job signature and the inputs of _static_candidate; nil when unknown.
local function _job_sig(entity)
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

-- Tri-state: true/false when provable, nil = unknown (always goes to stock).
local function _verdict_by_sig(sig, job_uri, level, roles, item)
   local bucket = _idx[sig]
   if not bucket then
      bucket = {}
      _idx[sig] = bucket
   end
   local id = item:get_id()
   local v = bucket[id]
   if v ~= nil then
      _c.cache_hits = _c.cache_hits + 1
      return v
   end
   v = _static_candidate(item, job_uri, level, roles)
   if v == nil then
      -- Unknown is never cached; the item is re-examined next time.
      return nil
   end
   if _idx_entries >= IDX_CAP then
      -- Prefer a cold cache to unbounded retention of item IDs.
      _idx = {}
      _idx_entries = 0
      _idx[sig] = { }
      bucket = _idx[sig]
   end
   bucket[id] = v
   _idx_entries = _idx_entries + 1
   return v
end

local function _shadow_verdict(self, item)
   local sig, job_uri, level, roles = _job_sig(self._entity)
   if sig == nil then
      return nil
   end
   return _verdict_by_sig(sig, job_uri, level, roles, item)
end

-- V-1305 (gate v1305_fix, default on): the guarded evaluation through fixed functions instead of a closure per
-- item, and in the prefilter scan the job signature built once per scan instead of once per item. Nothing in the
-- loop changes the entity's job before it returns (it returns as soon as the stock check makes the action ready),
-- so every item meets the same signature, counters and error path as before.
local LEAN = false
local _lean_seen = false

local function _guarded(self, item)
   if item and item:is_valid() then
      return _shadow_verdict(self, item)
   end
   return nil
end

local function _guarded_sig(sig, job_uri, level, roles, item)
   if item and item:is_valid() and sig ~= nil then
      return _verdict_by_sig(sig, job_uri, level, roles, item)
   end
   return nil
end

local function _counted(ok, verdict)
   if not ok or verdict == nil then
      _c.sig_fail = _c.sig_fail + 1
      return nil
   end
   _c.evals = _c.evals + 1
   if verdict == false then
      _c.would_skip = _c.would_skip + 1
   end
   return verdict
end

-- Guard predicate evaluation so diagnostics cannot interrupt the scan.
local function _verdict_or_nil(self, item)
   if LEAN then
      return _counted(pcall(_guarded, self, item))
   end
   local verdict = nil
   local ok = pcall(function()
      if item and item:is_valid() then
         verdict = _shadow_verdict(self, item)
      end
   end)
   if not ok or verdict == nil then
      _c.sig_fail = _c.sig_fail + 1
      return nil
   end
   _c.evals = _c.evals + 1
   if verdict == false then
      _c.would_skip = _c.would_skip + 1
   end
   return verdict
end

local function _assert_target_forms()
   assert(rawget(_G, 'stonehearth_ace'), 'ACE not present (vanilla mode)')
   local info = radiant.resources.load_json('/stonehearth_ace/version.json')
   assert(info and require('lib.ace_version').known(info.version, 'k29_shadow'), require('lib.ace_version').why('k29_shadow'))
   local FEU = radiant.mods.require('stonehearth.ai.actions.upgrade_equipment.find_equipment_upgrade_action')
   assert(type(FEU) == 'table', 'FindEquipmentUpgrade is missing')
   assert(type(FEU._check_equipment_piece) == 'function', '_check_equipment_piece is missing')
   assert(type(FEU._check_all_tracker_equipment) == 'function', '_check_all_tracker_equipment is missing')
   local EP = require 'stonehearth.components.equipment_piece.equipment_piece_component'
   assert(type(EP.get_slot) == 'function', 'get_slot is missing')
   assert(type(EP.suitable_for_roles) == 'function', 'suitable_for_roles is missing')
   assert(type(EP.get_required_job_level) == 'function', 'get_required_job_level is missing from the expected ACE implementation')
   assert(type(EP.is_upgrade_for) == 'function', 'is_upgrade_for is missing')
   return FEU
end

-- Pure shadow: stock decides, verdicts are only compared.
local function _k29s()
   local FEU = _assert_target_forms()
   assert(rawget(FEU, '_sperf_k29s') == nil, 'already shadowed')
   FEU._sperf_k29s = true

   local old_piece = FEU._check_equipment_piece
   FEU._check_equipment_piece = function(self, item, ...)
      local verdict = _verdict_or_nil(self, item)
      local was_ready = self._ready and true or false
      local r = old_piece(self, item, ...)
      -- A false negative invalidates the filter.
      if not was_ready and self._ready and verdict == false then
         _c.false_neg = _c.false_neg + 1
         pcall(function()
            log:always('K29SHADOW SHADOWFAIL false negative: item=%s (static filter missed a valid upgrade)',
               tostring(item))
         end)
      end
      return r
   end
end

-- Replica of the stock scan loop with statically rejected items skipped. ACE only patches
-- start_thinking and destroy (find_equipment_upgrade_action.lua:31-41).
local function _k29p(audit_n)
   local FEU = _assert_target_forms()
   assert(rawget(FEU, '_sperf_k29p') == nil, 'already prefiltered')
   -- The replica may replace only the stock scan loop. A type check cannot
   -- detect a foreign implementation, so verify its source and start line.
   local gi = nil
   if type(debug) == 'table' and type(debug.getinfo) == 'function' then
      gi = debug.getinfo(FEU._check_all_tracker_equipment, 'S')
   end
   assert(gi, 'debug.getinfo otillganglig -- bodyguard omojlig, patchen avstas')
   assert(string.find(tostring(gi.source), 'find_equipment_upgrade_action', 1, true) ~= nil,
      '_check_all_tracker_equipment has an unexpected implementation: ' .. tostring(gi.source))
   assert(gi.linedefined == 31,
      'unexpected linedefined=' .. tostring(gi.linedefined) .. ' (expected 31; method body changed)')
   FEU._sperf_k29p = true

   FEU._sperf_old__check_all = FEU._check_all_tracker_equipment
   FEU._check_all_tracker_equipment = function(self)
      _c.scans = _c.scans + 1
      -- Every Nth scan runs unfiltered and compares the predicate with stock.
      local audit = _filter_open and (_c.scans % audit_n == 0)
      if audit then
         _c.audits = _c.audits + 1
      end
      local lean = LEAN and _filter_open
      local sig, job_uri, level, roles, judged = nil, nil, nil, nil, 0
      if lean then
         local okS
         okS, sig, job_uri, level, roles = pcall(_job_sig, self._entity)
         if not okS then
            sig = nil
         end
      end
      for id, piece in self._tracker:get_tracking_data():each() do
         if piece and piece:is_valid() then
            -- Lua's and-or idiom collapses false into the fallback branch, so
            -- tri-state evaluation requires an explicit conditional.
            local verdict = nil
            if _filter_open then
               if lean then
                  verdict = _counted(pcall(_guarded_sig, sig, job_uri, level, roles, piece))
                  judged = judged + 1
                  if judged == 2 and not _lean_seen and sig ~= nil then
                     _lean_seen = true
                     pcall(log.always, log, 'V1305 DELIVERED #1 an equipment upgrade scan judged its items with one job signature built once')
                  end
               else
                  verdict = _verdict_or_nil(self, piece)
               end
            end
            if _filter_open and not audit and verdict == false then
               _c.skipped = _c.skipped + 1
            else
               local was_ready = self._ready and true or false
               self:_check_equipment_piece(piece)
               if audit and not was_ready and self._ready and verdict == false then
                  -- First false negative closes the filter atomically for
                  -- the rest of the process; this scan continues via stock.
                  _filter_open = false
                  _c.false_neg = _c.false_neg + 1
                  _c.filter_closed = 1
                  pcall(function()
                     log:always('K29SHADOW SHADOWFAIL AUDIT false negative: item=%s -- filter disabled for this process',
                        tostring(piece))
                  end)
               end
            end
         end
         if self._ready then
            return
         end
      end
   end
end

function K29Shadow.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   -- get_config depends on a fixed stack level and must not be tail-called.
   -- Default ON since 2026-08-15: large-scale proof (79 percent skip, zero
   -- false negatives over 55 audits) plus the interactive equip/promote/
   -- quality/save-load matrix both passed with the filter open throughout.
   -- The config remains the kill switch, and the Nth-audit guard closes the
   -- filter atomically on the first false negative in any session.
   local active = radiant.util.get_config('k29_prefilter', true)
   local shadow = radiant.util.get_config('k29_shadow', false)
   if active ~= true and shadow ~= true then
      return
   end

   local mode, ok, err
   if active == true then
      local audit_n = radiant.util.get_config('k29_audit_n', 16)
      if type(audit_n) ~= 'number' or audit_n < 2 then
         audit_n = 16
      end
      audit_n = math.floor(audit_n)   -- Modulo auditing requires an integer.
      mode = 'prefilter'
      ok, err = pcall(_k29p, audit_n)
   else
      mode = 'shadow'
      ok, err = pcall(_k29s)
   end
   log:always('PATCH k29_%s %s%s', mode, ok and 'INSTALLED' or 'SKIPPED',
      ok and '' or (' err=' .. tostring(err)))
   if not ok then
      return
   end
   local lean = radiant.util.get_config('v1305_fix', true)
   LEAN = lean ~= false
   if LEAN then
      log:always('PATCH v1305_k29 INSTALLED (an upgrade scan builds its job signature once and judges items without a closure each)')
   else
      log:always('PATCH v1305_k29 SKIPPED (kill switch mods.aoc.v1305_fix=false)')
   end

   local ticks = 0
   local done = false
   local interval = nil
   interval = require('lib.telemetry_gate').enabled() and radiant.set_realtime_interval('sperf k29shadow summary', 5000, function()
      if done then
         return
      end
      ticks = ticks + 1
      local sp = rawget(_G, 'aoc')
      local finished = sp and sp.benchmark_done == true
      if finished or ticks % 12 == 0 then
         log:always('K29SHADOW %s mode=%s evals=%d would_skip=%d cache_hits=%d false_neg=%d sig_fail=%d scans=%d skipped=%d audits=%d filter_open=%s',
            finished and 'FINAL' or 'SUMMARY', mode,
            _c.evals, _c.would_skip, _c.cache_hits, _c.false_neg, _c.sig_fail,
            _c.scans, _c.skipped, _c.audits, tostring(_filter_open))
      end
      if finished then
         done = true
         if interval then
            interval:destroy()
            interval = nil
         end
      end
   end)
end

function K29Shadow.verdict_or_nil(self, item)
   local v = _verdict_or_nil(self, item)
   return v
end

-- V-1305: for a scan loop that already holds the job signature (V-219): the parts once per scan, then each item
-- judged against them; the same verdicts and counters as verdict_or_nil
function K29Shadow.lean()
   return LEAN
end
K29Shadow.job_sig = _job_sig
function K29Shadow.verdict_with_sig(sig, job_uri, level, roles, item)
   _c.lean_items = _c.lean_items + 1
   if not _lean_seen then
      _lean_seen = true
      pcall(log.always, log, 'V1305 DELIVERED #1 an equipment upgrade scan judged its items with one job signature built once')
   end
   local v = _counted(pcall(_guarded_sig, sig, job_uri, level, roles, item))
   return v
end
function K29Shadow.counters()
   return _c
end

function K29Shadow.is_filter_open()
   return _filter_open
end

function K29Shadow.close_filter()
   _filter_open = false
   _c.filter_closed = 1
end

return K29Shadow
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file f9479d88
