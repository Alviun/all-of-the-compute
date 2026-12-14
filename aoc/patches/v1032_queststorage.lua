--[[
   V-1032 (gate v1032_fix, default on; kill switch false; server, ACE only): a quest storage's all-requirements check
   stops at the first storage that is not satisfied.

   ACE's QuestStorageComponent:_evaluate_requirements_satisfied (quest_storage_component.lua:312-330) folds
   `all_satisfied = all_satisfied and storage.satisfied` over every storage after each change. The fold only feeds
   `if all_satisfied`, so stopping at the first falsy flag gives the same branch (a truthy non-boolean flag included).
   The quantity, the bulletin row and the event are ACE's lines. Offline on ACE's real body
   (tools/tests/v1032_queststorage.test.lua). Pinned body; multiplayer latch first.
]]

local MPGate = require 'lib.mp_gate'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1032'))

local _installed = false
local _c = { calls = 0 }
V._cell_active = false
V.counters = _c

V.PIN = { 'stonehearth_ace/components/quest_storage/quest_storage_component.lua', 312, 330, '1c462961:1278' }

V._deps = {
   body_hash = function(fn) return require('patches.thought_icon_guard').body_hash(fn) end,
}

local function _pinned(fn, pin)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   local h = V._deps.body_hash(fn)
   if src:sub(-#pin[1]) == pin[1] and d.linedefined == pin[2] and d.lastlinedefined == pin[3] and h == pin[4] then return true end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(h)
end

-- quest_storage_component.lua:312-330 with the fold stopped at the first unsatisfied storage
function V.wrap(orig)
   return function(self, changed)
      if MPGate.latched() then
         return orig(self, changed)
      end
      _c.calls = _c.calls + 1
      changed.quantity = changed.entity:add_component('stonehearth:storage'):get_num_items()
      changed.satisfied = changed.quantity >= changed.requirement.quantity
      local bulletin = self._sv.bulletin
      -- :315, ACE's own guard since 0.9.6.22
      if bulletin and bulletin.add_i18n_data then
         local copied = radiant.shallow_copy(changed)
         copied.entity = nil
         copied.items_cached_class = copied.satisfied and 'fullyCached' or 'notFullyCached'
         bulletin:add_i18n_data('req_' .. changed.id, copied)
      end

      local all_satisfied = true
      for _, storage in ipairs(self._sv.storages) do
         if not storage.satisfied then
            all_satisfied = false
            break
         end
      end

      if all_satisfied then
         radiant.events.trigger(self._entity, 'stonehearth_ace:quest_storage:all_requirements_satisfied')
      end
   end
end

function V.install_on(Q)
   assert(type(Q) == 'table' and rawget(Q, '_aoc_v1032') == nil, 'class missing or already patched')
   local orig = Q._evaluate_requirements_satisfied
   local ok, why = _pinned(orig, V.PIN)
   assert(ok, '_evaluate_requirements_satisfied is not the pinned ACE body: ' .. tostring(why))
   rawset(Q, '_aoc_v1032', true)
   Q._evaluate_requirements_satisfied = V.wrap(orig)
   V._wrapped = true
end

function V.state()
   local s = {}
   for k, v in pairs(_c) do s[k] = v end
   return s
end

function V._reset()
   _installed = false
   for k in pairs(_c) do _c[k] = 0 end
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v1032_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v1032_fix', true) == false then
      log:always('PATCH v1032_fix SKIPPED (kill switch mods.aoc.v1032_fix=false)')
      return
   end
   local ok, err = pcall(function()
      V.install_on(radiant.mods.require('stonehearth_ace.components.quest_storage.quest_storage_component'))
   end)
   if ok then
      log:always('PATCH v1032_fix INSTALLED (a quest storage check stops at the first unsatisfied storage)')
   else
      log:always('PATCH v1032_fix SKIPPED err=%s', tostring(err))
   end
   pcall(function() require('lib.perf_counters').register('v1032', _c) end)
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file ec86a4e0
