--[[
   V-866 shepherd measurement on demand (route aoc:drive_v866 via call_handlers/cell_dispatch_handler.lua, gated by
   mods.aoc.drive_rpc; harness only). Alviun 2026-10-29 (G-1217): the farmers' plough order made them faster; are
   shepherds' rounds wasteful too? One shepherd harvests a real sheep pasture in the benchmark village.
     setup     park every other player_1 citizen, promote one to shepherd, a REAL pasture (ACE create_new_pasture) with
               arg.animals sheep (default 8) captured through its own convert_and_add_animals, each renewed and its
               harvest requested; installs the observers below
     state     harvests so far, sheep still harvestable, the shepherd's status
     result    per harvest: game time, the shepherd's position, how far the sheep had moved from where it stood when
               the shepherd picked it (stock adds the stopped buff only on arrival, harvest_renewable_resource.lua:105);
               arrivals at a sheep that was no longer harvestable or out of reach; the shepherd's status samples
     teardown  restore the observers, destroy the pasture and the sheep, release the parked citizens
     fetch     (Alviun 2026-12-07) the same shepherd and parking, an EMPTY sheep pasture, no observers: a tame listener
               on the shepherd and a status/pasture-count sampler; fstate reads them
     census/   a real save as it stands (nothing parked): every player_1 pasture and shepherd, the shepherds' find
     watch/    chance (the game's rule, ACE's stench buffs), then tames, pasture counts and status samples over time
     wstate/unwatch
   Observers, measurement only: pass-through wrappers on the live classes of the harvest's reserve step
   (stonehearth:reserve_entity start: the pick) and HarvestRenewableResourceAdjacent.run (the arrival); both call the
   original once with the same arguments.
]]

local CELL = {}
local Point3 = _radiant.csg.Point3
local SHEEP = 'stonehearth:sheep'
local SHEPHERD = 'stonehearth:jobs:shepherd'
local SESSION = { player_id = 'player_1' }

local Hold = radiant.class()
Hold.name = 'aoc v866 cell hold'
Hold.does = 'stonehearth:top'
Hold.args = {}
Hold.priority = 1
function Hold:start_thinking(ai, entity, args) ai:set_think_output() end
function Hold:run(ai, entity, args) ai:suspend('aoc v866 cell hold') end

local fx = nil
local function _now() return stonehearth.calendar:get_elapsed_time() end
local function _loc(e) return e and e:is_valid() and radiant.entities.get_world_grid_location(e) or nil end

local function _sample()
   if not (fx and fx.shepherd and fx.shepherd:is_valid()) then return end
   local ai = fx.shepherd:get_component('stonehearth:ai')
   local k = ai and ai:get_status_text_key() or ''
   k = tostring(k):match('([^%.:]+)$') or 'none'
   fx.status[k] = (fx.status[k] or 0) + 1
end

local function _is_sheep(e)
   return fx and e and fx.sheep_ids[e:get_id()] == true
end

