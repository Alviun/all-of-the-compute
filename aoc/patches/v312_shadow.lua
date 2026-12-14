--[[
   V312SHADOW (gate v312_shadow, default OFF) -- the BINDING first leg
   of V-312 per Verified: a read-only failed-signature shadow with a
   teardown probe, retry pairing and topology-signal stats. No behavior
   change whatsoever; V-312 stays shadow-only per the Codex boundary.

   G-410 v3 window census (gate v312_census, default OFF):
     - SYNCHRONOUS nonce-bound start/reset and end/freeze via
       aoc.benchmark_window_cbs (invoked inline from benchmark.lua at
       BENCH event=start / event=end; no polling interval owns state).
     - The window-scoped failed map is CLEARED at window start, so a
       pre-window exhaustion can never pair into the window.
     - Full retry signature: searcher id + destination id + requestor
       identity + AStar life + native job-ID. Requestor identity is
       the exhausted_cb closure (unique per action instance) -- the
       closest mechanical proxy for action/task/order reachable from
       AStarSearch; documented as a proxy, not the AI order itself.
     - Life = AStarSearch instance id ':' stop-epoch; _stop_pathfinder
       bumps the epoch, so a stop/new-search cycle is a new life.
     - jid nil on either side -> 'none' bucket, never classed reused.
     - Retry wall time has TERMINAL BUCKETS: exhausted / solved /
       removed / stopped / censored(window end). Wall is an UPPER
       BOUND on wall time, never A*-CPU.

   Surfaces (attested, all in astar_search.lua; aoc wrappers accepted
   since v326 composes on add/remove):
     add_destination      :39-61   remove_destination :68-88
     _start_pathfinder    :93-118  _on_solved         :120-142
     _on_exhausted        :144-155 _stop_pathfinder   :160-169
]]

local V312 = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v312'))

local _installed = false
local _c = {
   exhausts = 0, probes = 0, probe_err = 0,
   searches = 0, retries_no_invalidator = 0, retries_after_signal = 0,
   topo_signals = 0, retry_logs = 0,
}
V312.counters = _c

-- Lifetime shadow: (searcher_id .. '|' .. dest_id) -> rec
local _failed = {}
local _topo_gen = 0
local _topo_last_t = nil
local _topo_gaps = {}   -- bounded sample of inter-signal gaps (ms)

-- G-410 v3 window census state.
local _w = nil          -- window counters (nil before start, frozen table after end)
local _wnonce = nil
local _wfrozen = false
local _wfailed = nil    -- window-scoped failed map (cleared at start)
local _seen_ex = nil    -- jid|life dedup within window
-- Weak set of searches with pending armed retry walls (for censoring).
local _pending_searches = setmetatable({}, { __mode = 'k' })

-- v312_identity prep (C-378): the EXACT outer requestor identity is
-- capturable at PathFinderComponent:find_path_to_entity (:127-141) --
-- the action body's own source file:line. Additive metadata only; the
-- cb-proxy match semantics are unchanged pending the C-369 readback.
local _req_tag = nil
function V312._current_requestor()
   return _req_tag
end

local function _window_reset(nonce)
   _w = { searches = 0, jobs_new = 0, jobs_reused = 0,
          exhausts = 0, exhausts_unique_jidlife = 0,
          retries_no_inv = 0, retries_same_life = 0, retries_new_life = 0,
          retries_after_signal = 0, retries_diff_requestor = 0,
          retries_jid_none = 0,
          wall_exhausted_ms = 0, wall_solved_ms = 0, wall_removed_ms = 0,
          wall_stopped_ms = 0, wall_censored_ms = 0,
          -- G-421: per-bucket duration samples for n/median/p95/max
          -- (bounded; the sum fields above stay authoritative totals).
          samples = { wall_exhausted_ms = {}, wall_solved_ms = {},
                      wall_removed_ms = {}, wall_stopped_ms = {},
                      wall_censored_ms = {} } }
   _wnonce = nonce
   _wfrozen = false
   _wfailed = {}
   _seen_ex = {}
   for s in pairs(_pending_searches) do
      -- Arms from before the window never contribute wall time.
      s._sperf_v312_pending = nil
      _pending_searches[s] = nil
   end
end

