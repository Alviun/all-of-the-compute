--[[
   Real carriers for six small performance fixes (route aoc:drive_v1021 via call_handlers/cell_dispatch_handler.lua,
   gated by mods.aoc.drive_rpc; harness only; tools/cells/sixreal.ps1). Alviun 2026-11-23: an ID is solved when its fix
   has been seen doing its work in the running game, so every command here reaches the fixed function through the
   game's own caller on real engine objects. Nothing under test is replaced or wrapped; what is observed comes from
   real engine traces and the game's own events beside the path. The fish trap carrier (V-1021) is in v732_cell.lua
   (place2/resolve2/recalc/drop2) and the mining zone renderer (V-1102, client) in v1992_cell.lua (minecut).

     active {on}       the fix modules' cell flag, so the cell does not spend a player's one DELIVERED receipt
     heal_setup        V-1084: a new citizen promoted to cleric (the job's abilities inject the game's healing
                       observer) and a new ally beside it; a sync trace on the saved state of the cleric's own
                       'healing' target table counts real change marks, a listener on the table's own
                       stonehearth:target_table_changed event counts the observer's set_value calls
     heal_tick {who, delta}  the game's radiant.entities.modify_health on the ally or the cleric: the health event
                       reaches the observer, which re-scores the target (a full-health target scores 0 again)
     heal_read / heal_stop
     jobs              V-1091: the live get_worker_crafter_fighter_counts of player_1 against the same sums taken from
                       the game's own get_job_member_counts (and against the pinned original in the fix leg), and
                       the Lua memory 2000 calls allocate with the collector stopped
     garden_setup      V-1090: ACE's two herbalist exploration gardens placed in the world (their own listener on
                       the jobs controller's highest_level_changed event calls the fixed function), two new citizens
     garden_step {op}  promote (to herbalist), level (level_up), demote (to worker), other (a job without members):
                       the game's own _evaluate_highest_level fires the event; the gardens' eligibility flags are read
     garden_read / garden_stop
     alarm {op}        V-1030: start: the calendar is put at 11:57 with the stock test API and a real alarm for
                       "12:00" is set; clock {hour, minute}; read; stop. The game's own midnight resets the alarm.
     ring {op}         V-844 after G-1340 (tools/cells/v844wall.ps1): setup: a real small crate (one block tall) on
                       flat ground with terrain one block above the ground over its footprint and the cells around
                       it, so that no citizen can stand beside it (the shape of Alviun's barrel under the roof
                       slope). scan: the function the module's hourly interval runs (the harness village never
                       starts that interval: its new-game event fires before AOC installs there). wall: terrain
                       blocks in the three cells east of the footprint. state: the mark's recorded cells, whether a
                       citizen reaches the crate, where it is, the module's counters. cleanup
     zone {op}         V-1102 (server half): create a real 3x3x2 mining zone 40 blocks from the town, suspended at
                       once and for the whole cell so that nobody mines it; toggle its selectable bit (the
                       component's own setter: a datastore change the renderer's trace follows); read; destroy
     gold {op}         V-704 (CR-889, addendum on V-1085; tools/cells/g1438.ps1): setup: player_1's gold piles are
                       filled and two new full piles made, all with the game's own add_gold; with pass=1 the pass
                       follows in the same call, before haulers can lease the new piles. pass: the game's
                       add_gold(7, nil, true) (combine only), in which ACE sets every full pile it passes to its
                       maximum again; read beside it: the piles passed (the game's own stonehearth:inventory:item_updated
                       events), V-1085's counters during the call, one read after it and the total against the game's
                       own sum
]]

local CELL = {}
local Point3 = _radiant.csg.Point3
local Cube3 = _radiant.csg.Cube3
local Region3 = _radiant.csg.Region3
local SYNC = _radiant.dm.TraceCategories.SYNC_TRACE
local HERBALIST = 'stonehearth:jobs:herbalist'
local OTHER_JOBS = { 'stonehearth:jobs:potter', 'stonehearth:jobs:weaver', 'stonehearth:jobs:mason', 'stonehearth:jobs:blacksmith' }

