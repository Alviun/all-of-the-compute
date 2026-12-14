--[[
   V-873 (V-849's fix; gate v873_fix, default on; kill switch mods.aoc.v873_fix=false; SP only via lib.mp_gate). A
   citizen's appeal sample marks the appeal component changed only when the sampled value changed.

   Cost. Stock AppealComponent:_sample_environment (appeal_component.lua:294-309) runs whenever a citizen moved at least
   MIN_DISTANCE_BETWEEN_APPEAL_SAMPLES and always ends in `self._sv.last_sample = aggregate_appeal` plus
   `self.__saved_variables:mark_changed()`: the component's saved variables (preferences, discovered flags, the sample
   and the effective appeal) are then serialized and sent to every client again. On Ottoman 2 863 samples a minute,
   35 % of them identical to the citizen's previous sample (V-849 census, cells_fix_20261027_205146).

   Fix. A replica of the stock body in which only those two lines run when the new value differs from the stored one.
   An identical sample stores nothing new, so the saved state, the effective appeal (read from _sv.last_sample) and
   every client view stay what they were; preferences still reveal through their own mark (_reveal_item_preference)
   and the subject refresh is stock. Installed only on the stock body at its pinned span; MP runs stock.
]]

local MPGate = require 'lib.mp_gate'

local V873 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v873'))
local _installed = false
local _c = { samples = 0, marks = 0, skipped = 0, mp = 0, delivered = 0 }
V873.counters = _c
V873._cell_active = false

local PIN = { file = 'components/appeal/appeal_component.lua', from = 294, to = 309 }

function V873._wrap(orig)
   return function(self)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return orig(self)
      end
      _c.samples = _c.samples + 1
      -- stock :295-308; only the store and mark are conditional
      local aggregate_appeal, items = self:get_local_appeal()
      self:_check_and_reveal_preferences(items)
      if self._sv.last_sample ~= aggregate_appeal then
         self._sv.last_sample = aggregate_appeal
         self.__saved_variables:mark_changed()
         _c.marks = _c.marks + 1
      else
         _c.skipped = _c.skipped + 1
         if _c.delivered == 0 and not V873._cell_active then
            _c.delivered = 1
            pcall(function() log:always('V873 DELIVERED #1 an unchanged appeal sample did not mark the appeal component changed') end)
         end
      end

      -- Refresh conversation subjects.
      local subjects = self._entity:get_component('stonehearth:subject_matter')
      if subjects then
         for _, item in ipairs(items) do
            if not self._recently_seen_entities[item:get_id()] then
               subjects:add_subject(item:get_uri())
            end
         end
      end
   end
end

local function _install()
   local AC = radiant.mods.require('stonehearth.components.appeal.appeal_component')
   assert(type(AC) == 'table', 'AppealComponent missing')
   assert(rawget(AC, '_aoc_v873') == nil and rawget(AC, '_aoc_v849') == nil, 'already patched')
   local orig = rawget(AC, '_sample_environment')
   assert(type(orig) == 'function', '_sample_environment missing')
   local d = debug.getinfo(orig, 'S')
   local src = tostring(d.source):gsub('\\', '/')
   assert(src:sub(-#PIN.file) == PIN.file and d.linedefined == PIN.from and d.lastlinedefined == PIN.to,
      '_sample_environment is not the stock body: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined))
   rawset(AC, '_aoc_v873', true)
   rawset(AC, '_sample_environment', V873._wrap(orig))
end

function V873.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v873_fix', true) == false then
      log:always('PATCH v873_fix SKIPPED (kill switch mods.aoc.v873_fix=false)')
      return
   end
   local ok, err = pcall(_install)
   if not ok then
      log:always('PATCH v873_fix SKIPPED (fault: %s)', tostring(err))
      return
   end
   pcall(function() require('lib.perf_counters').register('v873', _c) end)
   log:always('PATCH v873_fix INSTALLED (an appeal sample marks the appeal component changed only when its value changed; MP keeps stock)')
end

return V873
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file a2ccff6a
