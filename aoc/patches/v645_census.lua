--[[
   V-645 read-only census (gate v645_census, default OFF; no product change, no receipt).

   ACE's lamp (stonehearth_ace/monkey_patches/ace_lamp_component.lua, mixed into the stock LampComponent) picks the
   state in _check_light (:190-221) and then ALWAYS calls light_on (:234-252) or light_off (:254-273). Both bodies end
   with an async 'stonehearth_ace:lamp:light_changed' (:249, :270) and a datastore mark_changed (:251, :272), also when
   is_lit already had that value; light_on also restores a missing effect handle (:241-243), buff (:245-247) and the
   lamp_on model (:237-239). The event's only Lua consumer in the shipped trees is a child lamp's parent listener
   (:99-106 -> _on_parent_light_changed :223-232), which calls the child's light_on/light_off and so emits the child's
   own event and mark. Callers: post_activate (:63-68, init/load), set_light_policy (:138-142, player commands), the
   calendar alarms (:182-187; sunrise passes is_sunrise), the parent listener and its creation, the firepit (direct).

   Recorded through pass-through wrappers (originals run unprotected; bookkeeping inside pcall):
     - every light_on/light_off with its origin (init, policy, alarm_sunrise, alarm_sunset, parent_create,
       parent_event, direct, cell) and its class from reads of the same lamp before and after the call: change (is_lit
       flipped), repair (is_lit kept, effect handle / buff presence / model variant changed) or noop (nothing changed
       but the event and the mark); wall time per call; the known child lamps listening to this lamp;
     - parent-event deliveries (_on_parent_light_changed from the listener) and their wall time incl. the child call;
     - the lamp population: components seen (weak), and at snapshot time live/lit/policies/parent links/listeners.
   Origins are kept per lamp and stamped with the game tick, so a throw inside a wrapped body cannot carry an origin
   into a later tick. Reads: _sv fields, _running_effect identity, radiant.entities.has_buff (buff sources only) and
   render_info:get_model_variant() (lamp_on models only). Nothing writes into the lamp, its _sv or the event bus.
]]

local V645 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v645'))
local _installed = false

local ACE_FILE = 'monkey_patches/ace_lamp_component.lua'
local PINS = {
   light_on = { ACE_FILE, 234, 252, '6cd9ab1b:953' },
   light_off = { ACE_FILE, 254, 273, '3d8e8202:835' },
   _check_light = { ACE_FILE, 190, 221, 'f7a95146:1414' },
   _on_parent_light_changed = { ACE_FILE, 223, 232, '5e16db1f:349' },
   set_light_policy = { ACE_FILE, 138, 142, '24cc3f23:256' },
   post_activate = { ACE_FILE, 63, 68, '7c1edbae:279' },
   _create_parent_light_listener = { ACE_FILE, 99, 106, '7f44d789:553' },
}
V645.PINS = PINS
local RING = 2000
local ORIGINS = { 'init', 'policy', 'alarm_sunrise', 'alarm_sunset', 'parent_create', 'parent_event', 'direct', 'cell' }
local CLASSES = { 'change', 'repair', 'noop' }
V645.ORIGINS, V645.CLASSES = ORIGINS, CLASSES

local _c = { calls_on = 0, calls_off = 0, change = 0, repair = 0, noop = 0, us_sum = 0, us_noop_sum = 0, us_max = 0,
             events = 0, marks = 0, children_reached = 0, noop_children_reached = 0, deliveries = 0, delivery_us = 0,
             lamps_seen = 0, origin_stale = 0, read_err = 0, ring_dropped = 0, err = 0 }
V645.counters = _c
local _by = {}         -- origin -> { ['on:change'] = n, ..., us = sum }
for _, o in ipairs(ORIGINS) do
   _by[o] = { us = 0 }
   for _, op in ipairs({ 'on', 'off' }) do
      for _, cl in ipairs(CLASSES) do _by[o][op .. ':' .. cl] = 0 end
   end
end
V645.by_origin = _by

local _lamps = setmetatable({}, { __mode = 'k' })       -- component -> true
local _origin = setmetatable({}, { __mode = 'k' })      -- component -> { name, tick }
local _children = {}                                    -- parent entity id -> weak set of child components
local _rows = {}
V645._lamps, V645._rows, V645._children = _lamps, _rows, _children
V645._in_cell = false
V645._class = nil

function V645.body_hash(fn)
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

