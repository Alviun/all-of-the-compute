--[[
   Code pins in place of the ACE version lock (Alviun 2026-12-07: «byt versions låsen mot kodkontrollerna»).

   Fifty-odd modules refused to install on an ACE version they did not know (lib/ace_version.lua). An ACE update
   changes a few dozen files, so most of those fixes went off although the code they replace had not changed (ACE
   0.9.6.21b -> 0.9.6.22: 169 fixes off at start, 42 of them on a changed function; research/ACE_09622_BOOT_SKIPS.json).
   Now a known version installs as before, and on an unknown version a fix installs when every function it replaces
   is still the one it was written for: same source file, same first and last line, same string.dump hash
   (lib/body_dump.lua, the 32-bit game widened to the 64-bit bytes).

   lib/ace_pins_data.lua holds the pins per fix name, written by tools/ace_pins_capture.py from a capture boot
   (mods.aoc.ace_pins_capture=true): prepass() keeps the original function of every pinned slot before the first AOC
   install (after ACE's monkey patches), and a capture snapshots the classes around each fix and logs, for every slot
   the fix replaced, the original's source, lines and hash ('ACEPIN' rows). A fix without pins stays locked to the
   known versions. Nothing is hashed while the ACE version is known.

   Kill switch mods.aoc.ace_pins=false: every unknown version is refused, as before.
]]

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('aoc.ace_pins'))
local BD = require 'lib.body_dump'

