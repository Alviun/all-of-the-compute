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

   Addendum (1.4.0; diagnosis bit mods.aoc.v1364_empty=false): no empty component info. ACE TransformComponent
   _update_component_info (transform_component.lua:687-793) adds the component to every entity with a transform
   component and then, when there is no next form to name, only removes its own detail from it: 3 685 of 4 528 trees,
   bushes and rocks in a town at 1280 carry an empty one, 12 095 at 2304, a tenth of all Lua parts in the save. The
   list stays empty exactly when the entity has no evolve component and the current option names no form
   (V._nothing_to_show, the stock lines 719-725); then the detail is removed from a component that is there and none is
   made. Every other writer asks with add_component, and the panel shows nothing for an entity without one. A loaded
   save's empty ones are dropped once at radiant:game_loaded. Without AOC, ACE makes them again at the next load.

   Second addendum (1.4.0; diagnosis bit mods.aoc.v1364_commands=false): no empty command list. The same component's
   _set_up_commands (transform_component.lua:276-294) adds stonehearth:commands to every tree before it asks whether the
   command (stunt growth) may be given at all, and a full-grown tree may never have it: 3 658 empty lists in that town at
   1280, 11 971 at 2304, 3 and 5 % of all objects in the save. A list that is not there is now only made when a command is
   due (V._command_due, the stock test); one that is there gets the stock body. Everybody else who gives a command asks
   with add_component. A loaded save's empty ones are dropped with the infos, except where the thing's own data declares a
   list or a placeable form uses it. Without AOC, ACE makes them again at the next load.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1364'))
local KEY = 'v1364_fix'
local _installed = false
local _c = { created = 0, loaded = 0, mp = 0, delivered = 0, blank = 0, stock = 0, dropped = 0, kept = 0,
             no_list = 0, list_stock = 0, lists_dropped = 0, lists_kept = 0 }
V.counters = _c
V._cell_active = false

local CLASS = 'stonehearth_ace.components.component_info.component_info_component'
local FILE = 'stonehearth_ace/components/component_info/component_info_component.lua'
-- release-949 ACE: initialize at lines 9-12 (body hash of patches.thought_icon_guard)
V.PIN = { 9, 12, '6e6602f4:169' }

local TRANSFORM_CLASS = 'stonehearth_ace.components.transform.transform_component'
local TRANSFORM_FILE = 'stonehearth_ace/components/transform/transform_component.lua'
V.TRANSFORM_PIN = { 687, 793, '1d981ed7:3489' }
local INFO = 'stonehearth_ace:component_info'
local EVOLVE = 'stonehearth:evolve'
local _empty = {}   -- entities loaded with an empty component info; nil once the loaded world is swept
V.COMMANDS_PIN = { 276, 294, 'ea72984d:976' }
local COMMANDS = 'stonehearth:commands'
local FORMS = { 'stonehearth:entity_forms', 'stonehearth:iconic_form', 'stonehearth:ghost_form' }
local _empty_lists = {}   -- the same for command lists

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

