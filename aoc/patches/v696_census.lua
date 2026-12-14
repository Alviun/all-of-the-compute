--[[
   V-696 read-only census (gate v696_census, default OFF; client; no product change, no receipt).

   ACE's subterranean view gives every root child a grid-location trace (ace_subterranean_view_service.lua:61-98,
   :72-78) built by radiant.entities.trace_grid_location (client_entities.lua:140-156). That FilteredTrace
   (filtered_trace.lua:4-16) runs the grid getter, the compare and its result table on every native transform
   delivery while a callback is set; the consumer's mode check (ace :74) only runs afterwards. This census counts
   that work and never touches the service's traces, callbacks, visibility handles or state:
     - raw deliveries of the 'subterranean view' location filters, split by the service mode at delivery
       (inactive = neither xray_mode nor clip_enabled), and the filter's wall time (getter + compare, microseconds;
       the timer's own cost is included -- calibrate() measures that floor on an empty filter);
     - filter outcomes: nil (unchanged), false, value (a grid change that reaches the consumer);
     - trace population: tagged constructions and the live (not destroyed) count at read time;
     - mode residence: one-second samples of the service mode.
   Instrumentation: a pass-through wrapper on radiant.entities.trace_grid_location marks the 'subterranean view'
   construction; a pass-through wrapper on the live FilteredTrace class's __init substitutes a counting filter only
   inside that mark. The class is taken from one disposable probe trace on the first marked call (created and
   destroyed by the census). Unmarked constructions, arguments, returns and errors pass through unchanged.
   Composition: an AOC owner of FilteredTrace.__init is accepted as the current owner, but the counting filter is
   not the producer's closure, so an owner that certifies filters by their dump (the staged V-535) keeps the tagged
   traces on the stock body. Install after any module that pins trace_grid_location to its stock body.
]]

local V696 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v696'))
local _installed = false

local REASON = 'subterranean view'
local PROBE_REASON = 'aoc v696 class probe'
V696.REASON = REASON

local _c = { raw_inactive = 0, raw_active = 0, ret_nil = 0, ret_false = 0, ret_value_inactive = 0, ret_value_active = 0,
             wall_us_inactive = 0, wall_us_active = 0, timed = 0, marked_calls = 0, traces_tagged = 0, class_probe = 0,
             class_refused = 0, res_inactive_s = 0, res_active_s = 0, res_unknown_s = 0, err = 0 }
V696.counters = _c

-- Tagged FilteredTrace instances (weak): instance -> true.
local _tagged = setmetatable({}, { __mode = 'k' })
V696._tagged = _tagged

local _st = { armed = false, class = nil, class_failed = nil, marking = false, orig_tgl = nil, orig_init = nil }
V696._st = _st

local PINS = {
   trace_grid_location = { 'modules/client_entities.lua', 140, 156, 'e5bd38ce:771' },
   init = { 'modules/filtered_trace.lua', 4, 16, 'd61270a5:561' },
   consumer = { 'monkey_patches/ace_subterranean_view_service.lua', 61, 98, '07e7665b:1854' },
}
V696.PINS = PINS

