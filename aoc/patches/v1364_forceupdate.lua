--[[
   V-1364 ACE's ComponentInfo leaves out the force_update = 0 nobody reads (gate v1364_fix, default on; kill switch
   mods.aoc.v1364_fix=false; server, ACE only; MPGate.latched_for first).

   ACE component_info_component.lua:9-12 initialize sets self._sv.components = {} and self._sv.force_update = 0. The
   field has no other reference in stock, ACE, AOC or the installed mods (Codex G-1359: 15 652 of 15 652 saved values
   were 0), and the component info panel reads compResult.components only (component_info.js:181-189). The save's
   serializer (LuaToProtobuf, stonehearthd 0x7BE680) walks the raw _sv keys, so a field that is not in the raw table is
   not in the save. Here the field is removed after initialize, and a loaded component drops it in restore (the class
   has none: one is added; another body already in the slot is wrapped). Nothing is marked changed: the remoted copy
   keeps its old value until the component's next real change, and nothing reads it there either.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1364'))
local KEY = 'v1364_fix'
local _installed = false
local _c = { created = 0, loaded = 0, mp = 0, delivered = 0 }
V.counters = _c
V._cell_active = false

local CLASS = 'stonehearth_ace.components.component_info.component_info_component'
local FILE = 'stonehearth_ace/components/component_info/component_info_component.lua'
-- release-949 ACE: initialize at lines 9-12 (body hash of patches.thought_icon_guard)
V.PIN = { 9, 12, '6e6602f4:169' }

local function _receipt(msg)
   if V._cell_active or _c.delivered ~= 0 then return end
   _c.delivered = 1
   pcall(function() log:always('V1364 DELIVERED #1 %s', msg) end)
end

local function _drop(self, what)
   local sv = self._sv
   if type(sv) == 'table' and rawget(sv, 'force_update') ~= nil then
      rawset(sv, 'force_update', nil)
      _c[what] = _c[what] + 1
      _receipt(what == 'created' and 'a new component info stores no force_update'
         or 'a loaded component info dropped its unread force_update; the next save leaves it out')
   end
end

local function _pinned(fn)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   local h = require('patches.thought_icon_guard').body_hash(fn)
   if src:sub(-#FILE) == FILE and d.linedefined == V.PIN[1] and d.lastlinedefined == V.PIN[2] and h == V.PIN[3] then
      return true
   end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(h)
end
V._pinned = _pinned

function V._install_class(C)
   assert(type(C) == 'table', 'ComponentInfoComponent missing')
   assert(rawget(C, '_aoc_v1364') == nil, 'already patched')
   local init = rawget(C, 'initialize')
   local ok, why = _pinned(init)
   assert(ok, 'initialize is not the ACE body (' .. tostring(why) .. ')')
   local restore = rawget(C, 'restore')
   rawset(C, '_aoc_v1364', true)
   rawset(C, 'initialize', function(self, ...)
      local r = { init(self, ...) }
      if MPGate.latched_for(KEY) then
         _c.mp = _c.mp + 1
      else
         _drop(self, 'created')
      end
      return unpack(r)
   end)
   rawset(C, 'restore', function(self, ...)
      if not MPGate.latched_for(KEY) then
         _drop(self, 'loaded')
      else
         _c.mp = _c.mp + 1
      end
      if restore then return restore(self, ...) end
   end)
   return restore ~= nil
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config(KEY, true) == false then
      log:always('PATCH v1364_fix SKIPPED (kill switch mods.aoc.v1364_fix=false)')
      return
   end
   local wrapped
   local ok, err = pcall(function()
      wrapped = V._install_class(radiant.mods.require(CLASS))
   end)
   if not ok then
      log:always('PATCH v1364_fix SKIPPED (%s)', tostring(err))
      return
   end
   pcall(function() require('lib.perf_counters').register('v1364', _c) end)
   log:always('PATCH v1364_fix INSTALLED (ACE component info stores no force_update: left out after initialize, dropped at %s)',
      wrapped and 'the existing restore' or 'restore')
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file d8e6dd3b
