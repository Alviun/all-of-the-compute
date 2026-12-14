--[[
   V-212 read-only census (gate v212_census, default OFF; harness only, no product change, no receipt).

   Every WildernessSignal owns its own unfiltered root trace (ACE wilderness_signal_component.lua:101-109 through
   radiant/modules/terrain.lua:289-311). One world add/remove is therefore dispatched natively to every live signal,
   and each signal's closure calls self:_on_entity_added/_on_entity_removed (:186-198). A shared root trace could
   save at most (N-1)/N of that per-signal dispatch. The earlier census of this ID wrapped only the public
   add_entity/remove_entity (the wilderness component's mobility interval), which the root trace never passes through.

   Recorded through pass-through wrappers on the live class slots. Originals run unprotected and see their own
   arguments and returns; bookkeeping runs in pcall before the entry stamp and after the exit stamp:
     - _on_entity_added/_on_entity_removed by path: 'pub' when inside a public add_entity/remove_entity on the same
       signal and entity id in the same game tick, otherwise 'trace' (the root-trace closures);
     - trace dispatches (counted at entry) and completed body walls; nested wrapped callbacks and the census's own
       bookkeeping are kept out of every enclosing wall;
     - world events: distinct (kind, entity id) per game tick, distinct signals per event (fan-out; its max is N),
       distinct signals seen;
     - native dispatch gap: entry stamp minus the previous trace callback's exit stamp when both serve the same
       event in the same tick on different signals. That span holds the native trace iteration, terrain.lua's
       closure with its is_valid call and ACE's closure; a foreign root trace in between makes it larger, never
       smaller.
   A throw inside an original skips that wrapper's exit: its body is not booked and no gap is measured across it.
   The pre-registered rule (Verified V-212: BOM if (N-1)/N of the dispatch wall is under 0.25 ms/s) is judged by
   tools/cells/v212census.ps1 from two SUMMARY rows, never here.
   Composition: V-064 z52 (default on) wraps add_entity; both its body and ACE's are pinned. mass_census seams
   v212a/v212b wrap the same two callbacks; this census refuses such a slot instead of stacking on it.
]]

local V212 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v212census'))
local _installed = false

local WSC_FILE = 'components/signals/wilderness_signal_component.lua'
local Z52_FILE = 'patches/v064_root.lua'
-- name -> accepted { owner, file suffix, linedefined, lastlinedefined, body hash } as the game loads them
-- (ACE 0.9.6.22; AOC V-064 z52 for add_entity)
local PINS = {
   _on_entity_added = { { 'ace', WSC_FILE, 186, 191, '8c463404:231' } },
   _on_entity_removed = { { 'ace', WSC_FILE, 193, 198, 'ce4a42f9:234' } },
   add_entity = { { 'ace', WSC_FILE, 71, 73, '1db752e2:170' }, { 'v064_z52', Z52_FILE, 259, 301, '422f5c79:2054' } },
   remove_entity = { { 'ace', WSC_FILE, 75, 77, 'fd16fb84:172' } },
}
V212.PINS = PINS

local _c = {
   trace_add_n = 0, trace_remove_n = 0, trace_done_n = 0, trace_us = 0, trace_add_us = 0, trace_remove_us = 0,
   events_n = 0, fanout_sum = 0, fanout_max = 0, signals_seen = 0,
   gap_n = 0, gap_us = 0, gap_min_us = -1, gap_max_us = 0,
   pub_add_n = 0, pub_remove_n = 0, pub_cb_n = 0, pub_done_n = 0, pub_us = 0,
   clock_floor_us = -1, err = 0,
}
V212.counters = _c
V212.owners = {}

local _seen = setmetatable({}, { __mode = 'k' })
local _ev, _ev_tick = {}, nil                  -- per-tick event map: key -> { n = distinct signals, [signal] = true }
local _last_exit, _last_key, _last_tick, _last_self = nil, nil, nil, nil
local _pub_self, _pub_id, _pub_tick = nil, nil, nil
local _excl = 0                                -- cumulative spans kept out of enclosing walls
local _t_install_us, _t_install_game = -1, -1

function V212.body_hash(fn)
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

local function _owner(fn, pins)
   if type(fn) ~= 'function' then return nil, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or d.short_src or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   local h = V212.body_hash(fn)
   for _, p in ipairs(pins) do
      if src:sub(-#p[2]) == p[2] and d.linedefined == p[3] and d.lastlinedefined == p[4] and h == p[5] then
         return p[1]
      end
   end
   return nil, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(h)
end
V212._owner = _owner

local _clock = function() return 0 end
local function _bind_clock()
   local h = rawget(_G, '_host')
   if h and type(h.get_realtime_us) == 'function' then
      _clock = function() return h:get_realtime_us() end
      return true
   end
   return false
end

local function _game_now()
   local ok, v = pcall(radiant.gamestate.now)
   return (ok and tonumber(v)) or -1
end

-- The smallest back-to-back clock delta: the floor every recorded wall and gap carries.
local function _calibrate()
   local best = nil
   for _ = 1, 32 do
      local a = _clock()
      local b = _clock()
      local d = b - a
      if d >= 0 and (best == nil or d < best) then best = d end
   end
   return best or -1
end

local function _event(kind, entity_id, self, now)
   if now ~= _ev_tick then _ev, _ev_tick = {}, now end
   local key = kind .. tostring(entity_id)
   local e = _ev[key]
   if not e then
      e = { n = 0 }
      _ev[key] = e
      _c.events_n = _c.events_n + 1
   end
   if not e[self] then
      e[self] = true
      e.n = e.n + 1
      _c.fanout_sum = _c.fanout_sum + 1
      if e.n > _c.fanout_max then _c.fanout_max = e.n end
   end
   return key
end

local function _book_entry(kind, self, entity_id, a0)
   local now = _game_now()
   local pub = _pub_self ~= nil and rawequal(_pub_self, self) and _pub_id == entity_id and _pub_tick == now
   if pub then
      _c.pub_cb_n = _c.pub_cb_n + 1
      return 'pub', nil, now
   end
   if kind == 'a' then _c.trace_add_n = _c.trace_add_n + 1 else _c.trace_remove_n = _c.trace_remove_n + 1 end
   if not _seen[self] then
      _seen[self] = true
      _c.signals_seen = _c.signals_seen + 1
   end
   local key = _event(kind, entity_id, self, now)
   if _last_exit ~= nil and _last_tick == now and _last_key == key and not rawequal(_last_self, self) then
      local g = a0 - _last_exit
      if g < 0 then g = 0 end
      _c.gap_n = _c.gap_n + 1
      _c.gap_us = _c.gap_us + g
      if _c.gap_min_us < 0 or g < _c.gap_min_us then _c.gap_min_us = g end
      if g > _c.gap_max_us then _c.gap_max_us = g end
   end
   return 'trace', key, now
end

local function _book_exit(kind, path, us)
   if us < 0 then us = 0 end
   if path == 'pub' then
      _c.pub_done_n = _c.pub_done_n + 1
      _c.pub_us = _c.pub_us + us
      return
   end
   _c.trace_done_n = _c.trace_done_n + 1
   _c.trace_us = _c.trace_us + us
   if kind == 'a' then _c.trace_add_us = _c.trace_add_us + us else _c.trace_remove_us = _c.trace_remove_us + us end
end

local function _wrap_callback(kind, orig)
   local function after(path, key, now, self, e0, a0, t0, ...)
      local t1 = _clock()
      if path ~= nil then
         if not pcall(_book_exit, kind, path, (t1 - t0) - (_excl - e0)) then _c.err = _c.err + 1 end
      end
      local b1 = _clock()
      _excl = e0 + (b1 - a0)
      if path == 'trace' then
         _last_exit, _last_key, _last_tick, _last_self = b1, key, now, self
      end
      return ...
   end
   return function(self, entity_id, ...)
      local a0 = _clock()
      local e0 = _excl
      local ok, path, key, now = pcall(_book_entry, kind, self, entity_id, a0)
      if not ok then
         _c.err = _c.err + 1
         path = nil
      end
      _last_exit = nil
      local t0 = _clock()
      return after(path, key, now, self, e0, a0, t0, orig(self, entity_id, ...))
   end
end

local function _id_of(entity) return entity:get_id() end

local function _wrap_public(kind, orig)
   local function leave(ps, pi, pt, ...)
      _pub_self, _pub_id, _pub_tick = ps, pi, pt
      return ...
   end
   return function(self, entity, ...)
      local ps, pi, pt = _pub_self, _pub_id, _pub_tick
      local ok, id = pcall(_id_of, entity)
      if kind == 'a' then _c.pub_add_n = _c.pub_add_n + 1 else _c.pub_remove_n = _c.pub_remove_n + 1 end
      if ok then
         _pub_self, _pub_id, _pub_tick = self, id, _game_now()
      else
         _pub_self, _pub_id, _pub_tick = nil, nil, nil
      end
      return leave(ps, pi, pt, orig(self, entity, ...))
   end
end

-- Read-only views for the rows and the offline test.
function V212.snapshot()
   local c = {}
   for k, v in pairs(_c) do c[k] = v end
   c.elapsed_us = (_t_install_us >= 0) and (_clock() - _t_install_us) or -1
   c.elapsed_game = (_t_install_game >= 0) and (_game_now() - _t_install_game) or -1
   return c
end

function V212.row(tag)
   local c = V212.snapshot()
   local s = string.format('V212CENSUS %s t=%d t_us=%.0f game_ms=%.0f trace_add=%d trace_remove=%d trace_done=%d trace_us=%.0f '
      .. 'trace_add_us=%.0f trace_remove_us=%.0f events=%d fanout_sum=%d fanout_max=%d signals_seen=%d gap_n=%d gap_us=%.0f '
      .. 'gap_min_us=%.0f gap_max_us=%.0f pub_add=%d pub_remove=%d pub_cb=%d pub_done=%d pub_us=%.0f clock_floor_us=%.0f err=%d',
      tostring(tag), math.floor(c.elapsed_us / 1000000), c.elapsed_us, c.elapsed_game, c.trace_add_n, c.trace_remove_n,
      c.trace_done_n, c.trace_us, c.trace_add_us, c.trace_remove_us, c.events_n, c.fanout_sum, c.fanout_max, c.signals_seen,
      c.gap_n, c.gap_us, c.gap_min_us, c.gap_max_us, c.pub_add_n, c.pub_remove_n, c.pub_cb_n, c.pub_done_n, c.pub_us,
      c.clock_floor_us, c.err)
   log:always('%s', s)
   return s
end

function V212.arm(WSC)
   assert(type(WSC) == 'table', 'WildernessSignalComponent missing')
   assert(rawget(WSC, '_aoc_v212') == nil, 'already installed')
   local f = {}
   for name, pins in pairs(PINS) do
      local fn = WSC[name]
      local o, why = _owner(fn, pins)
      assert(o, name .. ' drifted: ' .. tostring(why))
      f[name] = fn
      V212.owners[name] = o
   end
   assert(_bind_clock(), '_host:get_realtime_us missing')
   WSC._aoc_v212 = true
   _c.clock_floor_us = _calibrate()
   _t_install_us, _t_install_game = _clock(), _game_now()
   WSC._on_entity_added = _wrap_callback('a', f._on_entity_added)
   WSC._on_entity_removed = _wrap_callback('r', f._on_entity_removed)
   WSC.add_entity = _wrap_public('a', f.add_entity)
   WSC.remove_entity = _wrap_public('r', f.remove_entity)
   return V212.owners.add_entity
end

function V212.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v212_census', false) ~= true then
      log:always('PATCH v212_census SKIPPED (default off)')   -- reason kept as in benchmarks/expected_installs.json
      return
   end
   if not rawget(_G, 'stonehearth_ace') then
      log:always('PATCH v212_census SKIPPED (ACE not present)')
      return
   end
   local ok, err = pcall(function()
      V212.arm(radiant.mods.require('stonehearth_ace.components.signals.wilderness_signal_component'))
   end)
   log:always('PATCH v212_census %s', ok and ('INSTALLED (read-only: root-trace callbacks per signal, fan-out, walls, dispatch gaps; public path apart; add_entity owner '
      .. tostring(V212.owners.add_entity) .. '; clock floor ' .. tostring(_c.clock_floor_us) .. 'us)')
      or ('SKIPPED err=' .. tostring(err)))
   if not ok then return end
   pcall(function() require('lib.perf_counters').register('v212', _c) end)
   V212.row('SUMMARY')
   local iv
   iv = radiant.set_realtime_interval('aoc v212 census summary', 30000, function()
      V212.row('SUMMARY')
   end)
   radiant.events.listen_once(radiant, 'aoc:benchmark:complete', function()
      V212.row('FINAL')
      if iv then iv:destroy(); iv = nil end
   end)
end

return V212
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file a09fecb3
