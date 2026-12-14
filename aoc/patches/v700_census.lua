--[[
   V-700 read-only census (gate v700_census, default OFF; no product change, no receipt, never a speed claim).

   EffectTracks:__init (radiant/modules/effects/effect_tracks.lua:16-191) arms a finite finish timer (:165-187)
   whenever every track has a finite duration, also for a pure looping animation. FollowPathAction:_start_move_effect
   (follow_path_action.lua:251-260), ChaseEntity:_start_run_effect (chase_entity_action.lua:420-428) and
   RunEffectTimedAction:run (run_effect_timed_action.lua:28-44) start such an effect with set_cleanup_on_finish(false),
   set no finished callback and stop it themselves (FollowPath :252-254/:293-296, Chase :421-423/:498-503, timed
   :46-51). The timer callback still clears _finish_timer and _running (:168-175), which is_finished (:202-204) reads,
   and serves a finished callback or a re-enabled cleanup set before it fires.

   Recorded per owner class (fp = follow_path, ch = chase, tm = timed, ot = any other caller that turns cleanup off):
     tag        handles tagged at their set_cleanup_on_finish(false); finite/unbounded: finish timer present or not;
                dur_ms: deadline - tag (game ms); cb_at_tag: a finished callback already set at the tag
     stop       first stops by reason: replace (the owner's start), end (the owner's own stop; for ot the tagging
                file), mgr (EffectManager:destroy), foreign; double: later stops; cleaned: the handle had already left
                its manager (a fire with cleanup re-enabled); life_ms: stop - tag
     fate       cancelled (timer pending at the first stop and gone once that stop returned), fired (timer gone
                before it), stop_failed (the stop threw with the timer pending); before_dl/due_pending: stopped
                before the deadline / after it with the timer not yet fired; live, live_pending, live_fired (no
                stop yet, at the report) and lost (collected without a stop)
     flips      later set_finished_cb (cb/cbnil), set_cleanup_on_finish (cleanup_true/false) and is_finished calls,
                split into own_* (the owner's functions; ot: the tagging file) and fl_* (foreign); after_fire and
                after_stop count calls after the fire or the stop; isfin_late: a read at/after the deadline;
                served_cb/served_cleanup: fires that ran a callback or a cleanup set after the tag;
                needs_timer: stopped handles whose timer was observed (served or isfin_late)
   Timer walls are calibrated in-session on radiant.gamestate.set_timer (the function EffectTracks binds at load):
   create (with a fresh closure), destroy, and fire (consecutive dispatch of one bucket). Avoidable timer work per
   class = finite*create + cancelled*destroy + (fired + live_fired)*fire. The census's own cost is its timed tagged
   bookkeeping plus the calibrated untagged pass-through and start booking.

   Seams: EffectManager.start_exact_effect on the live class (the V-640/V-642 throwaway-manager route) counts every
   start and certifies the live EffectTracks class from the first returned handle; set_cleanup_on_finish,
   set_finished_cb, is_finished and stop are wrapped pass-through (originals run untouched, exactly once, with their
   own arguments, returns and errors; bookkeeping never throws into them). __init, _cleanup, EffectManager.destroy/
   _remove_effect and the six owner functions are pinned read-only; callers are classified by source, span and
   compiled-body hash, never by identity of a required copy. Handles are kept in a weak-keyed table whose records
   never reference a handle, a timer or a function.
   Admission: ACE 0.9.6.22; every seam at its pinned span and compiled-body hash; refused while v642_census is
   requested or installed (it instruments the same effect-start path); V-640's get_effect_json wrapper is a disjoint
   slot and stays. Rows: V700CENSUS SUMMARY every 60 s and FINAL once aoc.benchmark_done (5 s tick).
]]

local V700 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v700census'))
local _installed = false
local getinfo = debug.getinfo

local ACE_VERSION_LOCK = '0.9.6.22/0.9.6.22b'   -- lib/ace_version.lua decides
local ETF = 'modules/effects/effect_tracks.lua'
local EMF = 'modules/effects/effect_manager.lua'
local FPF = 'ai/actions/follow_path_action.lua'
local CEF = 'ai/actions/chase_entity_action.lua'
local RTF = 'ai/actions/run_effect_timed_action.lua'

-- { file suffix, linedefined, lastlinedefined, compiled-body hash }
local ET_PINS = {
   __init = { ETF, 16, 191, '4e248abf:5397' },
   set_cleanup_on_finish = { ETF, 197, 200, 'da5693ce:129' },
   is_finished = { ETF, 202, 204, '635e524a:107' },
   set_finished_cb = { ETF, 211, 214, '245dc6b9:122' },
   stop = { ETF, 216, 220, '8a23937d:107' },
   _cleanup = { ETF, 226, 250, '1afb0157:786' },
}
local ET_ORDER = { '__init', 'set_cleanup_on_finish', 'is_finished', 'set_finished_cb', 'stop', '_cleanup' }
local ET_WRAP = { 'set_cleanup_on_finish', 'set_finished_cb', 'is_finished', 'stop' }
local EM_PINS = {
   start_exact_effect = { EMF, 128, 139, '0743df03:472' },
   destroy = { EMF, 13, 18, 'd014c60f:324' },
   _remove_effect = { EMF, 177, 179, '70599a82:118' },
}
local EM_ORDER = { 'start_exact_effect', 'destroy', '_remove_effect' }
local OWNER_PINS = {
   { cls = 'follow_path', role = 'start', mod = 'stonehearth.ai.actions.follow_path_action', name = '_start_move_effect', file = FPF, lo = 251, hi = 260, hash = '7137044f:344' },
   { cls = 'follow_path', role = 'end', mod = 'stonehearth.ai.actions.follow_path_action', name = 'stop', file = FPF, lo = 262, hi = 306, hash = 'dd784a3e:1059' },
   { cls = 'chase', role = 'start', mod = 'stonehearth.ai.actions.chase_entity_action', name = '_start_run_effect', file = CEF, lo = 420, hi = 428, hash = '3864231f:349' },
   { cls = 'chase', role = 'end', mod = 'stonehearth.ai.actions.chase_entity_action', name = '_destroy_run_effect', file = CEF, lo = 498, hi = 503, hash = '1dcab3d1:157' },
   { cls = 'timed', role = 'start', mod = 'stonehearth.ai.actions.run_effect_timed_action', name = 'run', file = RTF, lo = 28, hi = 44, hash = '0dddb796:967' },
   { cls = 'timed', role = 'end', mod = 'stonehearth.ai.actions.run_effect_timed_action', name = '_destroy_effect', file = RTF, lo = 46, hi = 51, hash = '33f5cae7:153' },
}
local MGR_PIN = { cls = 'mgr', role = 'mgr', file = EMF, lo = 13, hi = 18, hash = 'd014c60f:324' }
-- ACE_VERSION_LOCK as exported is one version lib/ace_version.lua accepts (the offline test feeds it as version.json)
V700.ET_PINS, V700.EM_PINS, V700.OWNER_PINS, V700.ACE_VERSION_LOCK = ET_PINS, EM_PINS, OWNER_PINS, '0.9.6.22b'

local CLASSES = { 'follow_path', 'chase', 'timed', 'other' }
local SHORT = { follow_path = 'fp', chase = 'ch', timed = 'tm', other = 'ot' }
local GKEYS = { 'tag', 'finite', 'unbounded', 'no_deadline', 'dur_ms', 'cb_at_tag', 'not_running_at_tag', 'stop', 'replace',
                'owner_end', 'mgr', 'foreign', 'double', 'cleaned', 'life_ms', 'cancelled', 'fired', 'before_dl',
                'due_pending', 'fl_cb', 'fl_cbnil', 'fl_cleanup_true', 'fl_cleanup_false', 'fl_isfin', 'own_cb',
                'own_cbnil', 'own_cleanup', 'own_isfin', 'after_fire', 'after_stop', 'isfin_late', 'served_cb',
                'served_cleanup', 'needs_timer', 'anomaly' }
local OTHER_MAX, PATHS_MAX, FN_CACHE_MAX = 32, 64, 2048
local CAL_N, CAL_K, CAL_MS, CLOCK_SPIN = 1000, 200, 1000, 100000
local CAL_REASON = 'aoc v700 calibration'
V700.CLASSES, V700.GKEYS = CLASSES, GKEYS

local _c, _g, _st, _other, _paths, _cal
local _rec = setmetatable({}, { __mode = 'k' })   -- EffectTracks handle -> record (no handle/timer/function inside)
local _fn_cache = setmetatable({}, { __mode = 'k' })
local _fn_cache_n = 0

local function _reset()
   _c = { starts = 0, finite = 0, unbounded = 0, not_table = 0, tags = 0, untagged_cleanup_true = 0, untagged_calls = 0,
          start_in = 0, start_out = 0, tstop_in = 0, tstop_out = 0, self_us = 0, arm_us = 0, other_overflow = 0,
          path_overflow = 0, getinfo_err = 0, err = 0 }
   _g = {}
   for _, cls in ipairs(CLASSES) do
      local g = {}
      for _, k in ipairs(GKEYS) do g[k] = 0 end
      _g[cls] = g
   end
   _st = { state = 'off', refused = 'none', restored = false, v640 = false, clock = 'unbound', t0_us = 0, g0 = 0 }
   _other = { n = 0, map = {} }
   _paths = { n = 0, map = {} }
   _cal = { done = false, err = 'none', n = 0, create_ns = -1, destroy_ns = -1, fire_ns = -1, clock_ns = -1,
            passthru_ns = -1, start_ns = -1, fire_k = 0, fire_n = 0, fire_t = {}, fire_timers = {}, fired = {} }
end
_reset()

-- Compiled body after the dump header and the chunk name (same digest as V-114/V-617/V-642).
function V700.body_hash(fn)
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

local function _norm(s)
   s = tostring(s or ''):gsub('^[@=]', '')
   s = s:gsub('\\', '/')
   return (s:lower())
end

local function _ends_with_path(src, suffix)
   if src == suffix then return true end
   local n = #suffix
   return #src > n and src:sub(-n) == suffix and src:sub(-n - 1, -n - 1) == '/'
end

-- p = { file, linedefined, lastlinedefined, hash }
local function _pin(fn, name, p)
   assert(type(fn) == 'function', name .. ' missing')
   local d = getinfo(fn, 'S')
   local src = _norm(d.source or d.short_src)
   assert(_ends_with_path(src, p[1]) and d.linedefined == p[2] and d.lastlinedefined == p[3],
      name .. ' drifted: ' .. src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   local h, why = V700.body_hash(fn)
   assert(h == p[4], name .. ' body differs: read ' .. tostring(h or why) .. ' pinned ' .. p[4])
end

-- Caller classification: owner/manager function by source, span and body hash; cached per function object.
local BY_LINE = {}
for _, p in ipairs(OWNER_PINS) do
   BY_LINE[p.lo] = BY_LINE[p.lo] or {}
   table.insert(BY_LINE[p.lo], p)
end
BY_LINE[MGR_PIN.lo] = BY_LINE[MGR_PIN.lo] or {}
table.insert(BY_LINE[MGR_PIN.lo], MGR_PIN)

local function _classify(fn)
   if type(fn) ~= 'function' then return nil end
   local hit = _fn_cache[fn]
   if hit ~= nil then return hit or nil end
   local out = false
   local d = getinfo(fn, 'S')
   local list = d and BY_LINE[d.linedefined]
   if list then
      local src = _norm(d.source or d.short_src)
      for _, p in ipairs(list) do
         if d.lastlinedefined == p.hi and _ends_with_path(src, p.file) and V700.body_hash(fn) == p.hash then
            out = p
            break
         end
      end
   end
   if _fn_cache_n >= FN_CACHE_MAX then
      _fn_cache = setmetatable({}, { __mode = 'k' })
      _fn_cache_n = 0
   end
   _fn_cache[fn] = out
   _fn_cache_n = _fn_cache_n + 1
   return out or nil
end
V700._classify = _classify

-- file name and file:linedefined of a caller ('(tail)' when a tail call erased it)
local function _caller_file(fn)
   if type(fn) ~= 'function' then return '(tail)', '(tail):0' end
   local d = getinfo(fn, 'S')
   local src = _norm(d and (d.source or d.short_src))
   local file = src:match('([^/]+)$') or src
   return file, file .. ':' .. tostring(d and d.linedefined)
end

local _clock = function() return 0 end
local function _bind_clock()
   local h = rawget(_G, '_host')
   if h and type(h.get_realtime_us) == 'function' then
      _clock = function() return h:get_realtime_us() end
      return true
   end
   return false
end

-- A clock that does not advance inside one synchronous call (a frame-cached clock, G-1034/V-701) cannot time a body:
-- the walls are then reported as timing=unavailable (-1), never as a valid 0. The spin ends at the first advance.
local function _certify_clock()
   local t0 = _clock()
   for _ = 1, CLOCK_SPIN do
      if _clock() > t0 then return true end
   end
   return false
end

local function _now()
   return radiant.gamestate.now()
end

local function _err(e)
   _c.err = _c.err + 1
   if _c.err <= 3 then log:always('V700CENSUS bookkeeping error #%d: %s', _c.err, tostring(e)) end
end

local function _bump(t, key, max, ovf)
   local v = t.map[key]
   if v == nil then
      if t.n >= max then
         _c[ovf] = _c[ovf] + 1
         return
      end
      t.n = t.n + 1
      v = 0
   end
   t.map[key] = v + 1
end

local function _expire(t)
   return t:get_expire_time()
end

-- ---------------------------------------------------------------- bookkeeping (always inside pcall)
local function _tag(h, caller)
   local e = _classify(caller)
   local cls = (e and e.role == 'start') and e.cls or 'other'
   local g = _g[cls]
   local now = _now()
   local t = rawget(h, '_finish_timer')
   local r = { cls = cls, t0 = now, had = t ~= nil, dl = false, stopped = false, cb = false, cleanup = false,
               isfin_late = false, cancel_wait = false, file = nil }
   if cls == 'other' then
      -- an unknown caller (tail call, failed lookup) owns nothing: its later calls all count as foreign
      local file, key = _caller_file(caller)
      if caller ~= nil then r.file = file end
      _bump(_other, key, OTHER_MAX, 'other_overflow')
   end
   g.tag = g.tag + 1
   _c.tags = _c.tags + 1
   if t ~= nil then
      g.finite = g.finite + 1
      local ok, exp = pcall(_expire, t)
      if ok and type(exp) == 'number' then
         r.dl = exp
         g.dur_ms = g.dur_ms + (exp - now)
      else
         g.no_deadline = g.no_deadline + 1
      end
      local path = rawget(h, '_effect_path')
      if type(path) == 'string' then
         _bump(_paths, SHORT[cls] .. ':' .. (path:match('([^/]+/[^/]+/[^/]+)$') or path), PATHS_MAX, 'path_overflow')
      end
   else
      g.unbounded = g.unbounded + 1
   end
   if rawget(h, '_finished_cb') then
      g.cb_at_tag = g.cb_at_tag + 1
      r.cb = true
   end
   if rawget(h, '_running') ~= true then g.not_running_at_tag = g.not_running_at_tag + 1 end
   _rec[h] = r
end

local function _is_own(r, caller)
   if r.cls == 'other' then return r.file ~= nil and caller ~= nil and (_caller_file(caller)) == r.file end
   local e = _classify(caller)
   return e ~= nil and e.cls == r.cls
end

-- common head of the later-call books: nil when the call is after the stop (counted)
local function _later(h)
   local r = _rec[h]
   if r == nil then return nil end
   local g = _g[r.cls]
   if r.stopped then
      g.after_stop = g.after_stop + 1
      return nil
   end
   local pending = rawget(h, '_finish_timer') ~= nil
   if not pending and r.had then g.after_fire = g.after_fire + 1 end
   return r, g, pending
end

local function _book_cleanup(h, val, caller)
   if type(h) ~= 'table' then return end
   local on = val and true or false
   if _rec[h] == nil then
      if on then
         _c.untagged_cleanup_true = _c.untagged_cleanup_true + 1
      else
         _tag(h, caller)
      end
      return
   end
   local r, g, pending = _later(h)
   if not r then return end
   if _is_own(r, caller) then
      g.own_cleanup = g.own_cleanup + 1
   elseif on then
      g.fl_cleanup_true = g.fl_cleanup_true + 1
   else
      g.fl_cleanup_false = g.fl_cleanup_false + 1
   end
   if pending then r.cleanup = on end
end

local function _book_cb(h, cb, caller)
   local r, g, pending = _later(h)
   if not r then return end
   local set = cb and true or false
   local own = _is_own(r, caller)
   if set then
      if own then g.own_cb = g.own_cb + 1 else g.fl_cb = g.fl_cb + 1 end
   else
      if own then g.own_cbnil = g.own_cbnil + 1 else g.fl_cbnil = g.fl_cbnil + 1 end
   end
   if pending then r.cb = set end
end

local function _book_isfin(h, caller)
   local r, g, pending = _later(h)
   if not r then return end
   if _is_own(r, caller) then g.own_isfin = g.own_isfin + 1 else g.fl_isfin = g.fl_isfin + 1 end
   if r.had and not r.isfin_late and (not pending or (r.dl and _now() >= r.dl)) then
      r.isfin_late = true
      g.isfin_late = g.isfin_late + 1
   end
end

local function _book_stop(h, caller)
   local r = _rec[h]
   local g = _g[r.cls]
   if r.stopped then
      g.double = g.double + 1
      return
   end
   r.stopped = true
   g.stop = g.stop + 1
   local e = _classify(caller)
   if e and e.role == 'mgr' then
      g.mgr = g.mgr + 1
   elseif r.cls ~= 'other' and e and e.cls == r.cls then
      if e.role == 'start' then g.replace = g.replace + 1 else g.owner_end = g.owner_end + 1 end
   elseif r.cls == 'other' and r.file ~= nil and caller ~= nil and (_caller_file(caller)) == r.file then
      g.owner_end = g.owner_end + 1
   else
      g.foreign = g.foreign + 1
   end
   local now = _now()
   g.life_ms = g.life_ms + (now - r.t0)
   local m = rawget(h, '_mgr')
   local live = type(m) == 'table' and rawget(m, '_effects') or nil
   if type(live) == 'table' and rawget(live, h) == nil then g.cleaned = g.cleaned + 1 end
   if r.dl and now < r.dl then g.before_dl = g.before_dl + 1 end
   if not r.had then return end
   local pending = rawget(h, '_finish_timer') ~= nil
   if pending then
      -- booked as cancelled only once the original returns with the timer gone (_stop_settle)
      r.cancel_wait = true
      if r.dl and now >= r.dl then g.due_pending = g.due_pending + 1 end
   else
      g.fired = g.fired + 1
      -- the stock callback clears _running with _finish_timer; a timer gone before its deadline or with the
      -- handle still running was removed by something else
      if rawget(h, '_running') ~= false then g.anomaly = g.anomaly + 1 end
      if r.dl and now < r.dl then g.anomaly = g.anomaly + 1 end
      if r.cb then g.served_cb = g.served_cb + 1 end
      if r.cleanup then g.served_cleanup = g.served_cleanup + 1 end
   end
   if (not pending and (r.cb or r.cleanup)) or r.isfin_late then g.needs_timer = g.needs_timer + 1 end
end

-- after a stop returned: a pending timer seen at the first stop is cancelled once _cleanup destroyed it; a stop that
-- threw keeps cancel_wait (reported as stop_failed) and a later stop that completes settles it
local function _stop_settle(h)
   local r = type(h) == 'table' and _rec[h] or nil
   if not r then return end
   local g = _g[r.cls]
   local pending = rawget(h, '_finish_timer') ~= nil
   if r.cancel_wait then
      r.cancel_wait = false
      if pending then g.anomaly = g.anomaly + 1 else g.cancelled = g.cancelled + 1 end
   elseif pending then
      g.anomaly = g.anomaly + 1
   end
end

local function _stop_after(h, ...)
   _c.tstop_out = _c.tstop_out + 1
   local ok, e = pcall(_stop_settle, h)
   if not ok then _err(e) end
   return ...
end

-- ---------------------------------------------------------------- EffectTracks wrappers
-- The caller from pcall(getinfo, 3, 'f') inside a wrapper (level 1 is pcall, 2 the wrapper, 3 its caller); nil for a
-- tail call. A failed lookup is counted and never reaches the original.
local function _caller(ok, info)
   if not ok then
      _c.getinfo_err = _c.getinfo_err + 1
      return nil
   end
   return type(info) == 'table' and info.func or nil
end

local MAKERS = {}
function MAKERS.set_cleanup_on_finish(orig)
   return function(self, val, ...)
      local t0 = _clock()
      local caller = _caller(pcall(getinfo, 3, 'f'))
      local ok, e = pcall(_book_cleanup, self, val, caller)
      if not ok then _err(e) end
      _c.self_us = _c.self_us + (_clock() - t0)
      return orig(self, val, ...)
   end
end

function MAKERS.set_finished_cb(orig)
   return function(self, cb, ...)
      if _rec[self] == nil then
         _c.untagged_calls = _c.untagged_calls + 1
         return orig(self, cb, ...)
      end
      local t0 = _clock()
      local caller = _caller(pcall(getinfo, 3, 'f'))
      local ok, e = pcall(_book_cb, self, cb, caller)
      if not ok then _err(e) end
      _c.self_us = _c.self_us + (_clock() - t0)
      return orig(self, cb, ...)
   end
end

function MAKERS.is_finished(orig)
   return function(self, ...)
      if _rec[self] == nil then
         _c.untagged_calls = _c.untagged_calls + 1
         return orig(self, ...)
      end
      local t0 = _clock()
      local caller = _caller(pcall(getinfo, 3, 'f'))
      local ok, e = pcall(_book_isfin, self, caller)
      if not ok then _err(e) end
      _c.self_us = _c.self_us + (_clock() - t0)
      return orig(self, ...)
   end
end

function MAKERS.stop(orig)
   return function(self, ...)
      if _rec[self] == nil then
         _c.untagged_calls = _c.untagged_calls + 1
         return orig(self, ...)
      end
      local t0 = _clock()
      local caller = _caller(pcall(getinfo, 3, 'f'))
      local ok, e = pcall(_book_stop, self, caller)
      if not ok then _err(e) end
      _c.tstop_in = _c.tstop_in + 1
      _c.self_us = _c.self_us + (_clock() - t0)
      return _stop_after(self, orig(self, ...))
   end
end

-- ---------------------------------------------------------------- lazy EffectTracks certification
local function _refuse(why)
   _st.state, _st.refused = 'refused', tostring(why):gsub('%s+', '_')
   local C = _st.manager_class
   if C and rawequal(rawget(C, 'start_exact_effect'), _st.start_wrapper) then
      C.start_exact_effect = _st.start_orig
      rawset(C, '_aoc_v700c', nil)
      _st.restored = true
   end
   log:always('V700CENSUS REFUSED %s (start seam %s)', tostring(why), _st.restored and 'restored' or 'left pass-through')
end

local function _arm_tracks(effect)
   local C = type(effect) == 'table' and getmetatable(effect) or nil
   local ok, why = pcall(function()
      assert(type(C) == 'table' and rawequal(rawget(C, '__index'), C), 'EffectTracks class not reachable through the handle')
      assert(rawget(C, '_aoc_v700t') == nil, 'EffectTracks already wrapped by v700')
      for _, name in ipairs(ET_ORDER) do _pin(rawget(C, name), 'EffectTracks.' .. name, ET_PINS[name]) end
   end)
   if not ok then
      _refuse(why)
      return
   end
   -- every check above precedes the first class write
   rawset(C, '_aoc_v700t', true)
   for _, name in ipairs(ET_WRAP) do C[name] = MAKERS[name](rawget(C, name)) end
   _st.state, _st.track_class = 'armed', C
   log:always('V700CENSUS ARMED (EffectTracks certified from the first live handle; wrapped %s)', table.concat(ET_WRAP, ','))
end

local function _after_start(effect)
   if _st.state == 'pending' then
      local t0 = _clock()
      _arm_tracks(effect)
      _c.arm_us = _clock() - t0
   end
   _c.starts = _c.starts + 1
   if type(effect) ~= 'table' then
      _c.not_table = _c.not_table + 1
      return
   end
   if rawget(effect, '_finish_timer') ~= nil then _c.finite = _c.finite + 1 else _c.unbounded = _c.unbounded + 1 end
end

local function _post_start(...)
   _c.start_out = _c.start_out + 1
   if _st.state ~= 'refused' then
      local ok, e = pcall(_after_start, (...))
      if not ok then _err(e) end
   end
   return ...
end

-- deps = { manager_class, owners = { [module path] = class }, version }
function V700.arm(deps)
   assert(require('lib.ace_version').known(deps.version, 'v700_census'), 'ACE ' .. tostring(deps.version) .. ' != locked ' .. ACE_VERSION_LOCK)
   local C = deps.manager_class
   assert(type(C) == 'table', 'EffectManager class missing')
   assert(rawget(C, '_aoc_v700c') == nil, 'already installed')
   assert(rawget(C, '_aoc_v642c') == nil, 'v642_census wraps this class (same effect-start path)')
   for _, name in ipairs(EM_ORDER) do
      local fn = rawget(C, name)
      if fn == nil and name == 'destroy' then fn = rawget(C, '__user_destroy') end
      _pin(fn, 'EffectManager.' .. name, EM_PINS[name])
   end
   for _, p in ipairs(OWNER_PINS) do
      local cls = deps.owners and deps.owners[p.mod]
      assert(type(cls) == 'table', p.mod .. ' missing')
      _pin(rawget(cls, p.name), p.mod:match('[^.]+$') .. '.' .. p.name, { p.file, p.lo, p.hi, p.hash })
   end
   assert(_bind_clock(), '_host:get_realtime_us missing')
   _st.clock = _certify_clock() and 'certified' or 'frozen'
   -- every check above precedes the first class write
   local orig = rawget(C, 'start_exact_effect')
   local wrapper = function(self, ...)
      _c.start_in = _c.start_in + 1
      return _post_start(orig(self, ...))
   end
   _st.manager_class, _st.start_orig, _st.start_wrapper = C, orig, wrapper
   _st.v640 = rawget(C, '_aoc_v640') == true
   rawset(C, '_aoc_v700c', true)
   C.start_exact_effect = wrapper
   _st.state = 'pending'
   _st.t0_us, _st.g0 = _clock(), _now()
end

-- The live EffectManager class: radiant.effects keeps it in a local and requiring the file compiles a second copy,
-- so it is read off a throwaway manager's metatable (the V-640/V-642 route); the release is confirmed.
local function _live_class()
   local e = radiant.entities.create_entity('stonehearth:object:transient')
   local ok, C = pcall(function()
      local mgr = radiant.effects.get_effect_mgr(e)
      local cls = getmetatable(mgr)
      assert(type(cls) == 'table' and rawequal(cls.__index, cls) and type(rawget(cls, 'start_exact_effect')) == 'function',
         'EffectManager class not reachable through the instance')
      return cls
   end)
   local released, why = pcall(radiant.entities.destroy_entity, e)
   if not released or (e.is_valid and e:is_valid()) then
      _c.err = _c.err + 1
      log:always('V700 throwaway transient entity %s not released: %s', tostring(e), tostring(why))
   end
   if not ok then error(C, 0) end
   return C
end

-- ---------------------------------------------------------------- calibration
local function _median(t)
   local s = {}
   for i, v in ipairs(t) do s[i] = v end
   table.sort(s)
   return s[math.floor((#s + 1) / 2)]
end

local function _fire_done()
   local k = _cal.fire_k
   if k >= 2 and _cal.fire_n >= k then
      local per_us = (_cal.fire_t[k] - _cal.fire_t[1]) / (k - 1)
      _cal.fire_ns = math.max(0, per_us * 1000 - math.max(0, _cal.clock_ns))
   end
end

-- timer create/destroy/fire walls on radiant.gamestate.set_timer and the census's own untagged/start costs;
-- the census counters are saved and restored around the scratch calls
function V700.calibrate(n, k)
   n = tonumber(n) or CAL_N
   k = tonumber(k) or CAL_K
   assert(_st.clock == 'certified', 'clock ' .. tostring(_st.clock) .. ' (does not advance inside a synchronous call)')
   local set_timer = radiant.gamestate.set_timer
   assert(type(set_timer) == 'function', 'radiant.gamestate.set_timer missing')
   local clock = _clock
   local arr = {}
   local ck, base, cr, de = {}, {}, {}, {}
   for round = 1, 3 do
      local t0 = clock()
      for _ = 1, n do clock() end
      ck[round] = clock() - t0
      t0 = clock()
      for i = 1, n do arr[i] = i end
      base[round] = clock() - t0
      t0 = clock()
      for i = 1, n do
         arr[i] = set_timer(CAL_REASON, CAL_MS, function() _cal.sink = i end)
      end
      cr[round] = clock() - t0
      t0 = clock()
      for i = 1, n do arr[i]:destroy() end
      de[round] = clock() - t0
   end
   local b = _median(base)
   if not (_median(cr) > b and _median(de) > b) then
      _st.clock = 'frozen'
      error('clock did not resolve ' .. n .. ' timer creates/destroys', 0)
   end
   _cal.clock_ns = _median(ck) * 1000 / n
   _cal.create_ns = math.max(0, (_median(cr) - b) * 1000 / n)
   _cal.destroy_ns = math.max(0, (_median(de) - b) * 1000 / n)
   -- census costs on scratch objects
   local saved = {}
   for key, v in pairs(_c) do saved[key] = v end
   local noop = function(self) return self end
   local wrapped = MAKERS.stop(noop)
   local scratch = {}
   local t0 = clock()
   for _ = 1, n do noop(scratch) end
   local nb = clock() - t0
   t0 = clock()
   for _ = 1, n do wrapped(scratch) end
   local wt = clock() - t0
   _cal.passthru_ns = math.max(0, (wt - nb) * 1000 / n)
   if _st.state == 'armed' then
      t0 = clock()
      for _ = 1, n do _post_start(scratch) end
      _cal.start_ns = math.max(0, ((clock() - t0) - nb) * 1000 / n)
   end
   for key in pairs(_c) do _c[key] = saved[key] end
   -- fire: k zero-duration timers queued together fire consecutively in the next game loop
   _cal.fire_k, _cal.fire_n, _cal.fire_t, _cal.fired = k, 0, {}, {}
   for j = 1, k do
      _cal.fire_timers[j] = set_timer(CAL_REASON, 0, function()
         _cal.fired[j] = true
         _cal.fire_n = _cal.fire_n + 1
         _cal.fire_t[_cal.fire_n] = clock()
         if _cal.fire_n == k then _fire_done() end
      end)
   end
   _cal.n = n
   _cal.done = true
end

-- owner-exact: only calibration timers that never fired are destroyed
local function _cal_teardown()
   for j, t in pairs(_cal.fire_timers) do
      if not _cal.fired[j] then t:destroy() end
      _cal.fire_timers[j] = nil
   end
end
V700._cal_teardown = _cal_teardown

-- ---------------------------------------------------------------- views and rows
local function _live()
   local out = {}
   for _, cls in ipairs(CLASSES) do out[cls] = { live = 0, live_pending = 0, live_fired = 0, live_flagged = 0, stop_failed = 0 } end
   for h, r in pairs(_rec) do
      if r.cancel_wait then out[r.cls].stop_failed = out[r.cls].stop_failed + 1 end
      if not r.stopped then
         local o = out[r.cls]
         o.live = o.live + 1
         if r.had then
            if rawget(h, '_finish_timer') ~= nil then
               o.live_pending = o.live_pending + 1
               if r.cb or r.cleanup then o.live_flagged = o.live_flagged + 1 end
            else
               o.live_fired = o.live_fired + 1
            end
         end
      end
   end
   return out
end

-- ok: certified clock and complete calibration; pending: calibration (or its fire leg) not done yet
local function _timing()
   if _st.clock ~= 'certified' or _cal.err ~= 'none' then return 'unavailable' end
   if not _cal.done or _cal.create_ns < 0 or _cal.destroy_ns < 0 or _cal.fire_ns < 0 then return 'pending' end
   return 'ok'
end

local function _timer_us(g, o)
   if _st.clock ~= 'certified' or _cal.create_ns < 0 or _cal.destroy_ns < 0 or _cal.fire_ns < 0 then return -1 end
   return (g.finite * _cal.create_ns + g.cancelled * _cal.destroy_ns + (g.fired + o.live_fired) * _cal.fire_ns) / 1000
end

local function _top(t, n)
   local list = {}
   for key, v in pairs(t.map) do list[#list + 1] = { key = key, v = v } end
   table.sort(list, function(a, b) if a.v ~= b.v then return a.v > b.v end; return a.key < b.key end)
   local out = {}
   for i = 1, math.min(n, #list) do out[i] = list[i].key .. '=' .. list[i].v end
   return #out > 0 and table.concat(out, ',') or 'none'
end

-- flat numbers for the test and the cell (never the key `n`)
function V700.snapshot()
   local out = {}
   for key, v in pairs(_c) do out[key] = v end
   local live = _live()
   for _, cls in ipairs(CLASSES) do
      local s, g, o = SHORT[cls], _g[cls], live[cls]
      for _, key in ipairs(GKEYS) do out[s .. '_' .. key] = g[key] end
      for key, v in pairs(o) do out[s .. '_' .. key] = v end
      out[s .. '_lost'] = g.tag - g.stop - o.live
      out[s .. '_timer_us'] = _timer_us(g, o)
   end
   for _, key in ipairs({ 'create_ns', 'destroy_ns', 'fire_ns', 'clock_ns', 'passthru_ns', 'start_ns', 'fire_k', 'fire_n' }) do
      out['cal_' .. key] = _cal[key]
   end
   out.cal_done = _cal.done and 1 or 0
   out.cal_err = _cal.err
   out.state, out.refused, out.clock, out.timing = _st.state, _st.refused, _st.clock, _timing()
   return out
end

function V700.report(tag)
   local live = _live()
   local clocked = _st.clock == 'certified'
   local real_ms = clocked and (_clock() - _st.t0_us) / 1000 or -1
   local real_s = math.max(0.001, real_ms / 1000)
   local okg, gnow = pcall(_now)
   local game_ms = okg and (gnow - _st.g0) or -1
   local groups, us, ups = {}, {}, {}
   local owners_us = 0
   for _, cls in ipairs(CLASSES) do
      local s, g, o = SHORT[cls], _g[cls], live[cls]
      local parts = {}
      for _, key in ipairs(GKEYS) do parts[#parts + 1] = (key == 'owner_end' and 'end' or key) .. '=' .. tostring(math.floor(g[key] + 0.5)) end
      for _, key in ipairs({ 'live', 'live_pending', 'live_fired', 'live_flagged', 'stop_failed' }) do parts[#parts + 1] = key .. '=' .. o[key] end
      parts[#parts + 1] = 'lost=' .. (g.tag - g.stop - o.live)
      groups[#groups + 1] = s .. '[' .. table.concat(parts, ' ') .. ']'
      local tu = _timer_us(g, o)
      us[#us + 1] = string.format('%s=%.1f', s, tu)
      ups[#ups + 1] = string.format('%s=%.2f', s, tu < 0 and -1 or tu / real_s)
      if cls ~= 'other' and tu >= 0 and owners_us >= 0 then owners_us = owners_us + tu elseif cls ~= 'other' then owners_us = -1 end
   end
   -- the census's own cost: timed tagged bookkeeping plus the calibrated untagged pass-through and start booking
   local census_us = -1
   if clocked and _cal.passthru_ns >= 0 and _cal.start_ns >= 0 then
      census_us = _c.self_us + (_c.untagged_calls * _cal.passthru_ns + _c.starts * _cal.start_ns) / 1000
   end
   local row = string.format('V700CENSUS %s real_ms=%d game_ms=%d starts=%d finite=%d unbounded=%d tags=%d untagged_cleanup_true=%d untagged_calls=%d %s calib[create_ns=%d destroy_ns=%d fire_ns=%d clock_ns=%d passthru_ns=%d start_ns=%d fires=%d/%d n=%d err=%s] timer_us[%s owners=%.1f] timer_us_per_s[%s owners=%.2f floor=250] census_us=%d census_us_per_s=%.2f arm_us=%d timing=%s clock=%s paths_top=%s other_top=%s overflow=%d/%d state=%s refused=%s v640=%d start_unreturned=%d stop_unreturned=%d getinfo_err=%d err=%d',
      tag, real_ms, game_ms, _c.starts, _c.finite, _c.unbounded, _c.tags, _c.untagged_cleanup_true, _c.untagged_calls,
      table.concat(groups, ' '), _cal.create_ns, _cal.destroy_ns, _cal.fire_ns, _cal.clock_ns, _cal.passthru_ns, _cal.start_ns,
      _cal.fire_n, _cal.fire_k, _cal.n, tostring(_cal.err):gsub('%s+', '_'), table.concat(us, ' '), owners_us,
      table.concat(ups, ' '), owners_us < 0 and -1 or owners_us / real_s, census_us, census_us < 0 and -1 or census_us / real_s,
      clocked and _c.arm_us or -1, _timing(), _st.clock,
      _top(_paths, 6), _top(_other, 6), _c.path_overflow, _c.other_overflow, _st.state, _st.refused, _st.v640 and 1 or 0,
      _c.start_in - _c.start_out, _c.tstop_in - _c.tstop_out, _c.getinfo_err, _c.err)
   log:always('%s', row)
   return row
end

-- 5 s tick: calibration once the game clock runs, SUMMARY every 12th tick, FINAL once aoc.benchmark_done
function V700.tick(state)
   if state.done then return end
   state.ticks = state.ticks + 1
   if not _cal.done and _st.state == 'armed' then
      local okr, running = pcall(radiant.gamestate.is_running)
      if okr and running then
         local okc, why = pcall(V700.calibrate, CAL_N, CAL_K)
         if not okc then
            _cal.done, _cal.err = true, tostring(why)
         end
      end
   end
   local sp = rawget(_G, 'aoc')
   local finished = type(sp) == 'table' and sp.benchmark_done == true
   if finished or state.ticks % 12 == 0 then
      local ok, e = pcall(V700.report, finished and 'FINAL' or 'SUMMARY')
      if not ok then _err(e) end
   end
   if finished then
      state.done = true
      pcall(_cal_teardown)
      if state.interval then
         state.interval:destroy()
         state.interval = nil
      end
   end
end

function V700.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v700_census', false) ~= true then
      log:always('PATCH v700_census SKIPPED (default off; census only)')
      return
   end
   local ok, err = pcall(function()
      assert(rawget(_G, 'stonehearth_ace'), 'ACE not present (vanilla mode)')
      assert(radiant.util.get_config('v642_census', false) ~= true, 'v642_census requested (same effect-start path)')
      local info = radiant.resources.load_json('/stonehearth_ace/version.json')
      local version = info and tostring(info.version)
      assert(require('lib.ace_version').known(version, 'v700_census'), 'ACE ' .. tostring(version) .. ' != locked ' .. ACE_VERSION_LOCK)
      local owners = {}
      for _, p in ipairs(OWNER_PINS) do
         if owners[p.mod] == nil then owners[p.mod] = radiant.mods.require(p.mod) end
      end
      V700.arm({ manager_class = _live_class(), owners = owners, version = version })
   end)
   log:always('PATCH v700_census %s', ok and string.format('INSTALLED (read-only: owner-stopped effect finish timers per owner, fates, flips, calibrated timer walls; EffectTracks arms at the first start; v640=%d clock=%s)', _st.v640 and 1 or 0, _st.clock)
      or ('SKIPPED err=' .. tostring(err)))
   if not ok then return end
   pcall(function() require('lib.perf_counters').register('v700census', _c) end)
   local state = { ticks = 0, done = false, interval = nil }
   state.interval = radiant.set_realtime_interval('aoc v700 census summary', 5000, function() V700.tick(state) end)
end

return V700
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 49fe4561