function CELL.setup(arg)
   assert(not fx, 'already set up')
   local n = math.max(1, math.floor(tonumber(arg and arg.animals) or 8))
   fx = { parked = {}, sheep = {}, sheep_ids = {}, picks = {}, harvests = {}, arrivals = 0, not_ready = 0, status = {} }
   local out = { ok_n = 1 }
   local cits = {}
   for _, c in stonehearth.population:get_population('player_1'):get_citizens():each() do
      if c and c:is_valid() then cits[#cits + 1] = c end
   end
   fx.shepherd = assert(cits[1], 'no citizen')
   local job = fx.shepherd:get_component('stonehearth:job')
   if job:get_job_uri() ~= SHEPHERD then job:promote_to(SHEPHERD, { skip_visual_effects = true }) end
   for i = 2, #cits do
      local aic = cits[i]:get_component('stonehearth:ai')
      if aic then aic:add_custom_action(Hold); fx.parked[#fx.parked + 1] = cits[i] end
   end
   out.parked = #fx.parked
   out.job = tostring(job:get_job_uri())
   local o = stonehearth.town:get_town('player_1'):get_landing_location()
   local at = radiant.terrain.get_point_on_terrain(Point3(o.x + (tonumber(arg and arg.dx) or 20), o.y, o.z + (tonumber(arg and arg.dz) or 20)))
   local size = tonumber(arg and arg.size) or 12
   fx.pasture = stonehearth.shepherd:create_new_pasture(SESSION, at, { x = size, z = size })
   fx.pc = fx.pasture:get_component('stonehearth:shepherd_pasture')
   fx.pc:set_pasture_type_command(SESSION, nil, SHEEP)
   local c = fx.pc:get_center_point()
   local made = {}
   for i = 1, n do
      local dx, dz = ((i - 1) % 4) * 3 - 4, math.floor((i - 1) / 4) * 3 - 4
      local s = radiant.entities.create_entity(SHEEP, { owner = 'animals' })
      radiant.terrain.place_entity_at_exact_location(s, radiant.terrain.get_point_on_terrain(Point3(c.x + dx, c.y, c.z + dz)))
      made[#made + 1] = s
      fx.sheep_ids[s:get_id()] = true
   end
   fx.pc:convert_and_add_animals(made)
   fx.sheep = made
   local ready = 0
   for _, s in ipairs(made) do
      pcall(function()
         local node = s:get_component('stonehearth:renewable_resource_node')
         node:renew()
         node:request_harvest('player_1')
         if node:is_harvestable() then ready = ready + 1 end
      end)
   end
   out.sheep, out.ready = #made, ready
   out.owner = tostring(radiant.entities.get_player_id(made[1]))

   -- the pick: the harvest compound reserves its sheep before the path (harvest_renewable_resource.lua:90-93)
   local Reserve = radiant.mods.require('stonehearth.ai.actions.reserve_entity')
   local Adj = radiant.mods.require('stonehearth.ai.actions.harvest_renewable_resource_adjacent')
   fx.Reserve, fx.reserve0 = Reserve, rawget(Reserve, 'start')
   fx.Adj, fx.adj0 = Adj, rawget(Adj, 'run')
   assert(type(fx.reserve0) == 'function' and type(fx.adj0) == 'function', 'reserve/harvest bodies missing')
   rawset(Reserve, 'start', function(self, ai, entity, args, ...)
      pcall(function()
         if entity == fx.shepherd and _is_sheep(args.entity) then
            fx.picks[args.entity:get_id()] = { t = _now(), at = _loc(args.entity), from = _loc(entity) }
         end
      end)
      return fx.reserve0(self, ai, entity, args, ...)
   end)
   rawset(Adj, 'run', function(self, ai, entity, args, ...)
      pcall(function()
         if entity ~= fx.shepherd or not _is_sheep(args.resource) then return end
         fx.arrivals = fx.arrivals + 1
         local node = args.resource:get_component('stonehearth:renewable_resource_node')
         local pick = fx.picks[args.resource:get_id()]
         local s, f = _loc(args.resource), _loc(entity)
         local moved = (pick and pick.at and s) and (math.abs(s.x - pick.at.x) + math.abs(s.z - pick.at.z)) or -1
         local walked = (pick and pick.from and f) and (math.abs(f.x - pick.from.x) + math.abs(f.z - pick.from.z)) or -1
         if not node:is_harvestable() then fx.not_ready = fx.not_ready + 1 end
         fx.harvests[#fx.harvests + 1] = { t = _now(), picked = pick and pick.t or -1, moved = moved, walked = walked,
                                         gap = (s and f) and (math.abs(s.x - f.x) + math.abs(s.z - f.z)) or -1 }
      end)
      return fx.adj0(self, ai, entity, args, ...)
   end)
   -- every resource a sheep gives, and who took it (the shepherd, another entity, or nil: ACE's own drop/auto harvest)
   fx.by = {}
   local RRN = radiant.mods.require('stonehearth.components.renewable_resource_node.renewable_resource_node_component')
   fx.RRN, fx.spawn0 = RRN, rawget(RRN, 'spawn_resource')
   if type(fx.spawn0) == 'function' then
      rawset(RRN, 'spawn_resource', function(self, harvester, ...)
         pcall(function()
            if _is_sheep(self._entity) then
               local who = harvester == nil and 'none' or (harvester == fx.shepherd and 'shepherd' or tostring(harvester:get_uri()))
               fx.by[who] = (fx.by[who] or 0) + 1
            end
         end)
         return fx.spawn0(self, harvester, ...)
      end)
   end
   fx.timer = radiant.set_realtime_interval('aoc v866 status', 250, function() pcall(_sample) end)
   fx.t0 = _now()
   return out
end

function CELL.state()
   assert(fx, 'not set up')
   local ready = 0
   for _, s in ipairs(fx.sheep) do
      pcall(function() if s:is_valid() and s:get_component('stonehearth:renewable_resource_node'):is_harvestable() then ready = ready + 1 end end)
   end
   local ai = fx.shepherd:get_component('stonehearth:ai')
   return { ok_n = 1, harvested = #fx.harvests, ready = ready, arrivals = fx.arrivals, not_ready = fx.not_ready,
            status = tostring(ai and ai:get_status_text_key() or ''):match('([^%.:]+)$') or '', elapsed = _now() - fx.t0 }
end

function CELL.result()
   assert(fx, 'not set up')
   local h = fx.harvests
   local out = { ok_n = 1, harvests = #h, arrivals = fx.arrivals, not_ready = fx.not_ready, elapsed = _now() - fx.t0 }
   local sum_m, sum_w, sum_pa, sum_gap, nm = 0, 0, 0, 0, 0
   local rows = {}
   for i, r in ipairs(h) do
      if r.moved >= 0 then sum_m, nm = sum_m + r.moved, nm + 1 end
      if r.walked >= 0 then sum_w = sum_w + r.walked end
      if r.picked >= 0 then sum_pa = sum_pa + (r.t - r.picked) end
      if r.gap >= 0 then sum_gap = sum_gap + r.gap end
      if i <= 16 then rows[#rows + 1] = string.format('%.0f:%d/%d/%d', r.t - fx.t0, r.moved, r.walked, r.gap) end
   end
   local n = math.max(1, #h)
   out.moved_per = sum_m / math.max(1, nm)
   out.walked_per = sum_w / n
   out.pick_to_arrival_s = sum_pa / n
   out.gap_per = sum_gap / n
   out.span_s = #h > 1 and (h[#h].t - h[1].t) or 0
   out.rows = table.concat(rows, ' ')
   local st = {}
   for k, v in pairs(fx.status) do st[#st + 1] = k .. ':' .. v end
   table.sort(st)
   out.status = table.concat(st, ',')
   local by = {}
   for k, v in pairs(fx.by or {}) do by[#by + 1] = k .. ':' .. v end
   table.sort(by)
   out.spawned_by = table.concat(by, ',')
   return out
end

-- fetch: an EMPTY real pasture (min population 2): does the shepherd bring animals in? Measurement only, no hooks.
local function _pasture_count()
   local ok, n = pcall(function() return fx.pc:get_num_animals() end)
   return ok and n or -1
end

local function _fsample()
   if not (fx and fx.shepherd and fx.shepherd:is_valid()) then return end
   _sample()
   local n = _pasture_count()
   if n > (fx.max_n or 0) then
      fx.max_n = n
      fx.n_times[#fx.n_times + 1] = string.format('%d@%.0f', n, _now() - fx.t0)
   end
   local sc = fx.shepherd:get_component('stonehearth:job'):get_curr_job_controller()
   local trailing = 0
   pcall(function() for _ in pairs(sc:get_trailing_animals() or {}) do trailing = trailing + 1 end end)
   if trailing > (fx.max_trailing or 0) then fx.max_trailing = trailing end
end

function CELL.fetch(arg)
   assert(not fx, 'already set up')
   fx = { parked = {}, sheep = {}, sheep_ids = {}, picks = {}, harvests = {}, arrivals = 0, not_ready = 0, status = {},
          tamed = 0, n_times = {}, max_n = 0, max_trailing = 0 }
   local out = { ok_n = 1 }
   local cits = {}
   for _, c in stonehearth.population:get_population('player_1'):get_citizens():each() do
      if c and c:is_valid() then cits[#cits + 1] = c end
   end
   fx.shepherd = assert(cits[1], 'no citizen')
   local job = fx.shepherd:get_component('stonehearth:job')
   if job:get_job_uri() ~= SHEPHERD then job:promote_to(SHEPHERD, { skip_visual_effects = true }) end
   for i = 2, #cits do
      local aic = cits[i]:get_component('stonehearth:ai')
      if aic then aic:add_custom_action(Hold); fx.parked[#fx.parked + 1] = cits[i] end
   end
   out.parked = #fx.parked
   out.job = tostring(job:get_job_uri())
   local o = stonehearth.town:get_town('player_1'):get_landing_location()
   local at = radiant.terrain.get_point_on_terrain(Point3(o.x + (tonumber(arg and arg.dx) or 20), o.y, o.z + (tonumber(arg and arg.dz) or 20)))
   local size = tonumber(arg and arg.size) or 12
   fx.pasture = stonehearth.shepherd:create_new_pasture(SESSION, at, { x = size, z = size })
   fx.pc = fx.pasture:get_component('stonehearth:shepherd_pasture')
   fx.pc:set_pasture_type_command(SESSION, nil, SHEEP)
   out.min = fx.pc:get_min_animals()
   out.num = _pasture_count()
   fx.tame_listener = radiant.events.listen(fx.shepherd, 'stonehearth:tame_animal', function()
      fx.tamed = fx.tamed + 1
      if not fx.first_tame then fx.first_tame = _now() - fx.t0 end
   end)
   fx.t0 = _now()
   fx.timer = radiant.set_realtime_interval('aoc v866 fetch', 250, function() pcall(_fsample) end)
   return out
end

function CELL.fstate()
   assert(fx, 'not set up')
   local ai = fx.shepherd:get_component('stonehearth:ai')
   local st = {}
   for k, v in pairs(fx.status) do st[#st + 1] = k .. ':' .. v end
   table.sort(st)
   local sc = fx.shepherd:get_component('stonehearth:job'):get_curr_job_controller()
   local last_found = -1
   pcall(function() last_found = sc._sv.last_found_critter_time or -1 end)
   return { ok_n = 1, num = _pasture_count(), tamed = fx.tamed, first_tame_s = fx.first_tame or -1, max_trailing = fx.max_trailing,
            n_times = table.concat(fx.n_times, ' '), status_now = tostring(ai and ai:get_status_text_key() or ''):match('([^%.:]+)$') or '',
            status = table.concat(st, ','), elapsed = _now() - fx.t0, last_found = last_found,
            stenched = radiant.entities.has_buff(fx.shepherd, 'stonehearth:buffs:shepherd:stenched') and 1 or 0 }
end


-- town: a real save as it stands, nothing parked or changed. census reads every player_1 pasture and shepherd; watch
-- adds a tame listener on each shepherd and a status/pasture sampler; wstate reads them.
local function _short(k) return tostring(k or ''):match('([^%.:]+)$') or '' end
-- whether an animal stands inside its pasture's region (the test _collect_strays uses), nil when unknown
local function _inside(animal)
   local ok, r = pcall(function()
      local collar = animal:get_component('stonehearth:equipment'):has_item_type('stonehearth:pasture_equipment:tag')
      local pasture = collar:get_component('stonehearth:shepherded_animal'):get_pasture()
      local region = pasture:add_component('region_collision_shape'):get_region():get()
      local at = radiant.entities.get_world_grid_location(animal)
      return at and region:translated(radiant.entities.get_world_grid_location(pasture)):contains(at) or false
   end)
   if ok then return r end
   return nil
end

local function _shepherds()
   local out = {}
   for _, c in stonehearth.population:get_population('player_1'):get_citizens():each() do
      local job = c and c:is_valid() and c:get_component('stonehearth:job')
      if job and job:get_job_uri() == SHEPHERD then out[#out + 1] = c end
   end
   return out
end
local function _pastures()
   local out = {}
   for _, e in pairs(_radiant.sim.get_all_entities()) do
      if e and e:is_valid() and e:get_uri() == 'stonehearth:shepherd:shepherd_pasture' and radiant.entities.get_player_id(e) == 'player_1' then
         out[#out + 1] = e
      end
   end
   return out
end

-- per pasture: its animals inside/outside, and whether each one outside can walk to a standable point at the centre
local function _reach_rows()
   local rows = {}
   for _, e in ipairs(_pastures()) do
      pcall(function()
         local pc = e:get_component('stonehearth:shepherd_pasture')
         local c = pc:get_center_point()
         local inside_pt = radiant.terrain.get_standable_point(c)
         local n_in, n_out, n_reach, n_noreach = 0, 0, 0, 0
         for _, t in pairs(pc._sv.tracked_critters or {}) do
            local a = t.entity
            if a and a:is_valid() then
               local i = _inside(a)
               if i == true then n_in = n_in + 1
               elseif i == false then
                  n_out = n_out + 1
                  local at = radiant.entities.get_world_grid_location(a)
                  local ok, conn = pcall(function() return _radiant.sim.topology.are_strictly_connected(at, inside_pt, 0) end)
                  if ok and conn then n_reach = n_reach + 1 else n_noreach = n_noreach + 1 end
               end
            end
         end
         -- the shepherd's side: can a citizen standing at the town banner walk to the centre?
         local banner = stonehearth.town:get_town('player_1'):get_banner()
         local bl = banner and radiant.entities.get_world_grid_location(banner)
         local from_town = bl and select(2, pcall(function() return _radiant.sim.topology.are_strictly_connected(radiant.terrain.get_standable_point(bl), inside_pt, 0) end))
         rows[#rows + 1] = string.format('%d %s in=%d out=%d out_reach=%d out_noreach=%d centre_from_banner=%s', e:get_id(),
            tostring(pc:get_pasture_type()), n_in, n_out, n_reach, n_noreach, tostring(from_town))
      end)
   end
   return table.concat(rows, ' | ')
end

function CELL.census()
   local out = { ok_n = 1 }
   out.reach_rows = _reach_rows()
   local rows = {}
   local need = 0
   for _, e in ipairs(_pastures()) do
      local pc = e:get_component('stonehearth:shepherd_pasture')
      local r = {}
      pcall(function()
         local n, mn, mx = pc:get_num_animals(), pc:get_min_animals(), pc:get_max_animals()
         if n < mn then need = need + 1 end
         r[#r + 1] = string.format('pasture %d type=%s n=%s min=%s max=%s feed=%s', e:get_id(), tostring(pc:get_pasture_type()),
            tostring(n), tostring(mn), tostring(mx), tostring(pc:get_feed() and pc:get_feed():get_uri() or 'none'))
      end)
      rows[#rows + 1] = table.concat(r)
   end
   out.pastures, out.need = #rows, need
   out.pasture_rows = table.concat(rows, ' | ')
   local srows = {}
   local now = _now()
   local cs = stonehearth.calendar:get_constants()
   for _, c in ipairs(_shepherds()) do
      local r = { 'shepherd ' .. c:get_id() }
      pcall(function()
         local sc = c:get_component('stonehearth:job'):get_curr_job_controller()
         local job = c:get_component('stonehearth:job')
         r[#r + 1] = 'lvl=' .. tostring(job:get_current_job_level())
         local last = sc._sv.last_found_critter_time
         local hours = last and (now - last) / (cs.seconds_per_minute * cs.minutes_per_hour) or -1
         local chance = last and (hours / cs.hours_per_day) * 100 or 100
         if last and sc:has_perk('shepherd_improved_find_rate') then chance = chance * 2 end
         local comp = c:get_component('stonehearth:attributes'):get_attribute('compassion') or 0
         if last then chance = chance + comp * stonehearth.constants.attribute_effects.COMPASSION_SHEPHERD_SHEEP_MULTIPLIER end
         r[#r + 1] = string.format('hours_since_find=%.1f chance=%.0f%% compassion=%s', hours, chance, tostring(comp))
         r[#r + 1] = 'stench=' .. tostring(radiant.entities.has_buff(c, 'stonehearth:buffs:shepherd:stenched') and 1 or 0)
            .. '/' .. tostring(radiant.entities.has_buff(c, 'stonehearth_ace:buffs:shepherd:stenched_minor') and 1 or 0)
         local _, ntr = sc:get_trailing_animals()
         r[#r + 1] = 'trailing=' .. tostring(ntr or 0)
         local wo = c:get_component('stonehearth:work_order')
         r[#r + 1] = 'job_order=' .. tostring(wo and wo.is_work_order_enabled and wo:is_work_order_enabled('job'))
         r[#r + 1] = 'status=' .. _short(c:get_component('stonehearth:ai'):get_status_text_key())
      end)
      srows[#srows + 1] = table.concat(r, ' ')
   end
   out.shepherds = #srows
   out.shepherd_rows = table.concat(srows, ' | ')
   return out
end

-- the town's pending find_stray tasks: total, for animals already inside their pasture, duplicates per animal
local function _stray_tasks()
   local total, inside, dups, per = 0, 0, 0, {}
   pcall(function()
      local town = stonehearth.town:get_town('player_1')
      local G = town:get_task_group('stonehearth:task_groups:herding')
      for t, _ in pairs(G._tasks or {}) do
         if t._activity == 'stonehearth:find_stray_animal' and t._args and t._args.animal then
            local a = t._args.animal
            total = total + 1
            if a:is_valid() then
               local id = a:get_id()
               per[id] = (per[id] or 0) + 1
               if per[id] > 1 then dups = dups + 1 end
               if _inside(a) == true then inside = inside + 1 end
            end
         end
      end
   end)
   return total, inside, dups
end

local function _wsample()
   if not fx then return end
   -- trailing episodes: an animal that leaves a shepherd's trailing set is released; where does it stand then?
   if fx.trail then
      for _, c in ipairs(fx.sheps) do
         pcall(function()
            local sc = c:get_component('stonehearth:job'):get_curr_job_controller()
            local set = sc:get_trailing_animals() or {}
            for id, a in pairs(set) do
               if not fx.trail[id] then fx.trail[id] = { t = _now(), a = a } end
            end
            for id, rec in pairs(fx.trail) do
               if set[id] == nil then
                  fx.trail[id] = nil
                  local dur = _now() - rec.t
                  fx.released = fx.released + 1
                  fx.trail_time = fx.trail_time + dur
                  if dur > fx.trail_max then fx.trail_max = dur end
                  fx.rel_list[#fx.rel_list + 1] = rec.a
                  -- where the shepherd stands at the release: inside the animal's pasture or not, and the gap
                  pcall(function()
                     local collar = rec.a:get_component('stonehearth:equipment'):has_item_type('stonehearth:pasture_equipment:tag')
                     local pasture = collar:get_component('stonehearth:shepherded_animal'):get_pasture()
                     local region = pasture:add_component('region_collision_shape'):get_region():get()
                     local base = radiant.entities.get_world_grid_location(pasture)
                     local sl = radiant.entities.get_world_grid_location(c)
                     local al = radiant.entities.get_world_grid_location(rec.a)
                     local sin = sl and region:translated(base):extruded('y', 10, 10):contains(sl)
                     if sin then fx.shep_in = fx.shep_in + 1 else fx.shep_out = fx.shep_out + 1 end
                     if sl and al then
                        local gap = math.abs(sl.x - al.x) + math.abs(sl.z - al.z)
                        fx.gap_sum = fx.gap_sum + gap
                        if gap > fx.gap_max then fx.gap_max = gap end
                     end
                     local pid = pasture:get_id()
                     fx.rel_by[pid] = (fx.rel_by[pid] or 0) + 1
                  end)
                  local inside = rec.a:is_valid() and _inside(rec.a)
                  if inside == true then fx.released_inside = fx.released_inside + 1
                  elseif inside == false then fx.released_outside = fx.released_outside + 1 end
               end
            end
         end)
      end
   end
   for _, c in ipairs(fx.sheps) do
      if c:is_valid() then
         local k = _short(c:get_component('stonehearth:ai'):get_status_text_key())
         fx.status[k] = (fx.status[k] or 0) + 1
      end
   end
end

local function _v1536()
   local m = require 'patches.v1536_shepherd'   -- not a tail call: env.lua resolves the requiring module from this frame
   return m
end

function CELL.watch()
   assert(not fx, 'already set up')
   fx = { status = {}, tamed = 0, listeners = {}, sheps = _shepherds(), parked = {}, sheep = {}, sheep_ids = {}, t0 = _now() }
   pcall(function() _v1536()._cell_active = true end)
   fx.n0, fx.pastures = {}, _pastures()
   for _, e in ipairs(fx.pastures) do
      pcall(function() fx.n0[e:get_id()] = e:get_component('stonehearth:shepherd_pasture'):get_num_animals() end)
   end
   fx.claims, fx.claims_inside, fx.claimed = 0, 0, {}
   fx.trail, fx.released, fx.released_inside, fx.released_outside, fx.trail_time, fx.trail_max = {}, 0, 0, 0, 0, 0
   fx.rel_list = {}
   fx.shep_in, fx.shep_out, fx.gap_sum, fx.gap_max, fx.rel_by = 0, 0, 0, 0, {}
   fx.st0_total, fx.st0_inside, fx.st0_dups = _stray_tasks()
   for _, c in ipairs(fx.sheps) do
      fx.listeners[#fx.listeners + 1] = radiant.events.listen(c, 'stonehearth:add_trailing_animal', function(e)
         pcall(function()
            fx.claims = fx.claims + 1
            if _inside(e.animal) == true then fx.claims_inside = fx.claims_inside + 1 end
            local id = e.animal:get_id()
            fx.claimed[id] = (fx.claimed[id] or 0) + 1
         end)
      end)
      fx.listeners[#fx.listeners + 1] = radiant.events.listen(c, 'stonehearth:tame_animal', function()
         fx.tamed = fx.tamed + 1
         if not fx.first_tame then fx.first_tame = _now() - fx.t0 end
      end)
   end
   fx.timer = radiant.set_realtime_interval('aoc v866 watch', 250, function() pcall(_wsample) end)
   return { ok_n = 1, shepherds = #fx.sheps }
end

function CELL.wstate()
   assert(fx and fx.listeners, 'not watching')
   local st, d = {}, {}
   for k, v in pairs(fx.status) do st[#st + 1] = k .. ':' .. v end
   table.sort(st)
   for _, e in ipairs(fx.pastures) do
      pcall(function()
         local n = e:get_component('stonehearth:shepherd_pasture'):get_num_animals()
         d[#d + 1] = string.format('%d:%s->%d', e:get_id(), tostring(fx.n0[e:get_id()]), n)
      end)
   end
   local out = { ok_n = 1, tamed = fx.tamed, first_tame_s = fx.first_tame or -1, elapsed = _now() - fx.t0,
                 status = table.concat(st, ','), pastures = table.concat(d, ' ') }
   local uniq, rep = 0, 0
   for _, k in pairs(fx.claimed or {}) do uniq = uniq + 1; if k > rep then rep = k end end
   out.claims, out.claims_inside, out.claimed_animals, out.max_claims_one = fx.claims or 0, fx.claims_inside or 0, uniq, rep
   out.stray_tasks, out.stray_tasks_inside, out.stray_task_dups = _stray_tasks()
   out.released, out.released_inside, out.released_outside = fx.released or 0, fx.released_inside or 0, fx.released_outside or 0
   out.trail_time, out.trail_max = fx.trail_time or 0, fx.trail_max or 0
   local now_in, now_out = 0, 0
   for _, an in ipairs(fx.rel_list or {}) do
      local i = an:is_valid() and _inside(an)
      if i == true then now_in = now_in + 1 elseif i == false then now_out = now_out + 1 end
   end
   out.released_now_inside, out.released_now_outside = now_in, now_out
   out.shep_in_at_release, out.shep_out_at_release = fx.shep_in or 0, fx.shep_out or 0
   out.gap_avg = (fx.released or 0) > 0 and (fx.gap_sum or 0) / fx.released or 0
   out.gap_max = fx.gap_max or 0
   local rb = {}
   for pid, n in pairs(fx.rel_by or {}) do rb[#rb + 1] = pid .. ':' .. n end
   out.released_by_pasture = table.concat(rb, ' ')
   out.stray_tasks_at_start, out.stray_inside_at_start, out.stray_dups_at_start = fx.st0_total, fx.st0_inside, fx.st0_dups
   pcall(function()
      local k = _v1536().counters
      out.v1536_lifted, out.v1536_rolls_failed, out.v1536_retried = k.lifted, k.rolls_failed, k.rolls_retried
      out.v1536_found_after_wait, out.v1536_cell_events = k.found_after_wait, k.cell_events
      out.v1536_release_waits, out.v1536_release_arrived, out.v1536_release_timed_out = k.release_waits, k.release_arrived, k.release_timed_out
      out.v1536_release_wait_s, out.v1536_strays_ready, out.v1536_strays_back = k.release_wait_s, k.strays_ready, k.strays_back_inside
   end)
   return out
end

function CELL.unwatch()
   if not (fx and fx.listeners) then return { ok_n = 1, torn = 0 } end
   pcall(function() _v1536()._cell_active = false end)
   pcall(function() fx.timer:destroy() end)
   for _, l in ipairs(fx.listeners) do pcall(function() l:destroy() end) end
   fx = nil
   return { ok_n = 1, torn = 1 }
end

function CELL.teardown()
   if not fx then return { ok_n = 1, torn = 0 } end
   local out = { ok_n = 1, torn = 1, released = 0 }
   pcall(function() if fx.timer then fx.timer:destroy() end end)
   pcall(function() if fx.tame_listener then fx.tame_listener:destroy() end end)
   pcall(function()   -- fetch: the animals the shepherd brought in
      for _, t in pairs(fx.pc._sv.tracked_critters or {}) do
         if not fx.sheep_ids[t.entity:get_id()] and t.entity:is_valid() then radiant.entities.destroy_entity(t.entity) end
      end
   end)
   pcall(function() rawset(fx.Reserve, 'start', fx.reserve0); rawset(fx.Adj, 'run', fx.adj0) end)
   pcall(function() if fx.RRN then rawset(fx.RRN, 'spawn_resource', fx.spawn0) end end)
   pcall(function() radiant.entities.destroy_entity(fx.pasture) end)
   for _, s in ipairs(fx.sheep) do pcall(function() if s:is_valid() then radiant.entities.destroy_entity(s) end end) end
   for _, c in ipairs(fx.parked) do
      pcall(function() c:get_component('stonehearth:ai'):remove_custom_action(Hold); out.released = out.released + 1 end)
   end
   fx = nil
   return out
end

function CELL.drive(cmd, arg)
   local f = ({ setup = CELL.setup, state = CELL.state, result = CELL.result, teardown = CELL.teardown,
               fetch = CELL.fetch, fstate = CELL.fstate, census = CELL.census, watch = CELL.watch, wstate = CELL.wstate,
               unwatch = CELL.unwatch })[tostring(cmd)]
   assert(f, 'v866_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 1ea2cd78
