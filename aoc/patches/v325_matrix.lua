--[[
   DRAFT for the next source window. V325MATRIX (gate v325_matrix,
   default OFF; requires v325_fix=true): the two remaining G-322 arms --
   component removal while the ENTITY stays alive, and a late callback
   after the handle is reaped. ACE/no-ACE runs as two boots.

   Arms:
     1. STORAGE removal-alive: create+place a crate, then
        entity:remove_component('stonehearth:storage') while the entity
        lives -> the destroy wrap fires (storage_destroys+1,
        handles_destroyed or handle_absent moves), the entity remains
        valid, err stays 0.
     2. Late callback: after the removal, trigger the work-player
        event at the entity -> nothing throws, no counter drift
        (destroyed listener never runs).
        VERIFY AT LANDING: exact event name from the component source
        (_on_work_player_id_changing listener registration site).
     3. JOB removal-alive: spawn a disposable citizen via the
        population service, remove 'stonehearth:job' while alive ->
        job_destroys+1, entity valid; then destroy the citizen.
   Cleanup-digest parity (ovriga cleanupdigest oforandrad) attesteras av
   err=0 + destroy_failed=0 + inga felblock i booten.
]]

local V325M = {}

local _installed = false

function V325M.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v325m'))
   if radiant.util.get_config('v325_matrix', false) ~= true then
      return
   end
   if radiant.util.get_config('v325_fix', true) ~= true then
      log:always('V325MATRIX SKIPPED (v325_fix ar av)')
      return
   end
   local V325 = require 'patches.v325_worklistener'

   radiant.set_realtime_timer('sperf v325 matrix', 120000, function()
      local fails = {}
      local function check(cond, name)
         if not cond then fails[#fails + 1] = name end
      end
      local ok, err = pcall(function()
         local c = V325.counters
         local Point3 = _radiant.csg.Point3

         -- ARM 1: storage component removed while entity alive.
         local g = radiant.terrain.get_point_on_terrain(Point3(30, 0, 30))
         local crate = radiant.entities.create_entity('stonehearth:containers:small_crate', { owner = 'player_1' })
         radiant.terrain.place_entity(crate, g)
         -- Delta baseline for EVERY counter (mega14a: V325CELL's leg 3
         -- deliberately drives a throwing destroy, so absolute zero
         -- checks are false-red whenever cell and matrix share a boot).
         local df0 = c.destroy_failed
         local sd0, hd0, ha0, e0 = c.storage_destroys, c.handles_destroyed, c.handle_absent, c.err
         crate:remove_component('stonehearth:storage')
         check(c.storage_destroys == sd0 + 1, 'arm1: destroy-wrappen small')
         check((c.handles_destroyed + c.handle_absent) == (hd0 + ha0) + 1,
            'arm1: handle skordad eller korrekt franvarande')
         check(c.err == e0, 'arm1: noll fel')
         check(crate:is_valid(), 'arm1: entityn LEVER efter removal')

         -- ARM 2: late callback after reap -- must be inert.
         -- Event name source-verified (mega14a): registration at
         -- storage_component.lua:101 / job_component.lua:58, trigger
         -- at work_order_component.lua:183.
         local okT = pcall(function()
            radiant.events.trigger(crate, 'stonehearth:work_player_id_changing', { entity = crate })
         end)
         check(okT, 'arm2: sen trigger kastade inte')
         check(c.err == e0 and c.destroy_failed == df0, 'arm2: inga sena fel (delta)')
         pcall(radiant.entities.destroy_entity, crate)

         -- ARM 3: job component removed while citizen alive.
         local pop = stonehearth.population:get_population('player_1')
         local cit = pop and pop:create_new_citizen()
         if cit then
            radiant.terrain.place_entity(cit, g + Point3(2, 0, 2))
            local jd0 = c.job_destroys
            cit:remove_component('stonehearth:job')
            check(c.job_destroys == jd0 + 1, 'arm3: jobb-destroy-wrappen small')
            check(cit:is_valid(), 'arm3: medborgaren lever')
            pcall(radiant.entities.destroy_entity, cit)
         else
            fails[#fails + 1] = 'arm3: kunde inte skapa medborgare'
         end

         log:always('V325MATRIX %s storage_destroys=%d job_destroys=%d handles=%d absent=%d dfail=%d err=%d%s',
            #fails == 0 and 'PASS' or 'FAIL',
            c.storage_destroys, c.job_destroys, c.handles_destroyed,
            c.handle_absent, c.destroy_failed, c.err,
            #fails == 0 and '' or (' fails=[' .. table.concat(fails, '; ') .. ']'))
      end)
      if not ok then
         log:always('V325MATRIX FAIL err=%s', tostring(err))
      end
   end)
end

return V325M
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 48fc50fd
