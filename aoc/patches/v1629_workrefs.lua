--[[
   V-1629 A work order reference taken while a save is being restored is kept (gate v1629_fix, default on; kill
   switch mods.aoc.v1629_fix=false; server; MPGate first).

   The engine restores a save's data stores in one walk over its object table, whose order is a hash table's: a buff
   can come before or after the work order component of the hearthling it sits on. Buff:restore puts the buff's AI back
   at once (components/buffs/buff.lua:39-51), and a personal task group with a work order tag then takes its reference
   (services/server/tasks/task_group.lua:100-101). WorkOrderComponent:restore clears the saved references
   (components/work_order/work_order_component.lua:27-39) and, when it comes second, the fresh one with them. The
   carrier is ACE's training buff of a low-level cleric (group stonehearth_ace:task_groups:training, work order
   'job'). At the next job change or death that group gives a reference back it no longer has, the town's last group
   with that work order finds none, and the assert at work_order_component.lua:93 stops the change halfway (field
   groups 6c37aa11, 8413e8f4, 721f3084, 35d7d4c6; 0.96.9 to 1.1.0).

   Fix: while the save is restored, the references each work order component is given are counted, and its restore
   puts back exactly those after the game has cleared the saved ones. After radiant:game_loaded every call goes
   straight to the game's method. Pinned to the game's restore body.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1629'))
local _installed = false
local _loading = false
local _early = setmetatable({}, { __mode = 'k' })   -- work order component -> { tag -> references before its restore }
local _c = { early = 0, kept = 0, components = 0, mp = 0, delivered = 0 }
V.counters = _c
V.PIN = { 'components/work_order/work_order_component.lua', 27, 39, '035a02ed:614' }

function V._pinned(fn)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or d.short_src or ''):gsub('\\', '/'):lower()
   local h = require('patches.thought_icon_guard').body_hash(fn)
   local p = V.PIN
   if src:sub(-#p[1]) == p[1] and d.linedefined == p[2] and d.lastlinedefined == p[3] and h == p[4] then return true end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(h)
end

function V._install(W)
   assert(type(W) == 'table', 'WorkOrderComponent missing')
   assert(rawget(W, '_aoc_v1629_installed') == nil, 'already patched')
   local ok, why = V._pinned(rawget(W, 'restore'))
   assert(ok, 'restore is not the game\'s pinned body: ' .. tostring(why))
   local old_restore, old_add, old_remove = W.restore, W.add_work_order_ref, W.remove_work_order_ref
   assert(type(old_add) == 'function' and type(old_remove) == 'function', 'reference methods missing')
   rawset(W, '_aoc_v1629_installed', true)
   _loading = true

   function W:add_work_order_ref(tag, ...)
      if _loading and not MPGate.latched() then
         local e = _early[self]
         if e ~= false then   -- false: already restored
            if not e then e = {}; _early[self] = e end
            e[tag] = (e[tag] or 0) + 1
            _c.early = _c.early + 1
         end
      end
      return old_add(self, tag, ...)
   end
   function W:remove_work_order_ref(tag, ...)
      local e = _loading and _early[self]
      if e and e[tag] then e[tag] = e[tag] > 1 and e[tag] - 1 or nil end
      return old_remove(self, tag, ...)
   end
   function W:restore(...)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return old_restore(self, ...)
      end
      old_restore(self, ...)
      local e = _early[self]
      if _loading then _early[self] = false end
      if not e then return end
      local refs, n = self._sv.work_order_refs, 0
      for tag, k in pairs(e) do
         refs[tag] = (refs[tag] or 0) + k
         n = n + k
      end
      if n == 0 then return end
      _c.kept = _c.kept + n
      _c.components = _c.components + 1
      if _c.delivered == 0 then
         _c.delivered = 1
         pcall(function() log:always('V1629 DELIVERED #1 a work order reference taken before the restore was kept') end)
      end
   end
end

-- radiant:game_loaded: every component is restored; from here on the wrappers are the game's methods
function V._loaded()
   _loading = false
   _early = setmetatable({}, { __mode = 'k' })
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1629_fix', true) == false then
      log:always('PATCH v1629_fix SKIPPED (kill switch mods.aoc.v1629_fix=false)')
      return
   end
   local ok, err = pcall(function()
      V._install(radiant.mods.require('stonehearth.components.work_order.work_order_component'))
      radiant.events.listen_once(radiant, 'radiant:game_loaded', V._loaded)
   end)
   if ok then pcall(function() require('lib.perf_counters').register('v1629', _c) end) end
   log:always('PATCH v1629_fix %s', ok and 'INSTALLED (a work order reference taken while a save is restored is kept)'
      or ('SKIPPED err=' .. tostring(err)))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file db2afb1c
