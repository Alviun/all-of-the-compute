--[[
   V-537 (gate v537_fix, default on; kill switch mods.aoc.v537_fix=false; SP only via lib.mp_gate; Alviun 2026-10-30
   "yes gör alla 10"). Until 0.9.6.21b ACE's MechanicalComponent:_update_component_info (components/mechanical/
   mechanical_component.lua:237-266) published the consumption row with the key `produces`, while its text needs
   [str(consumes)] (stonehearth_ace en.json component_info...mechanical.consumes): a consuming device showed no current
   consumption. ACE 0.9.6.22 publishes `consumes` (:251). Still open: a loaded device keeps its saved row until its
   values change (post_activate :38-42 returns from set_power_percentage at :140-142 while the percentage is the saved
   one, so an unchanged running device never republishes), and a row saved by an older ACE still carries `produces`.

   Fix: post_activate also rewrites a restored consumption row that still has `produces` and no `consumes`: only that
   row's data, not power, effects or other rows. The publication is ACE's own body. Admission stays inside V-130's
   S10b after R-541 has certified that body (v130_wins.lua): the certified body is the proof that new rows are
   published as `consumes`. Multiplayer leaves the row alone.
]]

local MPGate = require 'lib.mp_gate'

local V537 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v537'))
local _c = { published = 0, repaired = 0, cell_repaired = 0, delivered = 0 }
V537.counters = _c
V537._cell_active = false
local _admitted = false

-- a restored consumption row that still carries the old key: renamed in place, nothing else
local function _repair(self)
   local ent = self._entity
   local ci = ent and ent:get_component('stonehearth_ace:component_info')
   local sv = ci and ci._sv
   local comp = sv and type(sv.components) == 'table' and sv.components['stonehearth_ace:mechanical']
   local row = comp and type(comp.details) == 'table' and comp.details.consumes
   local data = row and row.i18n_data
   if type(data) == 'table' and data.consumes == nil and data.produces ~= nil then
      data.consumes, data.produces = data.produces, nil
      pcall(function() ci.__saved_variables:mark_changed() end)
      if V537._cell_active then
         _c.cell_repaired = _c.cell_repaired + 1
      else
         _c.repaired = _c.repaired + 1
         if _c.delivered == 0 then
            _c.delivered = 1
            log:always('V537 DELIVERED #1 a loaded mechanical device\'s consumption row got its consumes value')
         end
      end
      return true
   end
   return false
end
V537._repair = _repair

-- Called from V-130's S10b with ACE's original body after R-541 certified it (pinned). The body to publish with is
-- always ACE's own; a certified body admits the repair of restored rows.
function V537.publication_body(orig, pinned)
   if _admitted then return orig end
   if radiant.util.get_config('v537_fix', true) == false then
      log:always('PATCH v537_fix SKIPPED (kill switch mods.aoc.v537_fix=false)')
      return orig
   end
   if not pinned then
      log:always('PATCH v537_fix SKIPPED (ACE _update_component_info is not R-541\'s certified body)')
      return orig
   end
   local MC = radiant.mods.require('stonehearth_ace.components.mechanical.mechanical_component')
   local pa = type(MC) == 'table' and rawget(MC, 'post_activate')
   if type(pa) ~= 'function' or rawget(MC, '_aoc_v537') ~= nil then
      log:always('PATCH v537_fix SKIPPED (post_activate missing or already wrapped)')
      return orig
   end
   rawset(MC, '_aoc_v537', { post_activate = pa })
   rawset(MC, 'post_activate', function(self, ...)
      local r = pa(self, ...)
      if not MPGate.latched() and self._is_restore then pcall(_repair, self) end
      return r
   end)
   _admitted = true
   pcall(function() require('lib.perf_counters').register('v537', _c) end)
   log:always('PATCH v537_fix INSTALLED (a restored mechanical consumption row that still has the old produces key is renamed to consumes; new rows are ACE\'s own publication; MP original)')
   return orig
end

return V537
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file a99624bf
