--[[
   V-1392 A happiness category with one thought key counts its stacks without a table (kill switch v1392_fix, default
   on; server; MPGate first; live switch). Codex G-1368 point 1.

   Stock HappinessComponent:_compile_normal_thoughts (happiness_component.lua:973-1022) makes `stack_map = {}` for every
   discrete category it compiles (about 10 a second in a town), to count each thought key's stacks against max_stacks.
   In two real saves 1 195 of 1 314 and 475 of 519 such lists held at most one distinct key. The replica below is
   :973-1022 line for line with the first key's count kept in two locals; the table is made, holding that count, the
   moment a second key turns up, so every count, warning, summary entry, removed key, list and mark is the shipped one.
   A list with a thought without a key runs the original (its table index raises there).
]]

local MPGate = require 'lib.mp_gate'
local LiveSwitch = require 'lib.live_switch'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1392'))
local _installed = false
local _c = { calls = 0, tables_saved = 0, nil_key = 0, mp = 0, live_off = 0 }
V.counters = _c

local CLASS = 'stonehearth.components.happiness.happiness_component'
V.PIN = { 'stonehearth/components/happiness/happiness_component.lua', 973, 1022, '5b65bb5d:1812' }   -- release-949

-- :973-1022 with the stack count of the first key in locals
function V._replica(self, category_name, thought_summary_data, time)
   local thought_events = self._sv._thought_map[category_name]
   local updated_thought_events = {}
   local stack_map = nil
   local first_key, first_count = nil, 0
   local happiness_change = 0
   local keys_to_remove = thought_summary_data.keys_to_remove
   local thought_stacks = self._sv._thought_stacks   -- read as stock reads it (unused there too)

   for _, thought_event in ipairs(thought_events) do
      if self:_is_active_thought(thought_event, time) then
         local thought_data = self:get_thought_data_for_key(thought_event.thought_key)
         local thought_key = thought_event.thought_key

         -- keep track of stacks and only update happiness change if this stack can contribute to it
         local num_stacks
         if stack_map then
            num_stacks = stack_map[thought_key] or 0
         elseif first_key == nil or first_key == thought_key then
            num_stacks = first_count
         else
            stack_map = { [first_key] = first_count }
            num_stacks = 0
         end
         local max_stacks = thought_data.stackable and thought_data.max_stacks or 1

         if num_stacks >= max_stacks then
            self._log:warning('%s exceeded max_stacks of %d. ignoring.', thought_key, max_stacks)
         else
            num_stacks = num_stacks + 1
            if stack_map then
               stack_map[thought_key] = num_stacks
            else
               first_key, first_count = thought_key, num_stacks
            end

            happiness_change = happiness_change + thought_data.happiness_delta
         end

         -- okay to add duplicate entries for thoughts, summary will take the most recent one added
         self:_add_to_thought_summary(thought_data, thought_summary_data, thought_key,
                                       {
                                          stacks = num_stacks > 1 and num_stacks or nil,
                                          tooltip_args = thought_event.tooltip_args,
                                          end_time = thought_event.end_time
                                       })

         table.insert(updated_thought_events, thought_event)
      else
         keys_to_remove[thought_event.thought_key] = true
      end
   end
   if not stack_map then _c.tables_saved = _c.tables_saved + 1 end

   -- Update thoughts in this category. Expired thoughts will have been removed
   if next(updated_thought_events) == nil then
      updated_thought_events = nil -- clear out category if no more thoughts in that category for better clarity when debugging
   end
   self._sv._thought_map[category_name] = updated_thought_events
   self.__saved_variables:mark_changed()

   return happiness_change
end

local function _has_nil_key(list)
   if type(list) ~= 'table' then return true end
   for _, ev in ipairs(list) do
      if type(ev) ~= 'table' or ev.thought_key == nil then return true end
   end
   return false
end

function V._wrap(orig)
   return function(self, category_name, thought_summary_data, time, ...)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return orig(self, category_name, thought_summary_data, time, ...)
      end
      if not LiveSwitch.on('v1392_fix') then
         _c.live_off = _c.live_off + 1
         return orig(self, category_name, thought_summary_data, time, ...)
      end
      local sv = self._sv
      if type(sv) ~= 'table' or type(sv._thought_map) ~= 'table' or _has_nil_key(sv._thought_map[category_name]) then
         _c.nil_key = _c.nil_key + 1
         return orig(self, category_name, thought_summary_data, time, ...)
      end
      _c.calls = _c.calls + 1
      return V._replica(self, category_name, thought_summary_data, time)
   end
end

-- exposed for the offline test
function V._install(C, pin)
   pin = pin or V.PIN
   assert(type(C) == 'table', 'HappinessComponent missing')
   assert(rawget(C, '_aoc_v1392_installed') == nil, 'already patched')
   local orig = C._compile_normal_thoughts
   local ok, why = require('patches.thought_icon_guard')._matches(orig, pin)
   assert(ok, '_compile_normal_thoughts is not the pinned stock body: ' .. tostring(why))
   rawset(C, '_aoc_v1392_installed', true)
   C._compile_normal_thoughts = V._wrap(orig)
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1392_fix', true) == false then
      log:always('PATCH v1392_fix SKIPPED (kill switch mods.aoc.v1392_fix=false)')
      return
   end
   local ok, err = pcall(function() V._install(radiant.mods.require(CLASS)) end)
   if ok then
      pcall(function() require('lib.perf_counters').register('v1392', _c) end)
      LiveSwitch.register('v1392_fix', true)
   end
   log:always('PATCH v1392_fix %s', ok and 'INSTALLED (a happiness category with one thought key counts its stacks without a table)'
      or ('SKIPPED err=' .. tostring(err)))
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 899985ee
