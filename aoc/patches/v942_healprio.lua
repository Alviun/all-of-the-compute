--[[
   V-942 The special-attention waiter reads one number without building and sorting condition rankings (gate v942_fix,
   default on; kill switch mods.aoc.v942_fix=false). Codex G-1260 (research/performance_followups_20261102.json).

   ACE WaitForSpecialAttentionCondition:_on_buffs_changed (ai/actions/wait_for_special_attention_condition.lua:43-55;
   _on_buff_added until ACE 0.9.6.22) runs when the waiter starts thinking and on every stonehearth:buff_added and
   stonehearth:buff_removed of its entity. It asks
   healing_lib.get_highest_priority_condition (ai/lib/healing_lib.lua:74-79), which builds get_conditions_needing_cure
   (:40-72): for every special-attention category present, an array of ranks sorted descending and an entry table, then
   the entries sorted by rank * weight -- and the waiter keeps only the resulting number.

   Fix: a wrapper on the live waiter class with :43-55 line for line, except that the number comes from one pass over the
   same category snapshots (get_buffs_by_category, buff:get_rank) keeping the highest rank * weight. The value equals the
   sorted list's first highest_priority; ties do not matter because only the number is used. Any category that is empty
   or holds a rank that is not a finite number, a healing_lib function that is not ACE's body, or MP runs the original
   method (stock raises on an empty category; that stays as shipped). Utility, signal and clear transitions unchanged.
]]

local MPGate = require 'lib.mp_gate'

local V942 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v942'))
local _installed = false
local _c = { calls = 0, scalar = 0, fallback = 0, delegated_mp = 0, faults = 0 }
V942.counters = _c

local WAITER_SRC = 'stonehearth_ace/ai/actions/wait_for_special_attention_condition'
local LIB_SRC = 'stonehearth_ace/ai/lib/healing_lib'
local FALLBACK = {}
V942.FALLBACK = FALLBACK

local function _pin(fn, name, src, lo, hi)
   assert(type(fn) == 'function', name .. ' missing')
   local d = debug.getinfo(fn, 'S')
   assert(tostring(d.source):gsub('\\', '/'):find(src, 1, true) and d.linedefined == lo and d.lastlinedefined == hi,
      name .. ' is not the ACE body: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   return fn
end

-- the highest rank * weight over the special-attention categories present, nil when none; FALLBACK when a category is
-- empty or a rank is not a finite number (the shapes the stock list either throws on or orders unpredictably)
function V942.highest_priority(entity)
   local buffs = entity and entity:is_valid() and entity:get_component('stonehearth:buffs')
   if not buffs then return nil end
   local best
   for condition, weight in pairs(stonehearth.constants.healing.SPECIAL_ATTENTION_CONDITIONS) do
      local category_buffs = buffs:get_buffs_by_category(condition)
      if category_buffs then
         local hi
         for _, buff in pairs(category_buffs) do
            local r = buff:get_rank()
            if type(r) ~= 'number' or r ~= r or r == math.huge or r == -math.huge then return FALLBACK end
            if hi == nil or r > hi then hi = r end
         end
         if hi == nil or type(weight) ~= 'number' then return FALLBACK end
         local p = hi * weight
         if p ~= p or p == math.huge or p == -math.huge then return FALLBACK end
         if best == nil or p > best then best = p end
      end
   end
   return best
end

function V942._wrap(W, lib)
   assert(type(W) == 'table', 'WaitForSpecialAttentionCondition missing')
   assert(rawget(W, '_aoc_v942') == nil, 'already patched')
   local old = _pin(W._on_buffs_changed, '_on_buffs_changed', WAITER_SRC, 43, 55)
   assert(type(lib) == 'table', 'healing_lib missing')
   local hpc = _pin(lib.get_highest_priority_condition, 'get_highest_priority_condition', LIB_SRC, 74, 79)
   local cnc = _pin(lib.get_conditions_needing_cure, 'get_conditions_needing_cure', LIB_SRC, 40, 72)
   W._aoc_v942 = true
   W._aoc_v942_old = old
   W._on_buffs_changed = function(self)
      if MPGate.latched() then
         _c.delegated_mp = _c.delegated_mp + 1
         return old(self)
      end
      _c.calls = _c.calls + 1
      -- another owner of the library functions decides the number: the original method asks it
      if lib.get_highest_priority_condition ~= hpc or lib.get_conditions_needing_cure ~= cnc then
         _c.fallback = _c.fallback + 1
         return old(self)
      end
      local ok, priority = pcall(V942.highest_priority, self._entity)
      if not ok then _c.faults = _c.faults + 1 end
      if not ok or priority == FALLBACK then
         _c.fallback = _c.fallback + 1
         return old(self)
      end
      _c.scalar = _c.scalar + 1
      -- :46-54 as shipped
      self._ai:set_utility(priority or 0)
      if priority ~= self._priority then
         self._priority = priority
         if priority then
            self:_signal()
         else
            self:_clear_signal()
         end
      end
   end
end

function V942.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v942_fix', true) == false then
      log:always('PATCH v942_fix SKIPPED (kill switch mods.aoc.v942_fix=false)')
      return
   end
   local ok, err = pcall(function()
      V942._wrap(radiant.mods.require('stonehearth_ace.ai.actions.wait_for_special_attention_condition'),
         radiant.mods.require('stonehearth_ace.ai.lib.healing_lib'))
   end)
   log:always('PATCH v942_fix %s', ok and 'INSTALLED (the special-attention waiter reads the highest rank * weight in one pass; odd shapes and MP run the shipped method)'
      or ('SKIPPED err=' .. tostring(err)))
   if ok then
      pcall(function() require('lib.perf_counters').register('v942', _c) end)
   end
end

return V942
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 15acda48