local function _owner(fn, p)
   if type(fn) ~= 'function' then return nil, 'missing' end
   local src, d = _src(fn)
   local n = #p[1]
   if src:sub(-n) == p[1] and d.linedefined == p[2] and d.lastlinedefined == p[3] and V645.body_hash(fn) == p[4] then
      return 'ace'
   end
   return nil, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(V645.body_hash(fn))
end
V645._owner = _owner

local _clock = function() return 0 end
local function _bind_clock()
   local h = rawget(_G, '_host')
   if h and type(h.get_realtime_us) == 'function' then
      _clock = function() return h:get_realtime_us() end
      return true
   end
   return false
end

local function _game_now() return radiant.gamestate.now() end
local function _now()
   local ok, v = pcall(_game_now)
   return (ok and tonumber(v)) or -1
end

local function _seen(self)
   if not _lamps[self] then
      _lamps[self] = true
      _c.lamps_seen = _c.lamps_seen + 1
   end
end

local function _get_origin(self)
   local o = _origin[self]
   if o == nil then return nil end
   if o.tick == _now() then return o.name end
   _origin[self] = nil
   _c.origin_stale = _c.origin_stale + 1
   return nil
end

local function _get_id(e) return e:get_id() end
local function _entity_id(e)
   local ok, id = pcall(_get_id, e)
   return (ok and id) or -1
end

local function _child_count(self)
   local set = _children[_entity_id(self._entity)]
   if not set then return 0 end
   local n = 0
   for child in pairs(set) do
      if child._parent_light_listener ~= nil then n = n + 1 end
   end
   return n
end

-- Observable state of one lamp: is_lit, effect handle identity, buff presence (buff sources), model variant.
local function _read(self)
   local sv = self._sv or {}
   local st = { lit = sv.is_lit == true, fx = self._running_effect, buff = false, variant = false }
   if sv.buff_source and sv.buff then
      st.buff = radiant.entities.has_buff(self._entity, sv.buff) and true or false
   end
   if self._has_lamp_on_model and self._render_info then
      st.variant = tostring(self._render_info:get_model_variant())
   end
   return st
end
V645._read = _read

