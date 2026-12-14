--[[
   V-697 read-only census (gate v697_census, default OFF; server; no product change, no receipt).

   ACE storage add_item/remove_item (ace_storage_component.lua:638,693) run _on_contents_changed (:270-299), which
   calls CommandsComponent:set_command_enabled('stonehearth:commands:undeploy_item', is_undeployable()) (:275).
   The stock setter (commands_component.lua:126-145) rewrites enabled/locked/previous/description and marks the
   whole Commands datastore on every call, equal or not. add_command (:65-83) deep-copies the command JSON per
   entity and returns the live table (a mutable alias, also returned by the setter), and Workshop:create (stock
   workshop_component.lua:21-26) writes event_data through that alias without a mark of its own. A tuple-only skip
   of the equal setter could therefore drop another change that only a later mark publishes.

   Counted through pass-through wrappers (current owner called first-class with unchanged arguments, returns and
   errors) on the nine CommandsComponent methods that mark:
     - setter calls: missing command (no mark), equal tuple (enabled, locked_value, previous_value, description
       unchanged), changed, locked at entry; the undeploy URI and the undeploy calls whose entity has storage
       (the storage-churn carrier) separately, with their inclusive wall (us; timer cost included);
     - every mark by method; successful add_command copies; remove-then-add of the same URI (replaced); restore;
       calls that did not return (entered - exited, read outside any call).
   Document mode (gate v697_doc, default OFF; costs one canonical serialization per mark/setter) adds, per equal
   setter, whether the whole document changed since the last mark ('alias carry' vs the mark-time digest) and since
   the first game loop after the last mark ('settled', which absorbs same-tick writes such as Workshop:create), and
   canonical document/command byte counts (sorted keys, no whitespace; NOT engine wire bytes).
   Nothing writes _sv, the commands, the datastore or the event bus.
]]

local V697 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v697'))
local _installed = false

local UNDEPLOY = 'stonehearth:commands:undeploy_item'
V697.UNDEPLOY = UNDEPLOY

local CC_FILE = 'components/commands/commands_component.lua'
local PINS = {
   set_command_enabled = { CC_FILE, 126, 145, '198eaf95:592' },
   set_command_enabled_lock = { CC_FILE, 148, 157, '8fd61f5e:453' },
   unset_command_enabled_lock = { CC_FILE, 160, 168, '7acb4801:367' },
   add_command = { CC_FILE, 65, 83, 'bec9cfb1:799' },
   set_command_event_data = { CC_FILE, 89, 98, 'cf339965:426' },
   remove_command = { CC_FILE, 100, 103, '3c53c999:214' },
   enable_commands = { CC_FILE, 55, 58, '742073cb:187' },
   disable_commands = { CC_FILE, 60, 63, '663f2934:187' },
   restore = { CC_FILE, 20, 44, 'a494e55b:952' },
}
V697.PINS = PINS
local ORDER = { 'set_command_enabled', 'set_command_enabled_lock', 'unset_command_enabled_lock', 'add_command',
                'set_command_event_data', 'remove_command', 'enable_commands', 'disable_commands', 'restore' }
V697.ORDER = ORDER

local _c = { setter = 0, setter_missing = 0, setter_equal = 0, setter_changed = 0, setter_locked = 0,
             undeploy = 0, undeploy_equal = 0, undeploy_storage = 0, storage_equal = 0, storage_wall_us = 0,
             storage_timed = 0,
             marks = 0, marks_setter = 0, marks_lock = 0, marks_add = 0, marks_event_data = 0, marks_remove = 0,
             marks_enable_disable = 0, marks_restore = 0, add_ok = 0, add_refused = 0, replaced = 0, replaced_same = 0,
             restores = 0,
             entered = 0, exited = 0,
             doc_equal_clean = 0, doc_equal_carry = 0, doc_equal_unknown = 0, doc_settled_clean = 0,
             doc_settled_carry = 0, doc_settled_unknown = 0, doc_marks = 0, doc_mark_bytes = 0, doc_add_bytes = 0,
             doc_settles = 0, err = 0 }
V697.counters = _c

local _st = { armed = false, doc = false, owners = {} }
V697._st = _st
-- Per component (weak keys): last mark-time digest, settled digest, whether a settle is pending, last removed URI.
local _mark = setmetatable({}, { __mode = 'k' })
local _settled = setmetatable({}, { __mode = 'k' })
local _pending = setmetatable({}, { __mode = 'k' })
local _removed = setmetatable({}, { __mode = 'k' })
V697._mark, V697._settled = _mark, _settled

function V697.body_hash(fn)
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

