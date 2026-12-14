--[[
   V-976 (a sickness rest that did not end when the patient was already well at its start) is retired: ACE 0.9.6.22's
   RunRestEffect:run asks _on_status_changed itself before its loop (ace_run_rest_effect_action.lua:14). The file keeps
   its name and holds V-1012, which works on that same completion test.

   V-1012 (gate v1012_fix, default on; kill switch mods.aoc.v1012_fix=false; MPGate first; ACE only): the
   completion test only asks whether healing_lib.get_conditions_needing_cure (ai/lib/healing_lib.lua:40-72) returns an
   empty list, at the start of the rest and on every health and buff_removed event of a resting patient, and that
   helper builds a rank list and an entry per condition and sorts both. With the gate on, _on_status_changed is
   :22-36 line for line with the list replaced by its emptiness, read in one pass with the helper's own reads in the
   helper's order (buffs component, each category's buffs, every rank); V976.well asks the same. Only while the helper
   is the pinned ACE body. An empty category, a rank or weight that is not a finite number, or any fault asks the
   helper itself, so what it raises stays; the health read stays before the condition read.
]]

local MPGate = require 'lib.mp_gate'

local V976 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v976'))
local _installed = false
local _c = { v1012_bool = 0, v1012_list = 0, v1012_mp = 0 }
V976.counters = _c
V976._cell_active = false   -- set by cells; V-1012 has no receipt to protect
V976._v1012 = nil   -- V-1012: { lib = healing_lib, cnc = its pinned get_conditions_needing_cure } once installed

local CLASS = 'stonehearth.ai.actions.health.run_rest_effect_action'
local SRC = 'stonehearth_ace/monkey_patches/ace_run_rest_effect_action.lua'
local PINS = {
   _on_status_changed = { SRC, 22, 36, 'b4a92066:696' },
}

local function _matches(fn, pin)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or d.short_src or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   local h = require('patches.thought_icon_guard').body_hash(fn)
   if src:sub(-#pin[1]) == pin[1] and d.linedefined == pin[2] and d.lastlinedefined == pin[3] and h == pin[4] then return true end
   return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(h)
end

local LIB_PIN = { 'stonehearth_ace/ai/lib/healing_lib.lua', 40, 72, 'fab0899b:1726' }   -- ACE 0.9.6.22
local FALLBACK = {}

local function _finite(x)
   return type(x) == 'number' and x == x and x ~= math.huge and x ~= -math.huge
end

-- V-1012: "is the list of healing_lib.get_conditions_needing_cure (:40-72) empty", with its reads in its order and
-- none of its rank lists, entries or sorts. FALLBACK where the helper raises or its sorts are not defined: an empty
-- category (:61 multiplies a nil rank), a rank or a weight that is not a finite number.
local function _none(entity)
   local buffs = entity and entity:is_valid() and entity:get_component('stonehearth:buffs')
   if not buffs then return true end
   local none = true
   for condition, rest_priority in pairs(stonehearth.constants.healing.SPECIAL_ATTENTION_CONDITIONS) do
      local category_buffs = buffs:get_buffs_by_category(condition)
      if category_buffs then
         local ranked = false
         for _, buff in pairs(category_buffs) do
            if not _finite(buff:get_rank()) then return FALLBACK end
            ranked = true
         end
         if not ranked or not _finite(rest_priority) then return FALLBACK end
         none = false
      end
   end
   return none
end

-- `not next(lib.get_conditions_needing_cure(entity))`; the helper itself answers every shape _none does not certify
function V976.none_needing_cure(entity, lib)
   local ok, none = pcall(_none, entity)
   if ok and none ~= FALLBACK then
      _c.v1012_bool = _c.v1012_bool + 1
      return none
   end
   _c.v1012_list = _c.v1012_list + 1
   return not next(lib.get_conditions_needing_cure(entity))
end

-- :24-29, the completion test of _on_status_changed
function V976.well(entity)
   local healing_lib = require 'stonehearth_ace.ai.lib.healing_lib'
   local percentage = radiant.entities.get_health_percentage(entity)
   local bool = V976._v1012
   if bool ~= nil and healing_lib.get_conditions_needing_cure == bool.cnc then
      local none = V976.none_needing_cure(entity, healing_lib)
      return percentage >= stonehearth.constants.health.STOP_RESTING_PERCENTAGE and none
   end
   local conditions = healing_lib.get_conditions_needing_cure(entity)
   return percentage >= stonehearth.constants.health.STOP_RESTING_PERCENTAGE and not next(conditions)
end

-- V-1012: _on_status_changed becomes :22-36 with the list's emptiness, on its own pins (the method and the helper);
-- lib is ACE's healing_lib module, the table the ACE body reads.
function V976._install_bool(C, lib)
   assert(type(C) == 'table', 'RunRestEffect missing')
   assert(rawget(C, '_aoc_v1012') == nil, 'already patched')
   assert(type(lib) == 'table', 'healing_lib missing')
   local cnc = lib.get_conditions_needing_cure
   local okL, whyL = _matches(cnc, LIB_PIN)
   assert(okL, 'get_conditions_needing_cure is not the pinned ACE body: ' .. tostring(whyL))
   local osc = rawget(C, '_on_status_changed')
   local okS, whyS = _matches(osc, PINS._on_status_changed)
   assert(okS, '_on_status_changed is not the pinned ACE body: ' .. tostring(whyS))
   C._aoc_v1012 = true
   V976._v1012 = { lib = lib, cnc = cnc }
   C._on_status_changed = function(self)
      if MPGate.latched() then
         _c.v1012_mp = _c.v1012_mp + 1
         return osc(self)
      end
      -- another owner of the helper decides the list: the ACE body asks it
      if lib.get_conditions_needing_cure ~= cnc then
         _c.v1012_list = _c.v1012_list + 1
         return osc(self)
      end
      -- :23-35 as shipped
      if not self._signaled then
         local percentage = radiant.entities.get_health_percentage(self._entity)
         -- no health share to compare: the ACE body raises its own error at :27
         if type(percentage) ~= 'number' then return osc(self) end
         local none = V976.none_needing_cure(self._entity, lib)

         if percentage >= stonehearth.constants.health.STOP_RESTING_PERCENTAGE and none then
            self._signaled = true
            self:_destroy_status_unchanged_timer()
         else
            self:_create_status_unchanged_timer()
         end
      end
   end
end

function V976.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   local okB = false
   if radiant.util.get_config('v1012_fix', true) == false then
      log:always('PATCH v1012_fix SKIPPED (kill switch mods.aoc.v1012_fix=false)')
   else
      local errB
      okB, errB = pcall(function()
         assert(rawget(_G, 'stonehearth_ace'), 'ACE not present')
         V976._install_bool(radiant.mods.require(CLASS), radiant.mods.require('stonehearth_ace.ai.lib.healing_lib'))
      end)
      log:always('PATCH v1012_fix %s', okB and 'INSTALLED (the rest completion test asks whether any condition needs cure in one pass, without rank lists and sorts; odd shapes and MP ask the shipped helper)'
         or ('SKIPPED err=' .. tostring(errB)))
   end
   if okB then pcall(function() require('lib.perf_counters').register('v976', _c) end) end
end

return V976
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file f3ddfe97