local function _push(rec)
   if #_rows >= RING then
      table.remove(_rows, 1)
      _c.ring_dropped = _c.ring_dropped + 1
   end
   _rows[#_rows + 1] = rec
end

local function _book(self, op, pre, us)
   _seen(self)
   local post = _read(self)
   local class
   if pre.lit ~= post.lit then
      class = 'change'
   elseif not rawequal(pre.fx, post.fx) or pre.buff ~= post.buff or pre.variant ~= post.variant then
      class = 'repair'
   else
      class = 'noop'
   end
   local origin = (V645._in_cell and 'cell') or _get_origin(self) or 'direct'
   us = tonumber(us) or 0
   if us < 0 then us = 0 end
   if op == 'on' then _c.calls_on = _c.calls_on + 1 else _c.calls_off = _c.calls_off + 1 end
   _c[class] = _c[class] + 1
   _c.events = _c.events + 1
   _c.marks = _c.marks + 1
   _c.us_sum = _c.us_sum + us
   if us > _c.us_max then _c.us_max = us end
   local kids = _child_count(self)
   _c.children_reached = _c.children_reached + kids
   if class == 'noop' then
      _c.us_noop_sum = _c.us_noop_sum + us
      _c.noop_children_reached = _c.noop_children_reached + kids
   end
   local b = _by[origin]
   b[op .. ':' .. class] = b[op .. ':' .. class] + 1
   b.us = b.us + us
   _push({ tick = _now(), entity = _entity_id(self._entity), origin = origin, op = op, class = class, us = us, kids = kids })
end

local function _after(self, op, pre, t0, ...)
   local us = _clock() - t0
   if pre then
      if not pcall(_book, self, op, pre, us) then _c.err = _c.err + 1 end
   end
   return ...
end

local function _pre(self)
   local ok, st = pcall(_read, self)
   if ok then return st end
   _c.read_err = _c.read_err + 1
   return nil
end

local function _restore(self, prev, ...)
   _origin[self] = prev
   return ...
end

local function _enter(self, name)
   local prev = _origin[self]
   _origin[self] = { name = name, tick = _now() }
   return prev
end

-- Read-only views for the cell.
function V645.snapshot()
   local c = {}
   for k, v in pairs(_c) do c[k] = v end
   local by = {}
   for o, t in pairs(_by) do
      by[o] = {}
      for k, v in pairs(t) do by[o][k] = v end
   end
   return c, by
end

function V645.population()
   local p = { seen = 0, live = 0, lit = 0, with_parent = 0, listening = 0, with_alarms = 0, policies = {} }
   for lamp in pairs(_lamps) do
      p.seen = p.seen + 1
      local live = false
      pcall(function() live = lamp._entity ~= nil and lamp._entity:is_valid() end)
      if live then
         p.live = p.live + 1
         local sv = lamp._sv or {}
         if sv.is_lit == true then p.lit = p.lit + 1 end
         if sv.parent ~= nil then p.with_parent = p.with_parent + 1 end
         if lamp._parent_light_listener ~= nil then p.listening = p.listening + 1 end
         if lamp._sunrise_listener ~= nil or lamp._sunset_listener ~= nil then p.with_alarms = p.with_alarms + 1 end
         local pol = tostring(sv.light_policy)
         p.policies[pol] = (p.policies[pol] or 0) + 1
      end
   end
   return p
end

function V645.arm(LC)
   assert(type(LC) == 'table', 'LampComponent missing')
   assert(rawget(LC, '_aoc_v645c') == nil, 'already installed')
   local f = {}
   for name, p in pairs(PINS) do
      local fn = rawget(LC, name)
      local o, why = _owner(fn, p)
      assert(o, name .. ' drifted: ' .. tostring(why))
      f[name] = fn
   end
   assert(type(radiant.entities.has_buff) == 'function', 'radiant.entities.has_buff missing')
   assert(_bind_clock(), '_host:get_realtime_us missing')
   rawset(LC, '_aoc_v645c', true)
   V645._class = LC
   local on, off, check, on_parent, set_policy, post_activate, create_parent =
      f.light_on, f.light_off, f._check_light, f._on_parent_light_changed, f.set_light_policy, f.post_activate, f._create_parent_light_listener

   LC.light_on = function(self, ...)
      local pre = _pre(self)
      local t0 = _clock()
      return _after(self, 'on', pre, t0, on(self, ...))
   end
   LC.light_off = function(self, ...)
      local pre = _pre(self)
      local t0 = _clock()
      return _after(self, 'off', pre, t0, off(self, ...))
   end
   LC.post_activate = function(self, ...)
      _seen(self)
      local prev = _enter(self, 'init')
      return _restore(self, prev, post_activate(self, ...))
   end
   LC.set_light_policy = function(self, ...)
      _seen(self)
      local prev = _enter(self, 'policy')
      return _restore(self, prev, set_policy(self, ...))
   end
   LC._create_parent_light_listener = function(self, parent, ...)
      _seen(self)
      if not pcall(function()
            local pid = _entity_id(parent)
            local set = _children[pid]
            if not set then
               set = setmetatable({}, { __mode = 'k' })
               _children[pid] = set
            end
            set[self] = true
         end) then _c.err = _c.err + 1 end
      local prev = _enter(self, 'parent_create')
      return _restore(self, prev, create_parent(self, parent, ...))
   end
   LC._check_light = function(self, is_sunrise, ...)
      _seen(self)
      if _get_origin(self) ~= nil then
         return check(self, is_sunrise, ...)
      end
      local prev = _enter(self, is_sunrise and 'alarm_sunrise' or 'alarm_sunset')
      return _restore(self, prev, check(self, is_sunrise, ...))
   end
   LC._on_parent_light_changed = function(self, parent, ...)
      _seen(self)
      if _get_origin(self) ~= nil then
         return on_parent(self, parent, ...)
      end
      local prev = _enter(self, 'parent_event')
      local t0 = _clock()
      return _restore(self, prev, V645._delivered(t0, on_parent(self, parent, ...)))
   end
   return 'ace'
end

function V645._delivered(t0, ...)
   _c.deliveries = _c.deliveries + 1
   local us = _clock() - t0
   if us > 0 then _c.delivery_us = _c.delivery_us + us end
   return ...
end

function V645.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v645_census', false) ~= true then
      log:always('PATCH v645_census SKIPPED (default off; census only)')
      return
   end
   local ok, err = pcall(function()
      V645.arm(radiant.mods.require('stonehearth.components.lamp.lamp_component'))
   end)
   log:always('PATCH v645_census %s', ok and 'INSTALLED (read-only: lamp light_on/light_off origin and change/repair/noop class, parent deliveries, population)'
      or ('SKIPPED err=' .. tostring(err)))
   if ok then
      pcall(function() require('lib.perf_counters').register('v645', _c) end)
   end
end

return V645
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 4be7b6ea
