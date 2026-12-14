--[[
   V-696 (client VM; gate mods.aoc.v696_fix, default on since its fix/control cells, c67; kill switch mods.aoc.v696_fix=false; master
   mods.aoc.patches_enabled). Client-local module: no MPGate (CLAUDE.md fix-closure rule 6); no multiplayer parity
   is claimed.

   Carrier. ACE's subterranean view gives every root child a grid-location FilteredTrace
   (ace_subterranean_view_service.lua:61-98) whose consumer (:73-77) acts only while xray_mode or clip_enabled is set,
   but FilteredTrace's native callback (radiant/modules/filtered_trace.lua:7-15) runs the producer's grid getter and
   compare first (client_entities.lua:142-151). While the view is inactive that work only moves the filter's private
   baseline (last_location).

   Behaviour contract (Alviun, approved): while the view is inactive the module may stop filtering. At the
   activation a delivery still queued for an entity may be consumed at another time or in another order than stock
   (about one frame, at the activation only). After the activation the picture and the consumer state equal stock.

   Retained: native registrations and their order, parent traces, visibility handles, interior-tile traces, dirty and
   xray tiles, every setter body. While the live service is EXACTLY inactive (xray_mode == nil, clip_enabled ==
   false) an owned location trace is muted: raw _changed_cb removed, metatable = this module's observer of the
   certified FilteredTrace class. The stock gate `if self._changed_cb then` (:8) reads the observer, which counts the
   delivery and answers false; the getter and compare never run. Methods resolve to the class unchanged.

   Activation = an outermost wrapped setter call that does not keep the exact inactive mode. BEFORE the original body,
   with the mode still inactive, every muted trace is released:
     clean (no delivery reached it while muted): callback back. Its baseline was touched by neither world.
     dirty: the producer's own filter is called directly (synchronous Lua, no native push, no consumer call) and then
            once more; that second call must return nil, which certifies baseline == current grid location (stock's
            baseline once its deliveries have flushed). Second call non-nil = certificate false; a throw = nil.
   Any certificate other than true: every trace is still released, then the module disarms BEFORE the original runs;
   nothing continues on an uncertified baseline. The original setter then runs unchanged. From the exact inactive
   mode every non-keeping call takes its stock full-refresh branch, which recomputes every root child from current
   state: set_clip_enabled :96-110 (:100), toggle_xray_mode :196-215 (:205, :208-210), both via
   _update_all_entities_visibility :538-550 -> _update_visiblity :552-568. The location consumer writes nothing but
   that per-entity visibility (it reads _interior_tiles, never _xray_tiles or _dirty_xray_tiles), so the end state is
   stock's by construction. The module never calls the consumer, never pushes native state and never delivers a
   queued callback itself; after the release every delivery runs the stock closure and filter.

   Residual (counted: activation_dirty_last is its upper bound): for a DIRTY trace whose delivery is still queued at
   the activation instant, stock evaluates the entity at that delivery, the module at the activation. Equal unless,
   between the two, the entity's other visibility inputs change or it moves back to stock's last baseline; then the
   difference lasts until the entity's next own callback or the next full refresh. Clean traces are exact even then.

   Seams: instance overrides of set_clip_enabled / toggle_xray_mode delegating to the class slot current at call time
   (stock or the V-268 wrapper, client_weather.lua:62-73, checked per call); a __newindex hook on _entity_traces (new
   ids only, after ACE's initial push :78, before :92); the per-trace observer while muted; a pass-through filter
   capture on FilteredTrace.__init installed at the first adopted trace (that first trace stays stock).
   Faults (each releases every trace with the same refresh/certificate, then disarms; nothing stays muted):
     - a delivery to a muted trace while the view is not exactly inactive (a mode written outside the setters): the
       release runs inside that dispatch, before the stock closure filters it. No muted delivery while active.
     - a mode drift seen at a setter entry, a replaced service/table/override, a throwing hook, a foreign class slot.
   Out-of-band activations run no stock full refresh, so only "no stale baseline, nothing muted" is guaranteed there;
   parity resumes at the next full refresh. No stock, ACE or AOC writer of these fields exists outside the setters.
   A foreign on_changed(v) on a muted trace is trapped: dirty refreshed (certified), the foreign value kept, the trace
   leaves the module. The 1 s watchdog is a backstop for replaced objects and mode writes with no delivery, not proof.
   Original setter errors are rethrown unchanged. Receipt: one `V696 DELIVERED #1` per VM at the first real delivery
   whose filter was skipped (never from a cell service or inside a cell scope).
]]

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v696fix'))

local SETTERS = { 'set_clip_enabled', 'toggle_xray_mode' }

-- { source suffix, linedefined, lastlinedefined, body hash (djb2 of string.dump minus the source string) }
local PINS = {
   create_entity_traces = { 'monkey_patches/ace_subterranean_view_service.lua', 61, 98, '07e7665b:1854' },
   consumer = { 'monkey_patches/ace_subterranean_view_service.lua', 73, 77, 'b5a7960c:236' },
   producer_filter = { 'modules/client_entities.lua', 142, 151, '18fbf1fb:267' },
   set_clip_enabled = { 'services/client/subterranean_view/subterranean_view_service.lua', 96, 110, '464ca26d:682' },
   toggle_xray_mode = { 'services/client/subterranean_view/subterranean_view_service.lua', 196, 215, 'c5ac2807:604' },
   ft_init = { 'modules/filtered_trace.lua', 4, 16, 'd61270a5:561' },
   ft_on_changed = { 'modules/filtered_trace.lua', 18, 21, 'cdbfab04:129' },
}
V.PINS = PINS

-- Known AOC bodies accepted in place of a stock one; each keeps the stock semantics relied on here.
local OWNERS = {
   -- V-268 setter wrapper: calls the stock setter it line-locked, then reads the getters, also after a setter error that it
-- then rethrows (client_weather.lua:62-73, 0.95).
   setter = { { 'aoc/patches/client_weather.lua', 62, 73, 'f6b693c5:460', 'v268' } },
   -- FilteredTrace.__init owners whose native callback keeps the `if self._changed_cb then` gate before the filter.
   ft_init = { { 'aoc/patches/v696_census.lua', 185, 193, '85a7cf8c:573', 'v696_census' },
               { 'aoc/patches/v535_filteredtrace.lua', 247, 280, '2eceee91:1676', 'v535' } },   -- G-1077 late unpack; G-1258 latched_for
}
V.OWNERS = OWNERS

-- Calls of the pinned setter bodies that leave an exactly inactive service exactly inactive (:97, :197-201).
local KEEPS_INACTIVE = {
   set_clip_enabled = function(enabled) return rawequal(enabled, false) end,
   toggle_xray_mode = function(mode) return rawequal(mode, nil) end,
}

local function _counters()
   return { adopted = 0, refused_class = 0, refused_callback = 0, refused_uncaptured = 0, refused_filter = 0,
            mutes = 0, mute_passes = 0, keep_calls = 0, muted_dispatches = 0,
            activations = 0, activation_clean = 0, activation_dirty = 0,
            activation_us_last = -1, activation_traces_last = 0, activation_dirty_last = 0,
            mute_us_last = -1, mute_traces_last = 0,
            cert_ok = 0, cert_false = 0, cert_nil = 0, uncertified_disarms = 0,
            foreign_writes = 0, foreign_dropped = 0, dead_dropped = 0, oob_dispatches = 0,
            released_on_disarm = 0, faults = 0, disarms = 0 }
end

local _c = _counters()
_c.delivered = 0
V.counters = _c

local _installed = false
local _live = nil                                    -- state of the live service once armed
local _states = setmetatable({}, { __mode = 'k' })   -- service instance -> state
local _ft = nil                                      -- certified FilteredTrace class { C, init, wrapper, owner }
local _ft_refused = nil
local _filters = setmetatable({}, { __mode = 'k' })  -- FilteredTrace instance -> filter passed to __init
local _verdict = setmetatable({}, { __mode = 'k' })  -- function -> { pin -> verdict }
local _proto_ok = {}                                 -- 'pin:source' -> body hash verdict for per-entity closures
local _norm = {}                                     -- raw debug source -> normalized lowercase path
local _cell_scope = 0
local _logged = {}

function V.body_hash(fn)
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

local function _src(fn)
   local d = debug.getinfo(fn, 'S')
   local raw = tostring(d.source or d.short_src or '')
   local s = _norm[raw]
   if s == nil then
      s = raw:gsub('^[@=]', ''):gsub('\\', '/'):lower()
      _norm[raw] = s
   end
   return s, d
end

local function _where(fn)
   if type(fn) ~= 'function' then return type(fn) end
   local src, d = _src(fn)
   return src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(V.body_hash(fn))
end
V._where = _where

local function _span(fn, p)
   local src, d = _src(fn)
   return src:sub(-#p[1]) == p[1] and d.linedefined == p[2] and d.lastlinedefined == p[3], src
end

-- Exact pin: source suffix, span and body hash; cached per function object.
local function _match(fn, p)
   if type(fn) ~= 'function' then return false end
   local v = _verdict[fn]
   if v == nil then
      v = {}
      _verdict[fn] = v
   end
   if v[p] == nil then
      v[p] = _span(fn, p) and V.body_hash(fn) == p[4]
   end
   return v[p]
end
V._match = _match

-- One closure per entity: span per closure, body hash once per prototype source (closures of one prototype share
-- source and span; hashing 12000 distinct closures would cost a visible hitch).
local function _match_closure(fn, p)
   if type(fn) ~= 'function' then return false end
   local ok, src = _span(fn, p)
   if not ok then return false end
   local key = p[1] .. ':' .. src
   if _proto_ok[key] == nil then _proto_ok[key] = (V.body_hash(fn) == p[4]) end
   return _proto_ok[key]
end

local function _setter_owner(fn, name)
   if _match(fn, PINS[name]) then return 'stock' end
   for _, o in ipairs(OWNERS.setter) do
      if _match(fn, o) then return o[5] end
   end
   return nil
end

local function _ft_init_owner(init)
   if _match(init, PINS.ft_init) then return 'stock' end
   for _, o in ipairs(OWNERS.ft_init) do
      if _match(init, o) then return o[5] end
   end
   return nil
end

local function _now()
   local h = rawget(_G, '_host')
   if h and type(h.get_realtime_us) == 'function' then
      local ok, v = pcall(require('lib.clock_us').now_us)   -- V-1197
      if ok and type(v) == 'number' then return v end
   end
   return nil
end

local function _once(key, fmt, ...)
   if _logged[key] then return end
   _logged[key] = true
   log:always(fmt, ...)
end

local function _pack(...)
   return { n = select('#', ...), ... }
end

local function _exact_inactive(svc)
   return rawequal(svc.xray_mode, nil) and rawequal(svc.clip_enabled, false)
end
V.exact_inactive = _exact_inactive

-- Certifies the live FilteredTrace class from the first adopted trace and installs the pass-through filter capture
-- on its __init. Traces built before it (the first one included) are never owned.
local function _certify_and_wrap(ft)
   local C = getmetatable(ft)
   assert(type(C) == 'table' and rawequal(rawget(C, '__index'), C), 'location trace is not a radiant.class instance')
   assert(rawget(C, '_aoc_v696fix') == nil, 'FilteredTrace already carries the v696fix capture')
   local init = rawget(C, '__init')
   local owner = _ft_init_owner(init)
   assert(owner, 'FilteredTrace.__init foreign: ' .. _where(init))
   local oc = rawget(C, 'on_changed')
   assert(_match(oc, PINS.ft_on_changed), 'FilteredTrace.on_changed foreign: ' .. _where(oc))
   local function capture(self, trace_impl, filter_fn, ...)
      _filters[self] = filter_fn
      return init(self, trace_impl, filter_fn, ...)
   end
   rawset(C, '__init', capture)
   rawset(C, '_aoc_v696fix', true)
   _ft = { C = C, init = init, wrapper = capture, owner = owner }
end

-- 'foreign' (not in the state this module left it), 'dead' (destroyed or no longer the service's entry), 'ok'.
local function _check(S, ft, rec)
   if rec.muted then
      if not rawequal(getmetatable(ft), S.obs) or rawget(ft, '_changed_cb') ~= nil then return 'foreign' end
   elseif not rawequal(getmetatable(ft), _ft.C) or not rawequal(rawget(ft, '_changed_cb'), rec.cb) then
      return 'foreign'
   end
   if rawget(ft, '_trace_impl') == nil then return 'dead' end
   local e = rawget(S.tbl, rec.id)
   if type(e) ~= 'table' or not rawequal(rawget(e, 'location'), ft) then return 'dead' end
   return 'ok'
end

local function _drop(S, ft, rec, why)
   S.recs[ft] = nil
   if rec.muted then
      rec.muted = false
      if S.muted > 0 then S.muted = S.muted - 1 end
   end
   local k = why .. '_dropped'
   S.c[k] = (S.c[k] or 0) + 1
end

local function _mute(S, ft, rec)
   rawset(ft, '_changed_cb', nil)
   setmetatable(ft, S.obs)
   rec.muted, rec.dispatches = true, 0
   S.muted = S.muted + 1
   S.c.mutes = S.c.mutes + 1
end

-- Back to the class and the given callback; the caller has checked the observer is still ours.
local function _unmute(S, ft, rec, cb)
   setmetatable(ft, _ft.C)
   rawset(ft, '_changed_cb', cb)
   rec.muted = false
   if S.muted > 0 then S.muted = S.muted - 1 end
end

-- The baseline catch-up stock's skipped deliveries made, done by the producer's own filter, then certified: a second
-- call returns nil only when the baseline equals the current grid location. true / false / nil (threw).
local function _refresh(S, rec)
   local c = S.c
   local ok, r = pcall(rec.filter)
   if ok then
      ok, r = pcall(rec.filter)
      if ok then
         if r == nil then
            c.cert_ok = c.cert_ok + 1
            return true
         end
         c.cert_false = c.cert_false + 1
         _once('cert_false', 'V696FIX baseline certificate false (trace %s): second filter call returned %s', tostring(rec.id), tostring(r))
         return false
      end
   end
   c.cert_nil = c.cert_nil + 1
   _once('cert_nil', 'V696FIX baseline certificate nil (trace %s): %s', tostring(rec.id), tostring(r))
   return nil
end

-- Releases one muted trace. Dirty baselines are refreshed for every trace still traced by the service, foreign-owned
-- ones included (the baseline is the producer filter's own state; a foreign callback or metatable is never touched).
-- Returns status, dirty, certificate (true for clean and dead traces).
local function _release(S, ft, rec)
   local st = _check(S, ft, rec)
   local dirty = rec.dispatches > 0
   local cert = true
   if dirty and st ~= 'dead' then cert = _refresh(S, rec) end
   if st == 'foreign' then
      if rawequal(getmetatable(ft), S.obs) then setmetatable(ft, _ft.C) end
      _drop(S, ft, rec, 'foreign')
   else
      _unmute(S, ft, rec, rec.cb)
      if st == 'dead' then _drop(S, ft, rec, 'dead') end
   end
   return st, dirty, cert
end

-- Releases every muted trace; never throws and never leaves a trace muted. Returns clean, dirty, uncertified.
local function _release_all(S)
   local clean, dirty, uncert = 0, 0, 0
   for ft, rec in pairs(S.recs) do
      if rec.muted then
         local ok, _, d, cert = pcall(_release, S, ft, rec)
         if ok then
            if d then dirty = dirty + 1 else clean = clean + 1 end
            if cert ~= true then uncert = uncert + 1 end
         else
            -- Raw restore (unreachable with the bodies above); counted as uncertified.
            if rawequal(getmetatable(ft), S.obs) then
               setmetatable(ft, _ft.C)
               if rawget(ft, '_changed_cb') == nil then rawset(ft, '_changed_cb', rec.cb) end
            end
            rec.muted = false
            uncert = uncert + 1
         end
      end
   end
   S.muted = 0
   S.all_muted = false
   return clean, dirty, uncert
end

local function _disarm(S, reason)
   if S.disarmed then return end
   S.disarmed = true
   S.armed = false
   S.failed = S.failed or tostring(reason)
   local released = 0
   local ok, clean, dirty = pcall(_release_all, S)
   if ok then released = clean + dirty end
   S.c.released_on_disarm = S.c.released_on_disarm + released
   for name, w in pairs(S.wrappers) do
      if rawequal(rawget(S.svc, name), w) then rawset(S.svc, name, nil) end
   end
   if rawequal(getmetatable(S.tbl), S.mt) then setmetatable(S.tbl, nil) end
   if S.watchdog then
      local wd = S.watchdog
      S.watchdog = nil
      pcall(function() wd:destroy() end)
   end
   if not S.cell and _ft and rawequal(rawget(_ft.C, '__init'), _ft.wrapper) then
      rawset(_ft.C, '__init', _ft.init)
      rawset(_ft.C, '_aoc_v696fix', nil)
      _ft.unwrapped = true
   end
   S.c.disarms = S.c.disarms + 1
   log:always('V696FIX DISARMED (%s) reason=%s released=%d', S.cell and 'cell' or 'live', tostring(S.failed), released)
end

local function _fault(S, why)
   S.c.faults = S.c.faults + 1
   if not pcall(_disarm, S, why) then
      S.armed = false
      S.disarmed = true
      pcall(_release_all, S)
   end
end

local function _receipt(S)
   if S.cell or _cell_scope > 0 or _c.delivered ~= 0 then return end
   _c.delivered = 1
   log:always('V696 DELIVERED #1 client: a subterranean location delivery skipped its filter while the view was inactive (%d traces detached, native registrations kept)',
      S.muted)
end

-- The observer a muted trace carries. The stock gate's read of _changed_cb is the only per-delivery cost.
local function _make_obs(S)
   local obs = {}
   obs.__index = function(t, k)
      if k ~= '_changed_cb' then return _ft.C[k] end
      local rec = S.recs[t]
      if rec ~= nil and rec.muted then
         local svc = S.svc
         if S.armed and rawequal(svc.xray_mode, nil) and rawequal(svc.clip_enabled, false) then
            rec.dispatches = rec.dispatches + 1
            S.c.muted_dispatches = S.c.muted_dispatches + 1
            if _c.delivered == 0 then _receipt(S) end
            return false
         end
         -- Dispatched while the view is not exactly inactive: release everything (dirty baselines refreshed and
         -- certified) and disarm, then hand this delivery to the stock closure with the restored callback.
         S.c.oob_dispatches = S.c.oob_dispatches + 1
         _fault(S, 'muted trace dispatched while the view was not exactly inactive')
         return rawget(t, '_changed_cb')
      end
      -- Not a muted trace of this module: back to the class; a missing raw callback is stock's nil.
      if rawequal(getmetatable(t), obs) then setmetatable(t, _ft.C) end
      return nil
   end
   obs.__newindex = function(t, k, v)
      local rec = (k == '_changed_cb') and S.recs[t] or nil
      if rec == nil or not rec.muted then
         rawset(t, k, v)
         return
      end
      -- A foreign on_changed(v) on a muted trace: the trace leaves with a certified current baseline and v.
      S.c.foreign_writes = S.c.foreign_writes + 1
      local cert = true
      if rec.dispatches > 0 then cert = _refresh(S, rec) end
      _unmute(S, t, rec, v)
      _drop(S, t, rec, 'foreign')
      if cert ~= true then _fault(S, 'foreign callback write: baseline not certified') end
   end
   return obs
end

-- Mutes every unmuted owned trace when the service is exactly inactive (outermost call only).
local function _settle(S)
   if not S.armed or S.depth ~= 0 or S.all_muted or not _exact_inactive(S.svc) then return end
   local t0 = _now()
   local n = 0
   for ft, rec in pairs(S.recs) do
      if not rec.muted then
         local st = _check(S, ft, rec)
         if st == 'ok' then
            _mute(S, ft, rec)
            n = n + 1
         else
            _drop(S, ft, rec, st)
         end
      end
   end
   S.all_muted = true
   local c, t1 = S.c, _now()
   c.mute_passes = c.mute_passes + 1
   c.mute_traces_last = n
   c.mute_us_last = (t0 and t1) and (t1 - t0) or -1
end

-- Off -> on, before the original setter runs and while the mode is still inactive.
local function _activate(S)
   local t0 = _now()
   local clean, dirty, uncert = _release_all(S)
   local c, t1 = S.c, _now()
   c.activations = c.activations + 1
   c.activation_clean = c.activation_clean + clean
   c.activation_dirty = c.activation_dirty + dirty
   c.activation_traces_last = clean + dirty
   c.activation_dirty_last = dirty
   c.activation_us_last = (t0 and t1) and (t1 - t0) or -1
   if uncert > 0 then
      c.uncertified_disarms = c.uncertified_disarms + 1
      _disarm(S, string.format('activation: %d trace baseline(s) not certified (false=%d nil=%d)', uncert, c.cert_false, c.cert_nil))
   end
end

local function _adopt(S, id, entry)
   if type(entry) ~= 'table' then return end
   local ft = rawget(entry, 'location')
   if type(ft) ~= 'table' or S.recs[ft] ~= nil then return end
   if _ft == nil then
      if _ft_refused then return end
      local ok, err = pcall(_certify_and_wrap, ft)
      if not ok then
         _ft_refused = tostring(err)
         error(err, 0)
      end
   end
   if not rawequal(getmetatable(ft), _ft.C) then
      S.c.refused_class = S.c.refused_class + 1
      return
   end
   if rawget(ft, '_trace_impl') == nil then return end
   local cb = rawget(ft, '_changed_cb')
   if not _match_closure(cb, PINS.consumer) then
      S.c.refused_callback = S.c.refused_callback + 1
      return
   end
   local filter = _filters[ft]
   if filter == nil then
      S.c.refused_uncaptured = S.c.refused_uncaptured + 1
      return
   end
   if not _match_closure(filter, PINS.producer_filter) then
      S.c.refused_filter = S.c.refused_filter + 1
      return
   end
   local rec = { id = id, cb = cb, filter = filter, muted = false, dispatches = 0 }
   S.recs[ft] = rec
   S.c.adopted = S.c.adopted + 1
   if S.depth == 0 and S.armed and _exact_inactive(S.svc) then
      _mute(S, ft, rec)
   else
      S.all_muted = false
   end
end

local function _pre(S, keeps, ...)
   if S.muted <= 0 then return end
   if not _exact_inactive(S.svc) then
      _disarm(S, 'mode changed outside the wrapped setters')
   elseif keeps(...) then
      S.c.keep_calls = S.c.keep_calls + 1
   else
      _activate(S)
   end
end

local function _post(S)
   if not S.armed then return end
   if _exact_inactive(S.svc) then
      _settle(S)
   elseif S.muted > 0 then
      _disarm(S, 'service left the inactive mode with detached traces')
   end
end

local function _make_setter(S, name)
   local keeps = KEEPS_INACTIVE[name]
   return function(self, ...)
      local orig = S.C[name]
      if not S.armed or not rawequal(self, S.svc) then
         return orig(self, ...)
      end
      if not _setter_owner(orig, name) then
         _fault(S, name .. ' class slot is foreign: ' .. _where(orig))
         return orig(self, ...)
      end
      if S.muted > 0 then
         local okp, errp = pcall(_pre, S, keeps, ...)
         if not okp then _fault(S, 'before ' .. name .. ': ' .. tostring(errp)) end
      end
      S.depth = S.depth + 1
      local r = _pack(pcall(orig, self, ...))
      S.depth = S.depth - 1
      if S.depth == 0 and S.armed then
         local oks, errs = pcall(_post, S)
         if not oks then _fault(S, 'after ' .. name .. ': ' .. tostring(errs)) end
      end
      if not r[1] then error(r[2], 0) end
      return unpack(r, 2, r.n)
   end
end

-- Backstop only: replaced service, table or override, or a mode written outside the setters with no delivery yet
-- (a delivery is handled by the observer itself, at once).
local function _watch(S)
   if not S.armed then return end
   local ok, err = pcall(function()
      local sh = rawget(_G, 'stonehearth')
      local live = type(sh) == 'table' and rawget(sh, 'subterranean_view') or nil
      if not S.cell and not rawequal(live, S.svc) then
         return _disarm(S, 'service instance replaced')
      end
      if not rawequal(rawget(S.svc, '_entity_traces'), S.tbl) or not rawequal(getmetatable(S.tbl), S.mt) then
         return _disarm(S, 'trace table replaced')
      end
      for name, w in pairs(S.wrappers) do
         if not rawequal(rawget(S.svc, name), w) then return _disarm(S, name .. ' instance override replaced') end
      end
      if S.muted > 0 and S.depth == 0 and not _exact_inactive(S.svc) then
         return _disarm(S, 'mode changed outside the wrapped setters')
      end
   end)
   if not ok then _fault(S, 'watchdog: ' .. tostring(err)) end
end

-- Arms one service instance. Every guard runs before anything is published; publication cannot throw after the
-- watchdog exists. opts.cell = a harness service (own counters, no watchdog, never the receipt).
function V.arm_service(svc, opts)
   opts = opts or {}
   assert(type(svc) == 'table', 'subterranean view service missing')
   assert(_states[svc] == nil, 'service already armed')
   -- The instance's own class is certified by the pins below; instance lookups must resolve straight to it.
   local C = getmetatable(svc)
   assert(type(C) == 'table' and rawequal(rawget(C, '__index'), C), 'service instance has no plain class metatable')
   local cet = rawget(C, '_create_entity_traces')
   assert(_match(cet, PINS.create_entity_traces), '_create_entity_traces is not the pinned ACE body: ' .. _where(cet))
   local owners = {}
   for _, name in ipairs(SETTERS) do
      assert(rawget(svc, name) == nil, name .. ' is already overridden on the instance')
      local fn = rawget(C, name)
      local o = _setter_owner(fn, name)
      assert(o, name .. ' foreign: ' .. _where(fn))
      owners[#owners + 1] = name .. '=' .. o
   end
   local tbl = rawget(svc, '_entity_traces')
   assert(type(tbl) == 'table' and getmetatable(tbl) == nil, '_entity_traces missing or already has a metatable')

   local S = { svc = svc, C = C, tbl = tbl, wrappers = {}, recs = setmetatable({}, { __mode = 'k' }), muted = 0,
               depth = 0, armed = true, all_muted = false, cell = opts.cell == true,
               c = (opts.cell == true) and _counters() or _c, composition = table.concat(owners, ',') }
   S.obs = _make_obs(S)
   S.mt = { __newindex = function(t, k, v)
      rawset(t, k, v)
      if v ~= nil and S.armed then
         local ok, err = pcall(_adopt, S, k, v)
         if not ok then _fault(S, 'adopt: ' .. tostring(err)) end
      end
   end }
   if not S.cell then
      S.watchdog = radiant.set_realtime_interval('aoc v696fix watchdog', 1000, function() _watch(S) end)
   end
   for _, name in ipairs(SETTERS) do
      S.wrappers[name] = _make_setter(S, name)
      rawset(svc, name, S.wrappers[name])
   end
   setmetatable(tbl, S.mt)
   _states[svc] = S
   for id, entry in pairs(tbl) do
      local ok, err = pcall(_adopt, S, id, entry)
      if not ok then
         _fault(S, 'adopt: ' .. tostring(err))
         break
      end
   end
   if S.armed then
      local ok, err = pcall(_settle, S)
      if not ok then _fault(S, 'settle: ' .. tostring(err)) end
   end
   return S
end

-- Teardown: every trace released with the activation's refresh and certificate, every seam removed.
function V.disarm_service(svc, reason)
   local S = _states[svc]
   if S then _disarm(S, reason or 'requested') end
   return S
end

function V.tick(svc)
   local S = _states[svc]
   if S then _watch(S) end
end

function V.cell_scope(on)
   _cell_scope = math.max(0, _cell_scope + (on and 1 or -1))
end

-- Read-only snapshot for cells and tests.
function V.state(svc)
   local S = _states[svc]
   if not S then return nil end
   local out = { armed = S.armed, failed = S.failed, cell = S.cell, depth = S.depth, composition = S.composition,
                 owned = 0, muted = 0, dirty = 0, observer = 0 }
   for ft, rec in pairs(S.recs) do
      out.owned = out.owned + 1
      if rec.muted then
         out.muted = out.muted + 1
         if rec.dispatches > 0 then out.dirty = out.dirty + 1 end
      end
      if rawequal(getmetatable(ft), S.obs) then out.observer = out.observer + 1 end
   end
   for k, v in pairs(S.c) do out['c_' .. k] = v end
   out.ft_owner = _ft and _ft.owner or 'none'
   out.ft_refused = _ft_refused
   return out
end

-- Per-trace view for tests and cells: muted, delivery count while muted, observer present.
function V.trace_state(svc, ft)
   local S = _states[svc]
   local rec = S and S.recs[ft]
   if not rec then return nil end
   return { muted = rec.muted, dispatches = rec.dispatches, observer = rawequal(getmetatable(ft), S.obs) }
end

function V.live() return _live and _live.svc or nil end
function V.is_live() return _live ~= nil and _live.armed == true end

function V.install(ctx)
   if _installed or ctx ~= 'client' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v696_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v696_fix', true) == false then
      log:always('PATCH v696_fix SKIPPED (kill switch mods.aoc.v696_fix=false)')
      return
   end
   local ok, err = pcall(function()
      local sh = rawget(_G, 'stonehearth')
      local svc = type(sh) == 'table' and rawget(sh, 'subterranean_view') or nil
      local S = V.arm_service(svc)
      assert(S.armed, 'disarmed while arming: ' .. tostring(S.failed))
      _live = S
   end)
   log:always('PATCH v696_fix %s', ok and ('INSTALLED (inactive subterranean view: owned location traces observed and detached, certified baseline refresh at activation, native registrations kept; '
      .. tostring(_live and _live.composition) .. '; client-local)') or ('SKIPPED err=' .. tostring(err)))
   if ok then
      pcall(function() require('lib.perf_counters').register('v696fix', _c) end)
   end
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file fad425ef
