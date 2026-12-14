--[[
   V-379 natural delivery fixture (route aoc:drive_v1379, pseudo-id 1379, via call_handlers/cell_dispatch_handler.lua;
   gated by mods.aoc.drive_rpc; harness only, disposable village world). Default composition: nothing in the product
   path is wrapped or observed, no siege start_thinking is called by the cell, and no product counter is written.

   Why a ranged breaker: the product's gate (v379_siegegate.lua, the entity-bound replica of ACE
   basic_run_to_siege_object.lua:8-31) only matters when the siege action STARTS THINKING while its entity is
   assaulting or defending. Siblings of a running unit do not think (native ExecutionFrame), so the think happens when
   the 'stonehearth:combat' frame restarts after an attack finished. A melee attack ends its assault inside its own
   run (the ogre carrier, G942: 0 in-combat thinks). A ranged shot keeps its assault open until the projectile's
   impact or pre_destroy (ace_attack_ranged_action.lua:114-154), so a restart while a slow projectile is still flying
   is a real in-combat think. The ACE Candledark witch is the shipped ranged siege breaker with the slowest projectile:
   witch_spell projectile_speed 14, range 25 (entities/weapons/candledark/witch_spell), shot at frame 18 of a 32-frame
   effect or frame 42 of archer_1h_shoot; its tuning equips basic_door_breaker_abilities, which inject ACE's
   basic_run_to_siege_object. At 20 blocks the bolt flies ~1.4 game s, longer than the rest of either effect.

     deliver_setup    the world's own NPC player 'undead' (stonehearth:data:npc_index, hostile to strangers) gets ONE
                      witch through the game's spawn path (game_master_lib.create_citizens, role candledark_witch,
                      tuning stonehearth_ace:monster_tuning:candledark:witch -- the Candledark invasions' own tuning);
                      HP pinned high so the village cannot end the fight. Its target is a disposable player_1 rabbit
                      ~20 blocks away (unkillable, speed 1, menace 2000 so the witch's own aggro table prefers it).
                      From here the witch's OWN AI shoots; when its combat frame restarts while a bolt is in flight the
                      product's normal gated branch prints the bounded `V379 DELIVERED #1`.
     deliver_state    read-only: product counter deltas, witch/rabbit facts, a read-only game-loop sampler's count of
                      loops in which the witch was assaulting and of gated increments seen while it was assaulting
     deliver_cleanup  stops the sampler, destroys the rabbit first (a bolt in flight then takes the stock invalid-target
                      branch) and then the witch; exact accounting

   A receipt printed earlier in the session makes setup skip the fixture.
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v379_deliver'))
local Point3 = _radiant.csg.Point3
local Cube3 = _radiant.csg.Cube3

local OWNER = 'player_1'
local NPC = 'undead'
local ROLE = 'candledark_witch'
local GENDER = 'female'
local TUNING = 'stonehearth_ace:monster_tuning:candledark:witch'
local ACE_RTS = 'stonehearth_ace.ai.actions.siege.basic_run_to_siege_object'
local GML = 'stonehearth.lib.game_master.game_master_lib'
local TARGET_URI = 'stonehearth:rabbit'
local HP = 100000
local MENACE = 2000
local MAX_LOOPS = 6000
local D = 0.7071
local DIRS = { { 1, 0 }, { -1, 0 }, { 0, 1 }, { 0, -1 }, { D, D }, { -D, -D }, { D, -D }, { -D, D } }
-- distances of the target and the witch from the landing location (witch -> target = 20 blocks)
local SPANS = { { 24, 44 }, { 20, 40 }, { 16, 36 } }
local KEYS = { 'thinks', 'gated', 'passed', 'err' }

local F = nil   -- the live fixture

local function V()
   local m = require 'patches.v379_siegegate'   -- not a tail call: env.lua resolves the requiring module from this frame
   return m
end

local function b(v) return v and 1 or 0 end

local function snapc()
   local t, c = {}, V().counters
   for _, k in ipairs(KEYS) do t[k] = tonumber(c[k]) or 0 end
   return t
end

local function units_near(p, r)
   local n = 0
   local ok = pcall(function()
      local cube = Cube3(Point3(p.x - r, p.y - 3, p.z - r), Point3(p.x + r + 1, p.y + 4, p.z + r + 1))
      for _, e in pairs(radiant.terrain.get_entities_in_cube(cube) or {}) do
         if e:is_valid() and e:get_component('stonehearth:ai') then n = n + 1 end
      end
   end)
   return ok and n or -1
end

local function ground(x, z, y)
   local ok, p = pcall(function() return radiant.terrain.get_point_on_terrain(Point3(math.floor(x + 0.5), y, math.floor(z + 0.5))) end)
   return ok and p or nil
end

-- target and witch points on terrain along one direction from the landing location; prefer a pair with no AI unit
-- near either point
local function find_site(o)
   local first = nil
   for _, span in ipairs(SPANS) do
      for _, d in ipairs(DIRS) do
         local tp = ground(o.x + d[1] * span[1], o.z + d[2] * span[1], o.y)
         local wp = ground(o.x + d[1] * span[2], o.z + d[2] * span[2], o.y)
         if tp and wp and math.abs(tp.y - wp.y) <= 4 then
            local nt, nw = units_near(tp, 6), units_near(wp, 6)
            if nt == 0 and nw == 0 then return tp, wp, nt + nw end
            first = first or { tp, wp, nt + nw }
         end
      end
   end
   if first then return first[1], first[2], first[3] end
   return nil
end

local function stop_sampler()
   if F and F.sampler then
      local s = F.sampler
      F.sampler = nil
      pcall(function() s:destroy() end)
   end
end

local function sample_body()
   F.loops = F.loops + 1
   local w = F.witch
   if not (w and w:is_valid()) then
      F.witch_gone_loop = F.loops
      stop_sampler()
      return
   end
   local a = stonehearth.combat:get_assaulting(w) and true or false
   if a then F.assault_loops = F.assault_loops + 1 end
   local okp, pt = pcall(function() return stonehearth.combat:get_primary_target(w) end)
   if okp and pt and pt:is_valid() and pt:get_id() == F.tid then F.primary_loops = F.primary_loops + 1 end
   local g = tonumber(V().counters.gated) or 0
   if g > F.last_gated then
      -- the gate ran in a think between the previous sample and this one; the bolt that opened the assault is still
      -- in flight for several loops, so the assault is visible on one side of that think
      if a or F.prev_a then F.gated_assaulting = F.gated_assaulting + (g - F.last_gated) else F.gated_other = F.gated_other + (g - F.last_gated) end
      F.last_gated = g
   end
   F.prev_a = a
   if F.loops >= F.max_loops then stop_sampler() end
end

local function on_sample()
   if not F then return end
   local ok, err = pcall(sample_body)
   if not ok then
      F.sampler_err = tostring(err)
      stop_sampler()
   end
end

local function equipped(e)
   local uris, abilities, weapon = {}, nil, nil
   pcall(function()
      local ec = e:get_component('stonehearth:equipment')
      for slot, item in pairs((ec and ec:get_all_items()) or {}) do
         local u = item and item:is_valid() and tostring(item:get_uri()) or ''
         uris[#uris + 1] = tostring(slot) .. '=' .. u
         if u:find('basic_door_breaker', 1, true) then abilities = u end
         if u:find('witch_spell', 1, true) then weapon = u end
      end
   end)
   return table.concat(uris, ','), abilities, weapon
end

function CELL.deliver_setup(arg)
   local out = { ok_n = 0, err = '', skipped_n = 0 }
   local ok, err = pcall(function()
      assert(F == nil, 'a fixture is live: cleanup first')
      local factory = radiant.mods.require(ACE_RTS)
      local RTS = type(factory) == 'table' and rawget(factory, '_base_action') or nil
      out.fix_live_n = b(type(RTS) == 'table' and rawget(RTS, '_sperf_v379') == true)
      out.mp_n = b(require('lib.mp_gate').latched())
      local c0 = snapc()
      out.gated_before = c0.gated
      out.thinks_before = c0.thinks
      assert(out.fix_live_n == 1, 'V-379 fix is not live on the ACE siege action')
      assert(out.mp_n == 0, 'not a single-player session')
      if c0.gated ~= 0 then
         -- the bounded receipt is printed at the first gate: already spent by an earlier carrier in this session
         out.skipped_n = 1
         out.ok_n = 1
         return
      end
      out.hostile_n = b(stonehearth.player:are_player_ids_hostile(NPC, OWNER))
      assert(out.hostile_n == 1, NPC .. ' is not hostile to ' .. OWNER)
      local pop = stonehearth.population:get_population(NPC)
      assert(pop, 'no ' .. NPC .. ' population')
      local gml = radiant.mods.require(GML)
      assert(type(gml) == 'table' and type(gml.create_citizens) == 'function', 'game_master_lib.create_citizens missing')
      local town = stonehearth.town:get_town(OWNER)
      local o = town and town:get_landing_location()
      assert(o, 'no landing location')
      local tp, wp, near = find_site(o)
      assert(tp, 'no target/witch terrain pair around the landing location')
      out.target_at = tostring(tp)
      out.witch_at = tostring(wp)
      out.units_near = near
      out.distance = math.floor(math.sqrt((tp.x - wp.x) ^ 2 + (tp.z - wp.z) ^ 2) + 0.5)
      -- every precondition holds; the world is mutated only from here
      F = { c0 = c0, created = 0, loops = 0, max_loops = tonumber(arg and arg.max_loops) or MAX_LOOPS, assault_loops = 0,
            primary_loops = 0, gated_assaulting = 0, gated_other = 0, last_gated = c0.gated, prev_a = false, sampler_err = '' }
      local t = radiant.entities.create_entity(TARGET_URI, { owner = OWNER })
      F.target, F.tid, F.created = t, t:get_id(), 1
      F.target_s = tostring(t)
      radiant.entities.set_player_id(t, OWNER)   -- a critter's json player id wins over the create option
      local ta = t:add_component('stonehearth:attributes')
      ta:set_attribute('max_health', HP)
      ta:set_attribute('speed', 1)
      ta:set_attribute('menace', MENACE)
      radiant.entities.set_health(t, HP)
      radiant.terrain.place_entity(t, tp, { force_iconic = false })
      local mobs = gml.create_citizens(pop, { from_population = { role = ROLE, gender = GENDER, min = 1, max = 1 }, tuning = TUNING }, wp,
         { player_id = OWNER })
      local w = type(mobs) == 'table' and mobs[1] or nil
      assert(w and w:is_valid(), 'no witch created')
      F.witch, F.wid, F.created = w, w:get_id(), 2
      F.witch_s = tostring(w)
      if not radiant.entities.get_world_location(w) then radiant.terrain.place_entity(w, wp) end
      w:add_component('stonehearth:attributes'):set_attribute('max_health', HP)   -- the witch's attributes are basic
      radiant.entities.set_health(w, HP)
      out.equipped, out.abilities_uri, out.weapon_uri = equipped(w)
      out.abilities_n = b(out.abilities_uri ~= nil)
      out.weapon_n = b(out.weapon_uri ~= nil)
      out.witch_player = tostring(radiant.entities.get_player_id(w))
      out.target_player = tostring(radiant.entities.get_player_id(t))
      out.hostile_pair_n = b(stonehearth.player:are_entities_hostile(w, t))
      out.witch = F.wid
      out.witch_s = F.witch_s
      out.target = F.tid
      out.target_s = F.target_s
      F.sampler = radiant.on_game_loop('aoc v379 deliver sampler', on_sample)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   log:always('V379DELIVER setup ok=%d skipped=%d witch=%s target=%s at %s/%s abilities=%s err=%s', out.ok_n, out.skipped_n,
      tostring(out.witch_s), tostring(out.target_s), tostring(out.witch_at), tostring(out.target_at), tostring(out.abilities_uri), out.err)
   return out
end

function CELL.deliver_state(arg)
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      local c1 = snapc()
      local base = F and F.c0 or c1
      for _, k in ipairs(KEYS) do out['d_' .. k] = c1[k] - (base[k] or 0) end
      out.gated = c1.gated
      out.fixture_n = b(F ~= nil and F.witch ~= nil)
      if F then
         out.loops = F.loops
         out.assault_loops = F.assault_loops
         out.primary_loops = F.primary_loops
         out.gated_assaulting = F.gated_assaulting
         out.gated_other = F.gated_other
         out.sampler_live_n = b(F.sampler ~= nil)
         out.sampler_err = F.sampler_err
         local w, t = F.witch, F.target
         out.witch_valid_n = b(w and w:is_valid())
         if out.witch_valid_n == 1 then
            out.witch_hp = radiant.entities.get_health(w) or -1
            out.witch_assaulting_n = b(stonehearth.combat:get_assaulting(w))
            out.witch_loc = tostring(radiant.entities.get_world_grid_location(w))
         end
         out.target_valid_n = b(t and t:is_valid())
         if out.target_valid_n == 1 then
            out.target_hp = radiant.entities.get_health(t) or -1
            out.target_loc = tostring(radiant.entities.get_world_grid_location(t))
         end
      end
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

local function retire(e, out, tag)
   if not e then return end
   if e:is_valid() then
      local okD, eD = pcall(radiant.entities.destroy_entity, e)
      if not okD then out.destroy_err = out.destroy_err .. tag .. ':' .. tostring(eD) .. ' ' end
      if e:is_valid() then out.still_valid = out.still_valid + 1 else out.destroyed = out.destroyed + 1 end
   else
      out.already_invalid = out.already_invalid + 1
   end
end

function CELL.deliver_cleanup(arg)
   local out = { ok_n = 0, err = '', created = 0, destroyed = 0, already_invalid = 0, still_valid = 0, destroy_err = '', sampler_stopped_n = 0 }
   local ok, err = pcall(function()
      if not F then return end
      stop_sampler()
      out.sampler_stopped_n = b(F.sampler == nil)
      out.created = F.created
      -- the target first: a bolt still in flight takes the stock invalid-target branch while its attacker is valid
      retire(F.target, out, 'target')
      retire(F.witch, out, 'witch')
      out.npc_population_kept_n = b(stonehearth.population:get_population(NPC) ~= nil)
   end)
   if ok and out.still_valid == 0 then F = nil end
   if not ok then out.err = tostring(err) end
   out.ok_n = ok and 1 or 0
   log:always('V379DELIVER cleanup ok=%d created=%d destroyed=%d gone=%d still=%d err=%s %s', out.ok_n, out.created, out.destroyed,
      out.already_invalid, out.still_valid, out.err, out.destroy_err)
   return out
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v1379_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 5b6dacbf