local function _pinned(fn, file, pin)
   file, pin = file or FILE, pin or V.PIN
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   local h = require('patches.thought_icon_guard').body_hash(fn)
   if src:sub(-#file) == file and d.linedefined == pin[1] and d.lastlinedefined == pin[2] and h == pin[3] then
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

-- the stock conditions (transform_component.lua:719-725) under which no list entry can be made
function V._nothing_to_show(self)
   if self._entity:get_component(EVOLVE) ~= nil then return false end
   local data = self._transform_data
   local form = data and (not data.request_action or self:is_transformable()) and data.transform_uri
   return not radiant.util.is_string(form)
end

function V._install_transform(T)
   assert(type(T) == 'table', 'TransformComponent missing')
   assert(rawget(T, '_aoc_v1364') == nil, 'already patched')
   local stock = rawget(T, '_update_component_info')
   local ok, why = _pinned(stock, TRANSFORM_FILE, V.TRANSFORM_PIN)
   assert(ok, '_update_component_info is not the ACE body (' .. tostring(why) .. ')')
   rawset(T, '_aoc_v1364', true)
   rawset(T, '_update_component_info', function(self)
      if MPGate.latched_for(KEY) then
         _c.mp = _c.mp + 1
         return stock(self)
      end
      if not V._nothing_to_show(self) then
         _c.stock = _c.stock + 1
         return stock(self)
      end
      _c.blank = _c.blank + 1
      _receipt('a thing with nothing to show gets no component info')
      local info = self._entity:get_component(INFO)
      if info then
         info:remove_component_detail('stonehearth_ace:transform', 'options')
         if _empty and self._is_restore and next(info._sv.components) == nil then _empty[#_empty + 1] = self._entity end
      end
   end)
end

-- the stock test (transform_component.lua:278-287) for an entity without a list: would any command be added?
function V._command_due(self)
   local options = self._all_transform_data.transform_options or { default = self._all_transform_data }
   for _, option in pairs(options) do
      if option.command and self:_meets_commmand_requirements(option.command_requirements) then return true end
   end
   return false
end

-- a list that holds nothing and that nothing but _set_up_commands asked for
function V._idle_list(entity)
   local list = entity:get_component(COMMANDS)
   local sv = list and list._sv
   if not sv or type(sv.commands) ~= 'table' or next(sv.commands) ~= nil or sv.disabled then return false end
   if radiant.entities.get_component_data(entity, COMMANDS) ~= nil then return false end
   for _, form in ipairs(FORMS) do
      if entity:get_component(form) then return false end
   end
   return true
end

function V._install_commands(T)
   assert(type(T) == 'table', 'TransformComponent missing')
   assert(rawget(T, '_aoc_v1364_commands') == nil, 'already patched')
   local stock = rawget(T, '_set_up_commands')
   local ok, why = _pinned(stock, TRANSFORM_FILE, V.COMMANDS_PIN)
   assert(ok, '_set_up_commands is not the ACE body (' .. tostring(why) .. ')')
   rawset(T, '_aoc_v1364_commands', true)
   rawset(T, '_set_up_commands', function(self)
      if MPGate.latched_for(KEY) then
         _c.mp = _c.mp + 1
         return stock(self)
      end
      local there = self._entity:get_component(COMMANDS) ~= nil
      if there or V._command_due(self) then
         _c.list_stock = _c.list_stock + 1
         stock(self)
         if there and _empty_lists and self._is_restore and not self._aoc_v1364_listed then
            self._aoc_v1364_listed = true
            _empty_lists[#_empty_lists + 1] = self._entity
         end
         return
      end
      _c.no_list = _c.no_list + 1
   end)
end

function V.sweep_lists()
   local list = _empty_lists
   _empty_lists = nil
   if not list or #list == 0 or MPGate.latched_for(KEY) then return end
   for _, entity in ipairs(list) do
      if entity:is_valid() and V._idle_list(entity) then
         entity:remove_component(COMMANDS)
         _c.lists_dropped = _c.lists_dropped + 1
      else
         _c.lists_kept = _c.lists_kept + 1
      end
   end
   if not V._cell_active then
      pcall(function() log:always('V1364 DELIVERED #3 %d empty command lists of the loaded world dropped', _c.lists_dropped) end)
   end
end

-- once per loaded world: the empty components the save brought along
function V.sweep()
   local list = _empty
   _empty = nil
   if not list or #list == 0 or MPGate.latched_for(KEY) then return end
   for _, entity in ipairs(list) do
      local info = entity:is_valid() and entity:get_component(INFO)
      if info and next(info._sv.components) == nil then
         entity:remove_component(INFO)
         _c.dropped = _c.dropped + 1
      else
         _c.kept = _c.kept + 1
      end
   end
   if not V._cell_active then
      pcall(function() log:always('V1364 DELIVERED #2 %d empty component infos of the loaded world dropped', _c.dropped) end)
   end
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
   local empty_ok, empty_err = false, 'mods.aoc.v1364_empty=false'
   if radiant.util.get_config('v1364_empty', true) ~= false then
      empty_ok, empty_err = pcall(function()
         V._install_transform(radiant.mods.require(TRANSFORM_CLASS))
         radiant.events.listen(radiant, 'radiant:game_loaded', function() pcall(V.sweep) end)
      end)
   end
   local list_ok, list_err = false, 'mods.aoc.v1364_commands=false'
   if radiant.util.get_config('v1364_commands', true) ~= false then
      list_ok, list_err = pcall(function()
         V._install_commands(radiant.mods.require(TRANSFORM_CLASS))
         radiant.events.listen(radiant, 'radiant:game_loaded', function() pcall(V.sweep_lists) end)
      end)
   end
   pcall(function() require('lib.perf_counters').register('v1364', _c) end)
   log:always('PATCH v1364_fix INSTALLED (ACE component info stores no force_update: left out after initialize, dropped at %s; %s; %s)',
      wrapped and 'the existing restore' or 'restore',
      empty_ok and 'no component info where there is nothing to show' or ('empty ones stay: ' .. tostring(empty_err)),
      list_ok and 'no command list where no command is due' or ('empty command lists stay: ' .. tostring(list_err)))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file d8e6dd3b
