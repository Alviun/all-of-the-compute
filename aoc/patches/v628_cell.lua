--[[
   V-628 host cell on demand (route aoc:drive_v628 via call_handlers/cell_dispatch_handler.lua,
   gated by mods.aoc.drive_rpc; harness only). A REAL EggHunt script controller
   (stonehearth_ace:game_master:encounters:firstbloom:egg_hunt) is created and started with the
   real egg uri (three real eggs placed by the shipped start_hunt, no bulletins, a ctx whose
   encounter/arc are inert stand-ins so a finish could never reach the live game master; the cell
   collects one egg only). Then the load boundary is emulated in place: the transient listener
   is destroyed exactly as a load drops it, the lifecycle methods a load calls (restore,
   post_activate) run when the class has them, and the REAL collection event is fired for one
   egg. Fix: one re-bound listener, score 0 -> 1, egg removed; control: no lifecycle methods,
   nothing listens, score stays 0. ONE synchronous command; the hunt, its timer and its eggs are
   destroyed before the call returns.
]]

local CELL = {}
local ALIAS = 'stonehearth_ace:game_master:encounters:firstbloom:egg_hunt'
local MODULE = 'stonehearth_ace.services.server.game_master.controllers.encounters.firstbloom.egg_hunt_encounter'
local EGG = 'stonehearth_ace:gizmos:firstbloom:hunt_egg'
local EVENT = 'firstbloom:egg_hunt'

function CELL.probe()
   local V = require 'patches.v628_egghuntrebind'
   V._cell_active = true
   local fx = {}
   local out = {}
   local ok, r = pcall(function()
      local C = radiant.mods.require(MODULE)
      out.has_restore = type(C.restore) == 'function' and 1 or 0
      out.has_post_activate = type(C.post_activate) == 'function' and 1 or 0
      out.wrapper_n = rawget(C, '_aoc_v628') and 1 or 0
      local d = debug.getinfo(C.__user_destroy, 'S')
      out.destroy_src = d.short_src:find('v628_egghuntrebind', 1, true) and 'v628' or (d.short_src:find('egg_hunt_encounter', 1, true) and 'shipped' or 'other')
      local ctx = {
         player_id = 'player_1',
         encounter = { stop_encounter_music = function() out.music_stops = (out.music_stops or 0) + 1 end },
         arc = { trigger_next_encounter = function() out.next_triggered = (out.next_triggered or 0) + 1 end },
      }
      -- The real encounter info shape (egg_hunt_quest.json): _create_egg :120/:129 indexes
      -- hidden_uris unconditionally, so the town/wild lists are the shipped ones.
      local info = {
         eggs = {
            amount = 3, uri = EGG,
            hidden_uris = {
               town = { EGG .. ':basket', EGG .. ':planter_pot', EGG .. ':urn', EGG .. ':sack', EGG .. ':mug' },
               wild = { EGG .. ':basket', EGG .. ':buried', EGG .. ':stone', EGG .. ':bark', EGG .. ':leaves' },
            },
         },
         duration = '16h',
         tiers = { 'quest_reward_tier_1', 'quest_reward_tier_4' },
      }
      local hunt = radiant.create_controller(ALIAS)
      fx.hunt = hunt
      hunt:start(ctx, info)
      out.eggs_n = #hunt._sv.eggs
      out.score0 = hunt._sv.score
      out.shipped_listener_n = hunt._listener and 1 or 0
      out.duration_n = hunt._sv.duration and 1 or 0
      -- The load boundary: the transient listener is gone, the saved _sv stays.
      if hunt._listener then
         hunt._listener:destroy()
         hunt._listener = nil
      end
      if out.has_restore == 1 then hunt:restore() end
      if out.has_post_activate == 1 then hunt:post_activate() end
      out.rebound_listener_n = hunt._aoc_v628_listener and 1 or 0
      if out.has_post_activate == 1 then hunt:post_activate() end   -- a second lifecycle pass must not add a listener
      out.rebound_listener_after_repeat = hunt._aoc_v628_listener and 1 or 0
      -- The real collection event for one egg (what transform_firstbloom_egg_hunt emits).
      local egg1 = hunt._sv.eggs[1]
      out.egg1_valid = (egg1 and egg1:is_valid()) and 1 or 0
      radiant.events.trigger(stonehearth.game_master, EVENT, { entity = egg1 })
      out.score1 = hunt._sv.score
      out.eggs_after = #hunt._sv.eggs
      out.finished_n = hunt._sv.already_finished and 1 or 0
      return out
   end)
   local res = ok and r or { ok = false, ok_n = 0, err = tostring(r) }
   if ok then
      res.ok = true
      res.ok_n = 1
   end
   local c = V.counters
   res.restores = c.restores; res.post_activates = c.post_activates; res.rebound = c.rebound; res.skipped_inactive = c.skipped_inactive
   res.skipped_bound = c.skipped_bound; res.callbacks = c.callbacks; res.resolved = c.resolved; res.cell_resolved = c.cell_resolved
   res.stale_callbacks = c.stale_callbacks; res.destroys = c.destroys; res.delivered = c.delivered; res.delegated_mp = c.delegated_mp
   -- Teardown: the remaining egg entities (the shipped destroy only drops the table), then the hunt
   -- (its own destroy stops the duration timer and the listeners).
   res.destroyed_eggs = 0
   pcall(function()
      local eggs = fx.hunt and fx.hunt._sv and fx.hunt._sv.eggs or {}
      for _, e in pairs(eggs) do
         if e and e.is_valid and e:is_valid() then
            radiant.entities.destroy_entity(e)
            res.destroyed_eggs = res.destroyed_eggs + 1
         end
      end
   end)
   res.hunt_destroyed = 0
   pcall(function()
      if fx.hunt then
         fx.hunt:destroy()
         res.hunt_destroyed = fx.hunt.__destroyed and 1 or 0
      end
   end)
   V._cell_active = false
   return res
end

function CELL.drive(cmd, arg)
   local fn = cmd and CELL[cmd]
   assert(cmd ~= 'drive' and type(fn) == 'function', 'unknown command')
   return fn(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 14b1204d
