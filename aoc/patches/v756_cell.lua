--[[
   V-756 cell (route aoc:drive_v756 via call_handlers/cell_dispatch_handler.lua, gated by mods.aoc.drive_rpc; harness
   only). One RPC on real components: a disposable worker (its stonehearth:lease_holder) reserves disposable oak logs
   through AiService:acquire_ai_lease (ai_reservation, not persistent, no duration -- the crafting reservation path),
   then:
     consumed  the log is destroyed before its Destructor (crafting consumes ingredients before the crafting progress
               releases them); the Destructor is destroyed: is the worker's backpointer gone
     live      a valid log's Destructor is destroyed: stock release removes the backpointer in both legs
     multiref  two reservations of one log, the log destroyed, both Destructors destroyed: one removal, no error
   The control leg (v756_fix=false) keeps the consumed backpointers: the positive control. Teardown in the same RPC.
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v756_cell'))
local Point3 = _radiant.csg.Point3
local LOG_URI = 'stonehearth:resources:wood:oak_log'
local WORKER = 'stonehearth:jobs:worker'

local function _ptr(worker, id)
   local m = worker:add_component('stonehearth:lease_holder')._sv.leases.ai_reservation
   return m and m[id] ~= nil and 1 or 0
end

function CELL.run()
   local out = { ok_n = 0 }
   local made = {}
   local ok, err = pcall(function()
      local V = require 'patches.v756_leaseticket'
      local Lease = radiant.mods.require('stonehearth.components.lease.lease_component')
      out.wrapped_n = rawget(Lease, '_aoc_v756') == true and 1 or 0
      V._cell_active = true
      local town = stonehearth.town:get_town('player_1')
      local o = town:get_landing_location()
      local w = stonehearth.population:get_population('player_1'):create_new_citizen()
      made[#made + 1] = w
      w:add_component('stonehearth:job'):promote_to(WORKER)
      radiant.terrain.place_entity(w, radiant.terrain.get_point_on_terrain(Point3(o.x + 4, o.y, o.z + 4)))
      local function mk()
         local e = radiant.entities.create_entity(LOG_URI, { owner = 'player_1' })
         made[#made + 1] = e
         return e
      end
      -- consumed
      local a = mk()
      local aid = a:get_id()
      local da = stonehearth.ai:acquire_ai_lease(a, w)
      out.consumed_before = _ptr(w, aid)
      radiant.entities.destroy_entity(a)
      if da then da:destroy() end
      out.consumed_after = _ptr(w, aid)
      -- live
      local b = mk()
      local bid = b:get_id()
      local db = stonehearth.ai:acquire_ai_lease(b, w)
      out.live_before = _ptr(w, bid)
      if db then db:destroy() end
      out.live_after = _ptr(w, bid)
      out.live_valid = b:is_valid() and 1 or 0
      -- multiref
      local c = mk()
      local cid = c:get_id()
      local dc1 = stonehearth.ai:acquire_ai_lease(c, w)
      local dc2 = stonehearth.ai:acquire_ai_lease(c, w)
      out.multi_before = _ptr(w, cid)
      radiant.entities.destroy_entity(c)
      local r0 = V.counters.retired
      if dc1 then dc1:destroy() end
      if dc2 then dc2:destroy() end
      out.multi_after = _ptr(w, cid)
      out.multi_retired = V.counters.retired - r0
      out.tickets = V.counters.tickets
      out.ok_n = 1
   end)
   pcall(function() require('patches.v756_leaseticket')._cell_active = false end)
   if not ok then out.err = tostring(err) end
   out.destroyed_count = 0
   for _, e in ipairs(made) do
      pcall(function()
         if e:is_valid() then radiant.entities.destroy_entity(e) end
         if not e:is_valid() then out.destroyed_count = out.destroyed_count + 1 end
      end)
   end
   log:always('V756CELL run ok=%d consumed=%s->%s live=%s->%s multi=%s->%s err=%s', out.ok_n, tostring(out.consumed_before), tostring(out.consumed_after),
      tostring(out.live_before), tostring(out.live_after), tostring(out.multi_before), tostring(out.multi_after), tostring(out.err))
   return out
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v756_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 1e10f860
