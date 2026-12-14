--[[
   V-372 host cell (route aoc:drive_v372 via call_handlers/cell_dispatch_handler.lua, gated by mods.aoc.drive_rpc;
   harness only). A REAL net thrower (stonehearth_ace:gizmos:net_thrower, owner player_1) placed on the terrain
   receives the REAL holding-net debuff through radiant.entities.add_buff -- the same Buff -> _create_modifiers ->
   modifiers_lib -> modify_attribute chain a fired net runs -- so the attribute path is exercised unchanged; only
   the shot itself is not fired here (the fired-shot leg is the contract's separate automated carrier).
     setup    spawn + place the net thrower, read the attribute state before anything touches it
     apply    add the holding-net buff; read has/base/effective of multiplicative_dmg_received_modifier
     remove   remove the buff; read again (the materialized base must survive removal as stock's would)
     cleanup  destroy the entity
   Under V372._cell_active the fix books cell_admitted, never the product receipt.
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v372_cell'))
local Point3 = _radiant.csg.Point3
local Cube3 = _radiant.csg.Cube3
local URI = 'stonehearth_ace:gizmos:net_thrower'
local BUFF = 'stonehearth_ace:buffs:holding_net:trapped'   -- manifest alias (file data/buffs/holding_net_trapped/...)
local NAME = 'multiplicative_dmg_received_modifier'

local fx = { entity = nil }

-- plain require (the pregate's require_form stage forbids a pcall-wrapped require); the module table exists in both
-- legs, the gate only decides whether it installs
local function _fix()
   local m = require 'patches.v372_neutraldefault'
   return m
end

local function _origin()
   local o
   pcall(function()
      local t = stonehearth.town:get_town('player_1')
      o = t and t:get_landing_location()
   end)
   if not o then
      pcall(function()
         for _, c in stonehearth.population:get_population('player_1'):get_citizens():each() do
            o = radiant.entities.get_world_grid_location(c)
            if o then break end
         end
      end)
   end
   assert(o, 'no origin (landing location or citizen)')
   return o
end

local function _ground(o, dx, dz)
   local p = Point3(o.x + dx, o.y, o.z + dz)
   local on
   pcall(function() on = radiant.terrain.get_point_on_terrain(p) end)
   return on or p
end

local function _read(out, prefix)
   local e = fx.entity
   local ac = e and e:is_valid() and e:get_component('stonehearth:attributes')
   out[prefix .. '_has_component'] = ac ~= nil
   if not ac then return end
   out[prefix .. '_has'] = ac:has_attribute(NAME)
   local data = rawget(ac, '_sv') and ac._sv._attribute_data and ac._sv._attribute_data[NAME]
   out[prefix .. '_base'] = data and tonumber(data.value) or -1
   out[prefix .. '_effective'] = tonumber(ac:get_attribute(NAME, -2)) or -3   -- explicit default: never reaches the seam
   out[prefix .. '_max_health'] = tonumber(ac:get_attribute('max_health', -1)) or -1
   out[prefix .. '_menace'] = tonumber(ac:get_attribute('menace', -1)) or -1
end

local function _counters(out)
   local V = _fix()
   if V and V.counters then
      for k, v in pairs(V.counters) do out['fix_' .. k] = v end
   end
end

function CELL.setup(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      assert(fx.entity == nil, 'setup already armed; cleanup first')
      local origin = _ground(_origin(), tonumber(arg and arg.dx) or 12, tonumber(arg and arg.dz) or 16)
      local e = radiant.entities.create_entity(URI, { owner = 'player_1' })
      fx.entity = e
      radiant.terrain.place_entity(e, origin, { force_iconic = false })
      out.entity_id = e:get_id()
      out.uri = e:get_uri()
      _read(out, 'before')
      _counters(out)
      log:always('V372CELL setup entity=%d uri=%s has_before=%s', out.entity_id, out.uri, tostring(out.before_has))
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.apply(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      assert(fx.entity and fx.entity:is_valid(), 'setup not armed')
      local V = _fix()
      if V then V._cell_active = true end
      local okA, errA = pcall(radiant.entities.add_buff, fx.entity, BUFF)
      if V then V._cell_active = false end
      out.add_ok = okA
      out.add_err = okA and '' or tostring(errA)
      local bc = fx.entity:get_component('stonehearth:buffs')
      out.buff_present = bc ~= nil and bc:has_buff(BUFF) or false
      _read(out, 'after')
      _counters(out)
      log:always('V372CELL apply buff=%s has=%s base=%s effective=%s', tostring(out.buff_present), tostring(out.after_has), tostring(out.after_base), tostring(out.after_effective))
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.remove(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      assert(fx.entity and fx.entity:is_valid(), 'setup not armed')
      local okR, errR = pcall(radiant.entities.remove_buff, fx.entity, BUFF)
      out.remove_ok = okR
      out.remove_err = okR and '' or tostring(errR)
      local bc = fx.entity:get_component('stonehearth:buffs')
      out.buff_present = bc ~= nil and bc:has_buff(BUFF) or false
      _read(out, 'after')
      _counters(out)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.cleanup(arg)
   local out = { ok_n = 0, destroyed_n = 0 }
   local ok, err = pcall(function()
      local e = fx.entity
      if e and e:is_valid() then
         pcall(radiant.entities.remove_buff, e, BUFF)
         radiant.entities.destroy_entity(e)
         if not e:is_valid() then out.destroyed_n = 1 end
      end
      fx.entity = nil
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

-- Fired-shot leg (the contract's automated carrier), second form after batch180: the SHOOTER A is the hostile
-- 'goblins' net thrower (the NPC player the game itself adds) and the TARGET B is a player_1 net thrower with its
-- siege uses forced to 0 so B never fires or self-destructs (ACE reloadable turrets replace themselves with a stump
-- when they run dry; batch180's goblin target did exactly that and vanished before the poll). The first net lands
-- within a second of setup (batch180 v180a: receipt 0.46 s after setup), so the attribute is captured in a
-- buff-added listener on B the moment the holding net lands (no poll race). Nothing here sets _cell_active: a
-- materialization on B is the natural path, so a receipt in this boot is a genuine automated-boot receipt
-- (provenance: harness village, not the player's game).
local shot = { a = nil, b = nil, cap = nil, listener = nil, a_loc = nil, b_loc = nil, buffs_before = -1 }
local GOBLINS = 'goblins'
local STUMP_URI = 'stonehearth_ace:gizmos:net_thrower:empty'
local TRAP_URI = 'stonehearth_ace:gizmos:traps:holding_net'

local function _read_of(out, prefix, e)
   local ac = e and e:is_valid() and e:get_component('stonehearth:attributes')
   out[prefix .. '_has_component'] = ac ~= nil
   if not ac then return end
   out[prefix .. '_has'] = ac:has_attribute(NAME)
   local data = rawget(ac, '_sv') and ac._sv._attribute_data and ac._sv._attribute_data[NAME]
   out[prefix .. '_base'] = data and tonumber(data.value) or -1
   out[prefix .. '_effective'] = tonumber(ac:get_attribute(NAME, -2)) or -3
end

local function _buff_count(e)
   local n = 0
   pcall(function()
      local bc = e:get_component('stonehearth:buffs')
      if bc then for _ in pairs(bc:get_buffs() or {}) do n = n + 1 end end
   end)
   return n
end

local function _capture()
   local b = shot.b
   if not (b and b:is_valid()) or shot.cap then return end
   if not radiant.entities.has_buff(b, BUFF) then return end
   local cap = { at = stonehearth.calendar:get_elapsed_time() }
   _read_of(cap, 'b', b)
   local V = _fix()
   for k, v in pairs(V.counters) do cap['fix_' .. k] = v end
   shot.cap = cap
   log:always('V372CELL net landed on B %d: has=%s base=%s effective=%s delivered=%s', b:get_id(), tostring(cap.b_has), tostring(cap.b_base), tostring(cap.b_effective), tostring(cap.fix_delivered))
end

-- Returns count, id list and the sweep error ('' when the query ran): a throwing sweep must never read as "clean".
local function _leftovers_near(loc)
   local n, ids = 0, {}
   if not loc then return 0, '', '' end
   local ok, err = pcall(function()
      local cube = Cube3(Point3(loc.x - 3, loc.y - 2, loc.z - 3), Point3(loc.x + 4, loc.y + 4, loc.z + 4))
      for id, e in pairs(radiant.terrain.get_entities_in_cube(cube)) do
         local uri = e:is_valid() and e:get_uri() or ''
         if uri == STUMP_URI or uri == TRAP_URI or uri == URI then
            n = n + 1
            ids[#ids + 1] = tostring(id) .. ':' .. uri:gsub('stonehearth_ace:gizmos:', '')
         end
      end
   end)
   return n, table.concat(ids, ','), ok and '' or tostring(err)
end

function CELL.shot_setup(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      assert(shot.a == nil and shot.b == nil, 'shot fixture already armed; shot_cleanup first')
      local okP, errP = pcall(function()
         stonehearth.player:add_player(GOBLINS, 'stonehearth:kingdoms:goblin', { is_npc = true })
      end)
      out.player_add_ok = okP
      out.player_add_err = okP and '' or tostring(errP):sub(1, 120)
      out.hostile = stonehearth.player:are_player_ids_hostile('player_1', GOBLINS) == true
      local dist = tonumber(arg and arg.dist) or 10
      -- far from the village: a hostile turret near the hearthlings is attacked before it can fire (batch182 v182b:
      -- the goblin shooter vanished without a shot); 70 blocks out on the terrain is beyond the town's sight
      local origin = _ground(_origin(), tonumber(arg and arg.dx) or 70, tonumber(arg and arg.dz) or 70)
      -- B: the player_1 target, passive (uses 0), placed first so it never shoots
      local b = radiant.entities.create_entity(URI, { owner = 'player_1' })
      radiant.terrain.place_entity(b, _ground(origin, dist, 0), { force_iconic = false })
      shot.b = b
      local swb = b:get_component('stonehearth:siege_weapon')
      if swb and swb._sv then swb._sv.num_uses = 0; swb.__saved_variables:mark_changed() end
      out.b_uses = swb and swb._sv and tonumber(swb._sv.num_uses) or -1
      shot.buffs_before = _buff_count(b)
      out.b_buffs_before = shot.buffs_before
      _read_of(out, 'b_before', b)
      shot.cap = nil
      shot.listener = radiant.events.listen(b, 'stonehearth:buff_added', function() _capture() end)
      -- A: the goblins shooter
      local a = radiant.entities.create_entity(URI, { owner = GOBLINS })
      radiant.terrain.place_entity(a, origin, { force_iconic = false })
      shot.a = a
      shot.a_loc = radiant.entities.get_world_grid_location(a)
      shot.b_loc = radiant.entities.get_world_grid_location(b)
      out.a_id = a:get_id()
      out.b_id = b:get_id()
      out.dist = dist
      local sw = a:get_component('stonehearth:siege_weapon')
      out.a_uses = sw and sw._sv and tonumber(sw._sv.num_uses) or -1
      out.a_weapon = stonehearth.combat:get_main_weapon(a) ~= nil
      out.a_ai = a:get_component('stonehearth:ai') ~= nil
      _counters(out)
      log:always('V372CELL shot_setup shooter(goblins)=%d target(player_1)=%d hostile=%s a_uses=%s b_uses=%s', out.a_id, out.b_id, tostring(out.hostile), tostring(out.a_uses), tostring(out.b_uses))
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.shot_state(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      local a, b = shot.a, shot.b
      assert(a and b, 'shot fixture not armed')
      _capture()   -- in case the async event has not been delivered yet
      out.a_valid = a:is_valid()
      out.b_valid = b:is_valid()
      out.a_uses = -1
      out.aggro_b = -1
      out.a_primary_is_b = false
      if out.a_valid then
         local sw = a:get_component('stonehearth:siege_weapon')
         out.a_uses = sw and sw._sv and tonumber(sw._sv.num_uses) or -1
         local pt = stonehearth.combat:get_primary_target(a)
         out.a_primary_is_b = (pt ~= nil and out.b_valid and pt == b)
         local tt = a:get_component('stonehearth:target_tables')
         local aggro = tt and tt:get_target_table('aggro')
         local v = aggro and out.b_valid and aggro:get_value(b) or nil
         out.aggro_b = tonumber(v) or 0
      end
      if out.b_valid then
         out.b_has_net = radiant.entities.has_buff(b, BUFF) == true
         out.b_buffs = _buff_count(b)
         _read_of(out, 'b', b)
      end
      out.cap_present = shot.cap ~= nil
      if shot.cap then for k, v in pairs(shot.cap) do out['cap_' .. k] = v end end
      _counters(out)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.shot_remove_net(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      local b = shot.b
      out.b_valid = b ~= nil and b:is_valid()
      if not out.b_valid then out.ok_n = 1; return end
      local okR, errR = pcall(radiant.entities.remove_buff, b, BUFF)
      out.remove_ok = okR
      out.remove_err = okR and '' or tostring(errR)
      out.b_has_net = radiant.entities.has_buff(b, BUFF) == true
      _read_of(out, 'b', b)
      _counters(out)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.shot_cleanup(arg)
   local out = { ok_n = 0, destroyed_n = 0 }
   local ok, err = pcall(function()
      if shot.listener then pcall(function() shot.listener:destroy() end); shot.listener = nil end
      for _, k in ipairs({ 'b', 'a' }) do
         local e = shot[k]
         if e and e:is_valid() then
            pcall(radiant.entities.remove_buff, e, BUFF)
            radiant.entities.destroy_entity(e)
            if not e:is_valid() then out.destroyed_n = out.destroyed_n + 1 end
         end
         shot[k] = nil
      end
      -- stumps (a shooter that ran dry) and traps (nets) left near the two spots
      local n1, l1, e1 = _leftovers_near(shot.a_loc)
      local n2, l2, e2 = _leftovers_near(shot.b_loc)
      out.leftovers_found = n1 + n2
      out.leftovers = l1 .. ';' .. l2
      out.leftovers_err = e1 .. e2
      local removed, sweep_err = 0, ''
      for _, loc in ipairs({ shot.a_loc, shot.b_loc }) do
         if loc then
            local okS, errS = pcall(function()
               local cube = Cube3(Point3(loc.x - 3, loc.y - 2, loc.z - 3), Point3(loc.x + 4, loc.y + 4, loc.z + 4))
               for _, e in pairs(radiant.terrain.get_entities_in_cube(cube)) do
                  local uri = e:is_valid() and e:get_uri() or ''
                  if uri == STUMP_URI or uri == TRAP_URI or uri == URI then
                     radiant.entities.destroy_entity(e)
                     removed = removed + 1
                  end
               end
            end)
            if not okS then sweep_err = sweep_err .. tostring(errS) end
         end
      end
      out.leftovers_removed = removed
      out.sweep_err = sweep_err
      out.sweep_ok_n = (out.leftovers_err == '' and sweep_err == '') and 1 or 0
      shot.cap = nil
      shot.a_loc = nil
      shot.b_loc = nil
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

-- Persistence block (G-932: the one named leg left before R372): two disposable player_1 net throwers -- T1 gets the
-- real holding net under _cell_active (the wrapper materializes the neutral base 1), the net is removed (base 1 /
-- effective 1); T2 gets an EXPLICIT saved 0 through the component's own set_attribute (the value the shipped default
-- left in older saves) -- then the world is saved explicitly (tools/cells/v372save.ps1) and, after the load,
-- persist_find reads the SAME entities by id: T1 still basic 1 / effective 1 with no new materialization and no
-- receipt, T2 still 0 (the module never migrates a saved value).
local pf = {}

local function _pf_facts(out, prefix, e)
   if not (e and e:is_valid()) then
      out[prefix .. '_valid_n'] = 0
      return
   end
   out[prefix .. '_valid_n'] = 1
   out[prefix .. '_id'] = e:get_id()
   _read_of(out, prefix, e)
   out[prefix .. '_buffs'] = _buff_count(e)
end

function CELL.persist_setup(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      assert(pf.t1 == nil, 'persist fixture already armed; persist_cleanup first')
      local V = _fix()
      local origin = _ground(_origin(), tonumber(arg and arg.dx) or 14, tonumber(arg and arg.dz) or 18)
      local t1 = radiant.entities.create_entity(URI, { owner = 'player_1' })
      local t2 = radiant.entities.create_entity(URI, { owner = 'player_1' })
      pf.t1, pf.t2 = t1, t2
      radiant.terrain.place_entity(t1, origin, { force_iconic = false })
      radiant.terrain.place_entity(t2, _ground(origin, 4, 0), { force_iconic = false })
      _pf_facts(out, 't1_before', t1)
      _pf_facts(out, 't2_before', t2)
      V._cell_active = true
      -- T1: the real net materializes the neutral base through the wrapper, then the net goes away
      local okA, errA = pcall(radiant.entities.add_buff, t1, BUFF)
      out.t1_add_ok_n = okA and 1 or 0
      out.t1_add_err = okA and '' or tostring(errA)
      _pf_facts(out, 't1_under_net', t1)
      local okR, errR = pcall(radiant.entities.remove_buff, t1, BUFF)
      out.t1_remove_ok_n = okR and 1 or 0
      out.t1_remove_err = okR and '' or tostring(errR)
      -- T2: an explicit saved 0 through the component's own setter (the shape older saves carry)
      local ac2 = t2:get_component('stonehearth:attributes')
      local okS, errS = pcall(function() ac2:set_attribute(NAME, 0) end)
      out.t2_set_ok_n = okS and 1 or 0
      out.t2_set_err = okS and '' or tostring(errS)
      V._cell_active = false
      _pf_facts(out, 't1', t1)
      _pf_facts(out, 't2', t2)
      _counters(out)
      out.elapsed = stonehearth.calendar:get_elapsed_time()
      log:always('V372CELL persist setup t1=%d base=%s eff=%s t2=%d base=%s eff=%s', t1:get_id(), tostring(out.t1_base), tostring(out.t1_effective), t2:get_id(), tostring(out.t2_base), tostring(out.t2_effective))
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.persist_pause(arg)
   local out = { ok_n = 0 }
   pcall(function() pf.speed0 = stonehearth.game_speed:get_game_speed() end)
   local okP = pcall(function() stonehearth.game_speed:set_game_speed(0, true) end)
   out.paused_n = okP and 1 or 0
   out.ok_n = 1
   return out
end

function CELL.persist_resume(arg)
   local out = { ok_n = 0 }
   local okP = pcall(function() stonehearth.game_speed:set_game_speed(pf.speed0 or 1, true) end)
   out.resumed_n = okP and 1 or 0
   out.ok_n = 1
   return out
end

function CELL.persist_state(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      _pf_facts(out, 't1', pf.t1)
      _pf_facts(out, 't2', pf.t2)
      _counters(out)
      out.elapsed = stonehearth.calendar:get_elapsed_time()
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

-- After the load: the SAME entities by id.
function CELL.persist_find(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      local id1, id2 = tonumber(arg and arg.id1), tonumber(arg and arg.id2)
      assert(id1 and id2, 'no entity ids')
      pf.t1 = radiant.entities.get_entity(id1)
      pf.t2 = radiant.entities.get_entity(id2)
      _pf_facts(out, 't1', pf.t1)
      _pf_facts(out, 't2', pf.t2)
      _counters(out)
      out.elapsed = stonehearth.calendar:get_elapsed_time()
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.persist_cleanup(arg)
   local out = { ok_n = 0, destroyed_n = 0 }
   for _, k in ipairs({ 't1', 't2' }) do
      local e = pf[k]
      if e and e:is_valid() then
         pcall(radiant.entities.remove_buff, e, BUFF)
         local okd = pcall(radiant.entities.destroy_entity, e)
         if okd and not e:is_valid() then out.destroyed_n = out.destroyed_n + 1 else out['left_' .. k] = 1 end
      end
   end
   pf = {}
   out.ok_n = 1
   return out
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v372_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file d5f22f37
