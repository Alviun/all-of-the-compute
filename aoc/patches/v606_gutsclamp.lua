--[[
   V-606 (gate v606_fix, default ON since 2026-09-11 after the batch142-144 fix/control cells; kill switch
   mods.aoc.v606_fix=false; blue contract 2026-09-11): ACE's bed-knockout transition
   normal -> recuperating (ace_incapacitation_component.lua:90-135) computes the guts
   subtraction for a Master Survivalist with a non-positive modifier as
   `math.max(1 + additive_guts_subtraction_modifier)` (:112, ONE argument), so a stamina tonic
   modifier of -2 subtracts -1 and the knocked-out hearthling GAINS guts. The ground branch
   (:71) and the no-perk branch clamp to at least 1.

   Fix: a wrapper on AceIncapacitationComponent._declare_state_transitions (:41-136). The
   shipped body runs once; then the normal -> recuperating transition it registered is
   certified as exactly the ACE closure (:90-135) and replaced by a line-by-line replica
   whose :112 line uses `math.max(1, math.floor((modifier + 0.5)))`, the ground branch's own
   clamp. Every other transition keeps its identity; an unknown post-install shape keeps the
   original transition and logs one SKIP row; errors from the shipped body propagate and
   nothing is re-run. MPGate.latched() is the first branch of the wrapper AND of the replica
   (a late multiplayer latch runs the captured shipped closure). The state machine's
   transition table is transient (rebuilt in post_activate on new game and load), so nothing
   is written to a save. One bounded `V606 DELIVERED #1` receipt the first time a natural bed
   knockout subtracts a different amount than the shipped formula would have.
]]

local MPGate = require 'lib.mp_gate'

local V606 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v606'))
local _installed = false
local _c = { declares = 0, certified = 0, shape_skips = 0, attempts = 0, transitions = 0, corrected = 0, cell_corrected = 0, delegated_late_mp = 0, delivered = 0, err = 0 }
V606.counters = _c
V606._cell_active = false

local GUTS_RESOURCE_NAME = 'guts'
local ADDITIVE_GUTS_SUBTRACTION_MODIFIER_ATTRIBUTE = 'additive_guts_subtraction_modifier'
local NORMAL, RECUPERATING = 'normal', 'recuperating'
local SRC = 'ace_incapacitation_component'

local function _pin(fn, name, src, lo, hi)
   assert(type(fn) == 'function', name .. ' missing')
   local d = debug.getinfo(fn, 'S')
   assert(d.short_src:find(src, 1, true) and d.linedefined == lo and d.lastlinedefined == hi,
      name .. ' drifted: ' .. tostring(d.short_src) .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined))
   return fn
end

