--[[
   V-1351 (kill switch mods.aoc.v1351_fix, default on; server; ACE only: the body is ACE's).

   ACE's JobComponent:_equip_equipment (ace_job_component.lua:400-440) equips each piece of the job's gear and then
   puts it in the job's own list, self._sv._job_equipment (:435). Promotion makes that list first (stock
   _equip_abilities, job_component.lua:802-812), but the rescue calls the gear step alone (ACE's _drop_equipment,
   ace_incapacitation_component.lua:36): with no list the insert throws after the first piece is on, before the
   patient reaches recuperating, gets its guts and asks for a medic (field signature 6df03494). Why a list was missing
   for that patient is not known.

   The wrapper makes the missing list before ACE's body runs, only when the job has gear to give; a list that exists
   is never touched. The list then lives as promotion's does: a job change removes what it holds and clears it
   (_remove_equipment, :846-872) before the next job makes its own. MP: ACE's body.
]]

local MPGate = require 'lib.mp_gate'
local TIG = require 'patches.thought_icon_guard'

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1351'))
local CLASS = 'stonehearth.components.job.job_component'
V.PIN = { 'stonehearth_ace/monkey_patches/ace_job_component.lua', 400, 440, 'a2988895:2251' }
local _c = { calls = 0, made = 0, mp = 0, delivered = 0 }
V.counters = _c
V._cell_active = false
local _installed, _wrapped = false, false

local function _receipt()
   if V._cell_active or _c.delivered ~= 0 then return end
   _c.delivered = 1
   pcall(function() log:always('V1351 DELIVERED #1 a job\'s missing gear list was made before its gear was given') end)
end

function V._wrap(orig)
   return function(self, json, talisman_entity, ...)
      if MPGate.latched() then
         _c.mp = _c.mp + 1
         return orig(self, json, talisman_entity, ...)
      end
      _c.calls = _c.calls + 1
      local sv = self._sv
      if sv and sv._job_equipment == nil and type(json) == 'table' and type(json.equipment) == 'table' and next(json.equipment) ~= nil then
         sv._job_equipment = {}
         _c.made = _c.made + 1
         _receipt()
      end
      return orig(self, json, talisman_entity, ...)
   end
end

function V._install(Job)
   assert(type(Job) == 'table', 'JobComponent class missing')
   assert(rawget(Job, '_aoc_v1351') == nil, 'already patched')
   local fn = Job._equip_equipment
   local ok, why = TIG._matches(fn, V.PIN)
   assert(ok, '_equip_equipment is not the pinned ACE body: ' .. tostring(why))
   Job._aoc_v1351 = true
   Job._equip_equipment = V._wrap(fn)
end

function V.state()
   local out = { installed = _wrapped and 1 or 0 }
   for k, v in pairs(_c) do out[k] = v end
   return out
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v1351_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   if radiant.util.get_config('v1351_fix', true) == false then
      log:always('PATCH v1351_fix SKIPPED (kill switch mods.aoc.v1351_fix=false)')
      return
   end
   local ok, err = pcall(function() V._install(radiant.mods.require(CLASS)) end)
   _wrapped = ok
   if not ok then
      log:always('PATCH v1351_fix SKIPPED err=%s', tostring(err))
      return
   end
   pcall(function() require('lib.perf_counters').register('v1351', _c) end)
   log:always('PATCH v1351_fix INSTALLED (a missing job gear list is made before ACE gives the gear; MP runs ACE\'s body)')
end

return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 99218d1f