-- a plain require inside a closure, not a tail call: env.lua resolves the owning mod from this frame
local function _module(name)
   local ok, M = pcall(function()
      local m = require(name)
      return m
   end)
   return ok and M or nil
end

local function _wins()
   return _module('patches.v1021_wins')
end
local function _counters()
   local V = _wins()
   return V and V.counters or {}
end
local function _installed(key)
   local V = _wins()
   return (V and V.orig and V.orig[key]) and 1 or 0
end

local function _centre()
   local town = stonehearth.town:get_town('player_1')
   assert(town, 'player_1 has no town')
   local banner = town:get_banner()
   local c = banner and banner:is_valid() and radiant.entities.get_world_grid_location(banner) or town:get_landing_location()
   assert(c, 'no town centre')
   return c
end
local function _spot(dx, dz, radius)
   local p = radiant.terrain.find_placement_point(_centre() + Point3(dx, 0, dz), 0, radius or 8)
   assert(p, 'no placement point')
   return p
end
local function _citizen(dx, dz)
   local pop = stonehearth.population:get_population('player_1')
   local c = pop:create_new_citizen()
   radiant.terrain.place_entity(c, _spot(dx, dz, 6))
   return c
end
local function _round(x)
   return math.floor(x * 10 + 0.5) / 10
end

function CELL.active(arg)
   local on = type(arg) == 'table' and tonumber(arg.on) == 1
   local count = 0
   for _, name in ipairs({ 'patches.v1021_wins', 'patches.v253_alarm' }) do
      local M = _module(name)
      if M then
         M._cell_active = on
         count = count + 1
      end
   end
   return { modules = count, on_n = on and 1 or 0 }
end

-- ---- V-1084: a real cleric's healing observer re-scores a healthy ally ---------------------------------------------
local H = nil

function CELL.heal_read()
   assert(H, 'no heal cell')
   local entries, nonzero = 0, 0
   for _, entry in pairs(H.tt:get_entries()) do
      entries = entries + 1
      if entry.value ~= 0 then nonzero = nonzero + 1 end
   end
   local value = H.tt:get_value(H.ally)
   local c = _counters()
   return {
      healer = H.healer:get_id(), ally = H.ally:get_id(), job = tostring(H.healer:get_component('stonehearth:job'):get_job_uri()),
      marks = H.n.marks, modify = H.n.modify, remove = H.n.remove, clear = H.n.clear, entries = entries, nonzero = nonzero,
      ally_value = value == nil and -1 or value,
      kept = (c.v1084_kept or 0) - H.kept0, marked = (c.v1084_marked or 0) - H.marked0, installed_n = _installed('v1084_fix'),
      town_count_calls = H.count_calls,
   }
end

function CELL.heal_setup()
   assert(H == nil, 'heal cell already set up')
   local healer = _citizen(-10, 12)
   local ally = _citizen(-8, 12)
   -- a first combat job in the town also makes the town ask for its job counts (town.lua:180-183): V-1091's caller
   local calls0 = _counters().v1091_calls or 0
   healer:get_component('stonehearth:job'):promote_to('stonehearth:jobs:cleric', { skip_visual_effects = true })
   local count_calls = (_counters().v1091_calls or 0) - calls0
   -- the observer's own table (find_healable_target_observer.lua:121-122)
   local tt = healer:add_component('stonehearth:target_tables'):get_target_table('healing')
   assert(tt and tt.__saved_variables, 'no healing target table')
   -- the callbacks hold only this counter table, never the trace or the listener
   local n = { marks = 0, modify = 0, remove = 0, clear = 0 }
   local trace = tt.__saved_variables:trace_data('aoc cell v1084', SYNC)
      :on_changed(function()
            n.marks = n.marks + 1
         end)
   local listener = radiant.events.listen(tt, 'stonehearth:target_table_changed', function(e)
         local kind = type(e) == 'table' and tostring(e[1]) or '?'
         n[kind] = (n[kind] or 0) + 1
      end)
   local c = _counters()
   H = { healer = healer, ally = ally, tt = tt, n = n, trace = trace, listener = listener, count_calls = count_calls,
         kept0 = c.v1084_kept or 0, marked0 = c.v1084_marked or 0 }
   return CELL.heal_read()
