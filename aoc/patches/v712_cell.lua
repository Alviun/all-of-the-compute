--[[
   V-712 native-drain cell (route aoc:drive_v712 via call_handlers/cell_dispatch_handler.lua, gated by mods.aoc.drive_rpc;
   harness only, observation only). Stock SensorAiInjector (components/sensor_ai_injector/sensor_ai_injector_component.lua)
   injects its json "ai" into every AI entity its sensor adds (:34-41) and revokes it only in on_removed_from_sensor
   (:43-50); its destroy (:29-32) only destroys the contents trace. The open question is whether the native sensor or the
   trace teardown still delivers a removal, so the injected action refs leave a recipient that survives the injector.

   The recipient is a disposable traitless player_1 citizen standing 4 blocks from a stock snare trap (sensor radius 32,
   injects stonehearth:actions:trapping:try_steal_bait and :trigger_trap). The citizen's AIComponent reference counter
   (ai_component.lua:244-) is the oracle: get_ref_count(uri) per injected action uri.
     setup {traps=1|2}   traps and the citizen; nothing else is changed
     state               per trap: injected entries; the citizen's ref counts for both uris
     destroy {i}         radiant.entities.destroy_entity on trap i (the ordinary destroy path)
     remove {i}          remove_component('stonehearth:sensor_ai_injector') on trap i (component retirement)
     cleanup             every fixture entity destroyed
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v712_cell'))
local Point3 = _radiant.csg.Point3
local TRAP_URI = 'stonehearth:trapper:snare_trap'
local URIS = { 'stonehearth:actions:trapping:try_steal_bait', 'stonehearth:actions:trapping:trigger_trap' }
local fx = {}

local function refs(c)
   local out = {}
   local aic = c and c:is_valid() and c:get_component('stonehearth:ai')
   local rc = aic and aic._ref_counts
   for i, uri in ipairs(URIS) do
      out[i] = rc and rc:get_ref_count(uri) or -1
   end
   return out
end

local function injected(trap)
   if not (trap and trap:is_valid()) then return -1 end
   local inj = trap:get_component('stonehearth:sensor_ai_injector')
   if not inj then return -2 end
   local n = 0
   for _ in pairs(inj._injected_ais or {}) do n = n + 1 end
   return n
end

function CELL.setup(arg)
   assert(fx.citizen == nil, 'already set up')
   local o = stonehearth.town:get_town('player_1'):get_landing_location()
   assert(o, 'no landing location')
   local n = tonumber(arg and arg.traps) or 1
   local dx, dz = tonumber(arg and arg.dx) or 30, tonumber(arg and arg.dz) or -26
   fx.traps = {}
   for i = 1, n do
      local p = radiant.terrain.get_point_on_terrain(Point3(o.x + dx + (i - 1) * 3, o.y, o.z + dz))
      local t = radiant.entities.create_entity(TRAP_URI, { owner = 'player_1' })
      radiant.terrain.place_entity(t, p)
      fx.traps[i] = t
   end
   local pc = radiant.terrain.get_point_on_terrain(Point3(o.x + dx, o.y, o.z + dz + 4))
   local c = stonehearth.population:get_population('player_1'):create_new_citizen_traitless()
   radiant.terrain.place_entity(c, pc)
   fx.citizen = c
   local r = refs(c)
   log:always('V712CELL setup traps=%d citizen=%d refs=%d/%d', n, c:get_id(), r[1], r[2])
   return { ok_n = 1, traps = n, citizen = c:get_id(), steal_ref = r[1], trigger_ref = r[2] }
end

function CELL.state()
   assert(fx.citizen, 'not set up')
   local r = refs(fx.citizen)
   local out = { ok_n = 1, steal_ref = r[1], trigger_ref = r[2] }
   if fx.watch and fx.watch.tab then
      out.entry_kept_n = fx.watch.tab[fx.watch.cid] ~= nil and 1 or 0
   end
   local p = fx.citizen:is_valid() and radiant.entities.get_world_grid_location(fx.citizen)
   out.citizen_at = p and string.format('%d,%d,%d', p.x, p.y, p.z) or 'none'
   for i, t in ipairs(fx.traps) do
      out['trap' .. i .. '_valid_n'] = (t and t:is_valid()) and 1 or 0
      out['trap' .. i .. '_injected'] = injected(t)
   end
   return out
end

function CELL.destroy(arg)
   local i = tonumber(arg and arg.i) or 1
   local t = fx.traps and fx.traps[i]
   assert(t and t:is_valid(), 'no trap ' .. i)
   local before = refs(fx.citizen)
   -- the injector's own table: an entry the sensor's removal callback revoked is gone from it (stock :43-50)
   local inj = t:get_component('stonehearth:sensor_ai_injector')
   local tab = inj and inj._injected_ais
   fx.watch = { tab = tab, cid = fx.citizen:get_id(), injector = tab and tab[fx.citizen:get_id()] }
   -- cell traffic never spends the product receipt
   local V = require 'patches.v712_drain'
   V._cell_active = true
   local okd, errd = pcall(radiant.entities.destroy_entity, t)
   V._cell_active = false
   assert(okd, tostring(errd))
   local after = refs(fx.citizen)
   local still = tab and tab[fx.watch.cid] ~= nil
   log:always('V712CELL destroy i=%d refs %d/%d -> %d/%d (same tick) entry_kept=%s', i, before[1], before[2], after[1], after[2], tostring(still))
   return { ok_n = 1, before_steal = before[1], after_steal_sync = after[1], before_trigger = before[2], after_trigger_sync = after[2],
            had_entry_n = fx.watch.injector and 1 or 0, entry_kept_sync_n = still and 1 or 0 }
end

function CELL.remove(arg)
   local i = tonumber(arg and arg.i) or 1
   local t = fx.traps and fx.traps[i]
   assert(t and t:is_valid(), 'no trap ' .. i)
   local before = refs(fx.citizen)
   local inj = t:get_component('stonehearth:sensor_ai_injector')
   local tab = inj and inj._injected_ais
   fx.watch = { tab = tab, cid = fx.citizen:get_id(), injector = tab and tab[fx.citizen:get_id()] }
   local V = require 'patches.v712_drain'
   V._cell_active = true
   local okr, errr = pcall(function() t:remove_component('stonehearth:sensor_ai_injector') end)
   V._cell_active = false
   assert(okr, tostring(errr))
   local after = refs(fx.citizen)
   log:always('V712CELL remove i=%d refs %d/%d -> %d/%d (same tick)', i, before[1], before[2], after[1], after[2])
   return { ok_n = 1, before_steal = before[1], after_steal_sync = after[1], removed_n = t:get_component('stonehearth:sensor_ai_injector') == nil and 1 or 0 }
end

function CELL.cleanup()
   local out = { destroyed_n = 0 }
   fx.watch = nil
   for _, e in ipairs(fx.traps or {}) do
      pcall(function() if e:is_valid() then radiant.entities.destroy_entity(e); out.destroyed_n = out.destroyed_n + 1 end end)
   end
   pcall(function() if fx.citizen and fx.citizen:is_valid() then radiant.entities.destroy_entity(fx.citizen); out.destroyed_n = out.destroyed_n + 1 end end)
   fx = {}
   log:always('V712CELL cleanup destroyed=%d', out.destroyed_n)
   return out
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v712_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 2922eaed
