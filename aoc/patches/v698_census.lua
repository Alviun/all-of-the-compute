--[[
   V-698 census (P9 red research; gate mods.aoc.v698_census, default OFF; server, read-only, single-player only).

   Permanent TYPE tasks are fed to every worker (task_feeder.lua:10-22/50-55/75-93). A TaskAction creates its child
   frame on the first start_thinking (task_action.lua:168-177, :45-52) and defers _start_stop_thinking (:54-122) to
   the next game loop; the four place/build TYPE leaves give no think output while their Town bucket
   (ace_town.lua:1072-1078) is exactly empty. Per activity this census records the bucket state at activation and at
   the deferred callback, the wall of the activation and of the child start/stop bodies, readiness, stops before the
   callback, and the supplied event tag against the bucket ACE derives from root placement data
   (ace_town.lua:1080-1134). Nothing is changed and there is no product receipt.

   Seams: pass-through wrappers on the live TaskAction.start_thinking/stop_thinking/_start_stop_thinking and
   AceTown.request_placement_task/request_build_placement_task, installed last (outside V-160/V-172/V-533), and
   V160.think_observer when that slot is free. A wrapper calls the original with the exact arguments and returns
   exactly its results; an error inside the original propagates unchanged and that call's bookkeeping is skipped.
   Bookkeeping runs under pcall. Records are keyed weakly by action and never reference it; the Town seen at
   activation sits in a weak-key/weak-value table.

   Deferred callback: under V-172 its armed flag (_sperf_armed) is cleared exactly before its callback re-enters;
   under the stock timer the first non-event re-entry after an activation that should think is taken.

   Cost: a matched call books its own wall (wrapper minus body). The PROBE row calibrates one clock read, the
   unmatched fast paths and the observer, and probe_est_us is the census's estimated total cost to subtract.
]]

local MPGate = require 'lib.mp_gate'
local TXN = require 'lib.txn_install'
local TelemetryGate = require 'lib.telemetry_gate'

local V698 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v698census'))
local getinfo = debug and debug.getinfo

local ACTION_PATH = 'stonehearth.services.server.tasks.task_action'
local TOWN_PATH = 'stonehearth.services.server.town.town'
local NO_PLACEMENT_TAG = '__NO_PLACEMENT_TAG__'   -- ace_town.lua:13
local EDGES = { 10, 25, 50, 100, 250, 500, 1000, 2500, 5000 }   -- histogram upper bounds in us, plus one overflow bucket
local SLOTS = { 'act_first', 'act_re', 'cb_lat', 'start_empty', 'start_nonempty', 'start_unknown', 'stop' }
local COUNTS = { 'activations', 'frames', 'restarts', 'e0_empty', 'e0_nonempty', 'e0_unknown', 'no_town', 'tag_missing',
   'cb', 'e1_empty', 'e1_nonempty', 'e1_unknown', 'filled_before_cb', 'drained_before_cb', 'town_changed',
   'cb_started', 'cb_refused', 'cb_noop', 'start_other', 'filled_in_body', 'ready_sync',
   'stop_before_cb', 'stop_before_cb_empty', 'stops', 'ready', 'unready', 'rejected', 'ready_on_empty',
   'ready_at_stop', 'unready_at_stop', 'calls' }
local TAG_CAP, PAIR_CAP, CALLER_CAP, SUMMARY_CAP, CALIB_N = 6, 8, 6, 60, 2000

-- Exact bodies the census depends on: { file basename, first line, last line, body hash }.
local PINS = {
   ta_frame = { 'task_action.lua', 45, 52, '8d5cafe2:413' },
   ta_sst = { 'task_action.lua', 54, 122, '65897150:3419' },
   ta_start = { 'task_action.lua', 168, 177, '17e35bae:576' },
   ta_stop = { 'task_action.lua', 179, 183, 'f7afdd74:282' },
   v160_sst = { 'v160_wins.lua', 101, 143, 'a207f22d:2019' },
   v172_start = { 'v172_fix.lua', 206, 250, 'aa17c765:2765' },
   v172_stop = { 'v172_fix.lua', 254, 270, '3808cbb2:729' },
   v172_sst = { 'v172_fix.lua', 296, 314, 'b2f8a4d8:859' },
   v533_sst = { 'v533_finitewake.lua', 198, 207, '39deb30e:578' },
   town_get_place = { 'ace_town.lua', 1072, 1074, '8d7673d0:218' },
   town_get_build = { 'ace_town.lua', 1076, 1078, '39442643:248' },
   town_req_place = { 'ace_town.lua', 1080, 1085, 'f1ab8ad1:571' },
   town_req_build = { 'ace_town.lua', 1091, 1096, '5c45965b:581' },
   town_req_inner = { 'ace_town.lua', 1102, 1134, '213a0c21:1631' },
   leaf_place_start = { 'place_item_type_on_structure_2.lua', 193, 204, 'aaff6ad6:694' },
   leaf_place_try = { 'place_item_type_on_structure_2.lua', 118, 182, '4a2e82a1:3306' },
   leaf_place_tag_start = { 'place_item_type_tag_on_structure.lua', 199, 211, '36f969bd:783' },
   leaf_place_tag_try = { 'place_item_type_tag_on_structure.lua', 120, 188, '8d10612e:3446' },
   leaf_build_start = { 'build_item_type_on_structure.lua', 192, 203, '805ee891:698' },
   leaf_build_try = { 'build_item_type_on_structure.lua', 117, 181, '3e66cbcc:3366' },
   leaf_build_tag_start = { 'build_item_type_tag_on_structure.lua', 197, 209, 'ce047934:787' },
   leaf_build_tag_try = { 'build_item_type_tag_on_structure.lua', 120, 186, '2c0fb8e2:3463' },
   v450_try = { 'v450_fix.lua', 121, 150, '3734a3ee:1448' },
   v336_try = { 'v336_fix.lua', 80, 87, 'c37233fd:537' },
   -- V-698's fix (v698_typerest.lua): its rest on the composed _start_stop_thinking and its leaf cursor reset
   v698f_sst = { 'v698_typerest.lua', 195, 213, '9f06af89:860' },
   v698f_leaf_start = { 'v698_typerest.lua', 181, 193, 'bed21fa1:1093' },
}
local OWNERS = {
   start_thinking = { 'ta_start', 'v172_start' },
   stop_thinking = { 'ta_stop', 'v172_stop' },
   sst = { 'ta_sst', 'v160_sst', 'v172_sst', 'v533_sst', 'v698f_sst' },
}
local TOWN_PINS = {
   { 'get_requested_placement_tasks', 'town_get_place' },
   { 'get_requested_build_placement_tasks', 'town_get_build' },
   { 'request_placement_task', 'town_req_place' },
   { 'request_build_placement_task', 'town_req_build' },
   { '_request_placement_task', 'town_req_inner' },
}

