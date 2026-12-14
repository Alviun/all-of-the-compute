--[[
   V-634 real carrier on demand (route aoc:drive_v634 via call_handlers/cell_dispatch_handler.lua, gated by
   mods.aoc.drive_rpc; harness only). A REAL pumpkin ward (stonehearth_ace:gizmos:candledark:pumpkin_ward, its JSON
   carries the Soulfire aura buff) is placed for player_1 next to a REAL candledark skeleton owned by the world's
   hostile npc player `goblins` (unkillable: max_health 100000; movement speed 1). The aura's own pulse gives the
   skeleton the Soulfire damage buff (can_only_affect candledark/vampire). The skeleton is then moved out of the
   aura's radius 16 so no pulse renews it, and the buff's own removal timer decides: shipped "20" = 0 (gone at
   once), fix 20m (1200 game s). With `cell=1` the module's _cell_active is raised (cell_corrected, never the
   receipt); `cell=0` is the natural delivery form.
     real_setup{cell}   skeleton + ward; aura pulse applies the buff
     real_state         buff present, remaining/default duration, health, counters
     real_move_out      the skeleton 40 blocks away (outside the radius)
     real_cleanup       ward and skeleton destroyed, cell flag down
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v634_cell'))
local Point3 = _radiant.csg.Point3

local NPC = 'goblins'
local ENEMY_URI = 'stonehearth_ace:monsters:candledark:skeleton_male'
local WARD_URI = 'stonehearth_ace:gizmos:candledark:pumpkin_ward'
local AURA = 'stonehearth_ace:buffs:candledark:pumpkin_ward:soulfire_aura'
local EFFECT = 'stonehearth_ace:buffs:candledark:pumpkin_ward:soulfire_effect'

local fx = {}

local function _module()
   local V = require 'patches.v634_soulfireduration'
   assert(type(V) == 'table', 'v634 module missing')
   return V
end

local function _origin()
   local o
   pcall(function()
      local t = stonehearth.town:get_town('player_1')
      o = t and t:get_landing_location()
   end)
   assert(o, 'no landing location')
   return o
end

local function _ground(x, z)
   local on
   pcall(function() on = radiant.terrain.get_point_on_terrain(Point3(x, 0, z)) end)
   assert(on, 'no terrain point at ' .. tostring(x) .. ',' .. tostring(z))
   return on
end

local function _now()
   return stonehearth.calendar:get_elapsed_time()
end

local function _buff(e)
   local bc = e and e:is_valid() and e:get_component('stonehearth:buffs')
   local sv = bc and bc._sv
   return sv and sv.buffs and sv.buffs[EFFECT] or nil
end

local function _state(out)
   local V = _module()
   out.now = _now()
   out.enemy_valid_n = (fx.enemy and fx.enemy:is_valid()) and 1 or 0
   local b = _buff(fx.enemy)
   out.has_buff_n = b and 1 or 0
   out.remaining = -1
   out.default_duration = -1
   if b then
      local sv = rawget(b, '_sv')
      if sv and type(sv.expire_time) == 'number' then out.remaining = math.floor(sv.expire_time - out.now + 0.5) end
      out.default_duration = tonumber(rawget(b, '_default_duration')) or -1
      local j = rawget(b, '_json')
      out.json_duration = j and tostring(j.duration) or 'nil'
   end
   out.health = (fx.enemy and fx.enemy:is_valid()) and radiant.entities.get_health(fx.enemy) or -1
   out.ward_valid_n = (fx.ward and fx.ward:is_valid()) and 1 or 0
   out.ward_aura_n = (fx.ward and fx.ward:is_valid() and radiant.entities.has_buff(fx.ward, AURA)) and 1 or 0
   local wl = fx.ward and fx.ward:is_valid() and radiant.entities.get_world_grid_location(fx.ward)
   local el = fx.enemy and fx.enemy:is_valid() and radiant.entities.get_world_grid_location(fx.enemy)
   out.distance = (wl and el) and math.floor(wl:distance_to(el) * 10) / 10 or -1
   out.added_events, out.removed_events = fx.added or 0, fx.removed or 0
   out.removed_at = fx.removed_at or -1
   local c = V.counters
   for k, v in pairs(c) do out['v634_' .. k] = v end
   out.cell_flag_n = V._cell_active and 1 or 0
   out.installed_n = rawget(radiant.mods.require('stonehearth.components.buffs.buff'), '_aoc_v634') and 1 or 0
end

function CELL.real_setup(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      assert(fx.enemy == nil, 'carrier already armed; real_cleanup first')
      local V = _module()
      V._cell_active = (arg and tonumber(arg.cell) == 1) and true or false
      out.hostile_ids_n = stonehearth.player:are_player_ids_hostile(NPC, 'player_1') and 1 or 0
      assert(out.hostile_ids_n == 1, NPC .. ' is not hostile to player_1')
      local o = _origin()
      local ex, ez = o.x + (tonumber(arg and arg.dx) or 18), o.z + (tonumber(arg and arg.dz) or 18)
      local enemy = radiant.entities.create_entity(ENEMY_URI, { owner = NPC })
      radiant.entities.set_player_id(enemy, NPC)
      fx.enemy = enemy
      local attrs = enemy:add_component('stonehearth:attributes')
      attrs:set_attribute('max_health', 100000)
      pcall(radiant.entities.set_health, enemy, 100000)
      attrs:set_attribute('speed', 1)
      radiant.terrain.place_entity(enemy, _ground(ex, ez), { force_iconic = false })
      out.species = tostring(radiant.entities.get_entity_data(enemy, 'stonehearth:species') and radiant.entities.get_entity_data(enemy, 'stonehearth:species').id)
      fx.added, fx.removed = 0, 0
      fx.l1 = radiant.events.listen(enemy, 'stonehearth:buff_added', function(e) if e and e.uri == EFFECT then fx.added = fx.added + 1 end end)
      -- read-only: the game time of each removal (the removal timer fires at its own deadline)
      fx.l2 = radiant.events.listen(enemy, 'stonehearth:buff_removed', function(e)
         if e and e.uri == EFFECT then
            fx.removed = fx.removed + 1
            fx.removed_at = _now()
         end
      end)
      local ward = radiant.entities.create_entity(WARD_URI, { owner = 'player_1' })
      fx.ward = ward
      radiant.terrain.place_entity(ward, _ground(ex + 8, ez), { force_iconic = false })
      out.hostile_pair_n = stonehearth.player:are_entities_hostile(enemy, ward) and 1 or 0
      out.enemy = tostring(enemy)
      out.ward = tostring(ward)
      _state(out)
      log:always('V634REAL carrier: skeleton %s (%s, species %s) and ward %s at distance %s; cell=%s',
         out.enemy, NPC, out.species, out.ward, tostring(out.distance), tostring(V._cell_active))
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.real_state()
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      assert(fx.enemy, 'no carrier armed')
      _state(out)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.real_move_out()
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      assert(fx.enemy and fx.enemy:is_valid(), 'no carrier armed')
      local el = radiant.entities.get_world_grid_location(fx.enemy)
      radiant.entities.move_to_grid_aligned(fx.enemy, _ground(el.x - 40, el.z))
      _state(out)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.real_cleanup()
   local out = { ok_n = 0, destroyed_n = 0 }
   pcall(function()
      for _, l in ipairs({ fx.l1, fx.l2 }) do pcall(function() l:destroy() end) end
      for _, k in ipairs({ 'ward', 'enemy' }) do
         local e = fx[k]
         if e and e:is_valid() then
            local okd = pcall(radiant.entities.destroy_entity, e)
            if okd and not e:is_valid() then out.destroyed_n = out.destroyed_n + 1 else out['left_' .. k] = 1 end
         end
      end
   end)
   pcall(function() _module()._cell_active = false end)
   fx = {}
   out.ok_n = 1
   return out
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v634_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 7561a553