end

function CELL.heal_tick(arg)
   assert(H, 'no heal cell')
   local e = (type(arg) == 'table' and arg.who == 'self') and H.healer or H.ally
   local res = e:get_component('stonehearth:expendable_resources')
   local before = res:get_value('health')
   local changed = radiant.entities.modify_health(e, tonumber(type(arg) == 'table' and arg.delta) or 0)
   return { before = before, after = res:get_value('health'), max = res:get_max_value('health'), changed_n = changed and 1 or 0 }
end

function CELL.heal_stop()
   assert(H, 'no heal cell')
   local out = CELL.heal_read()
   pcall(function() H.trace:destroy() end)
   pcall(function() H.listener:destroy() end)
   H = nil
   return out
end

-- ---- V-1091: the town's job counts ---------------------------------------------------------------------------------
function CELL.jobs()
   local jc = stonehearth.job:get_jobs_controller('player_1')
   assert(jc, 'no jobs controller')
   local c0 = _counters().v1091_calls or 0
   local crafters, fighters, workers = jc:get_worker_crafter_fighter_counts()
   -- the original's sums from the game's own member-count map
   local counts = jc:get_job_member_counts()
   local ec, ef, ew, with_members = 0, 0, 0, 0
   for _, job_info in pairs(jc._sv.jobs) do
      if job_info:has_members() then
         with_members = with_members + 1
         local roles = job_info:get_roles()
         local count = counts[job_info:get_alias()] or 0
         if roles['crafter'] then
            ec = ec + count
         elseif roles['combat'] then
            ef = ef + count
         else
            ew = ew + count
         end
      end
   end
   local out = {
      got = string.format('%d/%d/%d', crafters, fighters, workers), expected = string.format('%d/%d/%d', ec, ef, ew),
      sum = crafters + fighters + workers, jobs_with_members = with_members,
      citizens = stonehearth.population:get_population('player_1'):get_citizens():get_size(),
      installed_n = _installed('v1091_fix'), orig = '',
   }
   -- fix leg: the pinned original on the same controller
   local V = _wins()
   local orig = V and V.orig and V.orig.v1091_fix
   if orig then
      local oc, of, ow = orig(jc)
      out.orig = string.format('%d/%d/%d', oc, of, ow)
   end
   local N = 2000
   collectgarbage('collect')
   collectgarbage('stop')
   local k0 = collectgarbage('count')
   for _ = 1, N do
      jc:get_worker_crafter_fighter_counts()
   end
   local k1 = collectgarbage('count')
   collectgarbage('restart')
   out.alloc_kb, out.alloc_calls = _round(k1 - k0), N
   out.calls = (_counters().v1091_calls or 0) - c0
   return out
end

-- ---- V-1090: the gardens' job level listener -----------------------------------------------------------------------
local G = nil

