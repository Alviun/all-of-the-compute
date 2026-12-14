--[[
   V-954 read-only census (gate v954_census, default off; server; no product change): which buff and appeal datastore
   markings carry nothing a client reads. Every mark_changed streams the whole datastore to each client (CR-225: buff
   and buffs 126/s, appeal 85/s in MP Ottoman). Counted per marking site:
     buffs   calls of every Buff method that ends in mark_changed (stonehearth buff.lua + ACE ace_buff.lua, on the live
             Buff class ACE mixes into); _update_duration_stat (ace_buff.lua:334-341) only moves the server-side
             prev_duration_time, which no client file reads (stock and ACE ui: 0 references)
     appeal  _update_effective_appeal (appeal_component.lua:329-337): the client shows effective_appeal with one
             decimal (character sheet toFixed(1)) and as an arrow; a call that leaves the one-decimal text unchanged
             and moves the value by less than 0.05 is counted as invisible; _sample_environment likewise for last_sample
     attributes  _recalculate calls whose value, effective and visible value are unchanged (it marks at :516 anyway),
             and set_attribute calls with the stored value (it marks at :328 anyway)
   One V954SUM row every 60 real seconds with totals and the game seconds covered.
]]

local V954 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v954'))
local _installed = false
local _c = { appeal = 0, appeal_invisible = 0, appeal_same_text = 0, sample = 0, sample_same_text = 0, duration_stat = 0,
             duration_stat_marked = 0, attr_recalc = 0, attr_recalc_same = 0, attr_set = 0, attr_set_same = 0, faults = 0 }
local _buff = {}   -- method -> calls
V954.counters, V954.buff = _c, _buff
local BUFF_METHODS = { 'activate', '_create_timer', '_add_stack', '_add_properties', '_update_properties_from_json',
   '_copy_data_for_client', '_create_buff', '_create_bulletin', 'remove_stack', '_set_expiration_timer', 'reduce_rank' }

local function _fmt(v) return type(v) == 'number' and string.format('%.1f', v) or tostring(v) end

local function _install()
   local Buff = radiant.mods.require('stonehearth.components.buffs.buff')
   assert(type(Buff) == 'table', 'Buff class missing')
   for _, name in ipairs(BUFF_METHODS) do
      local f = rawget(Buff, name)
      if type(f) == 'function' then
         _buff[name] = 0
         Buff[name] = function(self, ...)
            _buff[name] = _buff[name] + 1
            return f(self, ...)
         end
      end
   end
   local f_stat = rawget(Buff, '_update_duration_stat')
   assert(type(f_stat) == 'function', 'ACE Buff._update_duration_stat missing')
   Buff._update_duration_stat = function(self, ...)
      _c.duration_stat = _c.duration_stat + 1
      pcall(function()
         -- the body marks only when the entity has ACE's statistics component (:335-341)
         if self._sv._entity:get_component('stonehearth_ace:statistics') then _c.duration_stat_marked = _c.duration_stat_marked + 1 end
      end)
      return f_stat(self, ...)
   end
   local Appeal = radiant.mods.require('stonehearth.components.appeal.appeal_component')
   assert(type(Appeal) == 'table', 'AppealComponent missing')
   local f_eff, f_sample = rawget(Appeal, '_update_effective_appeal'), rawget(Appeal, '_sample_environment')
   assert(type(f_eff) == 'function' and type(f_sample) == 'function', 'appeal methods missing')
   Appeal._update_effective_appeal = function(self, ...)
      local before = self._sv.effective_appeal
      local r = { f_eff(self, ...) }
      pcall(function()
         _c.appeal = _c.appeal + 1
         local after = self._sv.effective_appeal
         if _fmt(before) == _fmt(after) then
            _c.appeal_same_text = _c.appeal_same_text + 1
            if type(before) == 'number' and type(after) == 'number' and math.abs(after - before) < 0.05 then
               _c.appeal_invisible = _c.appeal_invisible + 1
            end
         end
      end)
      return unpack(r)
   end
   Appeal._sample_environment = function(self, ...)
      local before = self._sv.last_sample
      local r = { f_sample(self, ...) }
      pcall(function()
         _c.sample = _c.sample + 1
         if _fmt(before) == _fmt(self._sv.last_sample) then _c.sample_same_text = _c.sample_same_text + 1 end
      end)
      return unpack(r)
   end
   -- attributes (CR-268): _recalculate marks at :516 even when the attribute's value trio is unchanged, and
   -- set_attribute marks at :328 after _recalculate already did, or with nothing changed
   local Attr = radiant.mods.require('stonehearth.components.attributes.attributes_component')
   assert(type(Attr) == 'table', 'AttributesComponent missing')
   local f_recalc, f_set = rawget(Attr, '_recalculate'), rawget(Attr, 'set_attribute')
   assert(type(f_recalc) == 'function' and type(f_set) == 'function', 'attribute methods missing')
   Attr._recalculate = function(self, name, ...)
      local d = self._sv._attribute_data and self._sv._attribute_data[name]
      local b1, b2, b3 = d and d.value, d and d.effective_value, d and d.user_visible_value
      local r = { f_recalc(self, name, ...) }
      pcall(function()
         _c.attr_recalc = _c.attr_recalc + 1
         if d and d.value == b1 and d.effective_value == b2 and d.user_visible_value == b3 then
            _c.attr_recalc_same = _c.attr_recalc_same + 1
         end
      end)
      return unpack(r)
   end
   Attr.set_attribute = function(self, name, value, ...)
      pcall(function()
         _c.attr_set = _c.attr_set + 1
         local d = self._sv._attribute_data and self._sv._attribute_data[name]
         if d and d.value == value then _c.attr_set_same = _c.attr_set_same + 1 end
      end)
      return f_set(self, name, value, ...)
   end
   local t0 = stonehearth.calendar:get_elapsed_time()
   radiant.set_realtime_interval('aoc v954 census', 60000, function()
      pcall(function()
         local parts = {}
         for _, name in ipairs(BUFF_METHODS) do
            if _buff[name] then parts[#parts + 1] = name .. '=' .. _buff[name] end
         end
         log:always('V954SUM game_s=%.0f appeal=%d appeal_same_text=%d appeal_invisible=%d sample=%d sample_same_text=%d duration_stat=%d duration_stat_marked=%d attr_recalc=%d attr_recalc_same=%d attr_set=%d attr_set_same=%d buff_marks=[%s]',
            stonehearth.calendar:get_elapsed_time() - t0, _c.appeal, _c.appeal_same_text, _c.appeal_invisible, _c.sample,
            _c.sample_same_text, _c.duration_stat, _c.duration_stat_marked, _c.attr_recalc, _c.attr_recalc_same, _c.attr_set,
            _c.attr_set_same, table.concat(parts, ' '))
      end)
   end)
end

function V954.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v954_census', false) ~= true then return end
   local ok, err = pcall(_install)
   log:always('PATCH v954_census %s', ok and 'INSTALLED (read-only: buff and appeal markings per site)' or ('SKIPPED err=' .. tostring(err)))
end

return V954
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 85da3be6