-- Task activity -> the Town ledger and tag its leaf reads (the leaves' _try_next_entry).
local ACTS = {
   { key = 'place', activity = 'stonehearth:place_item_type_on_structure_2', ledger = '_placement_tasks', tagged = false,
     leaf = 'stonehearth.ai.actions.place_item_type_on_structure_2', pin_start = 'leaf_place_start', pin_try = 'leaf_place_try',
     try_owners = { 'leaf_place_try', 'v450_try' } },
   { key = 'place_tag', activity = 'stonehearth_ace:place_item_type_tag_on_structure', ledger = '_placement_tasks', tagged = true,
     leaf = 'stonehearth_ace.ai.actions.place_item_type_tag_on_structure', pin_start = 'leaf_place_tag_start', pin_try = 'leaf_place_tag_try',
     try_owners = { 'leaf_place_tag_try', 'v450_try', 'v336_try' } },
   { key = 'build', activity = 'stonehearth_ace:build_item_type_on_structure', ledger = '_build_placement_tasks', tagged = false,
     leaf = 'stonehearth_ace.ai.actions.build_item_type_on_structure', pin_start = 'leaf_build_start', pin_try = 'leaf_build_try',
     try_owners = { 'leaf_build_try', 'v450_try' } },
   { key = 'build_tag', activity = 'stonehearth_ace:build_item_type_tag_on_structure', ledger = '_build_placement_tasks', tagged = true,
     leaf = 'stonehearth_ace.ai.actions.build_item_type_tag_on_structure', pin_start = 'leaf_build_tag_start', pin_try = 'leaf_build_tag_try',
     try_owners = { 'leaf_build_tag_try', 'v450_try' } },
}
local BY_ACT = {}

local function _new_stats()
   local s = { obs_us = 0, t = {}, tags = { k = 0, over = 0, order = {}, t = {} } }
   for _, k in ipairs(COUNTS) do s[k] = 0 end
   for _, k in ipairs(SLOTS) do
      local h = {}
      for i = 1, #EDGES + 1 do h[i] = 0 end
      s.t[k] = { n = 0, us = 0, max = 0, h = h }
   end
   return s
end
for _, A in ipairs(ACTS) do
   A.s = _new_stats()
   BY_ACT[A.activity] = A
end

local function _bounded() return { k = 0, over = 0, order = {}, t = {} } end
local function _new_ledger(name)
   return { name = name, requests = 0, match = 0, mismatch = 0, no_root = 0, derived_tagged = 0, obs_us = 0,
            pairs = _bounded(), callers = _bounded() }
end
local LEDGERS = { place = _new_ledger('place'), build = _new_ledger('build') }

local _installed = false
local _live = false   -- wrappers record only while true; an MP latch turns it off for the rest of the session
-- self_us: the census's own measured wall so far; a wrapper subtracts what accrued inside its body (the observer
-- runs inside a child start that reports ready synchronously) so body walls exclude census time.
local _c = { err = 0, mp = 0, obs_matched = 0, obs_matched_us = 0, summaries = 0, self_us = 0 }
local _nf = { start = 0, stop = 0, sst = 0, obs = 0 }   -- unmatched (fast-path) calls
local _rec = setmetatable({}, { __mode = 'k' })        -- action -> record (numbers, strings, booleans, its activity row)
local _town0 = setmetatable({}, { __mode = 'kv' })     -- action -> Town read at its last activation
local _probe = { clock_us = 0, fast_start_us = 0, fast_stop_us = 0, fast_sst_us = 0, observer_us = 0, calib = 'none' }
local _probe0 = { clock_us = 0 }
local _owners = { start = '?', stop = '?', sst = '?' }
local _ready_source = 'none'
local _t_install = 0
local _final_done = false
local _iv, _iv_armed = nil, false
local _err_logged = false

