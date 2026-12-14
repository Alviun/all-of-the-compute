
local V316 = {}

local _installed = false
local _c = { rearms_enabled = 0, clears = 0 }
V316.counters = _c
V316._stock = {}

local VARIANTS = {
   { key = 'above',
     mod = 'stonehearth.ai.actions.wait_for_expendable_resource_above',
     file = 'wait_for_expendable_resource_above.lua', from = 62, to = 68 },
   { key = 'below',
     mod = 'stonehearth.ai.actions.wait_for_expendable_resource_below',
     file = 'wait_for_expendable_resource_below.lua', from = 62, to = 68 },
   { key = 'above_pct',
     mod = 'stonehearth.ai.actions.wait_for_expendable_resource_above_percentage',
     file = 'wait_for_expendable_resource_above_percentage.lua', from = 62, to = 68 },
   { key = 'below_pct',
     mod = 'stonehearth.ai.actions.wait_for_expendable_resource_below_percentage',
     file = 'wait_for_expendable_resource_below_percentage.lua', from = 61, to = 67 },
}

local function _install_one(v)
   local A = radiant.mods.require(v.mod)
   assert(type(A) == 'table', v.key .. ': klass saknas')
   assert(type(A._clear_signal) == 'function' and type(A._signal) == 'function'
      and type(A._on_resource_changed) == 'function',
      v.key .. ': metodform saknas')
   local d = debug.getinfo(A._clear_signal, 'S')
   assert(d.source:find(v.file, 1, true)
      and d.linedefined == v.from and d.lastlinedefined == v.to,
      v.key .. ': _clear_signal moved/wrapped: ' .. tostring(d.source)
      .. '@' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   assert(rawget(A, '_sperf_v316') == nil, v.key .. ': already patched')
   A._sperf_v316 = true
   V316._stock[v.key] = A._clear_signal

   A._clear_signal = function(self)
      if not self._signaled then
         return
      end
      _c.clears = _c.clears + 1
      _c.rearms_enabled = _c.rearms_enabled + 1
      self._signaled = false
      self._ai:clear_think_output()
   end
end

-- ==== Telemetry ==========================================================
local function _start_telemetry(log)
   local done = false
   local interval = nil
   interval = radiant.set_realtime_interval('v316 telemetry', 60000, function()
      if done then
         return
      end
      local sp = rawget(_G, 'aoc')
      local finished = sp and sp.benchmark_done == true
      log:always('V316COUNTERS %s clears=%d rearms_enabled=%d',
         finished and 'FINAL' or 'SUMMARY', _c.clears, _c.rearms_enabled)
      if finished then
         done = true
         if interval then
            interval:destroy()
            interval = nil
         end
      end
   end)
end

local function _drive(A, values, mk_entity, clear_body)
   local seq = {}
   local ai = {
      set_think_output = function() seq[#seq + 1] = 'set' end,
      clear_think_output = function() seq[#seq + 1] = 'clear' end,
      set_utility = function() seq[#seq + 1] = 'u' end,
   }
   local cur = { v = 0 }
   local inst = setmetatable({
      _ai = ai, _signaled = false, _resource_name = 'health',
      _value = 10, _percentage = 0.5,
      _entity = mk_entity(cur),
   }, { __index = A })
   if clear_body then
      inst._clear_signal = clear_body
   end
   for _, v in ipairs(values) do
      cur.v = v
      inst:_on_resource_changed()
   end
   return table.concat(seq, ','), inst
end

local function _run_cell(k)
   local saved_pct = radiant.entities.get_resource_percentage
   local ok, err = pcall(function()
      local function value_entity(cur)
         return { get_component = function()
            return { get_value = function() return cur.v end,
                     get_max_value = function() return 20 end }
         end }
      end
      local pct_holder = { v = 0 }
      radiant.entities.get_resource_percentage = function()
         return pct_holder.v
      end

      local FIXED = 'u,set,u,clear,u,set'
      local plan = {
         { key = 'above', leg = 'above_ok', values = { 15, 5, 15 }, pct = false },
         { key = 'below', leg = 'below_ok', values = { 5, 15, 5 }, pct = false },
         { key = 'above_pct', leg = 'above_pct_ok', values = { 0.8, 0.2, 0.8 }, pct = true },
         { key = 'below_pct', leg = 'below_pct_ok', values = { 0.2, 0.8, 0.2 }, pct = true },
      }
      for _, p in ipairs(plan) do
         local V = nil
         for _, vv in ipairs(VARIANTS) do
            if vv.key == p.key then
               V = vv
            end
         end
         local A = radiant.mods.require(V.mod)
         local seqFix, instFix
         if p.pct then
            -- Drive pct_holder from the current value.
            local seq = {}
            local ai = {
               set_think_output = function() seq[#seq + 1] = 'set' end,
               clear_think_output = function() seq[#seq + 1] = 'clear' end,
               set_utility = function() seq[#seq + 1] = 'u' end,
            }
            local inst = setmetatable({
               _ai = ai, _signaled = false, _resource_name = 'health',
               _percentage = 0.5, _entity = {},
            }, { __index = A })
            for _, x in ipairs(p.values) do
               pct_holder.v = x
               inst:_on_resource_changed()
            end
            seqFix, instFix = table.concat(seq, ','), inst
         else
            seqFix, instFix = _drive(A, p.values, value_entity, nil)
         end
         k[p.leg] = (seqFix == FIXED and instFix._signaled == true) and 1 or 0
      end

      local A = radiant.mods.require(VARIANTS[1].mod)
      local seqStock = _drive(A, { 15, 5, 15 }, value_entity, V316._stock.above)
      k.control_seen = (seqStock ~= FIXED) and 1 or 0
      k.stock_dead = (seqStock == 'u,set,u,clear,u') and 1 or 0
   end)
   radiant.entities.get_resource_percentage = saved_pct
   if not ok then
      error(err, 0)
   end
end

function V316.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v316'))

   if radiant.util.get_config('v316_fix', true) == true then
      local all_ok = true
      local first_err = nil
      for _, v in ipairs(VARIANTS) do
         local ok, err = pcall(_install_one, v)
         if not ok then
            all_ok = false
            first_err = first_err or err
         end
      end
      log:always('PATCH v316_fix %s%s',
         all_ok and 'INSTALLED (waiter rearm on clear, 4 variants)' or 'SKIPPED',
         all_ok and '' or (' err=' .. tostring(first_err)))
   else
      log:always('PATCH v316_fix SKIPPED (kill switch)')
   end

   if radiant.util.get_config('v316_telemetry', false) == true then
      _start_telemetry(log)
   end

   if radiant.util.get_config('v316_cell', false) == true then
      local nonce = tostring(radiant.util.get_config('v316_nonce', 'none'))
      radiant.set_realtime_timer('v316 cell start', 25000, function()
         local k = { above_ok = -1, below_ok = -1, above_pct_ok = -1,
                     below_pct_ok = -1, control_seen = -1, stock_dead = -1,
                     err = 0 }
         local okc, errc = pcall(_run_cell, k)
         if not okc then
            k.err = k.err + 1
            log:always('V316CELL korfel: %s', tostring(errc))
         end
         log:always('V316CELL RESULT nonce=%s schema=1 above_ok=%d below_ok=%d above_pct_ok=%d below_pct_ok=%d control_seen=%d stock_dead=%d err=%d',
            nonce, k.above_ok, k.below_ok, k.above_pct_ok, k.below_pct_ok,
            k.control_seen, k.stock_dead, k.err)
      end)
   end
end

return V316
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 72c8ba1d
