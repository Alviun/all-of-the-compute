--[[
   V-741 harness fixture (route aoc:drive_v741 via call_handlers/cell_dispatch_handler.lua, gated by mods.aoc.drive_rpc;
   harness only). Real young poyos (stonehearth:poyo:young, never placed) wearing a real pasture tag
   (stonehearth:pasture_equipment:tag) equipped through their equipment component, attached through the tag's real
   ShepherdedAnimalComponent:set_animal; no pasture. stonehearth:on_evolved (whose only listener is the tag) is
   triggered on the live animal with no evolved form, and a counter the cell puts in front of the class's
   _on_growth_event before any bind (removed again in the same call) counts the registrations that still reach a tag.
   One RPC:
     run   attach -> trigger; re-attach (type-change shape) -> trigger; free_animal -> trigger; a second poyo and tag:
           attach -> trigger, then the tag entity is destroyed (destroy -> free_animal(true)) -> trigger. Cleanup destroys
           every fixture entity. V741._cell_active books the fix's releases as cell provenance.
]]

local CELL = {}
local PLAYER = 'player_1'
local ANIMAL = 'stonehearth:poyo:young'
local TAG = 'stonehearth:pasture_equipment:tag'
local EVENT = 'stonehearth:on_evolved'

local function V()
   local m = require 'patches.v741_pasturegrowth'   -- not a tail call: env.lua resolves the requiring module from this frame
   return m
end

function CELL.run()
   local out = {}
   local made = {}
   local C = radiant.mods.require('stonehearth.components.shepherd_pasture.shepherded_animal_component')
   out.fix_live_n = rawget(C, '_aoc_v741') == true and 1 or 0
   local reached = 0
   local had_own = rawget(C, '_on_growth_event')
   local inner = C._on_growth_event
   C._on_growth_event = function(self, e)
      reached = reached + 1
      return inner(self, e)
   end
   local V741 = V()
   local c = V741.counters
   local c0 = { rf = c.retired_free, rd = c.retired_destroy, ra = c.retired_attach, ex = c.exchanged, stale = c.stale_callbacks,
                cr = c.cell_released, fail = c.release_failures }
   local function ent(uri)
      local e = radiant.entities.create_entity(uri, { owner = PLAYER })
      made[#made + 1] = e
      return e
   end
   local function attach(animal, tag)
      animal:add_component('stonehearth:equipment'):equip_item(tag)
      local comp = tag:get_component('stonehearth:shepherded_animal')
      comp:set_animal(animal)
      return comp
   end
   local function count(animal)
      local before = reached
      radiant.events.trigger(animal, EVENT, { entity = animal })
      return reached - before
   end
   V741._cell_active = true
   local ok, err = pcall(function()
      local p1, t1 = ent(ANIMAL), ent(TAG)
      local s1 = attach(p1, t1)
      out.attached = count(p1)
      s1:set_animal(p1)
      out.reattached = count(p1)
      s1:free_animal()
      out.after_free = count(p1)

      local p2, t2 = ent(ANIMAL), ent(TAG)
      attach(p2, t2)
      out.attached2 = count(p2)
      radiant.entities.destroy_entity(t2)
      out.after_destroy = count(p2)
   end)
   V741._cell_active = false
   if had_own ~= nil then C._on_growth_event = had_own else C._on_growth_event = nil end
   out.counter_removed_n = rawequal(C._on_growth_event, inner) and 1 or 0
   if not ok then out.err = tostring(err) end
   local destroyed = 0
   for i = #made, 1, -1 do
      local e = made[i]
      if e:is_valid() then
         radiant.entities.destroy_entity(e)
         destroyed = destroyed + 1
      end
   end
   out.cleanup_destroyed = destroyed
   out.d_retired_free = c.retired_free - c0.rf
   out.d_retired_destroy = c.retired_destroy - c0.rd
   out.d_retired_attach = c.retired_attach - c0.ra
   out.d_exchanged = c.exchanged - c0.ex
   out.d_stale = c.stale_callbacks - c0.stale
   out.d_cell_released = c.cell_released - c0.cr
   out.d_release_failures = c.release_failures - c0.fail
   out.debt = #V741.debt
   out.delivered = c.delivered
   return out
end

function CELL.drive(cmd, arg)
   if cmd == 'run' then return CELL.run() end
   error('unknown v741 cell command ' .. tostring(cmd))
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 44b7ff62
