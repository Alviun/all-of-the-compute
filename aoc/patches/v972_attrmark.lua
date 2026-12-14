--[[
   V-972 Attribute updates that change nothing send no dirty mark (gate v972_fix, default on since its fix/control
   cells c138; kill switch mods.aoc.v972_fix=false; server, MPGate first; installs after V-372, which pins
   set_attribute, and after V-565, whose _recalculate replica carries the second part).

   Every dirty mark makes the datastore send its public data to the clients again (the cost V-954's census measured in
   MP: attributes about 38 marks/s in Ottoman). Stock AttributesComponent:set_attribute (attributes_component.lua:305-331)
   marks at its end in every call (:328), although a changed value already marks through _recalculate and an unchanged
   one changed nothing; _recalculate (:421-517, V-565's replica) marks even when value, effective value and shown value
   come out as before.

   Fix: (1) set_attribute is the same body (pinned) without the unconditional mark; (2) V-565's replica skips its mark
   when the trio is unchanged (V565.skip_unchanged_mark, set here; without V-565 installed only part 1 runs). The public
   entry is rebuilt from that trio, dependencies mark for themselves, the attribute_changed events are untouched, and the
   datastore is saved whole either way (R-945). Appeal's sub-decimal changes are not part of this fix (they move the
   arrow on the character sheet; Alviun's word first).
]]

local MPGate = require 'lib.mp_gate'

local V972 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v972'))
local _installed = false
local _c = { sets = 0, set_unchanged = 0, mp = 0 }
V972.counters = _c

local CLASS = 'stonehearth.components.attributes.attributes_component'
local PIN = { 'stonehearth/components/attributes/attributes_component.lua', 305, 331, '7bc40365:888' }

local function _matches(fn, pin)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or d.short_src or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   local h = require('patches.thought_icon_guard').body_hash(fn)
   if src:sub(-#pin[1]) == pin[1] and d.linedefined == pin[2] and d.lastlinedefined == pin[3] and h == pin[4] then return true end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(h)
end

-- attributes_component.lua:305-331 without the unconditional mark at :328
function V972._set_attribute(self, name, value)
   local is_new_attribute = false
   local attribute_data = self._sv._attribute_data[name]
   if not attribute_data then
      attribute_data = {
         type = 'basic',
         value = 0,
         private = false,
      }
      self._sv._attribute_data[name] = attribute_data
      is_new_attribute = true
   else
      --If it already exists, just make sure it's not derived
      assert(attribute_data.type ~='derived', 'cannot set value for derived attribute')
      assert(not attribute_data.private, 'cannot set value for private attribute')
   end

   if value ~= attribute_data.value or is_new_attribute then
      attribute_data.value = value
      attribute_data.effective_value = nil
      attribute_data.user_visible_value = nil
      self:_recalculate(name)
   else
      _c.set_unchanged = _c.set_unchanged + 1
   end

   return self
end

function V972._install(C, V565)
   assert(type(C) == 'table', 'AttributesComponent missing')
   assert(rawget(C, '_aoc_v972') == nil, 'already patched')
   local orig = rawget(C, 'set_attribute')
   local ok, why = _matches(orig, PIN)
   assert(ok, 'set_attribute is not the pinned stock body: ' .. tostring(why))
   C._aoc_v972 = true
   C.set_attribute = function(self, name, value)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return orig(self, name, value)
      end
      _c.sets = _c.sets + 1
      return V972._set_attribute(self, name, value)
   end
   local part2 = type(V565) == 'table' and rawget(C, '_aoc_v565') == true and V565.orig ~= nil
   if part2 then V565.skip_unchanged_mark = true end
   return part2
end

function V972.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v972_fix', true) == false then
      log:always('PATCH v972_fix SKIPPED (kill switch mods.aoc.v972_fix=false)')
      return
   end
   local part2
   local ok, err = pcall(function()
      part2 = V972._install(radiant.mods.require(CLASS), require('patches.v565_visibleclamp'))
   end)
   if ok then pcall(function() require('lib.perf_counters').register('v972', _c) end) end
   log:always('PATCH v972_fix %s', ok and ('INSTALLED (unchanged attribute updates send no dirty mark; recalculation part '
      .. (part2 and 'on' or 'off: V-565 not installed') .. ')') or ('SKIPPED err=' .. tostring(err)))
end

return V972
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file c37aa594
