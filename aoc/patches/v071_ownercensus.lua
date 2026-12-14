--[[
   V-071 owner census (gate mods.aoc.v071_owner_census, default off; server, observation only -- the originals
   always run, nothing is destroyed or released).

   Storage restore (ACE ace_storage_component.lua:48-56, stock storage_component.lua:76-82) and ACE QuestStorage
   restore (quest_storage_component.lua:31-48) assign a NEW inventory tracker to _sv.item_tracker without destroying
   the deserialized one. InventoryTracker:activate (inventory_tracker.lua:35-37) registers a global
   stonehearth:item_quality_added listener and only :destroy (:39-48) removes it. Open question (G1078): does the
   replaced tracker activate/listen before or after its owner dropped it, and is it retained?

   Pass-through wrappers on the live StorageComponent.restore / QuestStorageComponent.restore record the replaced
   tracker in a weak-keyed table (kind, listening at replace, its _ids_to_keys size); a pass-through wrapper on
   InventoryTracker.activate records activations of those retired instances. _on_item_quality_added is NOT wrapped
   (V-691 compares the instance's resolved callback). One notice listener counts item_quality_added events.
   Rows: V071OWNER at world ready and 60 s later. A retired instance still present in the weak table is referenced
   elsewhere; one still listening receives every notice.
]]

local V071O = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v071owner'))
local MPGate = require 'lib.mp_gate'

local _installed = false
local _retired = setmetatable({}, { __mode = 'k' })   -- tracker -> { kind, listening_at_replace, ids, activated }
local _k = { replaced_storage = 0, replaced_quest = 0, same = 0, activations = 0, retired_activations = 0,
             notices = 0, rows = 0, err = 0 }
V071O.counters = _k
V071O._retired = _retired

local function _count_ids(t)
   local ok, n = pcall(function()
      local sv = t._sv
      local m = sv and sv._ids_to_keys
      local c = 0
      if type(m) == 'table' then for _ in pairs(m) do c = c + 1 end end
      return c
   end)
   return ok and n or -1
end

local function _wrap_restore(C, kind)
   local old = rawget(C, 'restore')
   assert(type(old) == 'function', kind .. ' restore missing')
   C.restore = function(self, ...)
      local pre = nil
      pcall(function() pre = self._sv.item_tracker end)
      local r = { old(self, ...) }
      if not MPGate.latched() and pre ~= nil then
         local post = nil
         pcall(function() post = self._sv.item_tracker end)
         if rawequal(pre, post) then
            _k.same = _k.same + 1
         else
            _k['replaced_' .. kind] = _k['replaced_' .. kind] + 1
            local listening = false
            pcall(function() listening = pre._item_quality_listener ~= nil end)
            _retired[pre] = { kind = kind, listening_at_replace = listening, ids = _count_ids(pre), activated = 0 }
         end
      end
      return unpack(r)
   end
end

local function _row(tag)
   local n, present, listening, activated, destroyed, ids, by = 0, 0, 0, 0, 0, 0, { storage = 0, quest = 0 }
   local at_replace = 0
   for t, rec in pairs(_retired) do
      present = present + 1
      by[rec.kind] = (by[rec.kind] or 0) + 1
      if rec.listening_at_replace then at_replace = at_replace + 1 end
      if rec.activated > 0 then activated = activated + 1 end
      local l, dead = false, false
      pcall(function() l = t._item_quality_listener ~= nil; dead = t._sv == nil or t._sv.controller == nil end)
      if l then listening = listening + 1 end
      if dead then destroyed = destroyed + 1 end
      if rec.ids > 0 then ids = ids + rec.ids end
   end
   n = _k.replaced_storage + _k.replaced_quest
   _k.rows = _k.rows + 1
   log:always('V071OWNER %s replaced=%d (storage=%d quest=%d) same=%d present=%d (storage=%d quest=%d) listening_at_replace=%d activated_after_replace=%d listening_now=%d destroyed=%d ids_to_keys_retained=%d activations_total=%d notices=%d',
      tag, n, _k.replaced_storage, _k.replaced_quest, _k.same, present, by.storage or 0, by.quest or 0, at_replace,
      activated, listening, destroyed, ids, _k.activations, _k.notices)
end

local function _install()
   local IT = radiant.mods.require('stonehearth.services.server.inventory.inventory_tracker')
   local SC = radiant.mods.require('stonehearth.components.storage.storage_component')
   local QS = radiant.mods.require('stonehearth_ace.components.quest_storage.quest_storage_component')
   assert(type(IT) == 'table' and type(SC) == 'table' and type(QS) == 'table', 'classes missing')
   local act = rawget(IT, 'activate')
   assert(type(act) == 'function', 'InventoryTracker.activate missing')
   _wrap_restore(SC, 'storage')
   _wrap_restore(QS, 'quest')
   IT.activate = function(self, ...)
      if not MPGate.latched() then
         _k.activations = _k.activations + 1
         local rec = _retired[self]
         if rec then rec.activated = rec.activated + 1; _k.retired_activations = _k.retired_activations + 1 end
      end
      return act(self, ...)
   end
   V071O._notice = radiant.events.listen(stonehearth, 'stonehearth:item_quality_added', function()
      _k.notices = _k.notices + 1
   end)
   local fired = false
   local function at_ready()
      if fired then return end
      fired = true
      pcall(_row, 'READY')
      V071O._later = radiant.set_realtime_timer('v071 owner census', 60000, function() pcall(_row, 'LATER') end)
   end
   radiant.events.listen_once(radiant, 'aoc:benchmark:world_ready', at_ready)
   radiant.events.listen_once(radiant, 'radiant:game_loaded', at_ready)
end

function V071O.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v071_owner_census', false) ~= true then return end
   if rawget(_G, 'stonehearth_ace') == nil then
      log:always('PATCH v071_owner_census SKIPPED (ACE not present)')
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v071_owner_census %s', ok and 'INSTALLED (pass-through Storage/QuestStorage restore + tracker activate census; originals always run)' or ('SKIPPED err=' .. tostring(err)))
   if ok then pcall(function() require('lib.perf_counters').register('v071_owner', _k) end) end
end

return V071O
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 48acd8e6
