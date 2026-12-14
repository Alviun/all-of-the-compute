--[[
   V-687 natural delivery fixture (route aoc:drive_v1687, pseudo-id 1687, via call_handlers/cell_dispatch_handler.lua;
   gated by mods.aoc.drive_rpc; harness only, disposable village world). Default composition: V687._cell_active is never
   raised, nothing in the product path is wrapped, and the cell never calls _shoot, _create_projectile, start or the
   projectile's loop.

   The game's own producer of "a valid target without a world location" in single player is the dispatch quest: a
   hearthling sent away leaves the world through Town:dispatch_citizen -> _suspend_citizen (town.lua:1516-1520,
   1544-1568; ACE ace_town.lua:1007-1017), called by DispatchQuest:_dispatch_citizens as stonehearth.town:get_town(citizen)
   :dispatch_citizen(citizen) (dispatch_quest_encounter.lua:148-153), and returns through Town:return_citizen
   (ACE ace_town.lua:1019-1033; dispatch_quest_encounter.lua:176-179). The cell makes exactly these two calls.

     deliver_setup    the world's own NPC player 'undead' gets ONE Candledark witch through game_master_lib.create_citizens
                      (role candledark_witch, the invasions' tuning; slow ranged bolt: speed 14, range 25); HP pinned
                      high. Its target is one disposable traitless player_1 citizen ~20 blocks away (promoted to worker:
                      a jobless citizen makes stock rescue_citizen rerates throw at job_component.lua:900 once it is
                      knocked out), held near its spot (speed modifier max 1, the shepherding buff's
                      form) and made the witch's preferred aggro entry (menace modifier +2000). A read-only game-loop
                      watcher is armed before the witch exists.
                      From here the witch's OWN AI shoots (AttackRanged -> ACE _shoot -> the live _create_projectile and
                      ProjectileComponent:start). The watcher reads the product's shot counter (read-only): the loop it
                      rises in, the bolt has just been created and started (speed 14 over ~20 blocks: many loops of
                      flight), and the watcher dispatches the citizen with the encounter's call. On the bolt's own next
                      game loop the product's normal flight branch sees a valid target whose mob reads back no world
                      location, removes the bolt with its assault and prints the bounded `V687 DELIVERED #1 flight`.
                      Once the product's flight-abort counter rises (or RETURN_AFTER loops pass) the watcher returns
                      the citizen; a shot that impacted before the dispatch is a miss and the watcher waits for the
                      next one (at most MAX_MISSES). The first run scanned the terrain for the bolt instead and found
                      none in 42 shots (boot 163635): the spatial query does not return the projectile; the scan is
                      kept for evidence only.
     deliver_state    read-only: watcher outcome, bolt and citizen facts, product counter deltas
     deliver_cleanup  stops the watcher, returns a citizen still away, removes the two modifiers, destroys the citizen
                      first (a bolt in flight then takes the stock invalid-target branch) and then the witch

   An impacted bolt is never acted on (post-impact the product keeps the stock path by design, G1015), so the watcher
   only dispatches before impact. Every watcher tick runs under pcall: a fixture fault is recorded, never raised.
   A receipt printed earlier in the session makes setup skip the fixture.
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v687_deliver'))
local Point3 = _radiant.csg.Point3
local Cube3 = _radiant.csg.Cube3

local OWNER = 'player_1'
local NPC = 'undead'
local ROLE = 'candledark_witch'
local GENDER = 'female'
local TUNING = 'stonehearth_ace:monster_tuning:candledark:witch'
local AR_PATH = 'stonehearth.ai.actions.combat.attack_ranged_action'
local PC_PATH = 'stonehearth.components.projectile.projectile_component'
local GML = 'stonehearth.lib.game_master.game_master_lib'
local HP = 100000
local MENACE = 2000
local SCAN_R = 28        -- > the witch's range 25
local RETURN_AFTER = 80  -- loops after the dispatch at most before the citizen is returned (covers the bolt's flight)
local MAX_MISSES = 6     -- shots that impacted before the dispatch, then the watcher gives up
local MAX_LOOPS = 6000
local D = 0.7071
local DIRS = { { 1, 0 }, { -1, 0 }, { 0, 1 }, { 0, -1 }, { D, D }, { -D, -D }, { D, -D }, { -D, D } }
local SPANS = { { 24, 44 }, { 20, 40 }, { 16, 36 } }
local KEYS = { 'shots', 'preshot_skips', 'create_aborts', 'flight_aborts', 'delegated_mp', 'cell_events', 'delivered' }

local F = nil   -- the live fixture

local function V()
   local m = require 'patches.v687_projectile_abort'   -- not a tail call: env.lua resolves the requiring module from this frame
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

local function stop_watch()
   if F and F.watch then
      local w = F.watch
      F.watch = nil
      pcall(function() w:destroy() end)
   end
end

local function finish(outcome)
   F.done, F.outcome = true, outcome
   stop_watch()
end

-- the first bolt around the citizen whose projectile component targets it (read-only)
local function find_bolt(c)
   local p = radiant.entities.get_world_location(c)
   if not p then return nil end
   local cube = Cube3(Point3(p.x - SCAN_R, p.y - 12, p.z - SCAN_R), Point3(p.x + SCAN_R + 1, p.y + 13, p.z + SCAN_R + 1))
   for _, e in pairs(radiant.terrain.get_entities_in_cube(cube) or {}) do
      if e and e:is_valid() and not F.passed_ids[e:get_id()] then
         local pc = e:get_component('stonehearth:projectile')
         if pc then
            local okT, tid = pcall(function() return pc._target and pc._target:is_valid() and pc._target:get_id() end)
            if okT and tid == F.cid then return e, pc end
         end
      end
   end
   return nil
end

local function watch_body()
   if F.done then return end
   F.loops = F.loops + 1
   local c = F.citizen
   if not (c and c:is_valid()) then
      finish('citizen_gone')
      return
   end
   if F.stage == 'wait' then
      local w = F.witch
      local a = false
      if w and w:is_valid() then
         a = stonehearth.combat:get_assaulting(w) and true or false
         if a and not F.prev_a then F.assault_rises = F.assault_rises + 1 end
         F.prev_a = a
      end
      -- the product's shot counter (read-only) rises in the loop a _shoot created and started a bolt; it is ours when
      -- the fixture witch is assaulting now (ACE _shoot begins the assault after start; impact ends it), so the bolt
      -- is still in flight. Any other shot (another attacker, or a witch bolt that already landed) is only counted.
      local shots = tonumber(V().counters.shots) or 0
      if shots > F.shots_seen and not a then
         F.shots_seen = shots
         F.foreign_shots = F.foreign_shots + 1
      elseif shots > F.shots_seen then
         F.shots_seen = shots
         F.shot_rises = F.shot_rises + 1
         local bolt, pc = find_bolt(c)   -- evidence only
         if bolt then
            F.bolt, F.bolt_id, F.bolt_s = bolt, bolt:get_id(), tostring(bolt)
            F.bolt_uri = tostring(bolt:get_uri())
            F.impacted_at_dispatch = pc._impacted and true or false
         end
         F.flight0 = tonumber(V().counters.flight_aborts) or 0
         F.seen_loop = F.loops
         F.returned = false
         local town = stonehearth.town:get_town(c)
         local okD, eD = pcall(function() town:dispatch_citizen(c) end)
         F.dispatch_err = okD and '' or tostring(eD)
         F.dispatched = okD
         F.absent_after_dispatch = radiant.entities.get_world_location(c) == nil
         F.bolt_valid_after_dispatch = bolt ~= nil and bolt:is_valid()
         if not okD then
            finish('dispatch_error')
            return
         end
         F.stage = 'dispatched'
         return
      end
      if F.loops >= F.max_loops then finish('no_shot') end
      return
   end
   -- dispatched: return the citizen once the product's flight branch aborted the bolt, bounded
   local aborted = (tonumber(V().counters.flight_aborts) or 0) > F.flight0
   if aborted or F.loops - F.seen_loop >= RETURN_AFTER then
      F.aborted_at_return = aborted
      F.bolt_gone_at_return = F.bolt == nil or not F.bolt:is_valid()
      F.return_loop = F.loops
      local town = stonehearth.town:get_town(c)
      local okR, eR = pcall(function() town:return_citizen(c) end)
      F.return_err = okR and '' or tostring(eR)
      F.returned = okR and radiant.entities.get_world_location(c) ~= nil
      if aborted then
         finish('raced')
      elseif not okR then
         finish('return_error')
      else
         -- the bolt impacted before the dispatch: a miss; wait for the witch's next shot
         F.misses = F.misses + 1
         if F.misses >= MAX_MISSES then finish('missed') else F.stage = 'wait' end
      end
   end
end

local function on_watch()
   if not F then return end
   local ok, err = pcall(watch_body)
   if not ok then
      F.watch_err = tostring(err)
      finish('watch_error')
   end
end

function CELL.deliver_setup(arg)
   local out = { ok_n = 0, err = '', skipped_n = 0 }
   local Vm = V()
   local ok, err = pcall(function()
      assert(F == nil, 'a fixture is live: cleanup first')
      local AR = radiant.mods.require(AR_PATH)
      local PC = radiant.mods.require(PC_PATH)
      out.fix_live_n = b(type(AR) == 'table' and type(PC) == 'table' and rawget(AR, '_aoc_v687') == true and rawget(PC, '_aoc_v687') == true)
      out.mp_n = b(require('lib.mp_gate').latched())
      out.cell_active_n = b(Vm._cell_active)
      local c0 = snapc()
      out.delivered_before = c0.delivered
      assert(out.fix_live_n == 1, 'V-687 fix is not live on AttackRanged/ProjectileComponent')
      assert(out.mp_n == 0 and out.cell_active_n == 0, 'not a default single-player session')
      if c0.delivered ~= 0 then
         out.skipped_n = 1
         out.ok_n = 1
         return
      end
      out.hostile_n = b(stonehearth.player:are_player_ids_hostile(NPC, OWNER))
      assert(out.hostile_n == 1, NPC .. ' is not hostile to ' .. OWNER)
      local npop = stonehearth.population:get_population(NPC)
      assert(npop, 'no ' .. NPC .. ' population')
      local pop = stonehearth.population:get_population(OWNER)
      assert(pop and type(pop.create_new_citizen_traitless) == 'function', OWNER .. ' population missing')
      local gml = radiant.mods.require(GML)
      assert(type(gml) == 'table' and type(gml.create_citizens) == 'function', 'game_master_lib.create_citizens missing')
      local town = stonehearth.town:get_town(OWNER)
      local o = town and town:get_landing_location()
      assert(o, 'no landing location')
      assert(type(town.dispatch_citizen) == 'function' and type(town.return_citizen) == 'function', 'town dispatch/return missing')
      local tp, wp, near = find_site(o)
      assert(tp, 'no citizen/witch terrain pair around the landing location')
      out.citizen_at = tostring(tp)
      out.witch_at = tostring(wp)
      out.units_near = near
      out.distance = math.floor(math.sqrt((tp.x - wp.x) ^ 2 + (tp.z - wp.z) ^ 2) + 0.5)
      -- every precondition holds; the world is mutated only from here
      F = { c0 = c0, created = 0, loops = 0, max_loops = tonumber(arg and arg.max_loops) or MAX_LOOPS, stage = 'wait', done = false,
            outcome = 'pending', passed_ids = {}, impacted_seen = 0, assault_rises = 0, prev_a = false, dispatch_err = '',
            return_err = '', watch_err = '', shots_seen = c0.shots, shot_rises = 0, foreign_shots = 0, misses = 0 }
      -- the watcher exists before the witch, so no bolt can predate it
      F.watch = radiant.on_game_loop('aoc v687 deliver watch', on_watch)
      local c = pop:create_new_citizen_traitless()
      assert(c and c:is_valid(), 'no citizen')
      F.citizen, F.cid, F.created = c, c:get_id(), 1
      F.citizen_s = tostring(c)
      -- a jobless citizen throws in stock rescue rerates (job_component.lua:900) once knocked out
      c:get_component('stonehearth:job'):promote_to('stonehearth:jobs:worker', { skip_visual_effects = true })
      local attrs = c:add_component('stonehearth:attributes')
      F.speed_mod = attrs:modify_attribute('speed', { max = 1 }, true)
      F.menace_mod = attrs:modify_attribute('menace', { add = MENACE }, true)
      radiant.terrain.place_entity(c, tp)
      out.speed = attrs:get_attribute('speed')
      out.menace = attrs:get_attribute('menace')
      local mobs = gml.create_citizens(npop, { from_population = { role = ROLE, gender = GENDER, min = 1, max = 1 }, tuning = TUNING }, wp,
         { player_id = OWNER })
      local w = type(mobs) == 'table' and mobs[1] or nil
      assert(w and w:is_valid(), 'no witch created')
      F.witch, F.wid, F.created = w, w:get_id(), 2
      F.witch_s = tostring(w)
      if not radiant.entities.get_world_location(w) then radiant.terrain.place_entity(w, wp) end
      w:add_component('stonehearth:attributes'):set_attribute('max_health', HP)
      radiant.entities.set_health(w, HP)
      out.hostile_pair_n = b(stonehearth.player:are_entities_hostile(w, c))
      out.citizen = F.cid
      out.citizen_s = F.citizen_s
      out.witch = F.wid
      out.witch_s = F.witch_s
      out.in_world_n = b(radiant.entities.get_world_location(c) ~= nil)
      out.watch_n = b(F.watch ~= nil)
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   log:always('V687DELIVER setup ok=%d skipped=%d citizen=%s witch=%s at %s/%s err=%s', out.ok_n, out.skipped_n,
      tostring(out.citizen_s), tostring(out.witch_s), tostring(out.citizen_at), tostring(out.witch_at), out.err)
   return out
end

function CELL.deliver_state(arg)
   local out = { ok_n = 0, err = '' }
   local Vm = V()
   local ok, err = pcall(function()
      local c1 = snapc()
      local base = F and F.c0 or c1
      for _, k in ipairs(KEYS) do out['d_' .. k] = c1[k] - (base[k] or 0) end
      out.delivered = c1.delivered
      out.cell_active_n = b(Vm._cell_active)
      out.fixture_n = b(F ~= nil and F.citizen ~= nil)
      if F then
         out.done_n = b(F.done)
         out.outcome = F.outcome
         out.stage = F.stage
         out.loops = F.loops
         out.watch_live_n = b(F.watch ~= nil)
         out.assault_rises = F.assault_rises
         out.shot_rises = F.shot_rises
         out.foreign_shots = F.foreign_shots
         out.misses = F.misses
         out.aborted_at_return_n = b(F.aborted_at_return)
         out.impacted_seen = F.impacted_seen
         out.bolt = F.bolt_id or 0
         out.bolt_uri = F.bolt_uri or ''
         out.seen_loop = F.seen_loop or 0
         out.return_loop = F.return_loop or 0
         out.impacted_at_dispatch_n = b(F.impacted_at_dispatch)
         out.dispatched_n = b(F.dispatched)
         out.absent_after_dispatch_n = b(F.absent_after_dispatch)
         out.bolt_valid_after_dispatch_n = b(F.bolt_valid_after_dispatch)
         out.bolt_gone_at_return_n = b(F.bolt_gone_at_return)
         out.returned_n = b(F.returned)
         out.dispatch_err = F.dispatch_err
         out.return_err = F.return_err
         out.watch_err = F.watch_err
         out.bolt_valid_n = b(F.bolt ~= nil and F.bolt:is_valid())
         local c = F.citizen
         out.citizen_valid_n = b(c and c:is_valid())
         if out.citizen_valid_n == 1 then out.citizen_in_world_n = b(radiant.entities.get_world_location(c) ~= nil) end
         out.witch_valid_n = b(F.witch and F.witch:is_valid())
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
   local out = { ok_n = 0, err = '', created = 0, destroyed = 0, already_invalid = 0, still_valid = 0, destroy_err = '', watch_stopped_n = 0,
                 returned_at_cleanup_n = 0, mods_removed = 0 }
   local ok, err = pcall(function()
      if not F then return end
      stop_watch()
      F.done = true
      out.watch_stopped_n = b(F.watch == nil)
      out.created = F.created
      out.outcome = F.outcome
      local c = F.citizen
      if c and c:is_valid() and F.dispatched and not F.returned then
         local okR = pcall(function() stonehearth.town:get_town(c):return_citizen(c) end)
         out.returned_at_cleanup_n = b(okR and radiant.entities.get_world_location(c) ~= nil)
      end
      for _, k in ipairs({ 'speed_mod', 'menace_mod' }) do
         local m = F[k]
         F[k] = nil
         if m and c and c:is_valid() and pcall(function() m:destroy() end) then out.mods_removed = out.mods_removed + 1 end
      end
      retire(c, out, 'citizen')
      retire(F.witch, out, 'witch')
   end)
   if ok and out.still_valid == 0 then F = nil end
   if not ok then out.err = tostring(err) end
   out.ok_n = ok and 1 or 0
   log:always('V687DELIVER cleanup ok=%d created=%d destroyed=%d gone=%d still=%d returned_at_cleanup=%d err=%s %s', out.ok_n,
      out.created, out.destroyed, out.already_invalid, out.still_valid, out.returned_at_cleanup_n, out.err, out.destroy_err)
   return out
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v1687_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 90611069