local function _owner(fn, p)
   if type(fn) ~= 'function' then return nil, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or d.short_src or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   if src:find('aoc/patches/', 1, true) then return 'aoc' end
   local n = #p[1]
   if src:sub(-n) == p[1] and d.linedefined == p[2] and d.lastlinedefined == p[3] and V697.body_hash(fn) == p[4] then
      return 'stock'
   end
   return nil, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(V697.body_hash(fn))
end
V697._owner = _owner

local function _now_us()
   local h = rawget(_G, '_host')
   if h and type(h.get_realtime_us) == 'function' then
      local ok, v = pcall(h.get_realtime_us, h)
      if ok and type(v) == 'number' then return v end
   end
   return nil
end

-- Canonical serialization: sorted keys, plain tables recursed, objects (tables with a metatable, userdata) by
-- identity, cycles and depth bounded. Used only for change detection and byte counts.
local function _ser(v, out, seen, depth)
   local t = type(v)
   if t == 'table' then
      if getmetatable(v) ~= nil then out[#out + 1] = 'o:' .. tostring(v); return end
      if seen[v] or depth > 12 then out[#out + 1] = '<cycle>'; return end
      seen[v] = true
      local keys = {}
      for k in pairs(v) do keys[#keys + 1] = k end
      table.sort(keys, function(a, b)
         local ta, tb = type(a), type(b)
         if ta ~= tb then return ta < tb end
         if ta == 'number' or ta == 'string' then return a < b end
         return tostring(a) < tostring(b)
      end)
      out[#out + 1] = '{'
      for i, k in ipairs(keys) do
         if i > 1 then out[#out + 1] = ',' end
         _ser(k, out, seen, depth + 1)
         out[#out + 1] = ':'
         _ser(v[k], out, seen, depth + 1)
      end
      out[#out + 1] = '}'
      seen[v] = nil
   elseif t == 'string' then
      out[#out + 1] = string.format('%q', v)
   elseif t == 'number' then
      -- '%d' goes through a 32-bit long on Windows; '%.0f' is exact for every integer below 1e15
      if v == math.floor(v) and v > -1e15 and v < 1e15 then out[#out + 1] = string.format('%.0f', v)
      else out[#out + 1] = string.format('%.17g', v) end
   elseif t == 'boolean' or t == 'nil' then
      out[#out + 1] = tostring(v)
   else
      out[#out + 1] = t:sub(1, 1) .. ':' .. tostring(v)
   end
end

-- Digest of a value: 'hash:bytes' over the canonical serialization (djb2), plus the byte count.
function V697.digest(v)
   local out = {}
   _ser(v, out, {}, 0)
   local s = table.concat(out)
   local h = 5381
   for k = 1, #s do h = (h * 33 + s:byte(k)) % 4294967296 end
   return string.format('%08x:%d', h, #s), #s
end

local function _doc(self)
   local sv = rawget(self, '_sv')
   if type(sv) ~= 'table' then return nil, 0 end
   return V697.digest({ commands = sv.commands, disabled = sv.disabled })
end

local function _settle_all()
   for comp in pairs(_pending) do
      _pending[comp] = nil
      local ok, d = pcall(_doc, comp)
      if ok then
         _settled[comp] = d
         _c.doc_settles = _c.doc_settles + 1
      else
         _c.err = _c.err + 1
      end
   end
   _st.settle_scheduled = false
end
V697._settle_all = _settle_all

-- A mark happened on comp: record the mark-time digest and schedule one settle for the next game loop.
local function _marked(comp, method_key)
   _c.marks = _c.marks + 1
   _c[method_key] = _c[method_key] + 1
   if not _st.doc then return end
   local d, bytes = _doc(comp)
   _mark[comp] = d
   _settled[comp] = nil
   _c.doc_marks = _c.doc_marks + 1
   _c.doc_mark_bytes = _c.doc_mark_bytes + bytes
   _pending[comp] = true
   if not _st.settle_scheduled then
      _st.settle_scheduled = true
      radiant.on_game_loop_once('aoc v697 census settle', _settle_all)
   end
end

local function _has_storage(self)
   local e = rawget(self, '_entity')
   if e == nil then return false end
   local ok, s = pcall(function() return e:get_component('stonehearth:storage') end)
   return ok and s ~= nil
end

local function _cmd(self, uri)
   local sv = rawget(self, '_sv')
   local cmds = type(sv) == 'table' and sv.commands or nil
   return type(cmds) == 'table' and cmds[uri] or nil
end

local function _classify(self, cmd, undeploy, storage, e0, l0, p0, d0, doc0, t0, t1)
   _c.setter = _c.setter + 1
   if undeploy then _c.undeploy = _c.undeploy + 1 end
   if cmd == nil then
      _c.setter_missing = _c.setter_missing + 1
      return
   end
   if l0 ~= nil then _c.setter_locked = _c.setter_locked + 1 end
   local equal = cmd.enabled == e0 and cmd.locked_value == l0 and cmd.previous_value == p0 and cmd.description == d0
   if equal then
      _c.setter_equal = _c.setter_equal + 1
      if undeploy then _c.undeploy_equal = _c.undeploy_equal + 1 end
      if storage then _c.storage_equal = _c.storage_equal + 1 end
      if doc0 ~= nil then
         local m, s = _mark[self], _settled[self]
         if m == nil then _c.doc_equal_unknown = _c.doc_equal_unknown + 1
         elseif m == doc0 then _c.doc_equal_clean = _c.doc_equal_clean + 1
         else _c.doc_equal_carry = _c.doc_equal_carry + 1 end
         if s == nil then _c.doc_settled_unknown = _c.doc_settled_unknown + 1
         elseif s == doc0 then _c.doc_settled_clean = _c.doc_settled_clean + 1
         else _c.doc_settled_carry = _c.doc_settled_carry + 1 end
      end
   else
      _c.setter_changed = _c.setter_changed + 1
   end
   if storage then
      _c.undeploy_storage = _c.undeploy_storage + 1
      if t0 and t1 then
         _c.storage_timed = _c.storage_timed + 1
         _c.storage_wall_us = _c.storage_wall_us + (t1 - t0)
      end
   end
   _marked(self, 'marks_setter')
end

-- Post-processing helpers take the original's results as varargs and return them unchanged (count and values).
local function _setter_post(self, cmd, undeploy, storage, e0, l0, p0, d0, doc0, t0, ...)
   local t1 = t0 and _now_us() or nil
   _c.exited = _c.exited + 1
   if not pcall(_classify, self, cmd, undeploy, storage, e0, l0, p0, d0, doc0, t0, t1) then _c.err = _c.err + 1 end
   return ...
end

local function _wrap_setter(f)
   return function(self, uri, is_enabled, ...)
      _c.entered = _c.entered + 1
      local cmd = _cmd(self, uri)
      local undeploy = uri == UNDEPLOY
      local storage = undeploy and cmd ~= nil and _has_storage(self)
      local e0, l0, p0, d0, doc0
      if cmd ~= nil then
         e0, l0, p0, d0 = cmd.enabled, cmd.locked_value, cmd.previous_value, cmd.description
         if _st.doc then doc0 = _doc(self) end
      end
      local t0 = storage and _now_us() or nil
      return _setter_post(self, cmd, undeploy, storage, e0, l0, p0, d0, doc0, t0, f(self, uri, is_enabled, ...))
   end
end

local function _simple_post(self, a, b, pre, method_key, marks_when, ...)
   _c.exited = _c.exited + 1
   local ok = pcall(function(...)
      if marks_when == nil or marks_when.post(self, a, b, (...), pre) then _marked(self, method_key) end
   end, ...)
   if not ok then _c.err = _c.err + 1 end
   return ...
end

local function _wrap_simple(f, method_key, marks_when)
   return function(self, a, b, ...)
      _c.entered = _c.entered + 1
      local pre = marks_when and marks_when.pre and marks_when.pre(self, a, b) or nil
      return _simple_post(self, a, b, pre, method_key, marks_when, f(self, a, b, ...))
   end
end

local WRAPS = {
   set_command_enabled = function(f) return _wrap_setter(f) end,
   -- marks iff the command exists and was not locked (:150)
   set_command_enabled_lock = function(f)
      return _wrap_simple(f, 'marks_lock', {
         pre = function(self, uri) local c = _cmd(self, uri); return c ~= nil and c.locked_value == nil end,
         post = function(self, uri, b, r, pre) return pre end })
   end,
   -- no mark of its own: the nested set_command_enabled marks (:166)
   unset_command_enabled_lock = function(f)
      return _wrap_simple(f, 'marks_lock', { post = function() return false end })
   end,
   -- marks iff a copy was stored (:80-82); an add directly after a remove on the same component is a replacement
   -- (ACE swaps command URIs that way, e.g. toggle_firepit_call_handler.lua:18-24), same URI counted separately
   add_command = function(f)
      return _wrap_simple(f, 'marks_add', {
         post = function(self, uri, b, r)
            if r == nil then _c.add_refused = _c.add_refused + 1; return false end
            _c.add_ok = _c.add_ok + 1
            local prev = _removed[self]
            if prev ~= nil then
               _c.replaced = _c.replaced + 1
               if prev == uri then _c.replaced_same = _c.replaced_same + 1 end
            end
            _removed[self] = nil
            if _st.doc then
               local _, bytes = V697.digest(r)
               _c.doc_add_bytes = _c.doc_add_bytes + bytes
            end
            return true
         end })
   end,
   set_command_event_data = function(f)
      return _wrap_simple(f, 'marks_event_data', {
         pre = function(self, uri) return _cmd(self, uri) ~= nil end,
         post = function(self, uri, b, r, pre) return pre end })
   end,
   remove_command = function(f)
      return _wrap_simple(f, 'marks_remove', {
         post = function(self, uri) _removed[self] = uri; return true end })
   end,
   enable_commands = function(f) return _wrap_simple(f, 'marks_enable_disable', nil) end,
   disable_commands = function(f) return _wrap_simple(f, 'marks_enable_disable', nil) end,
   restore = function(f)
      return _wrap_simple(f, 'marks_restore', {
         post = function() _c.restores = _c.restores + 1; return true end })
   end,
}

function V697.arm(CC, doc)
   assert(type(CC) == 'table', 'CommandsComponent missing')
   assert(rawget(CC, '_aoc_v697') == nil, 'already installed')
   local olds = {}
   for _, m in ipairs(ORDER) do
      local o, w = _owner(CC[m], PINS[m])
      assert(o, m .. ' foreign: ' .. tostring(w))
      olds[m] = CC[m]
      _st.owners[m] = o
   end
   rawset(CC, '_aoc_v697', true)
   for _, m in ipairs(ORDER) do
      CC[m] = WRAPS[m](olds[m])
   end
   _st.doc = doc == true
   _st.armed = true
   return olds
end

function V697.is_armed() return _st.armed end
function V697.doc_mode() return _st.doc end
-- Calls that did not return (an error escaped a wrapped method); exact only when read outside any wrapped call.
function V697.unreturned() return _c.entered - _c.exited end
-- Whole-document digest of a component as the census sees it (cells compare it around their own writes).
function V697.doc_digest(comp) return _doc(comp) end

local function _summary(tag)
   log:always('V697CENSUS %s setter[all=%d missing=%d equal=%d changed=%d locked=%d] undeploy[all=%d equal=%d storage=%d storage_equal=%d wall_us=%d timed=%d] marks[all=%d setter=%d lock=%d add=%d event=%d remove=%d endis=%d restore=%d] add[ok=%d refused=%d replaced=%d same=%d] restores=%d unreturned=%d doc[on=%s equal_clean=%d carry=%d unknown=%d settled_clean=%d settled_carry=%d settled_unknown=%d marks=%d mark_bytes=%d add_bytes=%d settles=%d] err=%d',
      tag, _c.setter, _c.setter_missing, _c.setter_equal, _c.setter_changed, _c.setter_locked, _c.undeploy,
      _c.undeploy_equal, _c.undeploy_storage, _c.storage_equal, _c.storage_wall_us, _c.storage_timed, _c.marks,
      _c.marks_setter, _c.marks_lock, _c.marks_add, _c.marks_event_data, _c.marks_remove, _c.marks_enable_disable,
      _c.marks_restore, _c.add_ok, _c.add_refused, _c.replaced, _c.replaced_same, _c.restores, V697.unreturned(), tostring(_st.doc),
      _c.doc_equal_clean, _c.doc_equal_carry, _c.doc_equal_unknown, _c.doc_settled_clean, _c.doc_settled_carry,
      _c.doc_settled_unknown, _c.doc_marks, _c.doc_mark_bytes, _c.doc_add_bytes, _c.doc_settles, _c.err)
end
V697._summary = _summary

function V697.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v697_census', false) ~= true then
      log:always('PATCH v697_census SKIPPED (default off; census only)')
      return
   end
   local doc = radiant.util.get_config('v697_doc', false) == true
   local ok, err = pcall(function()
      local CC = radiant.mods.require('stonehearth.components.commands.commands_component')
      V697.arm(CC, doc)
   end)
   local owners = {}
   for _, m in ipairs(ORDER) do owners[#owners + 1] = m .. '=' .. tostring(_st.owners[m]) end
   log:always('PATCH v697_census %s', ok and ('INSTALLED (read-only: Commands setter equal/changed/locked/missing, storage undeploy carrier and wall, marks by method, copies, replacements, restores; doc=' .. tostring(doc) .. '; ' .. table.concat(owners, ' ') .. ')')
      or ('SKIPPED err=' .. tostring(err)))
   if not ok then return end
   pcall(function() require('lib.perf_counters').register('v697', _c) end)
   local done, interval = false, nil
   interval = radiant.set_realtime_interval('aoc v697 census summary', 60000, function()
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

return V697
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file fd346828
