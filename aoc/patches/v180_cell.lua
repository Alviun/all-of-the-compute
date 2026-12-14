--[[
   Combat fixture (route aoc:drive_v180 via call_handlers/cell_dispatch_handler.lua,
   gated by mods.aoc.drive_rpc; harness only, disposable worlds). One real melee
   fight in the village so three read-only censuses get a carrier in one boot:
   V-180 (combat-idle shuffle/leash instrumentation, patches/v180_census.lua),
   V-190 (ACE move_to_targetable_location census, v0650_instruments v190_census:
   the promoted archer is the ranged carrier) and V-464 (HitStun generations,
   patches/v464_census.lua).
     setup {footmen, archers, goblins, goblin_hp}  promote player_1 workers through the real
            JobComponent:promote_to (non-NPC: job equipment is equipped), create the
            'goblins' NPC player exactly like the game (add_player(is_npc)) when
            absent, spawn goblins with cleavers on real terrain ~14 blocks away,
            leash them there (radius 12, so they hold the fight), aggressive stance
            and aggro on both sides.
     state  alive/hp of both sides, distances, hit counts from the censuses
     teardown destroy the goblins that are still alive (the promoted citizens stay;
            the world is disposable)
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v180cell'))
local Point3 = _radiant.csg.Point3

local GOBLIN_URI = 'stonehearth:monsters:goblins:goblin'
local CLEAVER = 'stonehearth:weapons:jagged_cleaver'
local fx = { soldiers = {}, goblins = {}, origin = nil, errors = 0 }

local function _citizens(player_id)
   local out = {}
   pcall(function()
      local pop = stonehearth.population:get_population(player_id)
      for _, c in pop:get_citizens():each() do
         if c and c:is_valid() then out[#out + 1] = c end
      end
   end)
   return out
end

local function _job(e)
   local j = e:get_component('stonehearth:job')
   return j and j:get_job_uri() or ''
end

local function _promote(n, job_uri, taken)
   local made = {}
   for _, c in ipairs(_citizens('player_1')) do
      if #made >= n then break end
      if not taken[c:get_id()] and _job(c) == 'stonehearth:jobs:worker' then
         local ok, err = pcall(function() c:get_component('stonehearth:job'):promote_to(job_uri) end)
         if ok then
            taken[c:get_id()] = true
            made[#made + 1] = c
         else
            fx.errors = fx.errors + 1
            log:always('V180FIX promote %s failed: %s', job_uri, tostring(err))
         end
      end
   end
   return made
end

local function _spawn_goblins(n, at, hp)
   local made = {}
   if not stonehearth.population:get_population('goblins') then
      stonehearth.player:add_player('goblins', 'stonehearth:kingdoms:goblin', { is_npc = true })
   end
   for i = 1, n do
      local g = radiant.entities.create_entity(GOBLIN_URI, { owner = 'goblins' })
      pcall(radiant.entities.equip_item, g, CLEAVER)
      if hp then
         -- tough goblins keep the melee assault alive for the whole observation window
         local ok, err = pcall(function()
            radiant.entities.set_attribute(g, 'max_health', hp)
            radiant.entities.set_health(g, hp)
         end)
         if not ok then
            fx.errors = fx.errors + 1
            log:always('V180FIX tough hp failed: %s', tostring(err))
         end
      end
      local p = radiant.terrain.get_point_on_terrain(Point3(at.x + (i % 3), at.y, at.z + math.floor(i / 3)))
      radiant.terrain.place_entity_at_exact_location(g, p)
      pcall(function()
         stonehearth.combat:set_leash(g, p, 12)
         g:add_component('stonehearth:leash'):create_leash(p, 12, 12)
      end)
      made[#made + 1] = g
   end
   return made
end

function CELL.setup(arg)
   local nf = tonumber(arg and arg.footmen) or 2
   local na = tonumber(arg and arg.archers) or 1
   local ng = tonumber(arg and arg.goblins) or 3
   local hp = tonumber(arg and arg.goblin_hp)
   local taken = {}
   local footmen = _promote(nf, 'stonehearth:jobs:footman', taken)
   local archers = _promote(na, 'stonehearth:jobs:archer', taken)
   for _, e in ipairs(footmen) do fx.soldiers[#fx.soldiers + 1] = e end
   for _, e in ipairs(archers) do fx.soldiers[#fx.soldiers + 1] = e end
   assert(#fx.soldiers > 0, 'no worker could be promoted')
   local o = radiant.entities.get_world_grid_location(fx.soldiers[1])
   assert(o, 'first soldier has no location')
   fx.origin = o
   fx.goblins = _spawn_goblins(ng, Point3(o.x + 14, o.y, o.z + 3), hp)
   -- V-839: backpack = N puts N logs into every soldier's backpack before the fight
   local nb, packed = tonumber(arg and arg.backpack) or 0, 0
   for _, s in ipairs(fx.soldiers) do
      for _ = 1, nb do
         local ok = pcall(function()
            local bp = s:get_component('stonehearth:storage')
            local item = radiant.entities.create_entity('stonehearth:resources:wood:oak_log', { owner = s })
            if bp and bp:add_item(item) then packed = packed + 1 else radiant.entities.destroy_entity(item) end
         end)
         if not ok then fx.errors = fx.errors + 1 end
      end
   end
   for _, s in ipairs(fx.soldiers) do
      pcall(function() stonehearth.combat:set_stance(s, 'aggressive') end)
      for _, g in ipairs(fx.goblins) do
         pcall(function() radiant.entities.get_target_table(s, 'aggro'):set_value(g, 10) end)
         pcall(function() radiant.entities.get_target_table(g, 'aggro'):set_value(s, 10) end)
      end
   end
   local ids = {}
   for _, s in ipairs(fx.soldiers) do ids[#ids + 1] = s:get_id() .. ':' .. _job(s) end
   local gids = {}
   for _, g in ipairs(fx.goblins) do gids[#gids + 1] = g:get_id() end
   log:always('V180FIX setup soldiers=[%s] goblins=[%s] origin=%s errors=%d', table.concat(ids, ','), table.concat(gids, ','), tostring(o), fx.errors)
   return { ok = true, ok_n = 1, footmen = #footmen, archers = #archers, goblins = #fx.goblins, soldiers = table.concat(ids, ','), goblin_ids = table.concat(gids, ','), errors = fx.errors, backpack_items = packed }
end

function CELL.state()
   local out = { ok = true, ok_n = 1, soldiers_alive = 0, goblins_alive = 0, soldier_hp = 0, goblin_hp = 0, min_dist = 999, errors = fx.errors }
   for _, s in ipairs(fx.soldiers) do
      if s:is_valid() and (radiant.entities.get_health(s) or 0) > 0 then
         out.soldiers_alive = out.soldiers_alive + 1
         out.soldier_hp = out.soldier_hp + math.floor(radiant.entities.get_health(s) or 0)
      end
   end
   for _, g in ipairs(fx.goblins) do
      if g:is_valid() and (radiant.entities.get_health(g) or 0) > 0 then
         out.goblins_alive = out.goblins_alive + 1
         out.goblin_hp = out.goblin_hp + math.floor(radiant.entities.get_health(g) or 0)
         for _, s in ipairs(fx.soldiers) do
            if s:is_valid() then
               local a, b = radiant.entities.get_world_grid_location(s), radiant.entities.get_world_grid_location(g)
               if a and b then
                  local d = math.max(math.abs(a.x - b.x), math.abs(a.z - b.z))
                  if d < out.min_dist then out.min_dist = d end
               end
            end
         end
      end
   end
   return out
end

function CELL.teardown()
   local n = 0
   for _, g in ipairs(fx.goblins) do
      if g:is_valid() then
         pcall(radiant.entities.destroy_entity, g)
         n = n + 1
      end
   end
   fx.goblins = {}
   log:always('V180FIX teardown goblins_destroyed=%d errors=%d', n, fx.errors)
   return { ok = true, ok_n = 1, destroyed = n, errors = fx.errors }
end

-- Ledge carrier (V-180, 2026-11-02): the fight on a raised 3 x 3 terrain platform (tag 200 body, tag 301 top, as stock
-- create_elevated_lake), footmen and one tough goblin on top, the goblin leashed to the centre. A 1.5-block sidestep
-- from the platform proposes points beyond its edge, where get_standable_point finds the ground below; the census
-- counts those destinations (V180CENSUS dy) and ledge_state counts footmen that ended up below the top.
local LG = nil
local Cube3 = _radiant.csg.Cube3

local function _census()
   -- not a tail call: env.lua resolves the requiring module from this frame
   local ok, m = pcall(function() local mm = require 'patches.v180_census'; return mm end)
   return ok and m or nil
end

local function _ledge_site(h)
   local town = stonehearth.town:get_town('player_1')
   local c = town and town:get_landing_location()
   assert(c, 'no landing location')
   for _, r in ipairs({ 18, 26, 34, 44, 56, 70 }) do
      for _, d in ipairs({ { 1, 0 }, { -1, 0 }, { 0, 1 }, { 0, -1 }, { 1, 1 }, { -1, -1 }, { 1, -1 }, { -1, 1 } }) do
         local p = radiant.terrain.get_point_on_terrain(Point3(c.x + d[1] * r, 0, c.z + d[2] * r))
         local ok = p ~= nil
         for x = 0, 4 do
            for z = 0, 4 do
               local q = ok and radiant.terrain.get_point_on_terrain(Point3(p.x + x, 0, p.z + z))
               if not q or q.y ~= p.y then ok = false end
            end
         end
         if ok and next(radiant.terrain.get_entities_in_cube(Cube3(p + Point3(-1, 0, -1), p + Point3(6, h + 4, 6))) or {}) == nil then
            return p
         end
      end
   end
end

-- a knocked-out citizen neither fights nor sidesteps: it is no carrier
local function _incapacitated(s)
   local out = false
   pcall(function()
      local ic = s:get_component('stonehearth:incapacitation')
      local st = ic and ic._sv and ic._sv.sm and ic._sv.sm:get_current_state()
      out = st ~= nil and st ~= 'normal'
   end)
   return out
end

-- departure record (V-180, 2026-11-02; recorded, never judged): when a footman's grid location falls below the top
-- while the goblin lives, its active AI activities at that moment (AIComponent:get_active_activities) are logged with
-- its last sidestep run (where it stood, where it was sent) and booked by what it is doing then: sidestep (combat:idle
-- running go_toward_location), incapacitated, patrol, other. The booking names the activity at that moment, not the
-- cause: a footman that follows a goblin which left the top is booked as other. One departure per footman until
-- ledge_place puts it back on the top.
local function _leave_kind(acts)
   local joined = ',' .. table.concat(acts, ',') .. ','
   if joined:find(',stonehearth:combat:idle,', 1, true) and joined:find(',stonehearth:go_toward_location,', 1, true) then return 'sidestep' end
   if joined:find('incapacitated', 1, true) then return 'incapacitated' end
   if joined:find(',stonehearth:patrol,', 1, true) then return 'patrol' end
   return 'other'
end
CELL._leave_kind = _leave_kind

local function _leave_watch()
   LG.traces, LG.leaves = {}, 0
   LG.leave_kinds = { sidestep = 0, incapacitated = 0, patrol = 0, other = 0 }
   for _, s in ipairs(LG.footmen) do
      local id = s:get_id()
      LG.traces[#LG.traces + 1] = radiant.entities.trace_grid_location(s, 'v180 ledge leave')
         :on_changed(function()
            pcall(function()
               if not LG or LG.left_seen and LG.left_seen[id] then return end
               local at = radiant.entities.get_world_grid_location(s)
               local g = LG.goblin
               if not (at and at.y < LG.top and g and g:is_valid() and (radiant.entities.get_health(g) or 0) > 0) then return end
               LG.left_seen = LG.left_seen or {}
               LG.left_seen[id] = true
               LG.leaves = LG.leaves + 1
               local acts = {}
               local kind = 'other'
               pcall(function()
                  for a in pairs(s:get_component('stonehearth:ai'):get_active_activities()) do acts[#acts + 1] = tostring(a) end
                  table.sort(acts)
                  kind = _leave_kind(acts)
               end)
               LG.leave_kinds[kind] = LG.leave_kinds[kind] + 1
               LG.left_kind = LG.left_kind or {}
               LG.left_kind[id] = kind
               local ga = radiant.entities.get_world_grid_location(g)
               local lr = LG.census and LG.census.last_run and LG.census.last_run[id]
               log:always('V180LEAVE entity=%d kind=%s at=%s goblin_at=%s goblin_hp=%d last_sidestep=%s->%s activities=%s', id, kind, tostring(at),
                  tostring(ga), math.floor(radiant.entities.get_health(g) or 0), tostring(lr and lr.at), tostring(lr and lr.dest), table.concat(acts, ','))
            end)
         end)
   end
end
local function _leave_unwatch()
   for _, t in ipairs(LG and LG.traces or {}) do pcall(function() t:destroy() end) end
   if LG then LG.traces = {} end
end

function CELL.ledge(arg)
   assert(LG == nil, 'a ledge is live: ledge_cleanup first')
   local h = tonumber(arg and arg.h) or 2
   local nf = tonumber(arg and arg.footmen) or 2
   local hp = tonumber(arg and arg.goblin_hp) or 3000
   local p = _ledge_site(h)
   assert(p, 'no flat free 5 x 5 site')
   local x, y, z = p.x, p.y, p.z
   local platform = Cube3(Point3(x + 1, y, z + 1), Point3(x + 4, y + h, z + 4))
   local air = radiant.terrain.intersect_cube(platform)
   assert(air ~= nil and air:get_area() == 0, 'the platform volume is not air')
   if h > 1 then radiant.terrain.add_cube(Cube3(Point3(x + 1, y, z + 1), Point3(x + 4, y + h - 1, z + 4), 200)) end
   radiant.terrain.add_cube(Cube3(Point3(x + 1, y + h - 1, z + 1), Point3(x + 4, y + h, z + 4), 301))
   local top = y + h
   LG = { h = h, platform = platform, ground = p, top = top, footmen = {}, goblin = nil }
   -- the V-180 fix books this fixture's refusals as cell traffic (no receipt)
   local okL, VL = pcall(function() local m = require 'patches.v180_ledgeshuffle'; return m end)
   if okL and VL then VL._cell_active = true; LG.vl = VL; LG.vl0 = VL.counters.cell_rejected; LG.npc0 = VL.counters.npc_kept or 0 end
   -- footmen: the ones promoted earlier first, then fresh promotions
   local taken = {}
   for _, s in ipairs(fx.soldiers) do
      taken[s:get_id()] = true
      -- a footman knocked out in an earlier phase is no carrier: a fresh worker is promoted in its place
      if #LG.footmen < nf and s:is_valid() and _job(s) == 'stonehearth:jobs:footman' and not _incapacitated(s)
            and radiant.entities.exists_in_world(s) then
         LG.footmen[#LG.footmen + 1] = s
      end
   end
   if #LG.footmen < nf then
      for _, s in ipairs(_promote(nf - #LG.footmen, 'stonehearth:jobs:footman', taken)) do
         LG.footmen[#LG.footmen + 1] = s
         fx.soldiers[#fx.soldiers + 1] = s
      end
   end
   assert(#LG.footmen > 0, 'no footman')
   if not stonehearth.population:get_population('goblins') then
      stonehearth.player:add_player('goblins', 'stonehearth:kingdoms:goblin', { is_npc = true })
   end
   local centre = Point3(x + 2, top, z + 2)
   local g = radiant.entities.create_entity(GOBLIN_URI, { owner = 'goblins' })
   pcall(radiant.entities.equip_item, g, CLEAVER)
   radiant.entities.set_attribute(g, 'max_health', hp)
   radiant.entities.set_health(g, hp)
   radiant.terrain.place_entity_at_exact_location(g, centre)
   pcall(function()
      stonehearth.combat:set_leash(g, centre, 1)
      g:add_component('stonehearth:leash'):create_leash(centre, 1, 1)
   end)
   LG.goblin = g
   local spots = { Point3(x + 1, top, z + 2), Point3(x + 3, top, z + 2), Point3(x + 2, top, z + 1) }
   for i, s in ipairs(LG.footmen) do
      radiant.terrain.place_entity_at_exact_location(s, spots[((i - 1) % #spots) + 1])
      pcall(function() stonehearth.combat:set_stance(s, 'aggressive') end)
      pcall(function() radiant.entities.get_target_table(s, 'aggro'):set_value(g, 10) end)
      pcall(function() radiant.entities.get_target_table(g, 'aggro'):set_value(s, 10) end)
   end
   local C = _census()
   local cn = C and C.counters or {}
   LG.c0 = { dy_big_player = cn.dy_big_player or 0, drop_player = cn.drop_player or 0, rise_player = cn.rise_player or 0,
             dy_big_npc = cn.dy_big_npc or 0, shuffle_runs = cn.shuffle_runs or 0, fp_drop = cn.fp_drop or 0,
             think_big_player = cn.think_big_player or 0, think_big_npc = cn.think_big_npc or 0,
             ran_big_player = cn.ran_big_player or 0, ran_big_npc = cn.ran_big_npc or 0,
             done_big = cn.done_big or 0, below_big = cn.below_big or 0, below2_big = cn.below2_big or 0,
             done_level = cn.done_level or 0, below_level = cn.below_level or 0, below2_level = cn.below2_level or 0 }
   LG.census = C
   -- movement attribution: the census names the actions behind every path of these footmen that ends 2+ blocks down
   if C and C.watch then for _, s in ipairs(LG.footmen) do C.watch[s:get_id()] = true end end
   _leave_watch()
   log:always('V180FIX ledge h=%d site=%s top=%d footmen=%d goblin=%d', h, tostring(p), top, #LG.footmen, g:get_id())
   return { ok_n = 1, h = h, site = tostring(p), top = top, footmen = #LG.footmen, goblin = g:get_id() }
end

-- puts the footmen back on the top beside the goblin and renews aggro (freshly promoted footmen may wander off first);
-- a footman put back can be booked as a departure again
function CELL.ledge_place()
   if not LG then return { ok_n = 0, err = 'no ledge' } end
   local x, z, top = LG.ground.x, LG.ground.z, LG.top
   local spots = { Point3(x + 1, top, z + 2), Point3(x + 3, top, z + 2), Point3(x + 2, top, z + 1) }
   local n = 0
   for i, s in ipairs(LG.footmen) do
      if s:is_valid() then
         radiant.terrain.place_entity_at_exact_location(s, spots[((i - 1) % #spots) + 1])
         pcall(function() radiant.entities.get_target_table(s, 'aggro'):set_value(LG.goblin, 10) end)
         pcall(function() radiant.entities.get_target_table(LG.goblin, 'aggro'):set_value(s, 10) end)
         if LG.left_seen then LG.left_seen[s:get_id()] = nil end
         if LG.left_kind then LG.left_kind[s:get_id()] = nil end
         n = n + 1
      end
   end
   return { ok_n = 1, placed = n }
end

function CELL.ledge_state()
   if not LG then return { ok_n = 0, err = 'no ledge' } end
   local out = { ok_n = 1, on_top = 0, below = 0, far = 0, goblin_hp = -1, min_dist = 999, sidestep_below = 0, sidestep_dist = -1,
                 sidestep_drop = -1 }
   local cx, cz = LG.ground.x + 2, LG.ground.z + 2
   for _, s in ipairs(LG.footmen) do
      local at = s:is_valid() and radiant.entities.get_world_grid_location(s)
      if at then
         if at.y >= LG.top then out.on_top = out.on_top + 1 else out.below = out.below + 1 end
         local d = math.max(math.abs(at.x - cx), math.abs(at.z - cz))
         if d > 3 then out.far = out.far + 1 end
         if LG.goblin and LG.goblin:is_valid() then
            local ga = radiant.entities.get_world_grid_location(LG.goblin)
            if ga then out.min_dist = math.min(out.min_dist, math.max(math.abs(at.x - ga.x), math.abs(at.z - ga.z), math.abs(at.y - ga.y))) end
            -- a footman that left by the sidestep and still stands below: how far it is from the goblin now
            if ga and at.y < LG.top and LG.left_kind and LG.left_kind[s:get_id()] == 'sidestep' then
               out.sidestep_below = out.sidestep_below + 1
               out.sidestep_dist = math.max(out.sidestep_dist, math.abs(at.x - ga.x), math.abs(at.z - ga.z), math.abs(at.y - ga.y))
               out.sidestep_drop = math.max(out.sidestep_drop, LG.top - at.y)
            end
         end
      end
   end
   if LG.goblin and LG.goblin:is_valid() then out.goblin_hp = math.floor(radiant.entities.get_health(LG.goblin) or 0) end
   local C = _census()
   local cn = C and C.counters or {}
   for k, v0 in pairs(LG.c0) do out['d_' .. k] = (cn[k] or 0) - v0 end
   out.leaves = LG.leaves or 0
   local lk = LG.leave_kinds or {}
   out.leaves_sidestep, out.leaves_incapacitated = lk.sidestep or 0, lk.incapacitated or 0
   out.leaves_patrol, out.leaves_other = lk.patrol or 0, lk.other or 0
   out.npc_kept = LG.vl and ((LG.vl.counters.npc_kept or 0) - (LG.npc0 or 0)) or -1
   out.fix_refused = LG.vl and (LG.vl.counters.cell_rejected - LG.vl0) or -1
   out.fix_receipts = LG.vl and LG.vl.counters.delivered or -1
   return out
end

function CELL.ledge_cleanup()
   if not LG then return { ok_n = 1, cleaned = 0 } end
   local out = { ok_n = 1, cleaned = 1, goblin_destroyed = 0, air_n = 0 }
   if LG.goblin and LG.goblin:is_valid() then pcall(radiant.entities.destroy_entity, LG.goblin); out.goblin_destroyed = 1 end
   -- the footmen leave the platform before it goes
   local g = LG.ground
   for i, s in ipairs(LG.footmen) do
      if s:is_valid() then pcall(radiant.terrain.place_entity_at_exact_location, s, Point3(g.x + i - 1, g.y, g.z)) end
   end
   radiant.terrain.subtract_cube(LG.platform)
   local rest = radiant.terrain.intersect_cube(LG.platform)
   out.air_n = (rest ~= nil and rest:get_area() == 0) and 1 or 0
   _leave_unwatch()
   if LG.vl then LG.vl._cell_active = false end
   local C = _census()
   if C and C.watch then for _, s in ipairs(LG.footmen) do C.watch[s:get_id()] = nil end end
   if C and C.last_run then for _, s in ipairs(LG.footmen) do C.last_run[s:get_id()] = nil end end
   LG = nil
   return out
end

-- V-180 patrol branch: a two-footman party whose patrol leader stands far away while the other member fights a tough
-- goblin beside it. ACE's ChasePatrolParty (chase_patrol_party_action.lua:26-59) pulls the member toward the leader in
-- every gap of the combat activity; patches/v180_patrolhold.lua holds that chase while an enemy is on the member.
--   patrol_setup {goblin_hp}  promote two workers to footman, a fresh party with both, the leader as patrol lead
--                             28 blocks away, a leashed tough goblin 2 blocks from the member, aggro both ways
--   patrol_state              member-goblin distance, goblin alive, the member's status text, V180P counters
--   patrol_cleanup            goblin destroyed, both footmen leave the party
local PT = nil

local function _patrol_counters()
   local ok, V = pcall(function() local m = require 'patches.v180_patrolhold'; return m end)
   return ok and V and V.counters or nil
end

function CELL.patrol_setup(arg)
   assert(PT == nil, 'patrol fixture already set up')
   local hp = tonumber(arg and arg.goblin_hp) or 3000
   local taken = {}
   local f = _promote(2, 'stonehearth:jobs:footman', taken)
   assert(#f == 2, 'two workers could not be promoted')
   local leader, member = f[1], f[2]
   local o = radiant.entities.get_world_grid_location(member)
   assert(o, 'member has no location')
   local party = stonehearth.unit_control:get_controller('player_1'):create_party()
   local pc = party:get_component('stonehearth:party')
   pc:add_member(leader)
   pc:add_member(member)
   local far = radiant.terrain.get_point_on_terrain(Point3(o.x + 28, o.y, o.z))
   radiant.terrain.place_entity_at_exact_location(leader, far)
   local lead_ok = pc:try_set_patrol_lead(leader)
   local goblin = _spawn_goblins(1, Point3(o.x + 2, o.y, o.z), hp)[1]
   pcall(function()
      stonehearth.combat:set_leash(goblin, radiant.entities.get_world_grid_location(goblin), 4)
      goblin:add_component('stonehearth:leash'):create_leash(radiant.entities.get_world_grid_location(goblin), 4, 4)
   end)
   for _, s in ipairs({ leader, member }) do pcall(function() stonehearth.combat:set_stance(s, 'aggressive') end) end
   pcall(function() radiant.entities.get_target_table(member, 'aggro'):set_value(goblin, 10) end)
   pcall(function() radiant.entities.get_target_table(goblin, 'aggro'):set_value(member, 10) end)
   local C = _patrol_counters()
   PT = { leader = leader, member = member, party = party, goblin = goblin, held0 = C and C.held or -1 }
   local V = (function() local ok, m = pcall(function() local x = require 'patches.v180_patrolhold'; return x end); return ok and m or nil end)()
   if V then V._cell_active = true end
   log:always('V180PATROL setup leader=%s member=%s party=%s goblin=%s lead_ok=%s', tostring(leader), tostring(member), tostring(party),
      tostring(goblin), tostring(lead_ok))
   return { ok_n = 1, leader = leader:get_id(), member = member:get_id(), goblin = goblin:get_id(), lead_ok = lead_ok and 1 or 0,
            lead_dist = radiant.entities.distance_between(leader, member) }
end

function CELL.patrol_state()
   if not PT then return { ok_n = 0 } end
   local out = { ok_n = 1, goblin_alive = 0, dist = -1, lead_dist = -1, status = '', incap = 0, held = -1 }
   local g, m = PT.goblin, PT.member
   if g and g:is_valid() and radiant.entities.exists_in_world(g) then out.goblin_alive = 1 end
   if m and m:is_valid() then
      if out.goblin_alive == 1 and radiant.entities.exists_in_world(m) then out.dist = radiant.entities.distance_between(m, g) end
      if PT.leader:is_valid() and radiant.entities.exists_in_world(PT.leader) then out.lead_dist = radiant.entities.distance_between(m, PT.leader) end
      pcall(function()
         local ai = m:get_component('stonehearth:ai')
         out.status = tostring(ai and ai._sv and ai._sv.status_text_key or '')
      end)
      pcall(function()
         local ic = m:get_component('stonehearth:incapacitation')
         local st = ic and ic._sv and ic._sv.sm and ic._sv.sm:get_current_state()
         out.incap = (st and st ~= 'normal') and 1 or 0
      end)
   end
   local C = _patrol_counters()
   if C and PT.held0 >= 0 then out.held = C.held - PT.held0 end
   return out
end

function CELL.patrol_cleanup()
   if not PT then return { ok_n = 1, cleaned = 0 } end
   if PT.goblin and PT.goblin:is_valid() then pcall(radiant.entities.destroy_entity, PT.goblin) end
   -- the party stays registered in the unit controller (unit_controller.lua:60-72): only its members leave it
   if PT.party and PT.party:is_valid() then
      pcall(function()
         local pc = PT.party:get_component('stonehearth:party')
         for _, s in ipairs({ PT.leader, PT.member }) do
            if s and s:is_valid() then pc:remove_member(s:get_id()) end
         end
      end)
   end
   local ok, V = pcall(function() local x = require 'patches.v180_patrolhold'; return x end)
   if ok and V then V._cell_active = false end
   PT = nil
   return { ok_n = 1, cleaned = 1 }
end

function CELL.drive(cmd, arg)
   assert(cmd == 'setup' or cmd == 'state' or cmd == 'teardown' or cmd == 'ledge' or cmd == 'ledge_place' or cmd == 'ledge_state'
      or cmd == 'ledge_cleanup' or cmd == 'patrol_setup' or cmd == 'patrol_state' or cmd == 'patrol_cleanup', 'unknown command')
   return CELL[cmd](arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file ffab7b5b