function CELL.garden_read()
   assert(G, 'no garden cell')
   local jc = stonehearth.job:get_jobs_controller('player_1')
   local job_info = jc:get_job(HERBALIST)
   local highest = job_info and job_info:get_highest_level() or -1
   local rows, marks, listed, wrong, eligible, modes = {}, 0, 0, 0, 0, 0
   for i, g in ipairs(G.gardens) do
      marks = marks + g.n.marks
      local by_job = rawget(g.comp, '_aoc_modes_by_job')
      if by_job and by_job[HERBALIST] then listed = listed + #by_job[HERBALIST] end
      local names = {}
      for mode in pairs(g.comp._json.modes) do names[#names + 1] = mode end
      table.sort(names)
      for _, mode in ipairs(names) do
         local req = g.comp._json.modes[mode].requirements
         local ui = g.comp._sv.ui_data[mode]
         local flag = ui and ui.has_eligible_job
         rows[#rows + 1] = string.format('%d:%s:L%s=%s', i, mode, tostring(req and req.job and (req.level or 1) or '-'), tostring(flag))
         if req and req.job == HERBALIST then
            modes = modes + 1
            if flag == true then eligible = eligible + 1 end
            if (flag == true) ~= (highest >= (req.level or 1)) then wrong = wrong + 1 end
         end
      end
   end
   return {
      highest = highest, flags = table.concat(rows, ' '), modes = modes, eligible = eligible, wrong = wrong, marks = marks,
      ev_herbalist = G.ev.herbalist, ev_other = G.ev.other, ev_levels = G.ev.levels, other_job = G.other_job or '',
      events = (_counters().v1090_events or 0) - G.events0, listed = listed, installed_n = _installed('v1090_fix'),
      herb_level = G.herb:get_component('stonehearth:job'):get_current_job_level() or -1,
   }
end

function CELL.garden_setup()
   assert(G == nil, 'garden cell already set up')
   local jc = stonehearth.job:get_jobs_controller('player_1')
   local p = _spot(16, 16, 8)
   local gardens = {}
   for i, uri in ipairs({ 'stonehearth_ace:herbalist:exploration_garden', 'stonehearth_ace:herbalist:exploration_garden:water' }) do
      local e = radiant.entities.create_entity(uri, { owner = 'player_1' })
      radiant.terrain.place_entity_at_exact_location(e, p + Point3((i - 1) * 6, 0, 0), { force_iconic = false })
      local comp = e:get_component('stonehearth_ace:periodic_interaction')
      assert(comp and type(comp._json) == 'table' and type(comp._json.modes) == 'table', uri .. ': no periodic interaction modes')
      local n = { marks = 0 }
      local trace = comp.__saved_variables:trace_data('aoc cell v1090', SYNC)
         :on_changed(function()
               n.marks = n.marks + 1
            end)
      gardens[i] = { entity = e, comp = comp, n = n, trace = trace }
   end
   local ev = { herbalist = 0, other = 0, levels = '' }
   local listener = radiant.events.listen(jc, 'stonehearth_ace:job:highest_level_changed', function(args)
         if args.job_uri == HERBALIST then
            ev.herbalist = ev.herbalist + 1
            ev.levels = ev.levels .. tostring(args.highest_level) .. ','
         else
            ev.other = ev.other + 1
         end
      end)
   G = { gardens = gardens, ev = ev, listener = listener, herb = _citizen(14, 20), other = _citizen(12, 20),
         events0 = _counters().v1090_events or 0 }
   return CELL.garden_read()
end

function CELL.garden_step(arg)
   assert(G, 'no garden cell')
   local op = tostring(type(arg) == 'table' and arg.op)
   local job = G.herb:get_component('stonehearth:job')
   if op == 'promote' then
      job:promote_to(HERBALIST, { skip_visual_effects = true })
   elseif op == 'level' then
      job:level_up(true)
   elseif op == 'demote' then
      job:promote_to('stonehearth:jobs:worker', { skip_visual_effects = true })
   elseif op == 'other' then
      local jc = stonehearth.job:get_jobs_controller('player_1')
      local uri
      for _, candidate in ipairs(OTHER_JOBS) do
         -- read where it lies: get_job would create the job info
         local job_info = jc._sv.jobs[candidate]
         if not uri and (not job_info or job_info:get_highest_level() == 0) then uri = candidate end
      end
      assert(uri, 'every candidate job already has a member')
      G.other:get_component('stonehearth:job'):promote_to(uri, { skip_visual_effects = true })
      G.other_job = uri
   else
      error('garden_step: unknown op ' .. op)
   end
   return CELL.garden_read()
end

function CELL.garden_stop()
   assert(G, 'no garden cell')
   local out = CELL.garden_read()
   pcall(function() G.listener:destroy() end)
   for _, g in ipairs(G.gardens) do
      pcall(function() g.trace:destroy() end)
   end
   G = nil
   return out
end

-- ---- V-1030: a real alarm over the game's own midnight -------------------------------------------------------------
local A = nil

local function _alarm_read()
   local cal = stonehearth.calendar
   local V253 = _module('patches.v253_alarm')
   local c = V253 and V253.counters or {}
   local d = cal:get_time_and_date() or {}
   local cache = rawget(A.alarm, '_aoc_v1030')
   return {
      fired = A.n.fired, at = A.n.at, expire = A.alarm:get_expire_time() or -1, expected = cal:parse_time('12:00'),
      day = d.day or -1, hour = d.hour or -1, minute = d.minute or -1,
      direct = (c.direct or 0) - A.direct0, resets = (c.resets or 0) - A.resets0,
      cache = type(cache) == 'table' and tostring(cache[1]) or '',
   }
end

function CELL.alarm(arg)
   local op = tostring(type(arg) == 'table' and arg.op)
   local cal = stonehearth.calendar
   assert(type(cal.set_time_unit_test_only) == 'function', 'set_time_unit_test_only missing')
   if op == 'start' then
      assert(A == nil, 'alarm cell already started')
      local V253 = _module('patches.v253_alarm')
      local c = V253 and V253.counters or {}
      cal:set_time_unit_test_only({ hour = 11, minute = 57, second = 0 })
      -- the callback holds only this counter table, never the alarm
      local n = { fired = 0, at = '' }
      local direct0, resets0 = c.direct or 0, c.resets or 0
      local alarm = cal:set_alarm('12:00', function()
            n.fired = n.fired + 1
            local d = cal:get_time_and_date() or {}
            n.at = n.at .. string.format('%s:%02d ', tostring(d.hour), tonumber(d.minute) or -1)
         end)
      A = { alarm = alarm, n = n, direct0 = direct0, resets0 = resets0 }
   elseif op == 'clock' then
      assert(A, 'no alarm cell')
      cal:set_time_unit_test_only({ hour = tonumber(arg.hour), minute = tonumber(arg.minute), second = 0 })
   elseif op == 'stop' then
      assert(A, 'no alarm cell')
      local out = _alarm_read()
      A.alarm:destroy()
      A = nil
      return out
   elseif op ~= 'read' then
      error('alarm: unknown op ' .. op)
   end
   assert(A, 'no alarm cell')
   return _alarm_read()
end

-- ---- V-1102 (server half): a real mining zone and the player's suspend/resume ---------------------------------------
local Z = nil

function CELL.zone(arg)
   local op = tostring(type(arg) == 'table' and arg.op)
   if op == 'create' then
      assert(Z == nil, 'zone already created')
      local s = radiant.terrain.find_placement_point(_centre() + Point3(-40, 0, 40), 0, 16)
      assert(s, 'no surface point')
      local cube = Cube3(Point3(s.x - 1, s.y - 2, s.z - 1), Point3(s.x + 2, s.y, s.z + 2))
      local zone = stonehearth.mining:dig_region('player_1', Region3(cube), nil, { disable_merging = true })
      assert(zone, 'no zone')
      local mz = zone:get_component('stonehearth:mining_zone')
      mz:set_enabled(false)   -- suspended: nobody mines it, so the designated region stays as it is
      Z = { zone = zone, mz = mz, toggles = 0 }
   elseif op == 'toggle' then
      assert(Z, 'no zone')
      assert(Z.zone:is_valid(), 'the zone is gone')
      Z.mz:set_selectable(Z.mz:get_selectable() == false)
      Z.toggles = Z.toggles + 1
   elseif op == 'destroy' then
      assert(Z, 'no zone')
      local id = Z.zone:get_id()
      radiant.entities.destroy_entity(Z.zone)
      Z = nil
      return { zone = id, destroyed = 1 }
   elseif op ~= 'read' then
      error('zone: unknown op ' .. op)
   end
   assert(Z, 'no zone')
   local area = -1
   pcall(function() area = Z.mz._sv.region:get():get_area() end)
   return { zone = Z.zone:get_id(), valid_n = Z.zone:is_valid() and 1 or 0, enabled_n = Z.mz:get_enabled() and 1 or 0,
            selectable_n = Z.mz:get_selectable() == false and 0 or 1, area = area, toggles = Z.toggles }
end

-- ---- V-844 (G-1340): a ringed storage and a wall built later in its middle cells -------------------------------------
-- A small crate (one block tall) on level ground, with terrain one block above the ground over its footprint and the
-- cells around it: one block of headroom, so nobody can stand beside it, and nothing blocked at the standing level.
-- Everything is laid out from the crate's own destination footprint in its local cells (the module's coordinates).
local R = nil
local RING_ITEM = 'stonehearth:containers:small_crate'

local function _ground(x, z)
   local ok, p = pcall(function() return radiant.terrain.get_point_on_terrain(Point3(x, 0, z)) end)
   return (ok and p) and p.y or nil
end
-- the ground height when the 11x11 around (cx, cz) is level and holds nothing, else nil
local function _flat11(cx, cz)
   local y0 = _ground(cx, cz)
   if not y0 then return nil end
   for x = cx - 5, cx + 5 do
      for z = cz - 5, cz + 5 do
         if _ground(x, z) ~= y0 then return nil end
         if next(radiant.terrain.get_entities_at_point(Point3(x, y0, z)) or {}) ~= nil then return nil end
      end
   end
   return y0
end
-- the world cell of a local cell of the item, at the standing level
local function _cell(lx, lz)
   local w = radiant.entities.local_to_world(Point3(lx, 0, lz), R.item)
   return Point3(math.floor(w.x + 0.5), R.y, math.floor(w.z + 0.5))
end
local function _block(lx, lz, dy)
   local c = _cell(lx, lz)
   return Cube3(Point3(c.x, R.y + dy, c.z), Point3(c.x + 1, R.y + dy + 1, c.z + 1), 200)
end
-- the module's own geometry: the middle cell a reach from (x, z) passes over
local function _mid(x, z)
   local x0, x1, z0, z1 = R.x0, R.x1, R.z0, R.z1
   local dx = x < x0 and x0 - x or (x > x1 and x - x1 or 0)
   local dz = z < z0 and z0 - z or (z > z1 and z - z1 or 0)
   return dx == 2 and (x < x0 and x + 1 or x - 1) or x, dz == 2 and (z < z0 and z + 1 or z - 1) or z
end

local function _ring_state()
   assert(R, 'no ring cell')
   local V = _module('patches.v844_reachring')
   local c = V and V.counters or {}
   local out = { item = R.item:get_id(), valid_n = R.item:is_valid() and 1 or 0, at = string.format('%d,%d,%d', R.px, R.y, R.pz),
                 footprint = string.format('%d..%d,%d..%d', R.x0, R.x1, R.z0, R.z1),
                 scans = c.scans or 0, checked = c.checked or 0, trapped = c.trapped or 0, ringed = c.ringed or 0, dropped = c.dropped or 0,
                 rechecked = c.rechecked or 0, verified = c.verified or 0, restored = c.restored or 0, no_ring = c.no_ring or 0,
                 faults = c.faults or 0, marked_n = 0, cells = '', east = 0, cells_count = 0, connected_n = 0, auto_n = -1,
                 wall_n = R.wall and 1 or 0, moved_n = 1, loc = '', beside_standable_n = -1, ring_standable_n = -1, middle_blocked_n = -1 }
   if not R.item:is_valid() then return out end
   local at = radiant.entities.get_world_grid_location(R.item)
   if at then
      out.loc = string.format('%d,%d,%d', at.x, at.y, at.z)
      out.moved_n = (at.x == R.px and at.y == R.y and at.z == R.pz) and 0 or 1
   end
   local ef = R.item:get_component('stonehearth:entity_forms')
   local mark = ef and rawget(ef, '_sv')._aoc_v844
   if mark then
      out.marked_n = 1
      local flat, parts = mark.root_cells, {}
      for i = 1, type(flat) == 'table' and #flat or 0, 2 do
         parts[#parts + 1] = flat[i] .. ':' .. flat[i + 1]
         -- the cells whose reach passes over one of the three cells east of the footprint
         local mx = _mid(flat[i], flat[i + 1])
         if mx == R.x1 + 1 then out.east = out.east + 1 end
      end
      out.cells, out.cells_count = table.concat(parts, ' '), #parts
   end
   local dst = R.item:get_component('destination')
   out.auto_n = (dst and dst:get_auto_update_adjacent()) and 1 or 0
   local pop = stonehearth.population:get_population('player_1')
   local seen = 0
   for _, cz in pop:get_citizens():each() do
      if cz:is_valid() and radiant.entities.get_world_grid_location(cz) then
         seen = seen + 1
         if _radiant.sim.topology.are_connected(cz, R.item) then out.connected_n = 1 end
         if seen == 1 then
            -- for a real hearthling: the cell west of the footprint (under the slab) and the ring cell beyond it
            out.beside_standable_n = radiant.terrain.is_standable(cz, _cell(R.x0 - 1, R.z0)) and 1 or 0
            out.ring_standable_n = radiant.terrain.is_standable(cz, _cell(R.x0 - 2, R.z0)) and 1 or 0
         end
         if seen >= 3 then break end
      end
   end
   out.middle_blocked_n = radiant.terrain.is_blocked(_cell(R.x1 + 1, R.z0)) and 1 or 0
   return out
end

function CELL.ring(arg)
   local op = tostring(type(arg) == 'table' and arg.op)
   if op == 'setup' then
      assert(R == nil, 'ring cell already set up')
      local o = _centre()
      local spot
      for _, off in ipairs({ { 30, -30 }, { -30, -30 }, { 40, 0 }, { 0, -40 }, { -40, 0 }, { 50, -50 }, { -50, -50 }, { 0, 50 }, { 50, 0 }, { 0, -55 } }) do
         local x, z = o.x + off[1], o.z + off[2]
         local y = _flat11(x, z)
         if y and not spot then spot = { x = x, y = y, z = z } end
      end
      assert(spot, 'no level 11x11 footprint found around the town')
      local item = radiant.entities.create_entity(RING_ITEM, { owner = 'player_1' })
      radiant.terrain.place_entity_at_exact_location(item, Point3(spot.x, spot.y, spot.z), { force_iconic = false })
      local dst = item:get_component('destination')
      local region = dst and dst:get_region() and dst:get_region():get()
      assert(region and not region:empty(), 'the item has no destination region')
      local b = region:get_bounds()
      R = { item = item, px = spot.x, y = spot.y, pz = spot.z, x0 = b.min.x, x1 = b.max.x - 1, z0 = b.min.z, z1 = b.max.z - 1, slab = {} }
      -- one block of headroom over the footprint and the cells around it
      for lx = R.x0 - 1, R.x1 + 1 do
         for lz = R.z0 - 1, R.z1 + 1 do
            local cube = _block(lx, lz, 1)
            radiant.terrain.add_cube(cube)
            R.slab[#R.slab + 1] = cube
         end
      end
   elseif op == 'scan' then
      assert(R, 'no ring cell')
      local V = _module('patches.v844_reachring')
      assert(V and type(V._scan) == 'function', 'v844 module missing')
      V._scan()
   elseif op == 'wall' then
      assert(R and not R.wall, 'no ring cell, or the wall stands')
      R.wall = {}
      for lz = R.z0 - 1, R.z1 + 1 do
         local cube = _block(R.x1 + 1, lz, 0)
         radiant.terrain.add_cube(cube)
         R.wall[#R.wall + 1] = cube
      end
   elseif op == 'cleanup' then
      assert(R, 'no ring cell')
      local out = _ring_state()
      if R.item:is_valid() then radiant.entities.destroy_entity(R.item) end
      for _, cube in ipairs(R.wall or {}) do radiant.terrain.subtract_cube(cube) end
      for _, cube in ipairs(R.slab) do radiant.terrain.subtract_cube(cube) end
      R = nil
      return out
   elseif op ~= 'state' then
      error('ring: unknown op ' .. op)
   end
   return _ring_state()
end

-- ---- V-704: ACE's add_gold passes full gold piles -------------------------------------------------------------------
local GOLD = 'stonehearth:loot:gold'
local function _gold_piles(inv)
   local out = {}
   local t = inv:get_items_of_type(GOLD)
   for _, item in pairs(t and t.items or {}) do
      local sc = item:is_valid() and item:get_component('stonehearth:stacks')
      if sc then out[#out + 1] = { item = item, sc = sc, leased = stonehearth.ai:get_ai_lease_owner(item) ~= nil } end
   end
   return out
end

function CELL.gold(arg)
   local op = tostring(type(arg) == 'table' and arg.op)
   local inv = stonehearth.inventory:get_inventory('player_1')
   assert(inv, 'player_1 has no inventory')
   local V = _module('patches.v1085_gold')
   assert(V and V.counters, 'v1085 module missing')
   local c = V.counters
   local out = { on85 = V.on85 and 1 or 0, full_same_on = V.full_same and 1 or 0 }
   V._cell_active = true
   local ok, err = pcall(function()
      if op == 'setup' then
         if #_gold_piles(inv) == 0 then inv:add_gold(1) end
         local room, max = 0, 0
         for _, p in ipairs(_gold_piles(inv)) do
            max = p.sc:get_max_stacks()
            if not p.leased then room = room + (max - p.sc:get_stacks()) end
         end
         if room > 0 then inv:add_gold(room) end
         inv:add_gold(2 * max)
         out.max, out.room = max, room
      end
      if op == 'pass' or (op == 'setup' and tonumber(arg.pass) == 1) then
         local piles = _gold_piles(inv)
         local full, leased = 0, 0
         for _, p in ipairs(piles) do
            if p.leased then leased = leased + 1
            elseif p.sc:get_stacks() == p.sc:get_max_stacks() then full = full + 1 end
         end
         local passed = 0
         local l = radiant.events.listen(inv, 'stonehearth:inventory:item_updated', function() passed = passed + 1 end)
         inv:get_gold_count()
         local s0, f0, b0, h0 = c.sums, c.full_same, c.bumps, c.hits
         local okc, left = pcall(inv.add_gold, inv, 7, nil, true)
         l:destroy()
         out.piles, out.full, out.leased, out.passed = #piles, full, leased, passed
         out.left = okc and tostring(left) or ('fault ' .. tostring(left))
         out.sums_during, out.kept_writes, out.steps, out.hits_during = c.sums - s0, c.full_same - f0, c.bumps - b0, c.hits - h0
         local s1 = c.sums
         out.total = inv:get_gold_count()
         out.sums_after = c.sums - s1
         out.stock_total = V.orig.get_gold_count and V.orig.get_gold_count(inv) or -1
      elseif op ~= 'setup' then
         error('gold: unknown op ' .. op)
      end
   end)
   V._cell_active = false
   if not ok then out.err = tostring(err) end
   return out
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v1021_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 4e449eca