function V696.body_hash(fn)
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
   return tostring(d.source or d.short_src or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower(), d
end

-- 'stock' for the pinned body, 'aoc' for an AOC wrapper, nil (with a reason) for anything else.
local function _owner(fn, p)
   if type(fn) ~= 'function' then return nil, 'missing' end
   local src, d = _src(fn)
   if src:find('aoc/patches/', 1, true) then return 'aoc' end
   local n = #p[1]
   if src:sub(-n) == p[1] and d.linedefined == p[2] and d.lastlinedefined == p[3] and V696.body_hash(fn) == p[4] then
      return 'stock'
   end
   return nil, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(V696.body_hash(fn))
end
V696._owner = _owner

local function _now_us()
   local h = rawget(_G, '_host')
   if h and type(h.get_realtime_us) == 'function' then
      local ok, v = pcall(h.get_realtime_us, h)
      if ok and type(v) == 'number' then return v end
   end
   return nil
end
V696._now_us = _now_us

-- The live service's mode: true = active (xray or clip), false = inactive, nil = no service.
local function _mode()
   local sh = rawget(_G, 'stonehearth')
   local svc = type(sh) == 'table' and rawget(sh, 'subterranean_view') or nil
   if type(svc) ~= 'table' then return nil end
   return (svc.xray_mode or svc.clip_enabled) and true or false
end
V696._mode = _mode

-- Books one finished filter call and returns its results unchanged (count and values).
local function _post(sink, t0, active, ...)
   local t1 = t0 and _now_us()
   if t1 then
      sink.timed = sink.timed + 1
      if active then sink.wall_us_active = sink.wall_us_active + (t1 - t0)
      else sink.wall_us_inactive = sink.wall_us_inactive + (t1 - t0) end
   end
   local first = (...)
   if first == nil then
      sink.ret_nil = sink.ret_nil + 1
   elseif first == false then
      sink.ret_false = sink.ret_false + 1
   elseif active then
      sink.ret_value_active = sink.ret_value_active + 1
   else
      sink.ret_value_inactive = sink.ret_value_inactive + 1
   end
   return ...
end

local function _counted(filter_fn, sink)
   return function(...)
      local active = _mode() == true
      if active then sink.raw_active = sink.raw_active + 1 else sink.raw_inactive = sink.raw_inactive + 1 end
      return _post(sink, _now_us(), active, filter_fn(...))
   end
end
V696._counted = _counted

-- Timer floor: n calls of an empty filter through the same counting path, into a private sink. Average us per call
-- (nil without a clock). Touches nothing live.
function V696.calibrate(n)
   n = tonumber(n) or 1000
   local sink = { raw_inactive = 0, raw_active = 0, ret_nil = 0, ret_false = 0, ret_value_inactive = 0,
                  ret_value_active = 0, wall_us_inactive = 0, wall_us_active = 0, timed = 0 }
   local f = _counted(function() return nil end, sink)
   for _ = 1, n do f() end
   if sink.timed == 0 then return nil end
   return (sink.wall_us_inactive + sink.wall_us_active) / sink.timed
end

function V696.live_traces()
   local live, total = 0, 0
   for ft in pairs(_tagged) do
      total = total + 1
      if rawget(ft, '_trace_impl') ~= nil then live = live + 1 end
   end
   return live, total
end

function V696.is_tagged(ft) return _tagged[ft] == true end
function V696.class() return _st.class end
function V696.is_armed() return _st.armed end

-- The live FilteredTrace class from a disposable probe trace; wraps its __init once.
local function _capture_class(entity)
   local probe = _st.orig_tgl(entity, PROBE_REASON)
   local C = getmetatable(probe)
   local ok, why = pcall(function()
      assert(type(C) == 'table' and rawget(C, '__index') == C, 'probe trace has no class metatable')
      assert(rawget(C, '_aoc_v696') == nil, 'class already wrapped')
      local init = rawget(C, '__init')
      local o, w = _owner(init, PINS.init)
      assert(o, 'FilteredTrace.__init foreign: ' .. tostring(w))
      assert(type(rawget(C, 'on_changed')) == 'function' and type(rawget(C, 'destroy')) == 'function',
         'FilteredTrace methods missing')
   end)
   -- The probe is ours: destroyed on every path.
   if type(probe) == 'table' and type(probe.destroy) == 'function' then probe:destroy() end
   _c.class_probe = _c.class_probe + 1
   if not ok then
      _c.class_refused = _c.class_refused + 1
      _st.class_failed = tostring(why)
      log:always('V696CENSUS class refused: %s (later subterranean traces pass through uncounted)', tostring(why))
      return false
   end
   local init0 = rawget(C, '__init')
   _st.orig_init = init0
   rawset(C, '_aoc_v696', true)
   rawset(C, '__init', function(self, trace_impl, filter_fn, ...)
      if _st.marking and type(filter_fn) == 'function' then
         _st.marking = false
         _tagged[self] = true
         _c.traces_tagged = _c.traces_tagged + 1
         return init0(self, trace_impl, _counted(filter_fn, _c), ...)
      end
      return init0(self, trace_impl, filter_fn, ...)
   end)
   _st.class = C
   return true
end

function V696.arm(E)
   assert(type(E) == 'table', 'radiant.entities missing')
   assert(rawget(E, '_aoc_v696') == nil, 'already installed')
   local tgl = E.trace_grid_location
   local o, w = _owner(tgl, PINS.trace_grid_location)
   assert(o, 'trace_grid_location foreign: ' .. tostring(w))
   _st.orig_tgl = tgl
   rawset(E, '_aoc_v696', true)
   E.trace_grid_location = function(entity, reason, ...)
      if reason ~= REASON then
         _st.marking = false
         local ft = tgl(entity, reason, ...)
         return ft
      end
      _c.marked_calls = _c.marked_calls + 1
      if _st.class == nil and _st.class_failed == nil then
         local okc, errc = pcall(_capture_class, entity)
         if not okc then
            _st.class_failed = tostring(errc)
            _c.err = _c.err + 1
         end
      end
      -- The mark is consumed by the next FilteredTrace construction. Every call resets it first, so an original
      -- that throws cannot leave a stale mark beyond the next call (only trace_grid_location builds FilteredTraces).
      _st.marking = _st.class ~= nil
      local ft = tgl(entity, reason, ...)
      _st.marking = false
      return ft
   end
   _st.armed = true
   return o
end

local function _summary(tag)
   local live, total = V696.live_traces()
   log:always('V696CENSUS %s raw[inactive=%d active=%d] ret[nil=%d false=%d value_inactive=%d value_active=%d] wall_us[inactive=%d active=%d timed=%d] traces[marked=%d tagged=%d live=%d seen=%d] class[probe=%d refused=%d] residence_s[inactive=%d active=%d unknown=%d] err=%d',
      tag, _c.raw_inactive, _c.raw_active, _c.ret_nil, _c.ret_false, _c.ret_value_inactive, _c.ret_value_active,
      _c.wall_us_inactive, _c.wall_us_active, _c.timed, _c.marked_calls, _c.traces_tagged, live, total,
      _c.class_probe, _c.class_refused, _c.res_inactive_s, _c.res_active_s, _c.res_unknown_s, _c.err)
end
V696._summary = _summary

function V696.sample_residence()
   local m = _mode()
   if m == nil then _c.res_unknown_s = _c.res_unknown_s + 1
   elseif m then _c.res_active_s = _c.res_active_s + 1
   else _c.res_inactive_s = _c.res_inactive_s + 1 end
end

function V696.install(ctx)
   if _installed or ctx ~= 'client' then return end
   _installed = true
   if radiant.util.get_config('v696_census', false) ~= true then
      log:always('PATCH v696_census SKIPPED (default off; census only)')
      return
   end
   local owner = ''
   local ok, err = pcall(function()
      -- The consumer must be the source-ledger body (ACE :61-98); the census does not wrap it.
      local SV = radiant.mods.require('stonehearth.services.client.subterranean_view.subterranean_view_service')
      assert(type(SV) == 'table', 'SubterraneanViewService missing')
      local oc, wc = _owner(SV._create_entity_traces, PINS.consumer)
      assert(oc == 'stock', '_create_entity_traces is not the pinned ACE body: ' .. tostring(oc or wc))
      owner = V696.arm(radiant.entities)
   end)
   log:always('PATCH v696_census %s', ok and ('INSTALLED (read-only: subterranean location-filter deliveries by mode, filter outcomes and wall, trace population, mode residence; trace_grid_location=' .. tostring(owner) .. ')')
      or ('SKIPPED err=' .. tostring(err)))
   if not ok then return end
   pcall(function() require('lib.perf_counters').register('v696', _c) end)
   _st.res_interval = radiant.set_realtime_interval('aoc v696 census residence', 1000, function()
      if not pcall(V696.sample_residence) then _c.err = _c.err + 1 end
   end)
   local done, interval = false, nil
   interval = radiant.set_realtime_interval('aoc v696 census summary', 60000, function()
      if done then return end
      local sp = rawget(_G, 'aoc')
      local finished = sp and sp.benchmark_done == true
      _summary(finished and 'FINAL' or 'SUMMARY')
      if finished then
         done = true
         if interval then interval:destroy(); interval = nil end
      end
   end)
end

return V696
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 546538d0