local _host_obj, _host_us, _clock_kind = nil, nil, 'radiant'
local function _bind_clock()
   local h = rawget(_G, '_host')
   if h ~= nil and type(h.get_realtime_us) == 'function' then
      _host_obj, _host_us, _clock_kind = h, h.get_realtime_us, 'host_us'
   end
end
local function _now()
   if _host_us ~= nil then return _host_us(_host_obj) end
   return radiant.get_realtime() * 1000000
end

local function _fault(e)
   _c.err = _c.err + 1
   if not _err_logged then
      _err_logged = true
      log:always('V698CENSUS ERR first=%s', tostring(e))
   end
end

local function _time(T, us)
   if us < 0 then us = 0 end
   T.n = T.n + 1
   T.us = T.us + us
   if us > T.max then T.max = us end
   local h = T.h
   for i = 1, #EDGES do
      if us < EDGES[i] then
         h[i] = h[i] + 1
         return
      end
   end
   h[#EDGES + 1] = h[#EDGES + 1] + 1
end

local function _bump(m, key, cap)
   local v = m.t[key]
   if v ~= nil then
      m.t[key] = v + 1
   elseif m.k >= cap then
      m.over = m.over + 1
   else
      m.k = m.k + 1
      m.order[m.k] = key
      m.t[key] = 1
   end
end

-- ------------------------------------------------------------------ pins
function V698.body_hash(fn)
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

local function _basename(short_src)
   local s = tostring(short_src):gsub('\\', '/')
   return (s:match('([^/]+)%.lua$') or s) .. '.lua'
end

local function _sig(fn)
   if type(fn) ~= 'function' or getinfo == nil then return nil end
   local ok, d = pcall(getinfo, fn, 'S')
   if not ok or type(d) ~= 'table' then return nil end
   return _basename(d.short_src), d.linedefined, d.lastlinedefined, (V698.body_hash(fn))
end

local function _sigstr(fn)
   local b, lo, hi, h = _sig(fn)
   return string.format('%s:%s-%s %s', tostring(b), tostring(lo), tostring(hi), tostring(h))
end

local function _matches(fn, name)
   local p = PINS[name]
   local b, lo, hi, h = _sig(fn)
   return b == p[1] and lo == p[2] and hi == p[3] and h == p[4]
end

local function _pin(fn, name, label)
   assert(type(fn) == 'function', label .. ' missing')
   if not _matches(fn, name) then
      local p = PINS[name]
      error(string.format('%s drifted: read %s pinned %s:%d-%d %s', label, _sigstr(fn), p[1], p[2], p[3], p[4]), 0)
   end
end

local function _owner(fn, label, names)
   assert(type(fn) == 'function', label .. ' missing')
   for _, n in ipairs(names) do
      if _matches(fn, n) then return n end
   end
   error(label .. ' unknown owner: ' .. _sigstr(fn), 0)
end

-- ------------------------------------------------------------------ bucket
-- 1 = exactly empty, 2 = non-empty, 0 = unknown. Same Town (work player) and table as the leaf's _try_next_entry;
-- the lookup mirrors AceTown:get_requested_[build_]placement_tasks without allocating its empty fallback.
-- An invalid entity or a player without a Town reads as 'town'.
local function _bucket(entity, A, tag)
   if A.tagged and tag == nil then return 0, nil, 'tag' end
   if entity == nil or not entity:is_valid() then return 0, nil, 'town' end
   local pid = radiant.entities.get_work_player_id(entity)
   local town = pid ~= nil and stonehearth.town:get_town(pid) or nil
   if not town then return 0, nil, 'town' end
   local tasks = town[A.ledger]
   if type(tasks) ~= 'table' then return 0, town, 'ledger' end
   local b = tasks[tag or NO_PLACEMENT_TAG]
   if b == nil or next(b) == nil then return 1, town, nil end
   return 2, town, nil
end

local function _tag_entry(A, tag)
   local m = A.s.tags
   local key = tag or '-'
   local e = m.t[key]
   if e ~= nil then return e end
   if m.k >= TAG_CAP then
      m.over = m.over + 1
      return nil
   end
   e = { cb = 0, e1_empty = 0, e1_nonempty = 0, e1_unknown = 0, started_empty = 0, started_nonempty = 0 }
   m.k = m.k + 1
   m.order[m.k] = key
   m.t[key] = e
   return e
end

-- ------------------------------------------------------------------ rows
local function _slot(T)
   return string.format('%d:%.0f:%.0f:%s', T.n, T.us, T.max, table.concat(T.h, '.'))
end

local function _fmt_bounded(m)
   if m.k == 0 then return '-' end
   local parts = {}
   for i, key in ipairs(m.order) do parts[i] = key .. ':' .. tostring(m.t[key]) end
   return table.concat(parts, ',')
end

local function _probe_est()
   local P = _probe
   local est = 0
   for _, A in ipairs(ACTS) do
      local S = A.s
      est = est + S.obs_us + S.calls * (P.clock_us + P.fast_sst_us)
   end
   est = est + _nf.start * P.fast_start_us + _nf.stop * P.fast_stop_us + _nf.sst * P.fast_sst_us
   est = est + math.max(0, _nf.obs - _c.obs_matched) * P.observer_us + _c.obs_matched_us
   for _, L in pairs(LEDGERS) do est = est + L.obs_us + L.requests * P.clock_us end
   return est
end

local function _emit(tag, full)
   local t = math.floor((_now() - _t_install) / 1000000)
   local tot = { activations = 0, cb = 0, cb_started = 0, stop_before_cb = 0, stops = 0, calls = 0, obs_us = 0,
                 se_n = 0, se_us = 0, sn_n = 0, sn_us = 0, su_n = 0, stop_us = 0, act_us = 0 }
   for _, A in ipairs(ACTS) do
      local S = A.s
      tot.activations = tot.activations + S.activations
      tot.cb = tot.cb + S.cb
      tot.cb_started = tot.cb_started + S.cb_started
      tot.stop_before_cb = tot.stop_before_cb + S.stop_before_cb
      tot.stops = tot.stops + S.stops
      tot.calls = tot.calls + S.calls
      tot.obs_us = tot.obs_us + S.obs_us
      tot.se_n, tot.se_us = tot.se_n + S.t.start_empty.n, tot.se_us + S.t.start_empty.us
      tot.sn_n, tot.sn_us = tot.sn_n + S.t.start_nonempty.n, tot.sn_us + S.t.start_nonempty.us
      tot.su_n = tot.su_n + S.t.start_unknown.n
      tot.stop_us = tot.stop_us + S.t.stop.us
      tot.act_us = tot.act_us + S.t.act_first.us + S.t.act_re.us
   end
   local requests, mismatch = 0, 0
   for _, L in pairs(LEDGERS) do
      requests = requests + L.requests
      mismatch = mismatch + L.mismatch
   end
   log:always('V698CENSUS %s t=%d live=%d mp=%d ready_source=%s activations=%d cb=%d cb_started=%d start_empty=%d start_nonempty=%d start_unknown=%d stop_before_cb=%d stops=%d start_empty_us=%.0f start_nonempty_us=%.0f stop_us=%.0f act_us=%.0f matched_calls=%d obs_us=%.0f fast_calls=%d observer_calls=%d observer_matched=%d requests=%d req_mismatch=%d clock_us=%.4f probe_est_us=%.0f err=%d',
      tag, t, _live and 1 or 0, _c.mp, _ready_source, tot.activations, tot.cb, tot.cb_started, tot.se_n, tot.sn_n, tot.su_n,
      tot.stop_before_cb, tot.stops, tot.se_us, tot.sn_us, tot.stop_us, tot.act_us, tot.calls, tot.obs_us,
      _nf.start + _nf.stop + _nf.sst, _nf.obs, _c.obs_matched, requests, mismatch, _probe.clock_us, _probe_est(), _c.err)
   for _, A in ipairs(ACTS) do
      local S = A.s
      log:always('V698CENSUS ACT %s act=%s activity=%s ledger=%s frames=%d activations=%d restarts=%d e0=%d/%d/%d no_town=%d tag_missing=%d cb=%d e1=%d/%d/%d filled_before_cb=%d drained_before_cb=%d town_changed=%d cb_started=%d cb_refused=%d cb_noop=%d start_other=%d filled_in_body=%d ready_sync=%d stop_before_cb=%d stop_before_cb_empty=%d stops=%d ready=%d unready=%d rejected=%d ready_on_empty=%d ready_at_stop=%d unready_at_stop=%d calls=%d obs_us=%.0f tags_over=%d',
         tag, A.key, A.activity, A.ledger, S.frames, S.activations, S.restarts, S.e0_empty, S.e0_nonempty, S.e0_unknown, S.no_town,
         S.tag_missing, S.cb, S.e1_empty, S.e1_nonempty, S.e1_unknown, S.filled_before_cb, S.drained_before_cb,
         S.town_changed, S.cb_started, S.cb_refused, S.cb_noop, S.start_other, S.filled_in_body, S.ready_sync,
         S.stop_before_cb, S.stop_before_cb_empty, S.stops, S.ready, S.unready, S.rejected, S.ready_on_empty,
         S.ready_at_stop, S.unready_at_stop, S.calls, S.obs_us, S.tags.over)
   end
   if not full then return end
   for _, A in ipairs(ACTS) do
      local T = A.s.t
      log:always('V698CENSUS TIME %s act=%s edges=%s act_first=%s act_re=%s cb_lat=%s start_empty=%s start_nonempty=%s start_unknown=%s stop=%s',
         tag, A.key, table.concat(EDGES, '.'), _slot(T.act_first), _slot(T.act_re), _slot(T.cb_lat),
         _slot(T.start_empty), _slot(T.start_nonempty), _slot(T.start_unknown), _slot(T.stop))
   end
   for _, A in ipairs(ACTS) do
      local m = A.s.tags
      for _, key in ipairs(m.order) do
         local e = m.t[key]
         log:always('V698CENSUS TAG %s act=%s tag=%s cb=%d e1=%d/%d/%d started_empty=%d started_nonempty=%d',
            tag, A.key, key, e.cb, e.e1_empty, e.e1_nonempty, e.e1_unknown, e.started_empty, e.started_nonempty)
      end
   end
   for _, name in ipairs({ 'place', 'build' }) do
      local L = LEDGERS[name]
      log:always('V698CENSUS REQ %s ledger=%s requests=%d match=%d mismatch=%d no_root=%d derived_tagged=%d pairs=%s pairs_over=%d callers=%s callers_over=%d obs_us=%.0f',
         tag, name, L.requests, L.match, L.mismatch, L.no_root, L.derived_tagged, _fmt_bounded(L.pairs), L.pairs.over,
         _fmt_bounded(L.callers), L.callers.over, L.obs_us)
   end
   local P = _probe
   log:always('V698CENSUS PROBE %s clock=%s calib=%s n=%d clock_us=%.4f clock_us_install=%.4f fast_start_us=%.4f fast_stop_us=%.4f fast_sst_us=%.4f observer_us=%.4f fast_start=%d fast_stop=%d fast_sst=%d observer_calls=%d observer_matched_us=%.0f probe_est_us=%.0f',
      tag, _clock_kind, P.calib, CALIB_N, P.clock_us, _probe0.clock_us, P.fast_start_us, P.fast_stop_us, P.fast_sst_us,
      P.observer_us, _nf.start, _nf.stop, _nf.sst, _nf.obs, _c.obs_matched_us, _probe_est())
end

local _calibrate   -- defined after the wrapper builders it measures

local function _final()
   if _final_done then return end
   _final_done = true
   local ok, e = pcall(_calibrate, 'final')
   if not ok then _fault(e) end
   _emit('FINAL', true)
end

local function _arm_interval()
   if _iv_armed then return end
   _iv_armed = true
   if not TelemetryGate.enabled() then return end
   local ticks = 0
   _iv = radiant.set_realtime_interval('aoc v698 census summary', 5000, function()
      ticks = ticks + 1
      local sp = rawget(_G, 'aoc')
      if sp ~= nil and sp.benchmark_done == true then
         local ok, e = pcall(_final)
         if not ok then _fault(e) end
         if _iv ~= nil then
            _iv:destroy()
            _iv = nil
         end
         return
      end
      if ticks % 12 == 0 and _c.summaries < SUMMARY_CAP then
         _c.summaries = _c.summaries + 1
         local ok, e = pcall(_emit, 'SUMMARY', false)
         if not ok then _fault(e) end
      end
   end)
end

-- ------------------------------------------------------------------ TaskAction bookkeeping
local function _pre_start(self, A)
   local rec = _rec[self]
   if rec == nil then
      rec = { A = A }
      _rec[self] = rec
   end
   local S = A.s
   S.activations = S.activations + 1
   if rec.pending then S.restarts = S.restarts + 1 end
   rec.pending = false
   rec.had_frame = self._execution_frame ~= nil
   local tag = nil
   local args = self._args
   if A.tagged and type(args) == 'table' then tag = args.placement_tag end
   rec.tag = tag
   local st, town, why = _bucket(self._entity, A, tag)
   rec.e0 = st
   if st == 1 then
      S.e0_empty = S.e0_empty + 1
   elseif st == 2 then
      S.e0_nonempty = S.e0_nonempty + 1
   else
      S.e0_unknown = S.e0_unknown + 1
      if why == 'town' then S.no_town = S.no_town + 1 elseif why == 'tag' then S.tag_missing = S.tag_missing + 1 end
   end
   _town0[self] = town
   return rec
end

local function _after_start(self, rec, us, t_end)
   local S = rec.A.s
   if rec.had_frame then
      _time(S.t.act_re, us)
   else
      _time(S.t.act_first, us)
      if self._execution_frame ~= nil then S.frames = S.frames + 1 end
   end
   rec.pending = true
   rec.v172 = rawget(self, '_sperf_armed') == true
   rec.t_arm = t_end
   _arm_interval()
end

-- Books a matched call's own wall: wrapper wall minus body wall (census time nested in the body is booked there).
local function _own(S, t0, a, b)
   local own = (_now() - t0) - (b - a)
   S.calls = S.calls + 1
   S.obs_us = S.obs_us + own
   _c.self_us = _c.self_us + own
end

local function _post_start(self, A, rec, t0, a, s0, ...)
   local b = _now()
   if rec ~= nil then
      local ok, e = pcall(_after_start, self, rec, (b - a) - (_c.self_us - s0), b)
      if not ok then _fault(e) end
   end
   _own(A.s, t0, a, b)
   return ...
end

local function _build_start(old)
   return function(self, ...)
      if not _live then return old(self, ...) end
      local A = BY_ACT[self._activity]
      if A == nil then
         _nf.start = _nf.start + 1
         return old(self, ...)
      end
      local t0 = _now()
      local okp, rec = pcall(_pre_start, self, A)
      if not okp then
         _fault(rec)
         rec = nil
      end
      local a = _now()
      local s0 = _c.self_us
      return _post_start(self, A, rec, t0, a, s0, old(self, ...))
   end
end

local function _pre_stop(self, A)
   local S = A.s
   local rec = _rec[self]
   if rec ~= nil and rec.pending then
      rec.pending = false
      S.stop_before_cb = S.stop_before_cb + 1
      if rec.e0 == 1 then S.stop_before_cb_empty = S.stop_before_cb_empty + 1 end
   end
   if self._thinking == true then
      if self._ready == true then S.ready_at_stop = S.ready_at_stop + 1 else S.unready_at_stop = S.unready_at_stop + 1 end
   end
end

local function _post_plain(A, t0, a, ...)
   _own(A.s, t0, a, _now())
   return ...
end

local function _build_stop(old)
   return function(self, ...)
      if not _live then return old(self, ...) end
      local A = BY_ACT[self._activity]
      if A == nil then
         _nf.stop = _nf.stop + 1
         return old(self, ...)
      end
      local t0 = _now()
      local okp, e = pcall(_pre_stop, self, A)
      if not okp then _fault(e) end
      local a = _now()
      return _post_plain(A, t0, a, old(self, ...))
   end
end

-- Returns 0/1 (another cause; not/already thinking) or 2/3 (the deferred callback; not/already thinking).
local function _pre_sst(self, A, t0, payload)
   local rec = _rec[self]
   local was = self._thinking == true
   local cb = false
   if rec ~= nil and rec.pending and self._should_think == true and rawget(self, '_sperf_destroyed') ~= true then
      if rec.v172 then
         cb = rawget(self, '_sperf_armed') ~= true
      else
         cb = type(payload) ~= 'table'   -- a Task state event passes the task
      end
   end
   if not cb then return was and 1 or 0 end
   rec.pending = false
   local S = A.s
   S.cb = S.cb + 1
   if rec.t_arm ~= nil then _time(S.t.cb_lat, t0 - rec.t_arm) end
   local st, town = _bucket(self._entity, A, rec.tag)
   rec.e1 = st
   local te = _tag_entry(A, rec.tag)
   if te ~= nil then te.cb = te.cb + 1 end
   if st == 1 then
      S.e1_empty = S.e1_empty + 1
      if rec.e0 == 2 then S.drained_before_cb = S.drained_before_cb + 1 end
      if te ~= nil then te.e1_empty = te.e1_empty + 1 end
   elseif st == 2 then
      S.e1_nonempty = S.e1_nonempty + 1
      if rec.e0 == 1 then S.filled_before_cb = S.filled_before_cb + 1 end
      if te ~= nil then te.e1_nonempty = te.e1_nonempty + 1 end
   else
      S.e1_unknown = S.e1_unknown + 1
      if te ~= nil then te.e1_unknown = te.e1_unknown + 1 end
   end
   local town0 = _town0[self]
   if (town0 ~= nil or town ~= nil) and not rawequal(town0, town) then S.town_changed = S.town_changed + 1 end
   return was and 3 or 2
end

local function _after_sst(self, A, mode, us)
   local S = A.s
   local was = mode == 1 or mode == 3
   local cb = mode >= 2
   local now = self._thinking == true
   if now and not was then
      local rec = _rec[self]
      if cb and rec ~= nil then
         S.cb_started = S.cb_started + 1
         local te = _tag_entry(A, rec.tag)
         if rec.e1 == 1 then
            _time(S.t.start_empty, us)
            if te ~= nil then te.started_empty = te.started_empty + 1 end
            -- a request that landed while the child started (between the empty read and the leaf's listener)
            if (_bucket(self._entity, A, rec.tag)) == 2 then S.filled_in_body = S.filled_in_body + 1 end
         elseif rec.e1 == 2 then
            _time(S.t.start_nonempty, us)
            if te ~= nil then te.started_nonempty = te.started_nonempty + 1 end
         else
            _time(S.t.start_unknown, us)
         end
         if self._ready == true then S.ready_sync = S.ready_sync + 1 end
      else
         S.start_other = S.start_other + 1
      end
   elseif was and not now then
      S.stops = S.stops + 1
      _time(S.t.stop, us)
   elseif cb then
      if was then S.cb_noop = S.cb_noop + 1 else S.cb_refused = S.cb_refused + 1 end
   end
end

local function _post_sst(self, A, mode, t0, a, s0, ...)
   local b = _now()
   if mode >= 0 then
      local ok, e = pcall(_after_sst, self, A, mode, (b - a) - (_c.self_us - s0))
      if not ok then _fault(e) end
   end
   _own(A.s, t0, a, b)
   return ...
end

local function _build_sst(old)
   return function(self, ...)
      if not _live then return old(self, ...) end
      local A = BY_ACT[self._activity]
      if A == nil then
         _nf.sst = _nf.sst + 1
         return old(self, ...)
      end
      local t0 = _now()
      local okp, mode = pcall(_pre_sst, self, A, t0, (...))
      if not okp then
         _fault(mode)
         mode = -1
      end
      local a = _now()
      local s0 = _c.self_us
      return _post_sst(self, A, mode, t0, a, s0, old(self, ...))
   end
end

-- V-160's cached think-progress callback calls this for every TaskAction before its own branches; only the
-- transitions it acts on (thinking; ready only when not yet ready) are counted.
local function _observe_matched(action, rec, state)
   if action._thinking ~= true then return end
   local A = rec.A
   local S = A.s
   if state == 'ready' then
      if action._ready ~= true then
         S.ready = S.ready + 1
         if (_bucket(action._entity, A, rec.tag)) == 1 then S.ready_on_empty = S.ready_on_empty + 1 end
      end
   elseif state == 'unready' then
      if action._ready == true then S.unready = S.unready + 1 end
   elseif state == 'rejected' then
      S.rejected = S.rejected + 1
   end
end

local function _observe(action, state)
   if not _live then return end
   _nf.obs = _nf.obs + 1
   local rec = _rec[action]
   if rec == nil then return end
   local t0 = _now()
   local ok, e = pcall(_observe_matched, action, rec, state)
   if not ok then _fault(e) end
   local dt = _now() - t0
   _c.obs_matched = _c.obs_matched + 1
   _c.obs_matched_us = _c.obs_matched_us + dt
   _c.self_us = _c.self_us + dt
end

-- ------------------------------------------------------------------ Town requests
local function _short_tag(t)
   if t == NO_PLACEMENT_TAG then return '-' end
   return tostring(t)
end

-- After ACE's request returned: the same catalog/entity-data reads it just made (no new lookups are created).
local function _after_req(L, di, uri, ptag)
   L.requests = L.requests + 1
   if type(di) == 'table' then _bump(L.callers, _basename(di.short_src) .. ':' .. tostring(di.currentline), CALLER_CAP) end
   local cat = stonehearth.catalog:get_catalog_data(uri)
   local root = cat and cat.root_entity_uri
   if not root then
      L.no_root = L.no_root + 1
      return
   end
   local pd = radiant.entities.get_entity_data(root, 'stonehearth:placement')
   local derived = (pd and pd.tag) or NO_PLACEMENT_TAG
   local supplied = ptag or NO_PLACEMENT_TAG
   if derived ~= NO_PLACEMENT_TAG then L.derived_tagged = L.derived_tagged + 1 end
   if derived == supplied then
      L.match = L.match + 1
   else
      L.mismatch = L.mismatch + 1
      _bump(L.pairs, _short_tag(supplied) .. '>' .. _short_tag(derived), PAIR_CAP)
   end
end

local function _post_req(L, t0, a, di, uri, ptag, ...)
   local b = _now()
   local ok, e = pcall(_after_req, L, di, uri, ptag)
   if not ok then _fault(e) end
   local own = (_now() - t0) - (b - a)
   L.obs_us = L.obs_us + own
   _c.self_us = _c.self_us + own
   return ...
end

local function _build_req(old, L)
   return function(self, ...)
      if not _live then return old(self, ...) end
      local t0 = _now()
      local di = nil
      if getinfo ~= nil then
         local okd, d = pcall(getinfo, 3, 'Sl')   -- 1 = pcall, 2 = this wrapper, 3 = its caller
         if okd then di = d end
      end
      local uri, _, _, ptag = ...
      local a = _now()
      return _post_req(L, t0, a, di, uri, ptag, old(self, ...))
   end
end

-- ------------------------------------------------------------------ calibration
_calibrate = function(label)
   local n = CALIB_N
   local was_live = _live
   local s_start, s_stop, s_sst, s_obs = _nf.start, _nf.stop, _nf.sst, _nf.obs
   _live = true
   local fake = { _activity = '__aoc_v698_calibration__' }
   local noop = function(_) end
   local w_start, w_stop, w_sst = _build_start(noop), _build_stop(noop), _build_sst(noop)
   local t0 = _now()
   for _ = 1, n do _now() end
   local t1 = _now()
   for _ = 1, n do noop(fake) end
   local t2 = _now()
   for _ = 1, n do w_start(fake) end
   local t3 = _now()
   for _ = 1, n do w_stop(fake) end
   local t4 = _now()
   for _ = 1, n do w_sst(fake) end
   local t5 = _now()
   for _ = 1, n do end
   local t6 = _now()
   for _ = 1, n do pcall(_observe, fake, 'ready') end
   local t7 = _now()
   _live = was_live
   _nf.start, _nf.stop, _nf.sst, _nf.obs = s_start, s_stop, s_sst, s_obs
   local empty, bare = t6 - t5, t2 - t1
   local function per(x)
      local v = x / n
      if v < 0 then v = 0 end
      return v
   end
   _probe.clock_us = per((t1 - t0) - empty)
   _probe.fast_start_us = per((t3 - t2) - bare)
   _probe.fast_stop_us = per((t4 - t3) - bare)
   _probe.fast_sst_us = per((t5 - t4) - bare)
   -- V-160 itself adds the pcall around the observer for every TaskAction progress callback
   _probe.observer_us = per((t7 - t6) - empty)
   _probe.calib = label
end

-- ------------------------------------------------------------------ install
local function _body(t)
   local TA, Town
   local owners = {}
   t:preflight(function()
      TA = radiant.mods.require(ACTION_PATH)
      assert(type(TA) == 'table', 'TaskAction missing')
      assert(rawget(TA, '_aoc_v698') == nil, 'already installed')
      assert(rawget(TA, '_sperf_ai2') == nil, 'AI2 shadow owns TaskAction')
      owners.start = _owner(TA.start_thinking, 'TaskAction.start_thinking', OWNERS.start_thinking)
      owners.stop = _owner(TA.stop_thinking, 'TaskAction.stop_thinking', OWNERS.stop_thinking)
      owners.sst = _owner(TA._start_stop_thinking, 'TaskAction._start_stop_thinking', OWNERS.sst)
      -- the callback test reads V-172's armed flag, so V-172 must own the live start/stop when installed
      if rawget(TA, '_sperf_v172') == true then
         assert(owners.start == 'v172_start' and owners.stop == 'v172_stop', 'V-172 installed but not the live start/stop owner')
      end
      _pin(TA._create_execution_frame, 'ta_frame', 'TaskAction._create_execution_frame')
      local saved = rawget(TA, '_sperf_old__start_stop_thinking')
      if saved ~= nil then _pin(saved, 'ta_sst', 'TaskAction stock _start_stop_thinking (V-160 saved)') end
      Town = radiant.mods.require(TOWN_PATH)
      assert(type(Town) == 'table', 'Town missing')
      assert(rawget(Town, '_aoc_v698') == nil, 'Town already censused')
      for _, p in ipairs(TOWN_PINS) do _pin(Town[p[1]], p[2], 'Town.' .. p[1]) end
      for _, A in ipairs(ACTS) do
         local f = radiant.mods.require(A.leaf)
         local C = type(f) == 'table' and (f._base_action or f) or nil
         assert(type(C) == 'table', A.key .. ' leaf missing')
         _owner(C.start_thinking, A.key .. ' start_thinking', { A.pin_start, 'v698f_leaf_start' })
         _owner(C._try_next_entry, A.key .. ' _try_next_entry', A.try_owners)
         local inner = rawget(C, '_sperf_v336_old_try')
         if inner ~= nil then _pin(inner, A.pin_try, A.key .. ' _try_next_entry (V-336 saved)') end
      end
   end)
   local old_start, old_stop, old_sst = TA.start_thinking, TA.stop_thinking, TA._start_stop_thinking
   local old_rp, old_rb = Town.request_placement_task, Town.request_build_placement_task
   t:sentinel(TA, '_aoc_v698', true)
   t:sentinel(Town, '_aoc_v698', true)
   t:mut(TA, 'start_thinking', _build_start(old_start))
   t:mut(TA, 'stop_thinking', _build_stop(old_stop))
   t:mut(TA, '_start_stop_thinking', _build_sst(old_sst))
   t:mut(Town, 'request_placement_task', _build_req(old_rp, LEDGERS.place))
   t:mut(Town, 'request_build_placement_task', _build_req(old_rb, LEDGERS.build))
   t:commit()
   _owners = owners
end

-- Readiness comes from V-160's cached callback; taken only while the slot is free and V-160's replica is in place.
local function _attach_observer()
   local TA = radiant.mods.require(ACTION_PATH)
   if type(TA) ~= 'table' or rawget(TA, '_sperf_old__start_stop_thinking') == nil then return 'none' end
   local okr, mod = pcall(function()
         local m = require('patches.v160_wins')
         return m
      end)
   if okr and type(mod) == 'table' and mod.think_observer == nil then
      mod.think_observer = _observe
      return 'v160'
   end
   return 'none'
end

function V698.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v698_census', false) ~= true then
      log:always('PATCH v698_census SKIPPED (gate off)')
      return
   end
   if rawget(_G, 'stonehearth_ace') == nil then
      log:always('PATCH v698_census SKIPPED (ACE not present)')
      return
   end
   if MPGate.latched() then
      log:always('PATCH v698_census SKIPPED (MP session; single-player census only)')
      return
   end
   _bind_clock()
   local ok, err = TXN.run('v698_census', _body)
   if not ok then
      log:always('PATCH v698_census SKIPPED err=%s', tostring(err))
      return
   end
   _live = true
   _t_install = _now()
   _ready_source = _attach_observer()
   pcall(MPGate.subscribe, 'v698_census', function()
      _live = false
      _c.mp = 1
   end)
   local okc, errc = pcall(_calibrate, 'install')
   if not okc then _fault(errc) end
   _probe0.clock_us = _probe.clock_us
   pcall(function()
      radiant.events.listen_once(radiant, 'aoc:benchmark:complete', function()
         local okf, errf = pcall(_final)
         if not okf then _fault(errf) end
      end)
   end)
   log:always('PATCH v698_census INSTALLED (read-only TYPE activation census; owners start=%s stop=%s sst=%s; ready_source=%s; clock=%s clock_us=%.4f fast_sst_us=%.4f observer_us=%.4f)',
      _owners.start, _owners.stop, _owners.sst, _ready_source, _clock_kind, _probe.clock_us, _probe.fast_sst_us, _probe.observer_us)
end

function V698.report()
   local ok, e = pcall(_emit, 'REPORT', false)
   if not ok then _fault(e) end
end

V698.PINS = PINS
V698.ACTS = ACTS
V698._builders = { start = _build_start, stop = _build_stop, sst = _build_sst, req = _build_req, ledger = _new_ledger }
V698._observe = _observe
function V698._debug()
   return { rec = _rec, town0 = _town0, nf = _nf, c = _c, ledgers = LEDGERS, probe = _probe, owners = _owners,
            ready_source = _ready_source, live = _live }
end

return V698
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 845b4bcc