local AP = {}
local _data = nil          -- [name] = { side = 'server'|'client', { path, field, file, first, last, hash }, ... }
local _orig = {}           -- [name] = { [i] = original function or false }
local _ok = {}             -- [name] = true | reason
local _version = nil
local _side = nil
local _capture = nil       -- capture state, only with mods.aoc.ace_pins_capture=true
AP.counters = { checked = 0, passed = 0, failed = 0, captured = 0 }
-- Modules that pin every body they replace themselves and assert the pins at install (a compound action's base
-- class, a service instance or AOC's own replica, which a class snapshot does not see): on an unknown ACE version
-- their own pins decide. Each was read for this list (2026-12-07): V-353 WorkAtStall.start_thinking and the stall
-- filter closures; V-489 the hunt action's start_thinking/stop_thinking spans and body; V-699 V-617's replica and
-- ACE's _create_tick_listener.
AP.SELF = { v353_freestall = true, v489_hunt = true, v699_nilbucket = true }

local function _get_config(key, default)
   -- not a tail call: get_config finds the mod by the frame that calls it
   local ok, v = pcall(function()
      local value = radiant.util.get_config(key, default)
      return value
   end)
   if ok then return v end
   return default
end

local function _load_data()
   if _data == nil then
      local ok, d = pcall(function() local m = require('lib.ace_pins_data'); return m end)
      _data = (ok and type(d) == 'table') and d or {}
   end
   return _data
end
AP._set_data = function(d) _data = d; _orig = {}; _ok = {} end   -- tests

function AP.hash(fn)
   if type(fn) ~= 'function' or type(string.dump) ~= 'function' then return nil, 'no dump' end
   local ok, d = pcall(BD.dump, fn)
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

local function _source(fn)
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or d.short_src or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   return src, d.linedefined, d.lastlinedefined
end

local function _ends_with_path(src, suffix)
   if src == suffix then return true end
   local n = #suffix
   return #src > n and src:sub(-n) == suffix and src:sub(-n - 1, -n - 1) == '/'
end

local function _require(path)
   local ok, m = pcall(function()
      local m
      if radiant and radiant.mods and radiant.mods.require then m = radiant.mods.require(path) else m = require(path) end
      return m
   end)
   if ok and type(m) == 'table' then return m end
   return nil
end

-- the function a slot resolves to: the class's own field, else through its __index chain; '_base_action.x' is the
-- field x of a compound action factory's base class
local function _resolve(cls, field)
   if type(cls) ~= 'table' then return nil end
   local head, rest = tostring(field):match('^([%w_]+)%.(.+)$')
   if head then
      local inner = rawget(cls, head)
      if type(inner) ~= 'table' then return nil end
      cls, field = inner, rest
   end
   local v = rawget(cls, field)
   if v ~= nil then return v end
   local seen = 0
   local t = cls
   while seen < 16 do
      local mt = getmetatable(t)
      local idx = mt and rawget(mt, '__index')
      if type(idx) ~= 'table' then return nil end
      v = rawget(idx, field)
      if v ~= nil then return v end
      t = idx
      seen = seen + 1
   end
   return nil
end

-- a class's own function fields, and those of a compound action factory's base class as '_base_action.<field>'
function AP._functions(cls)
   local t = {}
   for k, v in pairs(cls) do
      if type(v) == 'function' then t[k] = v end
   end
   local base = rawget(cls, '_base_action')
   if type(base) == 'table' then
      for k, v in pairs(base) do
         if type(v) == 'function' then t['_base_action.' .. tostring(k)] = v end
      end
   end
   return t
end

local function _ace_version()
   if _version == nil then
      local ok, info = pcall(function() return radiant.resources.load_json('/stonehearth_ace/version.json') end)
      _version = (ok and type(info) == 'table' and info.version) and tostring(info.version) or ''
   end
   return _version
end

-- one pin against a function: true, or the reason it does not hold
function AP.check_pin(fn, pin)
   if type(fn) ~= 'function' then return false, pin[2] .. ' missing' end
   local src, first, last = _source(fn)
   if not (_ends_with_path(src, pin[3]) and first == pin[4] and last == pin[5]) then
      return false, string.format('%s drifted: %s:%s-%s (pinned %s:%d-%d)', pin[2], src, tostring(first), tostring(last), pin[3], pin[4], pin[5])
   end
   local h, why = AP.hash(fn)
   if h ~= pin[6] then
      return false, string.format('%s body differs: read %s pinned %s', pin[2], tostring(h or why), pin[6])
   end
   return true
end

-- A slot another mod wrapped before AOC with a wrapper lib/reseat.lua lists (Autoharvest's cancel_current_task, V-076
-- off at 29 of 103 installs on 1.0.0): the pin holds when the function in the wrapper's backup field is the pinned
-- one, as the fix itself re-seats there (RS.resolve). Off with reseat_fix=false (RS.known answers nil). Answers the
-- mod or nil.
local function _under_wrapper(fn, pin)
   local okR, RS = pcall(function() local m = require('lib.reseat'); return m end)
   if not okR or type(RS) ~= 'table' or type(RS.known) ~= 'function' then return nil end
   local holder = _require(pin[1])
   local head = tostring(pin[2]):match('^([%w_]+)%.')
   if head and type(holder) == 'table' then holder = rawget(holder, head) end
   if type(holder) ~= 'table' then return nil end
   for _ = 1, 3 do
      local w = RS.known(fn)
      if not w or w.own_table then return nil end
      fn = rawget(holder, w.backup)
      if fn == nil then fn = holder[w.backup] end
      if AP.check_pin(fn, pin) then return w.mod end
   end
   return nil
end

local function _pins()
   local d = _load_data()
   return type(d.pins) == 'table' and d.pins or {}
end

-- Before the first AOC install of this VM: keep the original of every pinned slot (references only; nothing hashed).
-- In a capture boot also snapshot the classes the capture watches.
function AP.prepass(side)
   _side = side
   local data = _load_data()
   for name, pins in pairs(_pins()) do
      if type(pins) == 'table' and (pins.side == nil or pins.side == side) then
         local o = {}
         for i, pin in ipairs(pins) do
            local cls = _require(pin[1])
            local fn = cls and _resolve(cls, pin[2])
            o[i] = type(fn) == 'function' and fn or false
         end
         _orig[name] = o
      end
   end
   if _get_config('ace_pins_capture', false) == true then
      _capture = { side = side, snap = {}, open = nil, before = nil, paths = {} }
      local paths = type(data.capture_paths) == 'table' and data.capture_paths or {}
      for _, path in ipairs(paths) do
         local cls = _require(path)
         if cls then
            _capture.paths[#_capture.paths + 1] = path
            _capture.snap[path] = AP._functions(cls)
         end
      end
      log:always('ACEPIN capture armed side=%s paths=%d of %d', side, #_capture.paths, #paths)
   end
end

local function _snapshot()
   local s = {}
   for _, path in ipairs(_capture.paths) do
      local cls = _require(path)
      s[path] = cls and AP._functions(cls) or {}
   end
   return s
end

-- capture: the slots the open fix replaced since it began, each with its original's pin
function AP.finish(name)
   if not _capture or not _capture.open then return end
   if name and name ~= _capture.open then return end
   local open, before = _capture.open, _capture.before
   _capture.open, _capture.before = nil, nil
   local after = _snapshot()
   local n = 0
   for _, path in ipairs(_capture.paths) do
      local b, a = before[path] or {}, after[path] or {}
      for k, v in pairs(a) do
         local leaf = tostring(k):match('([^.]+)$')
         if b[k] ~= v and not leaf:match('^_sperf') and not leaf:match('^_aoc') then
            local orig = _capture.snap[path][k]
            if orig == nil then
               -- an override of an inherited function: the original is the base class's
               local cls = _require(path)
               local head, rest = tostring(k):match('^([%w_]+)%.(.+)$')
               local owner, k2 = cls, k
               if head and cls then owner, k2 = rawget(cls, head), rest end
               local mt = type(owner) == 'table' and getmetatable(owner)
               local idx = mt and rawget(mt, '__index')
               orig = type(idx) == 'table' and _resolve(idx, k2) or nil
            end
            if type(orig) == 'function' then
               local src, first, last = _source(orig)
               local h = AP.hash(orig)
               log:always('ACEPIN name=%s side=%s path=%s field=%s src=%s first=%s last=%s hash=%s', open, _capture.side,
                  path, tostring(k), src, tostring(first), tostring(last), tostring(h))
               n = n + 1
            else
               log:always('ACEPIN name=%s side=%s path=%s field=%s new', open, _capture.side, path, tostring(k))
            end
         end
      end
   end
   AP.counters.captured = AP.counters.captured + n
   log:always('ACEPIN done name=%s side=%s slots=%d', open, _capture.side, n)
end

function AP.begin(name)
   if not _capture then return end
   if _capture.open then AP.finish(_capture.open) end
   _capture.open = name
   _capture.before = _snapshot()
end

-- after every module of an install loop: the open capture ends there
function AP.close()
   if _capture and _capture.open then AP.finish(_capture.open) end
end

-- Whether a fix may install on this ACE version. A known version: yes (as before). An unknown one: only when the fix
-- has pins and every one holds on the original kept by prepass. Returns true, or false and the reason.
function AP.allowed(name, version, known)
   if _capture and name then AP.begin(name) end
   if known then return true end
   if _get_config('ace_pins', true) == false then return false, 'ACE ' .. tostring(version) .. ' unknown (ace_pins off)' end
   if not name then return false, 'ACE ' .. tostring(version) .. ' unknown (no pin name)' end
   local cached = _ok[name]
   if cached ~= nil then
      if cached == true then return true end
      return false, cached
   end
   local pins = _pins()[name]
   local o = _orig[name]
   local reason
   if (type(pins) ~= 'table' or #pins == 0) and AP.SELF[name] then
      -- no captured pins: the module's own install pins decide
      _ok[name] = true
      return true
   elseif type(pins) ~= 'table' or #pins == 0 then
      reason = 'ACE ' .. tostring(version) .. ' unknown and ' .. name .. ' has no code pins'
   elseif not o then
      reason = 'ACE ' .. tostring(version) .. ' unknown and the originals of ' .. name .. ' were not kept'
   else
      for i, pin in ipairs(pins) do
         AP.counters.checked = AP.counters.checked + 1
         local ok, why = AP.check_pin(o[i], pin)
         if not ok then
            local mod = _under_wrapper(o[i], pin)
            if mod then
               ok = true
               AP.counters.under_wrapper = (AP.counters.under_wrapper or 0) + 1
               log:always('ACEPIN %s: %s holds under %s\'s wrapper', name, tostring(pin[2]), mod)
            end
         end
         if not ok then reason = why; break end
      end
   end
   if reason then
      AP.counters.failed = AP.counters.failed + 1
      _ok[name] = reason
      log:always('ACEPIN %s refused: %s', name, reason)
      return false, reason
   end
   AP.counters.passed = AP.counters.passed + 1
   _ok[name] = true
   log:always('ACEPIN %s: ACE %s unknown, %d code pins hold', name, tostring(version), #pins)
   return true
end

AP._reset = function() _data = nil; _orig = {}; _ok = {}; _version = nil; _capture = nil end
AP._ace_version = _ace_version

return AP
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 2d600073
