--[[
   V-534 real carrier on demand (route aoc:drive_v534 via call_handlers/cell_dispatch_handler.lua, gated by
   mods.aoc.drive_rpc; harness only). A real player_1 worker (non-combat job, its own AvoidThreateningEntities
   observer reached through stonehearth:observers) meets an INERT threat: an oak log owned by the world's npc player
   `goblins` (hostile to player_1) carrying a basic `menace` attribute far above any hearthling's courage, placed a
   few blocks away with force_iconic=false so the root entity with the attribute stands in the sensor. No AI, no
   health: the village fighters ignore it, the worker's observer tracks it and panics through the shipped path.
   The cell then flips the relation with PlayerService:set_amenity (the same call OrcWar's make_orc_npcs_friendly
   makes), stages a panic completion exactly as StopPanicking does (set_panicking_from(worker, nil)) and delivers
   the queued location / panic-completion / menace callbacks to the live observer: the shipped bodies re-arm fear
   from the now-friendly log, the fix refuses; hostile again re-arms in both legs. Every cell-driven delivery runs
   under V534._cell_active (cell_prevented), never the product receipt. Cleanup restores the amenity, destroys the
   log (the sensor removes the row) and releases the cell listener.
     real_setup{dx,dz}       pick the worker, place the log, arm a panic_changed listener
     real_state{classify}    tracked row, panic identity, hostility cache, generation, counters (classify=1 also asks _is_threatening)
     real_flip{amenity}      set_amenity(goblins, player_1, amenity); cell provenance on from here
     real_deliver{kind,clear_panic}  stage a completion (optional) and deliver 'location' | 'panic' | 'menace'
     real_cleanup            restore amenity, destroy the log, release the listener, provenance off
     real_flip_natural / real_nudge   the natural-delivery path below (no cell provenance)
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v534_cell'))
local Point3 = _radiant.csg.Point3

local NPC = 'goblins'
-- A UNIT, not an item: batch210/230 (2026-09-18) showed the human 'sight' sensor (radius 64) never reports a placed
-- log (threat_in_sensor 0 at 10-23 blocks with 18-23 units in the sensor); every sensor consumer in stock tracks
-- units. A goblins-owned rabbit is harmless, carries attributes and is sensor-visible; the village's fighters may
-- kill it, which threat_valid_n records.
local THREAT_URI = 'stonehearth:rabbit'
local OBS_URI = 'stonehearth:observers:avoid_threatening_entities'
local MENACE = 200

local fx = {}

local function _now()
   local ok, t = pcall(function() return stonehearth.calendar:get_elapsed_time() end)
   return ok and tonumber(t) or -1
end

local function _module()
   local V = require 'patches.v534_threat_revalidate'
   assert(type(V) == 'table', 'v534 module missing')
   return V
end

local function _counters(out)
   local V = _module()
   local c = V.counters
   out.v534_module_n = c and 1 or 0
   if c then for k, v in pairs(c) do out['v534_' .. k] = v end end
   local g = fx.obs and V._generation_of(fx.obs)
   out.gen_n = g and 1 or 0
   out.gen_active_n = (g and g.active) and 1 or 0
end

local function _observer(entity)
   local oc = entity:get_component('stonehearth:observers')
   return oc and oc:get_observer(OBS_URI) or nil
end

local function _pick_worker()
   local pop = stonehearth.population:get_population('player_1')
   assert(pop, 'no player_1 population')
   for _, c in pop:get_citizens():each() do
      if c and c:is_valid() then
         local job = c:get_component('stonehearth:job')
         local combat = job and job:has_role('combat')
         local obs = _observer(c)
         if not combat and obs and type(obs._threats) == 'table' and radiant.entities.get_world_grid_location(c) then
            return c, obs
         end
      end
   end
   error('no player_1 worker with a live avoid-threatening-entities observer')
end

local function _ground(x, z)
   local on
   pcall(function() on = radiant.terrain.get_point_on_terrain(Point3(x, 0, z)) end)
   assert(on, 'no terrain point at ' .. tostring(x) .. ',' .. tostring(z))
   return on
end

local function _panic_id()
   local ok, t = pcall(function() return stonehearth.combat:get_panicking_from(fx.worker) end)
   if ok and t and t:is_valid() then return t:get_id() end
   return 0
end

local function _tracked_n()
   local row = fx.obs and fx.threat_id and fx.obs._threats and fx.obs._threats[fx.threat_id]
   if not row then return 0 end
   local ok, same = pcall(function() return row:get_threat() == fx.threat end)
   return (ok and same) and 1 or 2   -- 2 = a row for that id holding another entity
end

local function _cache_state()
   local t = fx.obs and fx.obs._entity_hostility
   local v = t and t[fx.threat_id]
   if v == nil then return 'nil' end
   return v and 'true' or 'false'
end

function CELL.real_setup(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      assert(fx.worker == nil, 'carrier already armed; real_cleanup first')
      fx.hostile0 = stonehearth.player:are_player_ids_hostile(NPC, 'player_1') and true or false
      out.hostile0_n = fx.hostile0 and 1 or 0
      assert(fx.hostile0, NPC .. ' is not hostile to player_1')
      local worker, obs = _pick_worker()
      fx.worker, fx.obs = worker, obs
      out.worker = tostring(worker)
      out.worker_id = worker:get_id()
      out.courage = radiant.entities.get_attribute(worker, 'courage', 0)
      -- batch238/240: the panic IS the flight. At the harness clock the worker is 100+ blocks away within a couple of
      -- real seconds and its own sight sensor loses the rabbit before the first read (distance 104, in_sensor 0).
      -- The worker's movement is pinned to speed 1 for the cell (original value restored in real_cleanup); the
      -- observer, the panic and the amenity paths under test do not read movement speed.
      -- A hearthling's speed is DERIVED (base_human.json: 77 + body * 3 + speed_adjustment) and speed_adjustment is
      -- private; set_attribute asserts on both. The stock shepherding buff pins speed with a `max` modifier
      -- (shepherding_buff.lua:32, floor 1): the same owned handle here, destroyed in real_cleanup.
      local wattr = worker:add_component('stonehearth:attributes')
      fx.worker_speed0 = wattr:get_attribute('speed', 100)
      local okp, handle = pcall(function() return wattr:modify_attribute('speed', { max = 1 }, true) end)
      fx.worker_mod = okp and handle or nil
      fx.worker_pinned = fx.worker_mod ~= nil and (wattr:get_attribute('speed', 100) == 1)
      out.worker_speed0 = fx.worker_speed0
      out.worker_speed_now = wattr:get_attribute('speed', -1)
      out.worker_pinned_n = fx.worker_pinned and 1 or 0
      local wl = radiant.entities.get_world_grid_location(worker)
      fx.worker_at0 = wl
      local at = _ground(wl.x + (tonumber(arg and arg.dx) or 6), wl.z + (tonumber(arg and arg.dz) or 0))
      local threat = radiant.entities.create_entity(THREAT_URI, { owner = NPC })
      -- the critter's json sets its own player_id ('animals') over the create option (batch235: owner=animals,
      -- hostile_pair 0, never tracked); the relation the observer tests is the entity's player id
      radiant.entities.set_player_id(threat, NPC)
      -- the village's fighters kill a goblins-owned rabbit within seconds at harness speed (batch237: threat_valid 0
      -- before the first read). The stock tests' unkillable-monster idiom (engineer_test.lua:52): a huge max_health,
      -- and the expendable resource set to it. is_killable_target_of_type only needs health > 0, so the fighters
      -- still engage; the observer under test only needs the rabbit alive, hostile and in the sensor.
      threat:add_component('stonehearth:attributes'):set_attribute('max_health', 100000)
      pcall(radiant.entities.set_health, threat, 100000)
      -- batch238: alive and hostile, but the rabbit's own AI had it 112-161 blocks away by the first read, outside
      -- the 64-block sight sensor (threat_in_sensor 0). Near-zero movement speed (critter json: 110) keeps it in
      -- the sensor; the ai component stays (a populated entity never loses stonehearth:ai in a cell).
      threat:add_component('stonehearth:attributes'):set_attribute('speed', 1)
      fx.threat = threat
      fx.threat_id = threat:get_id()
      threat:add_component('stonehearth:attributes'):set_attribute('menace', MENACE)
      radiant.terrain.place_entity(threat, at, { force_iconic = false })
      fx.threat_at0 = at
      out.threat = tostring(threat)
      out.threat_id = fx.threat_id
      out.threat_menace = radiant.entities.get_attribute(threat, 'menace', 0)
      out.threat_owner = tostring(radiant.entities.get_player_id(threat))
      out.threat_in_world_n = radiant.entities.get_world_grid_location(threat) and 1 or 0
      out.hostile_pair_n = stonehearth.player:are_entities_hostile(threat, worker) and 1 or 0
      fx.panic_events = 0
      fx.listener = radiant.events.listen(worker, 'stonehearth:combat:panic_changed', function()
         fx.panic_events = fx.panic_events + 1
      end)
      out.panic_id = _panic_id()
      out.tracked_n = _tracked_n()
      out.t = _now()
      _counters(out)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.real_state(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      assert(fx.worker, 'no carrier armed')
      out.worker_valid_n = fx.worker:is_valid() and 1 or 0
      out.threat_valid_n = (fx.threat and fx.threat:is_valid()) and 1 or 0
      out.tracked_n = _tracked_n()
      out.panic_id = _panic_id()
      out.panic_is_threat_n = (out.panic_id ~= 0 and out.panic_id == fx.threat_id) and 1 or 0
      out.panic_events = fx.panic_events or 0
      out.cache = _cache_state()   -- read before any classification below
      out.hostile_pair_n = (fx.threat and fx.threat:is_valid() and stonehearth.player:are_entities_hostile(fx.threat, fx.worker)) and 1 or 0
      out.hostile_ids_n = stonehearth.player:are_player_ids_hostile(NPC, 'player_1') and 1 or 0
      -- the sensor's own view, read without side effects (batch210: tracked stayed 0 -- sensor or classification?)
      local sn, ins, uris = 0, 0, {}
      pcall(function()
         for id, e in fx.obs._sensor:each_contents() do
            sn = sn + 1
            if id == fx.threat_id then ins = 1 end
            if #uris < 10 then uris[#uris + 1] = (e and e.is_valid and e:is_valid() and e:get_uri()) or tostring(id) end
         end
      end)
      out.sensor_n, out.in_sensor_n, out.sensor_uris = sn, ins, table.concat(uris, ',')
      if arg and tonumber(arg.classify) == 1 and fx.threat and fx.threat:is_valid() then
         out.is_threatening_n = fx.obs:_is_threatening(fx.threat, fx.threat_id) and 1 or 0
      end
      local wl = radiant.entities.get_world_grid_location(fx.worker)
      local tl = fx.threat and radiant.entities.get_world_grid_location(fx.threat)
      out.distance = (wl and tl) and math.floor(wl:distance_to(tl) * 10) / 10 or -1
      -- who moved since setup (batch240 could not tell the fleeing worker from a wandering rabbit)
      out.worker_moved = (wl and fx.worker_at0) and math.floor(wl:distance_to(fx.worker_at0) * 10) / 10 or -1
      out.threat_moved = (tl and fx.threat_at0) and math.floor(tl:distance_to(fx.threat_at0) * 10) / 10 or -1
      out.worker_speed = radiant.entities.get_attribute(fx.worker, 'speed', -1)
      out.t = _now()
      _counters(out)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.real_flip(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      assert(fx.worker, 'no carrier armed')
      local amenity = tostring(arg and arg.amenity or 'friendly')
      assert(amenity == 'friendly' or amenity == 'hostile' or amenity == 'neutral', 'unknown amenity ' .. amenity)
      _module()._cell_active = true
      stonehearth.player:set_amenity(NPC, 'player_1', amenity)
      fx.flipped = true
      out.amenity = amenity
      out.hostile_ids_n = stonehearth.player:are_player_ids_hostile(NPC, 'player_1') and 1 or 0
      out.hostile_pair_n = (fx.threat and fx.threat:is_valid() and stonehearth.player:are_entities_hostile(fx.threat, fx.worker)) and 1 or 0
      out.panic_id = _panic_id()
      out.t = _now()
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.real_deliver(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      assert(fx.worker and fx.obs and fx.threat, 'no carrier armed')
      local kind = tostring(arg and arg.kind or 'location')
      local V = _module()
      V._cell_active = true
      local c = V.counters
      local before = { cell_prevented = c.cell_prevented, prevented = c.prevented, refused_not_threatening = c.refused_not_threatening,
         refused_untracked = c.refused_untracked, ranked_out = c.ranked_out, avoided = c.avoided, legacy = c.legacy,
         inactive_suppressed = c.inactive_suppressed, checks = c.checks }
      if arg and tonumber(arg.clear_panic) == 1 then
         -- the staged completion StopPanicking performs; the cell's own act, under cell provenance
         stonehearth.combat:set_panicking_from(fx.worker, nil)
      end
      out.panic_before = _panic_id()
      out.tracked_before = _tracked_n()
      out.cache_before = _cache_state()
      out.events_before = fx.panic_events or 0
      -- The explicit callback only matters inside the avoidance distance (min(16 * menace / courage, 16) for a
      -- hearthling, base_human.json:414-415); batch243: the pinned pair still drifted apart over the arms and the
      -- late callbacks found the rabbit outside it (refused, but nothing to prevent). The rabbit is set 3 blocks
      -- from the worker's CURRENT position before every delivery: the cell's own fixture, under cell provenance.
      if not (arg and tonumber(arg.keep_close) == 0) then
         local wl = radiant.entities.get_world_grid_location(fx.worker)
         if wl then pcall(radiant.entities.move_to_grid_aligned, fx.threat, _ground(wl.x + 3, wl.z)) end
      end
      do
         local wl2 = radiant.entities.get_world_grid_location(fx.worker)
         local tl2 = radiant.entities.get_world_grid_location(fx.threat)
         out.distance = (wl2 and tl2) and math.floor(wl2:distance_to(tl2) * 10) / 10 or -1
         local oka, a_sq = pcall(function() return fx.obs:_get_avoidance_distance_sq(fx.obs:_get_threat_ratio(fx.threat)) end)
         out.avoid_distance = (oka and type(a_sq) == 'number') and math.floor(math.sqrt(a_sq) * 10) / 10 or -1
      end
      if kind == 'location' then
         fx.obs:_on_threat_location_changed(fx.threat)
      elseif kind == 'panic' then
         fx.obs:_on_panic_changed()
      elseif kind == 'menace' then
         fx.obs:_on_threat_menace_changed(fx.threat, fx.threat_id)
      else
         error('unknown kind ' .. kind)
      end
      out.kind = kind
      out.panic_after = _panic_id()
      out.rearmed_n = (out.panic_after ~= 0 and out.panic_after == fx.threat_id) and 1 or 0
      out.tracked_after = _tracked_n()
      out.cache_after = _cache_state()
      out.events_after = fx.panic_events or 0
      for k, v in pairs(before) do out['d_' .. k] = c[k] - v end
      out.t = _now()
      _counters(out)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.real_cleanup(arg)
   local out = { ok_n = 0 }
   pcall(function()
      if fx.flipped then
         pcall(function() stonehearth.player:set_amenity(NPC, 'player_1', fx.hostile0 and 'hostile' or 'friendly') end)
      end
      out.hostile_restored_n = (stonehearth.player:are_player_ids_hostile(NPC, 'player_1') == (fx.hostile0 == true)) and 1 or 0
      if fx.listener then pcall(function() fx.listener:destroy() end) end
      -- the worker's movement speed goes back to its own value (owner-exact: only the cell's modifier handle)
      if fx.worker_mod then
         pcall(function() fx.worker_mod:destroy() end)
         fx.worker_mod = nil
      end
      out.worker_speed_restored_n = ((not fx.worker_pinned) or (fx.worker and fx.worker:is_valid() and radiant.entities.get_attribute(fx.worker, 'speed', -1) == fx.worker_speed0)) and 1 or 0
      if fx.threat and fx.threat:is_valid() then pcall(radiant.entities.destroy_entity, fx.threat) end
      out.threat_gone_n = (not fx.threat or not fx.threat:is_valid()) and 1 or 0
      out.row_gone_n = (fx.obs and fx.obs._threats and fx.threat_id and fx.obs._threats[fx.threat_id] == nil) and 1 or 0
      out.panic_id = _panic_id()
      out.npc_player_kept_n = stonehearth.population:get_population(NPC) ~= nil and 1 or 0
      local okm, V = pcall(_module)
      if okm and V then V._cell_active = false end
      _counters(out)
   end)
   fx = {}
   out.ok_n = 1
   return out
end

-- Natural delivery (G-957/C849-C865: "an automated normal event path"; cell flag DOWN throughout). After real_setup
-- the relation flips through the same set_amenity call OrcWar makes, the worker's own flee ends the panic (no staged
-- completion), and the rabbit fixture is set 3 blocks from the worker's current position: the engine's own
-- grid-location trace (avoid_threatening_entities_observer.lua:241-243) delivers _on_threat_location_changed. The
-- cell never calls an observer method and never raises V534._cell_active, so the product's natural counters and its
-- receipt decide.
--   real_flip_natural{amenity}  set_amenity(goblins, player_1, amenity) without cell provenance
--   real_nudge                  move the rabbit next to the worker (fixture position only)
function CELL.real_flip_natural(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      assert(fx.worker, 'no carrier armed')
      local V = _module()
      assert(V._cell_active ~= true, 'cell flag is up')
      local amenity = tostring(arg and arg.amenity or 'friendly')
      assert(amenity == 'friendly' or amenity == 'hostile', 'unknown amenity ' .. amenity)
      stonehearth.player:set_amenity(NPC, 'player_1', amenity)
      fx.flipped = true
      out.amenity = amenity
      out.hostile_ids_n = stonehearth.player:are_player_ids_hostile(NPC, 'player_1') and 1 or 0
      out.panic_id = _panic_id()
      out.cell_flag_n = V._cell_active and 1 or 0
      out.t = _now()
      _counters(out)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.real_nudge(arg)
   local out = { ok_n = 0 }
   local ok, err = pcall(function()
      assert(fx.worker and fx.obs and fx.threat and fx.threat:is_valid(), 'no carrier armed')
      local V = _module()
      assert(V._cell_active ~= true, 'cell flag is up')
      out.panic_before = _panic_id()
      out.tracked_before = _tracked_n()
      local wl = radiant.entities.get_world_grid_location(fx.worker)
      assert(wl, 'worker has no location')
      local to = _ground(wl.x + 3, wl.z)
      local tl0 = radiant.entities.get_world_grid_location(fx.threat)
      -- the trace fires on a changed grid location only
      if tl0 and tl0.x == to.x and tl0.y == to.y and tl0.z == to.z then to = _ground(wl.x - 3, wl.z) end
      radiant.entities.move_to_grid_aligned(fx.threat, to)
      local tl = radiant.entities.get_world_grid_location(fx.threat)
      out.distance = tl and math.floor(wl:distance_to(tl) * 10) / 10 or -1
      local oka, a_sq = pcall(function() return fx.obs:_get_avoidance_distance_sq(fx.obs:_get_threat_ratio(fx.threat)) end)
      out.avoid_distance = (oka and type(a_sq) == 'number') and math.floor(math.sqrt(a_sq) * 10) / 10 or -1
      out.cell_flag_n = V._cell_active and 1 or 0
      out.t = _now()
      _counters(out)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v534_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 3288f8cd