local _clock = nil
pcall(function()
   local SP = require 'lib.sub_profiler'
   local picked = SP.pick_clock()
   local now = nil
   if type(picked) == 'table' and type(picked.now) == 'function' then
      now = picked.now
   elseif type(picked) == 'function' then
      now = picked
   end
   if now then
      _clock = function() return now() * 1000 end   -- ms
   end
end)

local function _searcher_id(self)
   local e = self._entity
   if e and e.get_id then
      local ok, id = pcall(function() return e:get_id() end)
      if ok then return id end
   end
   return -1
end

local function _life_of(self)
   return tostring(self._id or '?') .. ':' .. tostring(self._sperf_v312_epoch or 0)
end

local function _jid_of(self)
   local jid = nil
   pcall(function()
      if self._pathfinder and self._pathfinder.get_id then
         jid = self._pathfinder:get_id()
      end
   end)
   return jid
end

-- Terminal bucket flush for one armed retry wall.
local function _flush_pending(self, did, bucket)
   if not _w or _wfrozen then
      if self._sperf_v312_pending then self._sperf_v312_pending[did] = nil end
      return
   end
   local p = self._sperf_v312_pending
   local t0 = p and p[did]
   if t0 and _clock then
      local dur = _clock() - t0
      _w[bucket] = _w[bucket] + dur
      local arr = _w.samples and _w.samples[bucket]
      if arr and #arr < 2048 then
         arr[#arr + 1] = dur
      end
   end
   if p then
      p[did] = nil
      if not next(p) then
         self._sperf_v312_pending = nil
         _pending_searches[self] = nil
      end
   end
end

local function _flush_all_pending(self, bucket)
   local p = self._sperf_v312_pending
   if not p then return end
   for did in pairs(p) do
      _flush_pending(self, did, bucket)
   end
end

local function _install(want_census)
   local AS = radiant.mods.require('stonehearth.components.pathfinder.astar_search')
   assert(type(AS) == 'table', 'AStarSearch saknas')
   assert(rawget(AS, '_sperf_v312') == nil, 'already shadowed')

   local function lock(name, lo, hi)
      local fn = AS[name]
      assert(type(fn) == 'function', name .. ' saknas')
      local d = debug.getinfo(fn, 'S')
      assert(d.short_src:find('astar_search', 1, true)
            and d.linedefined == lo and d.lastlinedefined == hi
         or d.short_src:find('aoc', 1, true),
         name .. ' okand kropp: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined))
      return fn
   end
   local old_add = lock('add_destination', 39, 61)
   local old_remove = lock('remove_destination', 68, 88)
   local old_start = lock('_start_pathfinder', 93, 118)
   local old_solved = lock('_on_solved', 120, 142)
   local old_ex = lock('_on_exhausted', 144, 155)
   local old_stop = lock('_stop_pathfinder', 160, 169)
   AS._sperf_v312 = true

   -- Retry pairing at the REQUEST seam (add_destination carries both
   -- the destination and the requestor's callbacks).
   AS.add_destination = function(self, dst, solved_cb, exhausted_cb, ...)
      pcall(function()
         -- Remember the outer action tag on the SEARCH so exhaustion
         -- records carry it (identity prep; nil when gate is off).
         if _req_tag ~= nil then
            self._sperf_v312_tag = _req_tag
         end
         local sid = _searcher_id(self)
         local did = dst and dst.get_id and dst:get_id() or nil
         if did == nil then return end
         local key = tostring(sid) .. '|' .. tostring(did)

         -- Lifetime shadow (unchanged semantics, key: searcher|dest).
         local rec = _failed[key]
         if rec then
            if rec.topo_gen == _topo_gen then
               _c.retries_no_invalidator = _c.retries_no_invalidator + 1
               if _c.retry_logs < 50 then
                  _c.retry_logs = _c.retry_logs + 1
                  log:always('V312RETRY searcher=%s dest=%s jid=%s topo_gen=%d (INGEN invalidator emellan)',
                     tostring(sid), tostring(did), tostring(rec.jid), _topo_gen)
               end
            else
               _c.retries_after_signal = _c.retries_after_signal + 1
            end
            _failed[key] = nil
         end

         -- v3 window census with FULL signature.
         if _w and not _wfrozen then
            local wrec = _wfailed[key]
            if wrec then
               if wrec.topo_gen ~= _topo_gen then
                  _w.retries_after_signal = _w.retries_after_signal + 1
               elseif exhausted_cb == nil
                  or wrec.requestors == nil
                  or not wrec.requestors[exhausted_cb] then
                  -- Same pair but a DIFFERENT cb-requestor. C-369: this
                  -- is exactly where a re-created outer request lands
                  -- (new closure per new attempt), so the outer-token
                  -- buckets MUST classify this branch.
                  _w.retries_diff_requestor = _w.retries_diff_requestor + 1
                  if type(wrec.tag) == 'table' and type(_req_tag) == 'table' then
                     if wrec.tag.outer ~= 'unknown' and wrec.tag.outer == _req_tag.outer then
                        -- The positive carrier C-369 requires: the same
                        -- outer task retrying the same searcher|dest
                        -- with no invalidator in between.
                        _w.retries_same_outer = (_w.retries_same_outer or 0) + 1
                     else
                        _w.retries_diff_or_unknown_outer = (_w.retries_diff_or_unknown_outer or 0) + 1
                     end
                     if wrec.tag.prim == _req_tag.prim then
                        _w.retries_same_prim = (_w.retries_same_prim or 0) + 1
                        -- C-381-readback correction: the retry wall must
                        -- be timed on THIS branch -- the reported
                        -- same-prim retries were previously never
                        -- measured (all-zero buckets proved nothing).
                        if _clock then
                           self._sperf_v312_pending = self._sperf_v312_pending or {}
                           self._sperf_v312_pending[did] = _clock()
                           _pending_searches[self] = true
                           _w.timed_prim_retries = (_w.timed_prim_retries or 0) + 1
                        end
                     else
                        _w.retries_new_prim = (_w.retries_new_prim or 0) + 1
                     end
                  end
               elseif wrec.jid == nil then
                  -- nil jid is never classed reused/same-request.
                  _w.retries_jid_none = _w.retries_jid_none + 1
               else
                  _w.retries_no_inv = _w.retries_no_inv + 1
                  -- C-369 identity ledger (read-only buckets): outer
                  -- token, primitive attempt -- life/jid follow below.
                  if type(wrec.tag) == 'table' and type(_req_tag) == 'table' then
                     if wrec.tag.outer ~= 'unknown' and wrec.tag.outer == _req_tag.outer then
                        _w.retries_same_outer = (_w.retries_same_outer or 0) + 1
                     else
                        _w.retries_diff_or_unknown_outer = (_w.retries_diff_or_unknown_outer or 0) + 1
                     end
                     if wrec.tag.prim == _req_tag.prim then
                        _w.retries_same_prim = (_w.retries_same_prim or 0) + 1
                     else
                        _w.retries_new_prim = (_w.retries_new_prim or 0) + 1
                     end
                  end
                  if wrec.life == _life_of(self) then
                     _w.retries_same_life = _w.retries_same_life + 1
                  else
                     _w.retries_new_life = _w.retries_new_life + 1
                  end
                  if _clock then
                     self._sperf_v312_pending = self._sperf_v312_pending or {}
                     self._sperf_v312_pending[did] = _clock()
                     _pending_searches[self] = true
                  end
               end
               _wfailed[key] = nil
            end
         end
      end)
      return old_add(self, dst, solved_cb, exhausted_cb, ...)
   end

   AS.remove_destination = function(self, id, ...)
      pcall(function()
         _flush_pending(self, id, 'wall_removed_ms')
      end)
      return old_remove(self, id, ...)
   end

   AS._start_pathfinder = function(self, dst, ...)
      _c.searches = _c.searches + 1
      self._sperf_v312_gen = (self._sperf_v312_gen or 0) + 1
      local pf0 = self._pathfinder
      local r = old_start(self, dst, ...)
      pcall(function()
         if _w and not _wfrozen then
            _w.searches = _w.searches + 1
            if self._pathfinder ~= nil and pf0 == nil then
               _w.jobs_new = _w.jobs_new + 1
            elseif self._pathfinder ~= nil and rawequal(pf0, self._pathfinder) then
               _w.jobs_reused = _w.jobs_reused + 1
            elseif self._pathfinder ~= nil then
               _w.jobs_new = _w.jobs_new + 1
            end
         end
      end)
      return r
   end

   AS._on_solved = function(self, path, ...)
      pcall(function()
         local did = nil
         pcall(function() did = path:get_destination():get_id() end)
         if did ~= nil then
            _flush_pending(self, did, 'wall_solved_ms')
         end
      end)
      return old_solved(self, path, ...)
   end

   AS._on_exhausted = function(self, ...)
      _c.exhausts = _c.exhausts + 1
      local okP = pcall(function()
         local pf = self._pathfinder
         local jid, raw, ndst = _jid_of(self), nil, 0
         if pf and pf.get_progress then raw = pf:get_progress() end
         for _ in pairs(self._destinations or {}) do ndst = ndst + 1 end
         _c.probes = _c.probes + 1
         local sid = _searcher_id(self)
         local life = _life_of(self)
         for did, dst_info in pairs(self._destinations or {}) do
            local key = tostring(sid) .. '|' .. tostring(did)
            local requestors = {}
            for cb in pairs(dst_info.exhausted_cbs or {}) do
               requestors[cb] = true
            end
            _failed[key] = {
               t = _clock and _clock() or 0,
               jid = jid,
               gen = self._sperf_v312_gen or 0,
               topo_gen = _topo_gen,
               life = life,
            }
            if _w and not _wfrozen then
               _wfailed[key] = {
                  jid = jid, topo_gen = _topo_gen, life = life,
                  requestors = requestors,
                  tag = self._sperf_v312_tag,
               }
            end
         end
         if _w and not _wfrozen then
            _w.exhausts = _w.exhausts + 1
            local jkey = (jid ~= nil and tostring(jid) or 'nil') .. '|' .. life
            if not _seen_ex[jkey] then
               _seen_ex[jkey] = true
               _w.exhausts_unique_jidlife = _w.exhausts_unique_jidlife + 1
            end
         end
         _flush_all_pending(self, 'wall_exhausted_ms')
         if _c.probes <= 2 and raw then
            log:always('V312PROBE jid=%s ndst=%d raw=%s', tostring(jid), ndst, raw)
         end
      end)
      if not okP then
         _c.probe_err = _c.probe_err + 1
      end
      return old_ex(self, ...)
   end

   AS._stop_pathfinder = function(self, ...)
      pcall(function()
         _flush_all_pending(self, 'wall_stopped_ms')
         if self._pathfinder then
            -- A real stop ends this AStar life; the next start is a
            -- new life.
            self._sperf_v312_epoch = (self._sperf_v312_epoch or 0) + 1
         end
      end)
      return old_stop(self, ...)
   end

   -- Topology invalidator signal (probe-guarded; absence is loud info).
   local okT = pcall(function()
      local topo = _radiant.sim.topology
      assert(topo and topo.on_topology_processed, 'on_topology_processed saknas')
      V312._topo_guard = topo.on_topology_processed(0, function()
         _topo_gen = _topo_gen + 1
         _c.topo_signals = _c.topo_signals + 1
         if _clock then
            local t = _clock()
            if _topo_last_t and #_topo_gaps < 256 then
               _topo_gaps[#_topo_gaps + 1] = t - _topo_last_t
            end
            _topo_last_t = t
         end
      end)
   end)
   if not okT then
      log:always('V312SHADOW topologisignal EJ tillganglig -- retries klassas utan invalidatorgrund')
   end

   -- Identity per C-369: token INJECTED at the named upstream carrier
   -- (family: find_path_to_reachable_entity). start_thinking calls
   -- find_path_to_entity SYNCHRONOUSLY (:79-84 inside :20-85), so a
   -- scoped token covers exactly this request. Outer authority is the
   -- TaskAction-injected task id when the native ai facade exposes the
   -- debug route (TaskAction stamps 'ta:<id>' at task_action.lua:13
   -- and spawn inherits it); otherwise the outer bucket is 'unknown'.
   -- Primitive attempt id = the FPRE instance. Read-only classification
   -- only -- no suppression (C-369-gransen).
   if radiant.util.get_config('v312_identity', false) == true then
      local okI, errI = pcall(function()
         local FPRE = radiant.mods.require('stonehearth.ai.actions.find_path_to_reachable_entity')
         assert(type(FPRE) == 'table', 'FindPathToReachableEntity saknas')
         assert(rawget(FPRE, '_sperf_v312i') == nil, 'identity already wrapped')
         local oldT = FPRE.start_thinking
         assert(type(oldT) == 'function', 'start_thinking saknas')
         local dT = debug.getinfo(oldT, 'S')
         assert(dT.short_src:find('find_path_to_reachable_entity', 1, true)
            and dT.linedefined == 20 and dT.lastlinedefined == 85,
            'start_thinking driftad: ' .. tostring(dT.linedefined))
         FPRE._sperf_v312i = true
         local probed = false
         FPRE.start_thinking = function(self, ai, entity, args)
            local prev = _req_tag
            pcall(function()
               local outer = 'unknown'
               local okR, route = pcall(function()
                  return ai.get_debug_route and ai:get_debug_route() or nil
               end)
               if okR and type(route) == 'string' then
                  outer = route:match('ta:(%d+)') or 'noroute-ta'
               end
               if not probed then
                  probed = true
                  log:always('V312 identity-discovery: get_debug_route=%s outer=%s',
                     tostring(okR and route ~= nil), tostring(outer))
               end
               _req_tag = { family = 'fpre', outer = outer, prim = tostring(self) }
            end)
            local ok, r = pcall(oldT, self, ai, entity, args)
            _req_tag = prev
            if not ok then error(r, 0) end
            return r
         end
      end)
      log:always('V312 identity-seam %s%s',
         okI and 'ARMAD (upstream-token pa FindPathToReachableEntity)' or 'SKIPPAD',
         okI and '' or (' err=' .. tostring(errI)))
   end

   -- v3: synchronous nonce-bound window registration.
   if want_census then
      local sp = rawget(_G, 'aoc')
      if sp then
         sp.benchmark_window_cbs = sp.benchmark_window_cbs or {}
         table.insert(sp.benchmark_window_cbs, function(phase, nonce)
            if phase == 'start' then
               _window_reset(nonce)
               log:always('V312CENSUS WINDOW-RESET nonce=%s (synkron; _failed-fonstret nollat)', tostring(nonce))
            elseif phase == 'end' and _w and not _wfrozen then
               -- Censor every still-armed retry wall, then freeze.
               for s in pairs(_pending_searches) do
                  _flush_all_pending(s, 'wall_censored_ms')
               end
               _wfrozen = true
               -- G-421: per-bucket distribution line (n/median/p95/max)
               -- so wall sums can never masquerade as retry counts.
               pcall(function()
                  local parts = {}
                  for _, b in ipairs({ 'wall_exhausted_ms', 'wall_solved_ms',
                                       'wall_removed_ms', 'wall_stopped_ms',
                                       'wall_censored_ms' }) do
                     local arr = _w.samples[b]
                     table.sort(arr)
                     local n = #arr
                     local function pick(q)
                        if n == 0 then return 0 end
                        local i = math.max(1, math.min(n, math.floor(q * n + 0.5)))
                        return math.floor(arr[i] + 0.5)
                     end
                     parts[#parts + 1] = string.format('%s[n=%d med=%d p95=%d max=%d]',
                        b:gsub('wall_', ''):gsub('_ms', ''), n,
                        pick(0.5), pick(0.95), n > 0 and math.floor(arr[n] + 0.5) or 0)
                  end
                  log:always('V312DIST nonce=%s %s', tostring(_wnonce),
                     table.concat(parts, ' '))
               end)
               log:always('V312CENSUS FINAL nonce=%s window_only=1 searches=%d jobs_new=%d jobs_reused=%d exhausts=%d exhausts_unique_jidlife=%d retries_no_inv=%d (same_life=%d new_life=%d) after_signal=%d diff_requestor=%d jid_none=%d outer[same=%d diff_unknown=%d] prim[same=%d new=%d timed=%d] wall_ms[exhausted=%d solved=%d removed=%d stopped=%d censored=%d] (OVRE GRANS vaggtid, ej A*-CPU)',
                  tostring(_wnonce), _w.searches, _w.jobs_new, _w.jobs_reused,
                  _w.exhausts, _w.exhausts_unique_jidlife,
                  _w.retries_no_inv, _w.retries_same_life, _w.retries_new_life,
                  _w.retries_after_signal, _w.retries_diff_requestor,
                  _w.retries_jid_none,
                  (_w.retries_same_outer or 0),
                  (_w.retries_diff_or_unknown_outer or 0),
                  (_w.retries_same_prim or 0),
                  (_w.retries_new_prim or 0),
                  (_w.timed_prim_retries or 0),
                  math.floor(_w.wall_exhausted_ms + 0.5),
                  math.floor(_w.wall_solved_ms + 0.5),
                  math.floor(_w.wall_removed_ms + 0.5),
                  math.floor(_w.wall_stopped_ms + 0.5),
                  math.floor(_w.wall_censored_ms + 0.5))
            end
         end)
      end
   end
end

-- Cell (gate v312_cell3): synthetic arms on the v3 census mechanics.
local function _run_cell3()
   local AS = radiant.mods.require('stonehearth.components.pathfinder.astar_search')
   local fails = {}
   local function check(cond, name)
      if not cond then fails[#fails + 1] = name end
   end
   if rawget(AS, '_sperf_v312') == nil then
      log:always('V312CELL3 FAIL fails=[shadowen inte installerad]')
      return
   end

   local function mk_search(id)
      local fake_pf = {
         _next = 100,
         get_id = function() return 7000 + id end,
         get_progress = function() return 'fake' end,
         add_destination = function(s, d) return 1 end,
         remove_destination = function() end,
         destroy = function() end,
      }
      return setmetatable({
         _id = 90000 + id,
         _entity = { get_id = function() return 5000 + id end },
         _destinations = {},
         _pathfinder = fake_pf,
         _log = { info = function() end, detail = function() end,
                  set_prefix = function() end },
      }, { __index = AS })
   end
   local function mk_dst(id)
      return { get_id = function() return id end }
   end

   -- The cell owns a scratch window; a live bench window in the same
   -- boot is saved and restored untouched.
   local sw, swf, sse, swfz, swn = _w, _wfailed, _seen_ex, _wfrozen, _wnonce
   local ok, err = pcall(function()
      -- Arm 1: synchronous reset excludes pre-window exhaustion.
      _window_reset('cellnonce')
      local s1 = mk_search(1)
      local cbA = function() end
      local d1 = mk_dst(111)
      s1._destinations[111] = { solved_cbs = {}, exhausted_cbs = { [cbA] = true } }
      s1:_on_exhausted()
      _window_reset('cellnonce2')   -- window (re)start AFTER the exhaustion
      local r0 = _w.retries_no_inv
      s1:add_destination(d1, function() end, cbA)
      check(_w.retries_no_inv == r0 and _w.retries_diff_requestor == 0,
         'arm1: pre-window-exhaustion parar inte in i fonstret')

      -- Arm 2: full-signature match -> retries_no_inv + same_life.
      s1._destinations[111] = { solved_cbs = {}, exhausted_cbs = { [cbA] = true } }
      s1:_on_exhausted()
      s1:add_destination(d1, function() end, cbA)
      check(_w.retries_no_inv == r0 + 1 and _w.retries_same_life == 1,
         'arm2: full signatur ger retry same_life')

      -- Arm 3: different requestor -> own bucket, no wall arm.
      s1._destinations[111] = { solved_cbs = {}, exhausted_cbs = { [cbA] = true } }
      s1:_on_exhausted()
      s1:add_destination(d1, function() end, function() end)
      check(_w.retries_diff_requestor == 1 and _w.retries_no_inv == r0 + 1,
         'arm3: annan requestor klassas inte som samma request')

      -- Arm 4: nil jid -> jid_none, never reused/matched.
      local s2 = mk_search(2)
      s2._pathfinder = nil
      local cbB = function() end
      local d2 = mk_dst(222)
      s2._destinations[222] = { solved_cbs = {}, exhausted_cbs = { [cbB] = true } }
      s2:_on_exhausted()
      -- Restore a fake pathfinder so add_destination's start reuses it.
      s2._pathfinder = { get_id = function() return nil end,
         add_destination = function() return 1 end,
         remove_destination = function() end, destroy = function() end }
      s2:add_destination(d2, function() end, cbB)
      check(_w.retries_jid_none == 1, 'arm4: nil jid gar i none-bucketen')

      -- Arm 5: stop bumps the epoch -> next pairing is new_life.
      local s3 = mk_search(3)
      local cbC = function() end
      local d3 = mk_dst(333)
      s3._destinations[333] = { solved_cbs = {}, exhausted_cbs = { [cbC] = true } }
      s3:_on_exhausted()
      s3:_stop_pathfinder()
      s3._pathfinder = { get_id = function() return 7003 end,
         add_destination = function() return 1 end,
         remove_destination = function() end, destroy = function() end }
      s3:add_destination(d3, function() end, cbC)
      check(_w.retries_new_life == 1, 'arm5: stop-epok ger new_life')

      -- Arm 6: terminal buckets -- solved and censored.
      check(_w.wall_exhausted_ms >= 0 and _w.wall_stopped_ms >= 0, 'arm6a: buckets finns')
      local s4 = mk_search(4)
      local cbD = function() end
      local d4 = mk_dst(444)
      s4._destinations[444] = { solved_cbs = {}, exhausted_cbs = { [cbD] = true } }
      s4:_on_exhausted()
      s4:add_destination(d4, function() end, cbD)   -- arms pending wall
      local had_pending = s4._sperf_v312_pending ~= nil
      local fake_path = { get_destination = function() return mk_dst(444) end }
      s4:_on_solved(fake_path)
      -- Without a picked clock no wall is armed; the flush contract is
      -- then vacuous and must not fail the cell.
      check(_clock == nil or (had_pending and s4._sperf_v312_pending == nil),
         'arm6b: solved flushar den armerade retryvaggen')

      -- Arm 7: window end censors remaining arms and freezes.
      local s5 = mk_search(5)
      local cbE = function() end
      local d5 = mk_dst(555)
      s5._destinations[555] = { solved_cbs = {}, exhausted_cbs = { [cbE] = true } }
      s5:_on_exhausted()
      s5:add_destination(d5, function() end, cbE)
      for s in pairs(_pending_searches) do
         _flush_all_pending(s, 'wall_censored_ms')
      end
      _wfrozen = true
      local before = _w.retries_no_inv
      s5._destinations[555] = { solved_cbs = {}, exhausted_cbs = { [cbE] = true } }
      s5:_on_exhausted()
      s5:add_destination(d5, function() end, cbE)
      check(_w.retries_no_inv == before and s5._sperf_v312_pending == nil,
         'arm7: frysen stoppar all vidare fonsterbokforing')

   end)
   -- Restore whatever window state existed before the cell.
   _w, _wfailed, _seen_ex, _wfrozen, _wnonce = sw, swf, sse, swfz, swn
   if not ok then
      log:always('V312CELL3 FAIL err=%s', tostring(err))
      return
   end
   log:always('V312CELL3 %s arms=7 (synkron reset + full signatur + none/new_life + terminalbuckets + frys)%s',
      #fails == 0 and 'PASS' or 'FAIL',
      #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
end

function V312.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   local want_shadow = radiant.util.get_config('v312_shadow', false) == true
   local want_census = radiant.util.get_config('v312_census', false) == true
   local want_cell3 = radiant.util.get_config('v312_cell3', false) == true
   if not want_shadow and not want_census and not want_cell3 then
      return
   end
   local ok, err = pcall(_install, want_census or want_cell3)
   log:always('PATCH v312_shadow %s%s',
      ok and ('INSTALLED (v3: failed-signature-shadow + synkron noncebunden fonstercensus'
         .. ((want_census or want_cell3) and '; full signatur/terminalbuckets armade' or '') .. ')') or 'SKIPPED',
      ok and '' or (' err=' .. tostring(err)))
   if not ok then
      return
   end

   if want_cell3 then
      radiant.set_realtime_timer('sperf v312 cell3', 40000, function()
         local okc, errc = pcall(_run_cell3)
         if not okc then
            log:always('V312CELL3 FAIL err=%s', tostring(errc))
         end
      end)
   end

   local ticks = 0
   local done = false
   local interval = nil
   interval = radiant.set_realtime_interval('sperf v312 shadow', 5000, function()
      if done then return end
      ticks = ticks + 1
      local sp = rawget(_G, 'aoc')
      local finished = sp and sp.benchmark_done == true
      if finished or ticks % 12 == 0 then
         local gsum, gmax = 0, 0
         for _, g in ipairs(_topo_gaps) do
            gsum = gsum + g
            if g > gmax then gmax = g end
         end
         local gavg = #_topo_gaps > 0 and math.floor(gsum / #_topo_gaps + 0.5) or 0
         log:always('V312SHADOW %s searches=%d exhausts=%d probes=%d retries_no_inv=%d retries_after_signal=%d topo_signals=%d topo_gap_avg_ms=%d topo_gap_max_ms=%d probe_err=%d',
            finished and 'FINAL' or 'SUMMARY',
            _c.searches, _c.exhausts, _c.probes,
            _c.retries_no_invalidator, _c.retries_after_signal,
            _c.topo_signals, gavg, math.floor(gmax + 0.5), _c.probe_err)
      end
      if finished then
         done = true
         if interval then interval:destroy(); interval = nil end
      end
   end)
end

return V312
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file feb8c318
