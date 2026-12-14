
local V238 = {}

local _installed = false
local _c = { max_calls_saved = 0, fresh_max_calls = 0, v246_modifies = 0 }
V238.counters = _c

-- Injectable dependency seam. Avoid tail calls for M8 attribution.
V238._dep_suspended = function(entity)
   local s = radiant.entities.is_entity_suspended(entity)
   return s
end

local function _get_class()
   local EX = radiant.mods.require('stonehearth.components.expendable_resources.expendable_resources_component')
   assert(type(EX) == 'table', 'ExpendableResourcesComponent saknas')
   return EX
end

local function _guard(fn, file, from, to, name)
   local d = debug.getinfo(fn, 'S')
   assert(d.short_src:find(file, 1, true)
      and d.linedefined == from and d.lastlinedefined == to,
      name .. ' moved/wrapped: ' .. tostring(d.short_src)
      .. '@' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
end

local function _install_v238(EX)
   _guard(EX._on_limits_changed, 'expendable_resources_component', 111, 161, '_on_limits_changed')
   V238._stock_limits = EX._on_limits_changed

   EX._on_limits_changed = function(self, e)
      self._restoring = false

      local changed_attribute = e.name

      for resource_name, data in pairs(self._resource_data) do
         local min_attribute = data.min.linked_attribute
         local max_attribute = data.max.linked_attribute
         local value = self._resources[resource_name]
         local changed = false
         local have_fresh_max = false
         local fresh_max

         if min_attribute == changed_attribute then
            local min = self:_get_and_update_min_value(resource_name)
            if min and value < min then
               value = min
               changed = true
            end
         end

         if max_attribute == changed_attribute then
            local old_max = self._sv._cached_max[resource_name] or value
            local max = self:_get_and_update_max_value(resource_name)
            fresh_max = max
            have_fresh_max = true
            if max then
               if max > old_max then
                  -- If the max increased, scale the old value
                  value = value * (max / old_max)
               end

               if value > max then
                  value = max
               end
            end

            changed = true
         end

         if changed then
            local max
            if have_fresh_max then
               max = fresh_max
               _c.max_calls_saved = _c.max_calls_saved + 1
            else
               max = self:_get_and_update_max_value(resource_name)
               _c.fresh_max_calls = _c.fresh_max_calls + 1
            end
            local percentage = self:_calculate_percentage(value, max)

            self._resources[resource_name] = value
            self._resource_percentages[resource_name] = percentage
            self:_trigger_resource_changed_events(resource_name)
            self.__saved_variables:mark_changed()
         end
      end
   end
end

local function _set_body(self, resource_name, value, source)
   local min = self:_get_and_update_min_value(resource_name)
   local max = self:_get_and_update_max_value(resource_name)
   local old_value = self._resources[resource_name]
   local new_value = value

   if min then
      new_value = math.max(new_value, min)
   end

   if max then
      new_value = math.min(new_value, max)
   end

   if old_value == new_value then
      return false
   end

   local percentage = self:_calculate_percentage(new_value, max)

   self._resources[resource_name] = new_value
   self._resource_percentages[resource_name] = percentage

   self:_trigger_resource_changed_events(resource_name, source)
   self.__saved_variables:mark_changed()
   return true
end
V238._set_body = _set_body

local function _install_v246(EX)
   assert(rawget(_G, 'stonehearth_ace') ~= nil, 'ACE absent')
   _guard(EX.set_value, 'ace_expendable_resources_component', 3, 33, 'set_value')
   _guard(EX.modify_value, 'ace_expendable_resources_component', 36, 57, 'modify_value')
   V238._stock_set = EX.set_value
   V238._stock_modify = EX.modify_value

   EX.set_value = function(self, resource_name, value, source)
      if V238._dep_suspended(self._entity) then
         return false
      end
      return _set_body(self, resource_name, value, source)
   end

   EX.modify_value = function(self, resource_name, change, source)
      if V238._dep_suspended(self._entity) then
         return nil
      end

      -- Retain the stock validity fallback even though callers should validate
      -- the entity first.
      if not self._resource_data then
         -- Missing resource tuning usually indicates a destroyed component.
         return nil
      end

      local old_value = self._resources[resource_name]
      if not old_value then
         return nil
      end

      _c.v246_modifies = _c.v246_modifies + 1
      local new_value = old_value + change
      _set_body(self, resource_name, new_value, source)

      return self:get_value(resource_name)
   end
end

-- ==== Telemetry ==========================================================
local function _start_telemetry(log)
   local done = false
   local interval = nil
   interval = radiant.set_realtime_interval('v238 telemetry', 60000, function()
      if done then
         return
      end
      local sp = rawget(_G, 'aoc')
      local finished = sp and sp.benchmark_done == true
      log:always('V238COUNTERS %s max_saved=%d fresh_max=%d v246_modifies=%d',
         finished and 'FINAL' or 'SUMMARY',
         _c.max_calls_saved, _c.fresh_max_calls, _c.v246_modifies)
      if finished then
         done = true
         if interval then
            interval:destroy()
            interval = nil
         end
      end
   end)
end

-- ==== Cell ================================================================
local function _mk_ex(EX, marks, events, limits)
   return setmetatable({
      _sv = { _cached_max = {}, _cached_min = {} },
      _resources = { hp = 50 },
      _resource_percentages = {},
      _resource_data = { hp = { min = { linked_attribute = 'min_hp' },
                               max = { linked_attribute = 'max_hp' } } },
      _entity = { get_component = function() return nil end,
                  is_valid = function() return true end },
      __saved_variables = { mark_changed = function() marks.n = marks.n + 1 end },
      _trigger_resource_changed_events = function(self, rn, src)
         events[#events + 1] = rn .. ':' .. tostring(src)
      end,
      _get_value_limit = function(self, rn, limit_name)
         return limits[limit_name]
      end,
   }, { __index = EX })
end

local function _state_digest(f, marks, events)
   return string.format('v=%s p=%s cmax=%s cmin=%s marks=%d ev=%s',
      tostring(f._resources.hp), tostring(f._resource_percentages.hp),
      tostring(f._sv._cached_max.hp), tostring(f._sv._cached_min.hp),
      marks.n, table.concat(events, ','))
end

local function _run_cell(k)
   local EX = _get_class()

   -- ==== V-238 =============================================================
   if V238._stock_limits then
      local stock = V238._stock_limits
      -- LEG 1: parity matrix: maximum increase, maximum decrease, minimum only, and nil maximum.
      local cases = {
         { name = 'max_up',   ev = 'max_hp', limits = { max = 200 }, pre_max = 100 },
         { name = 'max_down', ev = 'max_hp', limits = { max = 40 },  pre_max = 100 },
         { name = 'min_only', ev = 'min_hp', limits = { min = 60, max = 120 } },
         { name = 'max_nil',  ev = 'max_hp', limits = {} },
      }
      local parity_ok = true
      for _, case in ipairs(cases) do
         local mS, eS = { n = 0 }, {}
         local mP, eP = { n = 0 }, {}
         local fS = _mk_ex(EX, mS, eS, case.limits)
         local fP = _mk_ex(EX, mP, eP, case.limits)
         if case.pre_max then
            fS._sv._cached_max.hp = case.pre_max
            fP._sv._cached_max.hp = case.pre_max
         end
         fS._on_limits_changed = stock
         fS:_on_limits_changed({ name = case.ev })
         fP:_on_limits_changed({ name = case.ev })
         if _state_digest(fS, mS, eS) ~= _state_digest(fP, mP, eP) then
            parity_ok = false
         end
      end
      k.limits_parity = parity_ok and 1 or 0

      local function count_max(body, ev, limits)
         local m, e = { n = 0 }, {}
         local f = _mk_ex(EX, m, e, limits)
         local n = { c = 0 }
         local real = EX._get_and_update_max_value
         f._get_and_update_max_value = function(self, rn, ig)
            n.c = n.c + 1
            return real(self, rn, ig)
         end
         f._on_limits_changed = body
         f:_on_limits_changed({ name = ev })
         return n.c
      end
      k.max_call_count = (count_max(EX._on_limits_changed, 'max_hp', { max = 90 }) == 1
         and count_max(stock, 'max_hp', { max = 90 }) == 2
         and count_max(EX._on_limits_changed, 'min_hp', { min = 60 }) == 1
         and count_max(stock, 'min_hp', { min = 60 }) == 1) and 1 or 0
   end

   -- ==== V-246 =============================================================
   if V238._stock_set then
      local stock_set, stock_modify = V238._stock_set, V238._stock_modify
      local saved_dep = V238._dep_suspended

      V238._dep_suspended = function() return true end
      local m3, e3 = { n = 0 }, {}
      local f3 = _mk_ex(EX, m3, e3, { max = 100 })
      local r_set = f3:set_value('hp', 80)
      local r_mod = f3:modify_value('hp', 10)
      k.suspended = (r_set == false and r_mod == nil and m3.n == 0
         and #e3 == 0 and f3._resources.hp == 50) and 1 or 0

      -- LEG 4: compare active set, modify, and no-change paths with stock.
      V238._dep_suspended = function() return false end
      local mS, eS = { n = 0 }, {}
      local mP, eP = { n = 0 }, {}
      local fS = _mk_ex(EX, mS, eS, { min = 10, max = 100 })
      local fP = _mk_ex(EX, mP, eP, { min = 10, max = 100 })
      fS.set_value = stock_set
      fS.modify_value = stock_modify
      local retS = {}
      local retP = {}
      local function seq(f, out)
         out[#out + 1] = tostring(f:set_value('hp', 80, 'src1'))
         out[#out + 1] = tostring(f:modify_value('hp', 40, 'src2'))   -- Clamped to maximum.
         out[#out + 1] = tostring(f:modify_value('hp', 0, 'src3'))    -- no-change
         out[#out + 1] = tostring(f:modify_value('saknas', 5))        -- Missing resource.
         out[#out + 1] = tostring(f:set_value('hp', -50))             -- Clamped to minimum.
      end
      seq(fS, retS)
      seq(fP, retP)
      k.v246_parity = (table.concat(retS, '|') == table.concat(retP, '|')
         and _state_digest(fS, mS, eS) == _state_digest(fP, mP, eP)) and 1 or 0

      local n = { c = 0 }
      V238._dep_suspended = function() n.c = n.c + 1; return false end
      local m5, e5 = { n = 0 }, {}
      local f5 = _mk_ex(EX, m5, e5, { max = 100 })
      f5:modify_value('hp', 5)
      local fix_checks = n.c
      local m6, e6 = { n = 0 }, {}
      local f6 = _mk_ex(EX, m6, e6, { max = 100 })
      local sets = { c = 0 }
      f6.set_value = function(self, rn, v, src)
         sets.c = sets.c + 1
         return _set_body(self, rn, v, src)
      end
      f6:modify_value('hp', 5)
      local fix_inner_sets = sets.c
      f6._resources.hp = 50
      f6.modify_value = stock_modify
      f6:modify_value('hp', 5)
      k.v246_checks = (fix_checks == 1 and fix_inner_sets == 0 and sets.c == 1) and 1 or 0

      V238._dep_suspended = saved_dep
   end
end

function V238.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v238'))
   local EX_ok, EX = pcall(_get_class)
   if not EX_ok then
      log:always('PATCH v238_fix SKIPPED err=%s', tostring(EX))
      return
   end

   if radiant.util.get_config('v238_fix', true) == true then
      local ok, err = pcall(_install_v238, EX)
      log:always('PATCH v238_fix %s%s',
         ok and 'INSTALLED (single max lookup per limit change)' or 'SKIPPED',
         ok and '' or (' err=' .. tostring(err)))
   else
      log:always('PATCH v238_fix SKIPPED (kill switch)')
   end

   if rawget(_G, 'stonehearth_ace') == nil then
      log:always('PATCH v246_fix SKIPPED (ACE absent)')
   elseif radiant.util.get_config('v246_fix', true) == true then
      local ok, err = pcall(_install_v246, EX)
      log:always('PATCH v246_fix %s%s',
         ok and 'INSTALLED (single suspension check per modify)' or 'SKIPPED',
         ok and '' or (' err=' .. tostring(err)))
   else
      log:always('PATCH v246_fix SKIPPED (kill switch)')
   end

   if radiant.util.get_config('v238_telemetry', false) == true then
      _start_telemetry(log)
   end

   if radiant.util.get_config('v238_cell', false) == true then
      local nonce = tostring(radiant.util.get_config('v238_nonce', 'none'))
      radiant.set_realtime_timer('v238 cell start', 25000, function()
         local k = { limits_parity = -1, max_call_count = -1, suspended = -1,
                     v246_parity = -1, v246_checks = -1, err = 0 }
         local okc, errc = pcall(_run_cell, k)
         if not okc then
            k.err = k.err + 1
            log:always('V238CELL korfel: %s', tostring(errc))
         end
         log:always('V238CELL RESULT nonce=%s schema=1 limits_parity=%d max_call_count=%d suspended=%d v246_parity=%d v246_checks=%d err=%d',
            nonce, k.limits_parity, k.max_call_count, k.suspended,
            k.v246_parity, k.v246_checks, k.err)
      end)
   end
end

return V238
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file b2ee6166