-- Line-by-line replica of the ACE closure registered at :90-135 for `comp` (the component
-- instance the shipped closure closed over). `old_fn` is that shipped closure, run instead
-- when the multiplayer gate latched after install.
function V606._make_transition(comp, old_fn)
   return function()
      if MPGate.latched() then
         _c.delegated_late_mp = _c.delegated_late_mp + 1
         return old_fn()
      end
      local entity = comp._entity

      entity:get_component('mob'):set_has_free_will(false)

      radiant.entities.add_buff(entity, 'stonehearth:buffs:incapacitated')

      -- set guts to 75%
      -- (ACE) Add some flexbility for some possible "guts" altering modifiers to be supported; subtraction limited to a value between 1 and max_guts-1 (23 with default base human values)
      local expendable_resource_component = entity:get_component('stonehearth:expendable_resources')
      local attributes_component = entity:get_component('stonehearth:attributes')
      local guts_value = expendable_resource_component:get_value(GUTS_RESOURCE_NAME)
      local additive_guts_subtraction_modifier = attributes_component:get_attribute(ADDITIVE_GUTS_SUBTRACTION_MODIFIER_ATTRIBUTE) or 0
      local ic_data = radiant.entities.get_entity_data(entity, 'stonehearth:incapacitate_data')

      local initial_subtraction = 1
      local shipped_subtraction = nil   -- V-606: the shipped :112 value in the corrected branch, receipt bookkeeping only

      if radiant.entities.has_job_perk(entity, 'trapper_master_survivalist') then
         -- (ACE) Trapper perk will also half the modifiers, but only if they're positive (negative modifiers are a buff)
         if additive_guts_subtraction_modifier > 0 then
            initial_subtraction = math.max(1, math.floor((additive_guts_subtraction_modifier + 0.5) / 2))
         else
            initial_subtraction = math.max(1, math.floor((additive_guts_subtraction_modifier + 0.5)))   -- V-606: shipped :112 is math.max(1 + modifier)
            shipped_subtraction = math.max(1 + additive_guts_subtraction_modifier)
         end
      else
         initial_subtraction = math.max(1, (ic_data.on_incapacitate_guts_subtraction or 1) + additive_guts_subtraction_modifier)
      end

      initial_subtraction = math.min(initial_subtraction, guts_value - 1)

      -- The attempt is counted before any mutation; the outcome counters and the receipt move
      -- only after the last statement of the transition returned (G-911: a receipt logged
      -- before modify_value credited a transition that then threw). A throw anywhere below
      -- propagates as shipped and leaves no completed receipt and no replay.
      _c.attempts = _c.attempts + 1
      local corrected_now = shipped_subtraction ~= nil and math.min(shipped_subtraction, guts_value - 1) ~= initial_subtraction

      expendable_resource_component:modify_value(GUTS_RESOURCE_NAME,  -(initial_subtraction))

      radiant.events.trigger_async(entity, 'stonehearth:entity:became_incapacitated', { entity = entity })

      comp:_drop_equipment()

      radiant.entities.add_buff(entity, 'stonehearth:buffs:recuperating')
      radiant.entities.remove_buff(entity, 'stonehearth:buffs:incapacitated')

      _c.transitions = _c.transitions + 1
      if corrected_now then
         if V606._cell_active then
            _c.cell_corrected = _c.cell_corrected + 1
         else
            _c.corrected = _c.corrected + 1
            if _c.delivered == 0 then
               _c.delivered = 1
               log:always('V606 DELIVERED #1 (bed knockout with perk and modifier %s: guts subtraction %s instead of the shipped %s; transition completed)',
                  tostring(additive_guts_subtraction_modifier), tostring(initial_subtraction), tostring(math.min(shipped_subtraction, guts_value - 1)))
            end
         end
      end
   end
end

-- After the shipped declaration ran on `sm`: certify the normal -> recuperating transition
-- as the ACE closure and replace that slot only. Throws describe the shape that stopped it.
function V606._certify_and_replace(comp, sm)
   local ft = rawget(sm, '_full_transitions')
   local row = type(ft) == 'table' and ft[NORMAL] or nil
   local fn = type(row) == 'table' and row[RECUPERATING] or nil
   if type(fn) ~= 'function' then
      error('normal -> recuperating transition not registered')
   end
   _pin(fn, 'normal -> recuperating transition', SRC, 90, 135)
   row[RECUPERATING] = V606._make_transition(comp, fn)
   return true
end

-- Wraps _declare_state_transitions on the live class; exposed for the offline test.
function V606._wrap(C)
   assert(type(C) == 'table', 'IncapacitationComponent missing')
   assert(rawget(C, '_aoc_v606') == nil, 'already patched')
   local old = _pin(C._declare_state_transitions, '_declare_state_transitions', SRC, 41, 136)
   C._aoc_v606 = true
   C._declare_state_transitions = function(self, sm, ...)
      if MPGate.latched() then
         return old(self, sm, ...)
      end
      local r = old(self, sm, ...)   -- the shipped declaration runs exactly once; a throw propagates
      _c.declares = _c.declares + 1
      local ok, why = pcall(V606._certify_and_replace, self, sm)
      if ok then
         _c.certified = _c.certified + 1
      else
         -- Unknown shape: the original transition stays; one row per VM.
         _c.shape_skips = _c.shape_skips + 1
         if _c.shape_skips == 1 then
            log:always('V606 transition kept as shipped (shape): %s', tostring(why))
         end
      end
      return r
   end
end

local function _install()
   local C = radiant.mods.require('stonehearth.components.incapacitation.incapacitation_component')
   V606._wrap(C)
end

function V606.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v606_fix', true) == false then
      log:always('PATCH v606_fix SKIPPED (kill switch mods.aoc.v606_fix=false)')
      return
   end
   local ok, err = pcall(_install)
   log:always('PATCH v606_fix %s', ok and 'INSTALLED (bed-knockout guts subtraction clamped to at least 1 for the Master Survivalist branch; MP delegates to stock)' or ('SKIPPED err=' .. tostring(err)))
   if ok then
      pcall(function() require('lib.perf_counters').register('v606', _c) end)
   end
end

return V606
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 577761d8
