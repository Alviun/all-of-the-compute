--[[
   V-1627 A personal task group revoked after its AI shut down ends cleanly (gate v1627_fix, default on; kill switch
   mods.aoc.v1627_fix=false; server; MPGate first).

   AIComponent:destroy (the game's components/ai/ai_component.lua:158-218; ACE keeps it) drops the reference counts
   (self._ref_counts = nil) and marks the AI dead, but leaves its personal task groups. When the whole entity is torn
   down (destroy_entity: the starting hearthling not picked, the return to the main menu) the engine destroys the AI
   before the buffs, and a buff's AiInjector revoked then (buff.lua:294 -> ai_injector.lua:119; field error 379ab3a8,
   0.98.0 and 1.0.0.2; ACE's training_allowed buff of a healing cleric, levels 1-4, Codex G-1543) gets that dead AI
   back from add_component and calls remove_personal_task_group (:266-276), which indexes the missing counts and
   raises; the revoke stops there, so the injector's observers and components stay too. remove_action (:312-316)
   already ignores a dead AI.

   Fix: on exactly a dead AI without reference counts whose group's every worker still holds this AI (and the work
   order reference the group took), the group for that uri is destroyed as the last dec_ref would destroy it (its
   tasks, workers, work order reference and listeners end; remove_custom_action is a no-op on the dead AI) and the
   entry is cleared; the revoke then goes on. Any other shape (a worker without this AI, a missing reference), a live
   AI and MP run the game's method unchanged. Pinned to the game's body (span and body hash).
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1627'))
local _installed = false
local _c = { calls = 0, passed = 0, ended = 0, absent = 0, declined = 0, cell_ended = 0, mp = 0, delivered = 0 }
V.counters = _c
V._cell_active = false
V.PIN = { 'components/ai/ai_component.lua', 266, 276, '5a1822e1:479' }   -- the game's body; ACE does not touch it (0.9.6.23b)

function V._pinned(fn)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or d.short_src or ''):gsub('\\', '/'):lower()
   local h = require('patches.thought_icon_guard').body_hash(fn)
   local p = V.PIN
   if src:sub(-#p[1]) == p[1] and d.linedefined == p[2] and d.lastlinedefined == p[3] and h == p[4] then return true end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(h)
end

-- the state AIComponent:destroy leaves: dead, its reference counts gone
function V._dead_without_counts(self)
   return rawget(self, '_dead') == true and rawget(self, '_ref_counts') == nil
end

-- every worker of the group still holds this AI and, for a group with a work order tag, the reference and the
-- listener the group took: its own teardown (task_group.lua:111-122) can then run; anything else is left to the game
function V._workers_attached(self, tg)
   local workers = rawget(tg, '_workers')
   if type(workers) ~= 'table' then return false end
   local tag = rawget(tg, '_work_order_tag')
   for _, w in pairs(workers) do
      local ok, fine = pcall(function()
         if not w:is_valid() then return false end
         if not rawequal(w:get_component('stonehearth:ai'), self) then return false end
         if tag ~= nil then
            local wo = w:get_component('stonehearth:work_order')
            local refs = wo and wo._sv and wo._sv.work_order_refs
            if type(refs) ~= 'table' or refs[tag] == nil then return false end
            local listeners = rawget(tg, '_work_order_listeners')
            if type(listeners) ~= 'table' or listeners[w:get_id()] == nil then return false end
         end
         return true
      end)
      if not (ok and fine) then return false end
   end
   return true
end

function V._wrap(old)
   return function(self, uri, ...)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return old(self, uri, ...)
      end
      _c.calls = _c.calls + 1
      if not V._dead_without_counts(self) then
         _c.passed = _c.passed + 1
         return old(self, uri, ...)
      end
      local groups = rawget(self, '_personal_task_groups')
      local tg = type(groups) == 'table' and groups[uri] or nil
      if tg == nil then
         _c.absent = _c.absent + 1
         return
      end
      if not V._workers_attached(self, tg) then
         _c.declined = _c.declined + 1
         return old(self, uri, ...)
      end
      tg:destroy()  -- will remove its actions (the game's own comment at :272)
      groups[uri] = nil
      if V._cell_active then
         _c.cell_ended = _c.cell_ended + 1
      else
         _c.ended = _c.ended + 1
         if _c.delivered == 0 then
            _c.delivered = 1
            pcall(function() log:always('V1627 DELIVERED #1 a personal task group revoked after its AI shut down ended without an error') end)
         end
      end
   end
end

-- exposed for the offline test
function V._install(C)
   assert(type(C) == 'table', 'AIComponent missing')
   assert(rawget(C, '_aoc_v1627_installed') == nil, 'already patched')
   local ok, why = V._pinned(rawget(C, 'remove_personal_task_group'))
   assert(ok, 'remove_personal_task_group is not the game\'s pinned body: ' .. tostring(why))
   rawset(C, '_aoc_v1627_installed', true)
   C.remove_personal_task_group = V._wrap(C.remove_personal_task_group)
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1627_fix', true) == false then
      log:always('PATCH v1627_fix SKIPPED (kill switch mods.aoc.v1627_fix=false)')
      return
   end
   local ok, err = pcall(function()
      V._install(radiant.mods.require('stonehearth.components.ai.ai_component'))
   end)
   if ok then pcall(function() require('lib.perf_counters').register('v1627', _c) end) end
   log:always('PATCH v1627_fix %s', ok and 'INSTALLED (a personal task group revoked after its AI shut down is ended, not an error)'
      or ('SKIPPED err=' .. tostring(err)))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 536085e4
