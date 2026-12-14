--[[
   World cost lab (tools/cells/worldcost.ps1; route aoc:drive_v468, server, via call_handlers/cell_dispatch_handler.lua,
   gated by mods.aoc.drive_rpc; harness only, no product change). Three green performance findings, each situation built
   through the game's own functions in a loaded town, counted and timed around the real calls:
     fence {op}    V-542  ACE fence posts (stonehearth_ace:fence:simple_wooden):
                          arm | centre (one post alone) | joiners (four posts two cells away on the axes, one connection
                          each) | read | probe | remove (the x+ post) | isolate (the other three) | cleanup.
                          Per FenceComponent._update of a lab post: joiners after the call, region publications (the
                          reconsider_entity(fence, 'region changed') EntityModificationComponent.set_region3 makes once
                          per publication, entity_modification_component.lua:61), set_region3 calls and walls.
                          probe (four joiners): the published region against a union built here from the same json and
                          transform chain, the transform output's alias and mutability, and the Region3()+copy_region
                          scratch the narrow fix would remove, timed on the real transformed regions.
     qsz {op}      V-468  setup (ACE's QuestCallHandler.create_quest_storage_zone, P points) | add {k} (a container of
                          the zone's sample uri through the zone's own add_quest_storage) | remove {k} (destroyed: the
                          zone's pre_destroy listener) | settings (apply_settings with the identical values) | cleanup
     trap {op}     V-468  find (an existing player_1 fish trap; none is built) | poke {id} (_update_water_region, the
                          body ACE's water-change listener runs: same water, same region)
     axle {op}     V-468  place (three ACE horizontal axles in a row: one mechanical graph, so selecting the first sends
                          in_selected_graphs to the others) | state (connections, graph members) | cleanup
     unequip {op}  V-454  arm | equip {count} | state | cleanup. Pass-through recorders on ConsiderUnequipping
                          (start_thinking, stop_thinking, destroy, _consider_unequipping, run), on the calendar's
                          set_interval for 'consider unequipping' and on radiant.events.listen for the action's seasons
                          listener: restart walls, interval creations, judgements, generation lifetimes (game seconds).
                          equip: new citizens each wear the first first-party seasonal outfit whose value is negative in
                          the current season; arm also follows up to ten citizens already wearing negative gear. state:
                          per carrier whether the piece is still worn, and if not whether ConsiderUnequipping's run took
                          it off (latency in game seconds) or another path did.
   The client half (M.client(cmd, arg), reached through debugtools:exec_script_client; one line of key=value pairs):
     arm | mode {mode} | select {id} | step {label, ids} | stop
   Pass-through recorders on the _update of QuestStorageZoneRenderer, ConnectionRenderer and FishTrapRenderer (and on
   ConnectionRenderer._on_entity_in_selected_graphs_changed, for renderers made after arm): calls, HUD view, whether the
   inputs the method reads changed since that renderer's last call, nodes destroyed and created (by identity), nodes
   rebuilt for unchanged inputs, walls. step reports the deltas since the last step, for all renderers and for the ids
   given.
   Every wrapper calls what is installed with the same arguments and returns its results and errors; the bookkeeping
   runs beside the call under pcall. ConsiderUnequipping's methods are called directly (no pcall around a method an AI
   thread runs). Walls come from lib.host_clock: radiant.get_realtime is the frame clock and times synchronous work as 0.
   Replies carry numbers and strings only, never the key `n`.
]]

local Point3 = _radiant.csg.Point3
local Cube3 = _radiant.csg.Cube3
local Region3 = _radiant.csg.Region3
local HC = require 'lib.host_clock'
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v468_cell'))

local CELL = {}

-- a mod-qualified module, or nil
local function _req(name)
   local m
   pcall(function() m = radiant.mods.require(name) end)
   return m
end

local function _pack(...)
   return { count = select('#', ...), ... }
end

local function _id(e)
   local ok, id = pcall(function() return e:get_id() end)
   return ok and id or nil
end

local function _valid(e)
   local ok, v = pcall(function() return e ~= nil and e:is_valid() end)
   return ok and v == true
end

local function _game()
   return stonehearth.calendar:get_elapsed_time()
end

local function _ploc(p)
   if not p then return 'nil' end
   return string.format('%g,%g,%g', p.x or 0, p.y or 0, p.z or 0)
end

local function _round(x, d)
   local m = 10 ^ (d or 1)
   return math.floor(x * m + 0.5) / m
end

local function _centre()
   local town = stonehearth.town:get_town('player_1')
   assert(town, 'player_1 has no town')
   local banner = town:get_banner()
   local c = banner and banner:is_valid() and radiant.entities.get_world_grid_location(banner) or town:get_landing_location()
   assert(c, 'no town centre')
   return c
end

local function _ground_y(x, z)
   local ok, p = pcall(function() return radiant.terrain.get_point_on_terrain(Point3(x, 0, z)) end)
   return (ok and p) and p.y or nil
end

-- w x d cells at one height with nothing but terrain in the three cells above them
local function _clear(x0, z0, w, d, y)
   for x = x0, x0 + w - 1 do
      for z = z0, z0 + d - 1 do
         if _ground_y(x, z) ~= y then return false end
      end
   end
   local root = radiant._root_entity_id
   local ok, ents = pcall(radiant.terrain.get_entities_in_cube, Cube3(Point3(x0, y, z0), Point3(x0 + w, y + 3, z0 + d)))
   if not ok then return false end
   for id in pairs(ents or {}) do
      if id ~= root then return false end
   end
   return true
end

local function _overlaps(x0, z0, w, d, taken)
   for _, a in ipairs(taken or {}) do
      if x0 < a[1] + a[3] + 2 and a[1] < x0 + w + 2 and z0 < a[2] + a[4] + 2 and a[2] < z0 + d + 2 then return true end
   end
   return false
end

local _taken = {}   -- areas this lab uses, so the next one keeps its distance

local function _release(area)
   for i = #_taken, 1, -1 do
      if _taken[i] == area then table.remove(_taken, i) end
   end
end

local RINGS = { 14, 18, 22, 26, 30, 36, 44, 52, 60 }
local DIRS = { { 1, 0 }, { 0, 1 }, { -1, 0 }, { 0, -1 }, { 1, 1 }, { -1, 1 }, { -1, -1 }, { 1, -1 } }

local function _find_area(w, d)
   local c = _centre()
   for _, r in ipairs(RINGS) do
      for _, dir in ipairs(DIRS) do
         local x0, z0 = c.x + dir[1] * r, c.z + dir[2] * r
         local y = _ground_y(x0, z0)
         if y and not _overlaps(x0, z0, w, d, _taken) and _clear(x0, z0, w, d, y) then
            local area = { x0, z0, w, d }
            _taken[#_taken + 1] = area
            return x0, y, z0, area
         end
      end
   end
   return nil
end

-- ---- V-542: fence region publications ------------------------------------------------------------------------------
local FENCE_URI = 'stonehearth_ace:fence:simple_wooden'
local FENCE_SIDES = { { 'xp', 2, 0 }, { 'xn', -2, 0 }, { 'zp', 0, 2 }, { 'zn', 0, -2 } }
local F = nil

local function _post(x, y, z)
   local e = radiant.entities.create_entity(FENCE_URI, { owner = 'player_1' })
   F.ids[e:get_id()] = true   -- before placement: the component's first update comes from a later trace
   radiant.terrain.place_entity_at_exact_location(e, Point3(x, y, z), { force_iconic = false })
   return e
end

local function _fence_arm()
   assert(F == nil, 'fence lab already armed')
   HC.certify()
   local FC = _req('stonehearth_ace.components.fence.fence_component')
   local EM = _req('stonehearth_ace.components.entity_modification.entity_modification_component')
   assert(type(FC) == 'table' and type(FC._update) == 'function', 'FenceComponent._update missing')
   assert(type(EM) == 'table' and type(EM.set_region3) == 'function', 'EntityModificationComponent.set_region3 missing')
   local ai = stonehearth.ai
   assert(ai and type(ai.reconsider_entity) == 'function', 'AiService.reconsider_entity missing')
   local st = { FC = FC, EM = EM, ai = ai, ids = {}, posts = {}, calls = {}, other = 0, cur = nil }
   st.upd_prev, st.s3_prev = FC._update, EM.set_region3
   st.rc_had, st.rc_prev = rawget(ai, 'reconsider_entity'), ai.reconsider_entity
   st.upd = function(self, ...)
      local id = _id(self._entity)
      if not (id and st.ids[id]) then
         st.other = st.other + 1
         return st.upd_prev(self, ...)
      end
      local rec = { id = id, j = -1, pubs = 0, s3 = 0, s3_us = 0, rc_us = 0, us = -1, t = _game() }
      local outer = st.cur
      st.cur = rec
      local t0 = HC.now_us()
      local r = _pack(pcall(st.upd_prev, self, ...))
      rec.us = HC.elapsed_us(t0) or -1
      st.cur = outer
      pcall(function() rec.j = #self._sv.joiners end)
      st.calls[#st.calls + 1] = rec
      if not r[1] then error(r[2], 0) end
      return unpack(r, 2, r.count)
   end
   st.s3 = function(self, ...)
      local rec = st.cur
      if not rec or _id(self._entity) ~= rec.id then
         return st.s3_prev(self, ...)
      end
      local t0 = HC.now_us()
      local r = _pack(pcall(st.s3_prev, self, ...))
      rec.s3 = rec.s3 + 1
      rec.s3_us = rec.s3_us + (HC.elapsed_us(t0) or 0)
      if not r[1] then error(r[2], 0) end
      return unpack(r, 2, r.count)
   end
   st.rc = function(svc, entity, reason, ...)
      local rec = st.cur
      if rec and reason == 'region changed' and _id(entity) == rec.id then
         local t0 = HC.now_us()
         local r = _pack(pcall(st.rc_prev, svc, entity, reason, ...))
         rec.pubs = rec.pubs + 1
         rec.rc_us = rec.rc_us + (HC.elapsed_us(t0) or 0)
         if not r[1] then error(r[2], 0) end
         return unpack(r, 2, r.count)
      end
      return st.rc_prev(svc, entity, reason, ...)
   end
   FC._update = st.upd
   EM.set_region3 = st.s3
   rawset(ai, 'reconsider_entity', st.rc)
   F = st
   return { armed = 1, hc = HC.available() and 1 or 0, res_us = HC.resolution_us() }
end

local function _fence_centre()
   assert(F and not F.centre, 'fence lab not armed, or the centre is placed')
   -- the five posts span 5 x 5 cells; one free cell around them keeps every other connector away
   local x0, y, z0, area = _find_area(7, 7)
   assert(x0, 'no clear flat 7x7 area near the town')
   F.area = area
   F.cx, F.y, F.cz = x0 + 3, y, z0 + 3
   F.centre = _post(F.cx, F.y, F.cz)
   F.centre_id = F.centre:get_id()
   return { centre = F.centre_id, at = string.format('%d,%d,%d', F.cx, F.y, F.cz) }
end

local function _fence_joiners()
   assert(F and F.centre and not next(F.posts), 'no centre, or the joiners are placed')
   local ids = { F.centre_id }
   for _, s in ipairs(FENCE_SIDES) do
      local e = _post(F.cx + s[2], F.y, F.cz + s[3])
      F.posts[s[1]] = e
      ids[#ids + 1] = e:get_id()
   end
   return { posts = table.concat(ids, ','), placed = #ids - 1 }
end

local function _fence_read()
   assert(F, 'fence lab not armed')
   local out = { centre = F.centre_id or 0, calls = 0, max_j = -1, at4 = 0, pubs_at4 = -1, s3_at4 = -1, us_at4 = -1,
                 s3us_at4 = -1, rcus_at4 = -1, ctl_n = 0, ctl_pubs_min = -1, ctl_pubs_max = -1, ctl_us = -1,
                 consistent = 0, nb_calls = 0, nb_pubs = 0, other_calls = F.other, calls_text = '' }
   local text = {}
   for _, rec in ipairs(F.calls) do
      if rec.id == F.centre_id then
         out.calls = out.calls + 1
         if rec.j > out.max_j then out.max_j = rec.j end
         if rec.pubs == rec.j + 1 then out.consistent = out.consistent + 1 end
         if rec.j == 4 and out.at4 == 0 then
            out.at4, out.pubs_at4, out.s3_at4, out.us_at4, out.s3us_at4, out.rcus_at4 = 1, rec.pubs, rec.s3, rec.us, rec.s3_us, rec.rc_us
         end
         if rec.j == 0 then
            out.ctl_n = out.ctl_n + 1
            if out.ctl_pubs_min < 0 or rec.pubs < out.ctl_pubs_min then out.ctl_pubs_min = rec.pubs end
            if rec.pubs > out.ctl_pubs_max then out.ctl_pubs_max = rec.pubs end
            if out.ctl_us < 0 then out.ctl_us = rec.us end
         end
         text[#text + 1] = string.format('j%d.p%d.s%d.w%d', rec.j, rec.pubs, rec.s3, rec.us)
      else
         out.nb_calls = out.nb_calls + 1
         out.nb_pubs = out.nb_pubs + rec.pubs
      end
   end
   out.calls_text = table.concat(text, ' ')
   return out
end

-- With four joiners: the published region against a union built here from the same json and transform chain (the
-- transform output the fix would publish without a copy), whether that output aliases or is a read-only view of the
-- threshold region it came from, and the Region3()+copy_region the narrow fix would remove, timed on the real regions.
local function _fence_probe()
   assert(F and _valid(F.centre), 'no centre post')
   local e = F.centre
   local fc = e:get_component('stonehearth_ace:fence')
   local out = { joiners = 0, output_equal = 0, exact_equal = 0, alias_ok = 0, mutable = 0, scratch_us = -1, scratch_iter = 0, pub_area = -1, union_area = -1 }
   local joiners = fc and fc._sv.joiners or {}
   out.joiners = #joiners
   local origin = e:add_component('mob'):get_region_origin()
   local data = radiant.entities.get_component_data(e, 'region_collision_shape')
   local union = Region3()
   union:load(data.region)
   local chain = {}
   for _, j in ipairs(joiners) do
      local thr
      for _, info in ipairs(fc._thresholds or {}) do
         if info.model == j.model then thr = info break end
      end
      assert(thr, 'no threshold for a joiner model')
      local t = thr.collision_region:translated(-origin):rotated(j.rotation):translated(origin)
      union:add_region(t)
      chain[#chain + 1] = { t = t, src = thr.collision_region, rotation = j.rotation }
   end
   local pub = e:get_component('region_collision_shape'):get_region():get()
   out.pub_area, out.union_area = pub:get_area(), union:get_area()
   -- equal as geometry: the same area and the intersection covering it (equals may compare the cube lists)
   local okeq, eq = pcall(function() return pub:equals(union) end)
   local okg, inter = pcall(function() return pub:intersect_region(union):get_area() end)
   local same = okg and math.abs(out.pub_area - out.union_area) < 1e-6 and math.abs(inter - out.union_area) < 1e-6
   out.exact_equal = (okeq and eq) and 1 or 0
   out.output_equal = ((okeq and eq) or same) and 1 or 0
   -- alias/mutability: a fresh output of the same chain is grown in place; its threshold source must keep its area
   -- and bounds
   local function bounds(r)
      local b = r:get_bounds()
      return _ploc(b.min) .. '>' .. _ploc(b.max) .. '#' .. r:get_area()
   end
   local alias_ok, mutable = 1, 1
   for _, c in ipairs(chain) do
      local b0 = bounds(c.src)
      local t = c.src:translated(-origin):rotated(c.rotation):translated(origin)
      local ta = t:get_area()
      local okm = pcall(function() t:add_region(t:translated(Point3(4, 0, 0))) end)
      if not okm or t:get_area() <= ta then mutable = 0 end
      if bounds(c.src) ~= b0 then alias_ok = 0 end
   end
   out.alias_ok, out.mutable = (#chain > 0) and alias_ok or 0, (#chain > 0) and mutable or 0
   -- the scratch: exactly set_region3's `r3 = Region3(); r3:copy_region(region)` (entity_modification_component.lua:28-29)
   if #chain > 0 and HC.available() then
      local iter = 500
      local t0 = HC.now_us()
      for i = 1, iter do
         local r3 = Region3()
         r3:copy_region(chain[(i - 1) % #chain + 1].t)
      end
      local us = HC.elapsed_us(t0)
      if us then out.scratch_us, out.scratch_iter = _round(us / iter, 3), iter end
   end
   return out
end

local function _fence_remove()
   assert(F and F.posts.xp, 'no x+ post')
   local id = F.posts.xp:get_id()
   radiant.entities.destroy_entity(F.posts.xp)
   F.posts.xp = nil
   return { removed = id }
end

local function _fence_isolate()
   assert(F, 'fence lab not armed')
   local count = 0
   for key, e in pairs(F.posts) do
      if _valid(e) then
         radiant.entities.destroy_entity(e)
         count = count + 1
      end
      F.posts[key] = nil
   end
   return { removed = count }
end

local function _fence_cleanup()
   if not F then return { restored = 1, destroyed = 0 } end
   local st, count = F, 0
   for key, e in pairs(st.posts) do
      if _valid(e) then
         pcall(radiant.entities.destroy_entity, e)
         count = count + 1
      end
      st.posts[key] = nil
   end
   if _valid(st.centre) then
      pcall(radiant.entities.destroy_entity, st.centre)
      count = count + 1
   end
   local restored = 1
   if st.FC._update == st.upd then st.FC._update = st.upd_prev else restored = 0 end
   if st.EM.set_region3 == st.s3 then st.EM.set_region3 = st.s3_prev else restored = 0 end
   if rawget(st.ai, 'reconsider_entity') == st.rc then rawset(st.ai, 'reconsider_entity', st.rc_had) else restored = 0 end
   if st.area then _release(st.area) end
   F = nil
   return { restored = restored, destroyed = count }
end

-- ---- V-468 server half: a quest storage zone and an existing fish trap --------------------------------------------
local Q = nil
local ZONE = 'stonehearth_ace:quest_storage_zone'

local function _zone_comp()
   assert(Q and _valid(Q.zone), 'no lab zone')
   return Q.zone:get_component(ZONE)
end

local function _qsz_setup(arg)
   assert(Q == nil, 'qsz lab already set up')
   local want = math.max(1, math.min(10, tonumber(arg.p) or 10))
   local QCH = _req('stonehearth_ace.call_handlers.quest_call_handler')
   assert(type(QCH) == 'table' and type(QCH.create_quest_storage_zone) == 'function', 'QuestCallHandler.create_quest_storage_zone missing')
   -- the widest of P, 7 and 4 points (ACE's valid widths 3P+1) that finds a clear flat area
   local p, w, x0, y, z0, area
   for _, try in ipairs({ want, 7, 4 }) do
      if try <= want then
         p, w = try, 3 * try + 1
         x0, y, z0, area = _find_area(w, 4)
         if x0 then break end
      end
   end
   assert(x0, 'no clear flat area for the zone')
   local points = {}
   for i = 0, p - 1 do
      points[#points + 1] = { x = 1 + 3 * i, y = 0, z = 1 }
   end
   local res = {}
   local response = { resolve = function(_, r) res.r = r end, reject = function(_, e) res.e = e end }
   QCH.create_quest_storage_zone(QCH, { player_id = 'player_1' }, response, Point3(x0, y, z0), { x = w, y = 4 }, 0, points)
   local zone = res.r and res.r.quest_storage
   assert(_valid(zone), 'the call handler made no zone: ' .. tostring(res.e))
   Q = { zone = zone, storages = {}, area = area }
   local zc = zone:get_component(ZONE)
   return { zone = zone:get_id(), points = #zc._sv.points, at = string.format('%d,%d,%d', x0, y, z0) }
end

local function _qsz_add(arg)
   local zc = _zone_comp()
   local k = tonumber(arg.k) or 1
   local pt = zc._sv.points[k]
   assert(pt and not pt.storage and not Q.storages[k], 'point ' .. k .. ' missing or taken')
   local world = radiant.entities.get_world_grid_location(Q.zone) + pt.location
   local storage = radiant.entities.create_entity(zc._sv.sample_container, { owner = 'player_1' })
   Q.storages[k] = storage
   radiant.terrain.place_entity_at_exact_location(storage, world, { force_iconic = false })
   zc:add_quest_storage(storage, world)
   return { k = k, storage = storage:get_id(), taken = zc._sv.points[k].storage and 1 or 0 }
end

local function _qsz_remove(arg)
   local zc = _zone_comp()
   local k = tonumber(arg.k) or 1
   local storage = Q.storages[k]
   assert(_valid(storage), 'no container at point ' .. k)
   radiant.entities.destroy_entity(storage)
   Q.storages[k] = nil
   return { k = k, cleared = zc._sv.points[k].storage == nil and 1 or 0 }
end

local function _qsz_settings()
   local zc = _zone_comp()
   local locs = {}
   for i, p in ipairs(zc._sv.points) do
      assert(not p.storage, 'a container is still attached at point ' .. i)
      locs[i] = p.location
   end
   zc:apply_settings(zc._sv.size, zc._sv.rotation, locs)
   return { same = 1, points = #zc._sv.points }
end

local function _qsz_cleanup()
   if not Q then return { restored = 1, destroyed = 0 } end
   local count = 0
   for k, s in pairs(Q.storages) do
      if _valid(s) then
         pcall(radiant.entities.destroy_entity, s)
         count = count + 1
      end
      Q.storages[k] = nil
   end
   if _valid(Q.zone) then
      pcall(radiant.entities.destroy_entity, Q.zone)
      count = count + 1
   end
   if Q.area then _release(Q.area) end
   Q = nil
   return { restored = 1, destroyed = count }
end

local function _trap_find()
   local ts = stonehearth.trapping
   for _, d in pairs(ts and ts._fish_traps or {}) do
      for tid, trap in pairs(d.traps or {}) do
         if _valid(trap) and trap:get_player_id() == 'player_1' then
            local ft = trap:get_component('stonehearth_ace:fish_trap')
            local wr = ft and ft._sv.water_region
            if wr and not wr:empty() and _valid(ft._sv.water_entity) then
               return { found = 1, trap = tid, area = wr:get_area() }
            end
         end
      end
   end
   return { found = 0, trap = 0 }
end

local function _trap_poke(arg)
   local trap = radiant.entities.get_entity(tonumber(arg.id) or -1)
   assert(_valid(trap), 'no trap ' .. tostring(arg.id))
   local ft = trap:get_component('stonehearth_ace:fish_trap')
   local before = ft._sv.water_region and Region3(ft._sv.water_region)
   assert(before and not before:empty() and _valid(ft._sv.water_entity), 'the trap has no water region')
   ft:_update_water_region()
   local after = ft._sv.water_region
   return { trap = trap:get_id(), same = (after and after:equals(before)) and 1 or 0, area = after and after:get_area() or -1 }
end

-- ---- V-468 (ConnectionRenderer, V-715): three ACE horizontal axles in a row. Fence connections keep no graph
-- (connection_types.json: only 'mechanical' sets maintain_graphs), so a selection sends in_selected_graphs only to
-- members of a mechanical graph (connection_client_service.lua:37-63, connection_service.lua:189-201).
local AXLE_URI = 'stonehearth_ace:gizmos:axles:horizontal'
local A = nil

local function _axle_place()
   assert(A == nil, 'axles already placed')
   local x0, y, z0, area = _find_area(3, 5)
   assert(x0, 'no clear flat area for the axles')
   A = { ents = {}, area = area }
   local ids = {}
   for i = 0, 2 do
      local e = radiant.entities.create_entity(AXLE_URI, { owner = 'player_1' })
      A.ents[#A.ents + 1] = e
      -- zhigh of one and zlow of the next cover the same two cells: rank 1 on both sides
      radiant.terrain.place_entity_at_exact_location(e, Point3(x0 + 1, y, z0 + 1 + i), { force_iconic = false })
      ids[#ids + 1] = e:get_id()
   end
   return { axles = table.concat(ids, ','), first = ids[1] }
end

local function _axle_state()
   assert(A, 'no axles')
   local out = { connected = 0, graph_n = 0 }
   for _, e in ipairs(A.ents) do
      local cc = _valid(e) and e:get_component('stonehearth_ace:connection')
      local stats = cc and cc:get_connected_stats('mechanical')
      local t = stats and stats.mechanical
      if t and (t.num_connections or 0) > 0 then out.connected = out.connected + 1 end
   end
   local svc = stonehearth_ace and stonehearth_ace.connection
   local fid = _id(A.ents[1])
   for _, graph in pairs(svc and svc._graphs or {}) do
      if fid and graph.nodes and graph.nodes[fid] then
         for _, e in ipairs(A.ents) do
            if graph.nodes[_id(e)] then out.graph_n = out.graph_n + 1 end
         end
         break
      end
   end
   return out
end

local function _axle_cleanup()
   if not A then return { restored = 1, destroyed = 0 } end
   local count = 0
   for _, e in ipairs(A.ents) do
      if _valid(e) then
         pcall(radiant.entities.destroy_entity, e)
         count = count + 1
      end
   end
   if A.area then _release(A.area) end
   A = nil
   return { restored = 1, destroyed = count }
end

-- ---- V-454: ConsiderUnequipping restarts and negative gear ----------------------------------------------------------
local CU_PATH = 'stonehearth_ace.ai.actions.consider_unequipping_action'
local SEASON_EVENT = 'stonehearth:seasons:changed'
local INTERVAL_REASON = 'consider unequipping'
local MIN_PERIOD = 7200   -- '2h+20m' is 2 h plus 1..1200 game seconds (CalendarService:parse_duration)
local OUTFITS = { 'stonehearth_ace:field_work:outfit:sunstroke', 'stonehearth_ace:field_work:outfit:freezing' }
local MAX_NATURAL = 10
local U = nil

local function _trk(inst)
   local id = _id(inst._entity)
   return id and U and U.track[id] or nil
end

local function _negative(item, job)
   local ep = item and item:get_component('stonehearth:equipment_piece')
   if not ep then return nil end
   local ok, can = pcall(ep.get_can_unequip, ep)
   if not ok or not can then return nil end
   local okv, v = pcall(ep.get_value, ep, job)
   if okv and type(v) == 'number' and v < 0 then return v, ep:get_slot() end
   return nil
end

local function _unequip_arm()
   assert(U == nil, 'unequip lab already armed')
   HC.certify()
   local CU = _req(CU_PATH)
   assert(type(CU) == 'table' and type(CU.start_thinking) == 'function' and type(CU._consider_unequipping) == 'function',
      'ConsiderUnequipping missing')
   local cal, ev = stonehearth.calendar, radiant.events
   local st = { CU = CU, prev = {}, mine = {}, gen = setmetatable({}, { __mode = 'k' }), track = {}, order = {}, removed = {},
                citizens = {}, items = {}, in_stop = 0,
                c = { start = 0, start_us = 0, stop = 0, stop_us = 0, destroy = 0, dout = 0, dout_us = 0, si = 0, si_us = 0,
                      listen = 0, listen_us = 0, consider = 0, consider_us = 0, ready = 0, run = 0, seasons = 0,
                      life_n = 0, life_ge = 0, life_max = 0 } }
   local c = st.c
   local function wrap(name, fn)
      st.prev[name] = rawget(CU, name)
      st.mine[name] = fn
      CU[name] = fn
   end
   -- a generation starts once: at the action's seasons listen when that seam sees it, else after start_thinking
   local function gen_start(inst)
      local now = _game()
      st.gen[inst] = now
      local rec = _trk(inst)
      if rec then
         rec.starts = rec.starts + 1
         rec.cur = now
      end
   end
   -- radiant.class keeps a raw destroy; an unclasslib class keeps it as __user_destroy behind a dispatcher
   local dkey = (rawget(CU, 'destroy') == nil and type(rawget(CU, '__user_destroy')) == 'function') and '__user_destroy' or 'destroy'
   local p_start, p_stop, p_destroy, p_cons, p_run = CU.start_thinking, CU.stop_thinking, rawget(CU, dkey) or CU[dkey], CU._consider_unequipping, CU.run
   wrap('start_thinking', function(self, ...)
      st.starting, st.started = self, false
      local t0 = HC.now_us()
      local r = _pack(p_start(self, ...))
      local us = HC.elapsed_us(t0)
      st.starting = nil
      c.start = c.start + 1
      c.start_us = c.start_us + (us or 0)
      if not st.started then pcall(gen_start, self) end
      return unpack(r, 1, r.count)
   end)
   wrap('stop_thinking', function(self, ...)
      st.in_stop = st.in_stop + 1
      local t0 = HC.now_us()
      local r = _pack(p_stop(self, ...))
      local us = HC.elapsed_us(t0)
      st.in_stop = st.in_stop - 1
      c.stop = c.stop + 1
      c.stop_us = c.stop_us + (us or 0)
      return unpack(r, 1, r.count)
   end)
   wrap(dkey, function(self, ...)
      local inside = st.in_stop > 0
      local t0 = HC.now_us()
      local r = _pack(p_destroy(self, ...))
      local us = HC.elapsed_us(t0)
      pcall(function()
         c.destroy = c.destroy + 1
         if not inside then
            c.dout = c.dout + 1
            c.dout_us = c.dout_us + (us or 0)
         end
         local born = st.gen[self]
         if born then
            st.gen[self] = nil
            local life = _game() - born
            c.life_n = c.life_n + 1
            if life >= MIN_PERIOD then c.life_ge = c.life_ge + 1 end
            if life > c.life_max then c.life_max = life end
            local rec = _trk(self)
            if rec then
               rec.cur = nil
               if life > rec.life_max then rec.life_max = life end
            end
         end
      end)
      return unpack(r, 1, r.count)
   end)
   wrap('_consider_unequipping', function(self, ...)
      local was = self._ready
      local t0 = HC.now_us()
      local r = _pack(p_cons(self, ...))
      local us = HC.elapsed_us(t0)
      pcall(function()
         c.consider = c.consider + 1
         c.consider_us = c.consider_us + (us or 0)
         local became = (not was) and self._ready == true
         if became then c.ready = c.ready + 1 end
         local rec = _trk(self)
         if rec then
            rec.consider = rec.consider + 1
            if became then rec.ready = rec.ready + 1 end
         end
      end)
      return unpack(r, 1, r.count)
   end)
   wrap('run', function(self, ai, entity, ...)
      local items = {}
      pcall(function()
         for _, it in ipairs(self._items or {}) do items[#items + 1] = it end
      end)
      local r = _pack(p_run(self, ai, entity, ...))
      pcall(function()
         c.run = c.run + 1
         local rec = _trk(self)
         if rec then rec.run = rec.run + 1 end
         local now = _game()
         local eq = entity and entity:get_component('stonehearth:equipment')
         for _, it in ipairs(items) do
            local iid = _id(it)
            local still = false
            if iid and eq and _valid(it) then
               local ep = it:get_component('stonehearth:equipment_piece')
               still = (ep and eq:get_item_in_slot(ep:get_slot()) == it) and true or false
            end
            if iid and not still and not st.removed[iid] then st.removed[iid] = now end
         end
      end)
      return unpack(r, 1, r.count)
   end)
   -- the calendar's set_interval: creations of the action's interval and their wall
   st.si_had, st.si_prev = rawget(cal, 'set_interval'), cal.set_interval
   st.si = function(svc, reason, ...)
      if reason ~= INTERVAL_REASON then return st.si_prev(svc, reason, ...) end
      local t0 = HC.now_us()
      local r = _pack(st.si_prev(svc, reason, ...))
      local us = HC.elapsed_us(t0)
      c.si = c.si + 1
      c.si_us = c.si_us + (us or 0)
      return unpack(r, 1, r.count)
   end
   rawset(cal, 'set_interval', st.si)
   -- radiant.events.listen: the action's seasons listener, its wall, and the generation's start (game seconds)
   st.listen_prev = ev.listen
   st.listen = function(sender, event, inst, ...)
      if event ~= SEASON_EVENT or type(inst) ~= 'table' or (inst ~= st.starting and getmetatable(inst) ~= CU) then
         return st.listen_prev(sender, event, inst, ...)
      end
      local t0 = HC.now_us()
      local r = _pack(st.listen_prev(sender, event, inst, ...))
      local us = HC.elapsed_us(t0)
      pcall(function()
         c.listen = c.listen + 1
         c.listen_us = c.listen_us + (us or 0)
         gen_start(inst)
         if inst == st.starting then st.started = true end
      end)
      return unpack(r, 1, r.count)
   end
   ev.listen = st.listen
   st.season_listener = st.listen_prev(stonehearth.seasons, SEASON_EVENT, function()
      c.seasons = c.seasons + 1
   end)
   U = st
   st.w0_us, st.w0_game, st.w0_real = HC.now_us(), _game(), radiant.get_realtime()
   -- citizens already wearing negative gear
   local pop = stonehearth.population:get_population('player_1')
   local natural = 0
   for _, cit in pop:get_citizens():each() do
      if natural >= MAX_NATURAL then break end
      local eq = cit:get_component('stonehearth:equipment')
      local job = cit:get_component('stonehearth:job')
      if eq then
         for _, item in pairs(eq:get_all_items()) do
            local v, slot = _negative(item, job)
            if v then
               local eid = cit:get_id()
               st.track[eid] = { kind = 'natural', eid = eid, iid = item:get_id(), slot = slot, value = v, t0 = st.w0_game,
                                 starts = 0, consider = 0, ready = 0, run = 0, life_max = 0 }
               st.order[#st.order + 1] = eid
               natural = natural + 1
               break
            end
         end
      end
   end
   return { armed = 1, hc = HC.available() and 1 or 0, res_us = HC.resolution_us(), citizens = pop:get_citizen_count(),
            natural = natural, season = tostring((stonehearth.seasons:get_current_season() or {}).id) }
end

local function _unequip_equip(arg)
   assert(U, 'unequip lab not armed')
   local pop = stonehearth.population:get_population('player_1')
   local centre = _centre()
   local out = { made = 0, wearing = 0, uris = '', values = '' }
   local uris, values = {}, {}
   for i = 1, math.max(1, math.min(3, tonumber(arg.count) or 2)) do
      local cit = pop:create_new_citizen()
      U.citizens[#U.citizens + 1] = cit
      local spot = radiant.terrain.find_placement_point(centre + Point3(2 * i, 0, 3), 0, 8) or centre
      radiant.terrain.place_entity(cit, spot)
      out.made = out.made + 1
      local eq = cit:add_component('stonehearth:equipment')
      local job = cit:get_component('stonehearth:job')
      for _, uri in ipairs(OUTFITS) do
         local _, item = eq:equip_item(uri)
         local v, slot = _negative(item, job)
         if v then
            local eid = cit:get_id()
            U.track[eid] = { kind = 'test', eid = eid, iid = item:get_id(), slot = slot, value = v, t0 = _game(),
                             starts = 0, consider = 0, ready = 0, run = 0, life_max = 0 }
            U.order[#U.order + 1] = eid
            U.items[#U.items + 1] = item
            out.wearing = out.wearing + 1
            uris[#uris + 1] = uri
            values[#values + 1] = _round(v, 2)
            break
         end
         if _valid(item) then
            pcall(function() eq:unequip_item(item) end)
            pcall(radiant.entities.destroy_entity, item)
         end
      end
   end
   out.uris, out.values = table.concat(uris, ' '), table.concat(values, ' ')
   out.season = tostring((stonehearth.seasons:get_current_season() or {}).id)
   return out
end

local function _carrier(rec, now)
   local cit = radiant.entities.get_entity(rec.eid)
   local item = radiant.entities.get_entity(rec.iid)
   local worn = 0
   if _valid(cit) and _valid(item) then
      local eq = cit:get_component('stonehearth:equipment')
      worn = (eq and eq:get_item_in_slot(rec.slot) == item) and 1 or 0
   end
   local by, lat = '', -1
   if worn == 0 then
      local t = U.removed[rec.iid]
      if t then by, lat = 'consider', _round(t - rec.t0, 0) else by = 'other' end
   end
   return { kind = rec.kind, worn = worn, by = by, lat = lat, since = _round(now - rec.t0, 0), starts = rec.starts,
            consider = rec.consider, ready = rec.ready, run = rec.run, life_max = _round(rec.life_max, 0),
            cur_age = rec.cur and _round(now - rec.cur, 0) or -1, value = _round(rec.value, 2) }
end

local function _unequip_state()
   assert(U, 'unequip lab not armed')
   local now = _game()
   local c = U.c
   local w_us = HC.elapsed_us(U.w0_us)
   local out = { window_real_s = w_us and _round(w_us / 1e6, 2) or _round(radiant.get_realtime() - U.w0_real, 2),
                 window_game_s = _round(now - U.w0_game, 0), hc = HC.available() and 1 or 0,
                 citizens = stonehearth.population:get_population('player_1'):get_citizen_count(),
                 class_wrap = c.start > 0 and 1 or 0, tracked = #U.order }
   for k, v in pairs(c) do
      out[k] = type(v) == 'number' and _round(v, 1) or v
   end
   for i, eid in ipairs(U.order) do
      for k, v in pairs(_carrier(U.track[eid], now)) do
         out['t' .. i .. '_' .. k] = v
      end
   end
   return out
end

local function _unequip_cleanup()
   if not U then return { restored = 1, citizens = 0 } end
   local st, count = U, 0
   for _, cit in ipairs(st.citizens) do
      if _valid(cit) then
         pcall(radiant.entities.destroy_entity, cit)
         count = count + 1
      end
   end
   for _, item in ipairs(st.items) do
      if _valid(item) then pcall(radiant.entities.destroy_entity, item) end
   end
   local restored = 1
   for name, fn in pairs(st.mine) do
      if rawget(st.CU, name) == fn then st.CU[name] = st.prev[name] else restored = 0 end
   end
   local cal, ev = stonehearth.calendar, radiant.events
   if rawget(cal, 'set_interval') == st.si then rawset(cal, 'set_interval', st.si_had) else restored = 0 end
   if ev.listen == st.listen then ev.listen = st.listen_prev else restored = 0 end
   if st.season_listener then pcall(function() st.season_listener:destroy() end) end
   U = nil
   return { restored = restored, citizens = count }
end

-- ---- server dispatch ----------------------------------------------------------------------------------------------------
local SERVER = {
   fence = { arm = _fence_arm, centre = _fence_centre, joiners = _fence_joiners, read = _fence_read, probe = _fence_probe,
             remove = _fence_remove, isolate = _fence_isolate, cleanup = _fence_cleanup },
   qsz = { setup = _qsz_setup, add = _qsz_add, remove = _qsz_remove, settings = _qsz_settings, cleanup = _qsz_cleanup },
   trap = { find = _trap_find, poke = _trap_poke },
   axle = { place = _axle_place, state = _axle_state, cleanup = _axle_cleanup },
   unequip = { arm = _unequip_arm, equip = _unequip_equip, state = _unequip_state, cleanup = _unequip_cleanup },
}

function CELL.drive(cmd, arg)
   local group = SERVER[tostring(cmd)]
   assert(group, 'v468_cell: unknown command ' .. tostring(cmd))
   arg = type(arg) == 'table' and arg or {}
   local f = group[tostring(arg.op)]
   assert(f, 'v468_cell: unknown op ' .. tostring(cmd) .. '.' .. tostring(arg.op))
   return f(arg)
end

-- ---- client half: HUD renderer rebuilds ---------------------------------------------------------------------------
local RC = nil
local KINDS = {
   { key = 'q', path = 'stonehearth_ace.renderers.quest_storage_zone.quest_storage_zone_renderer' },
   { key = 'c', path = 'stonehearth_ace.renderers.connection.connection_renderer' },
   { key = 'f', path = 'stonehearth_ace.renderers.fish_trap.fish_trap_renderer' },
}
local FIELDS = { 'calls', 'hud', 'init', 'chg', 'unchg', 'needless', 'nd', 'nc', 'us', 'burst', 'sel' }
local BURST_US = 2000

-- nodes a renderer holds, as a list (identity is what tells kept from rebuilt)
local NODES = {
   q = function(self)
      local list = {}
      for _, node in ipairs(self._storage_point_nodes or {}) do list[#list + 1] = node end
      return list
   end,
   c = function(self)
      local list = {}
      for _, nodes in pairs(self._outline_nodes or {}) do
         for _, node in ipairs(nodes) do list[#list + 1] = node end
      end
      return list
   end,
   f = function(self)
      return { self._water_region_node }
   end,
}

local function _stats_digest(cs)
   local parts = {}
   for t, td in pairs(cs or {}) do
      local cp = {}
      for name, cd in pairs(td.connectors or {}) do
         cp[#cp + 1] = tostring(name) .. '=' .. tostring(cd.num_connections) .. '/' .. tostring(cd.max_connections)
      end
      table.sort(cp)
      parts[#parts + 1] = tostring(t) .. ':' .. tostring(td.num_connections) .. '/' .. tostring(td.max_connections) .. '[' .. table.concat(cp, ',') .. ']'
   end
   table.sort(parts)
   return table.concat(parts, ';')
end

local function _dyn_digest(dyn)
   local parts = {}
   for t, conn in pairs(dyn or {}) do
      for name, connector in pairs(conn.connectors or {}) do
         local r = connector.region
         local b = 'none'
         if r then
            local ok, s = pcall(function() local bb = r:get_bounds(); return _ploc(bb.min) .. '>' .. _ploc(bb.max) .. '#' .. r:get_area() end)
            b = ok and s or 'region'
         end
         parts[#parts + 1] = tostring(t) .. '.' .. tostring(name) .. '=' .. b
      end
   end
   table.sort(parts)
   return table.concat(parts, ';')
end

local function _colors_digest(static, dyn)
   local cc = stonehearth_ace and stonehearth_ace.connection_client
   local parts = {}
   for _, set in ipairs({ static or {}, dyn or {} }) do
      for t in pairs(set) do
         local have = cc and (cc:get_connection_type_colors(t) and 't' or (cc:get_connection_type_colors('default') and 'd' or '0')) or '?'
         parts[#parts + 1] = tostring(t) .. '=' .. have
      end
   end
   table.sort(parts)
   return table.concat(parts, ';')
end

-- what each _update reads (after the call; the call does not change it), as a comparable signature
local SNAP = {
   q = function(self)
      local data = self._datastore:get_data()
      local hud = self._ui_view_mode == 'hud'
      local color = type(data.zone_color) == 'table' and table.concat(data.zone_color, ',') or 'nil'
      local size = data.size and string.format('%g,%g', data.size.x or 0, data.size.y or 0) or 'nil'
      local key = table.concat({ hud and 'hud' or 'off', tostring(data.sample_container), tostring(data.rotation), size, color }, '|')
      local empty, list = {}, {}
      for i, p in ipairs(data.points or {}) do
         if not p.storage then
            local k = i .. '@' .. _ploc(p.location)
            empty[k] = true
            list[#list + 1] = k
         end
      end
      return { key = key, hud = hud, empty = empty, sig = key .. '#' .. table.concat(list, ';') }
   end,
   c = function(self)
      local data = self._datastore:get_data() or {}
      local hud = self._ui_view_mode == 'hud'
      local loc = radiant.entities.get_world_grid_location(self._entity)
      -- in_selected_graphs is left out: _update reads it only behind ignore_hilighting, which it sets true (:156)
      local sig = table.concat({ hud and 'hud' or 'off', tostring(self._show_connectors), _ploc(loc),
         _stats_digest(data.connected_stats), _dyn_digest(data.dynamic_connections), _colors_digest(self._connections, data.dynamic_connections) }, '|')
      return { key = sig, hud = hud, sig = sig }
   end,
   f = function(self)
      local data = self._datastore._sv or self._datastore:get_data() or {}
      local hud = self._ui_view_mode == 'hud'
      local wr = data.water_region
      local rs, copy = 'nil', nil
      if wr then
         local ok, s = pcall(function()
            local b = wr:get_bounds()
            return _ploc(b.min) .. '>' .. _ploc(b.max) .. '#' .. wr:get_area()
         end)
         rs = ok and s or 'unreadable'
         pcall(function() copy = Region3(wr) end)
      end
      local sig = (hud and 'hud' or 'off') .. '|' .. rs
      return { key = sig, hud = hud, sig = sig, region = copy }
   end,
}

local function _counters()
   local t = { smax = 0 }
   for _, f in ipairs(FIELDS) do t[f] = 0 end
   return t
end

local function _book(kind, self, before, us)
   local id = _id(self._entity) or -1
   local ent = RC.ent[id]
   if not ent then
      ent = _counters()
      ent.kind = kind
      RC.ent[id] = ent
   end
   local after = NODES[kind](self)
   local was = {}
   for _, node in ipairs(before) do was[node] = true end
   local kept = 0
   for _, node in ipairs(after) do
      if was[node] then kept = kept + 1 end
   end
   local nd, nc = #before - kept, #after - kept
   local snap = SNAP[kind](self)
   ent.calls = ent.calls + 1
   if snap.hud then ent.hud = ent.hud + 1 end
   ent.nd, ent.nc = ent.nd + nd, ent.nc + nc
   us = us or 0
   ent.us = ent.us + us
   if us > ent.smax then ent.smax = us end
   if us > BURST_US then ent.burst = ent.burst + 1 end
   local prev = RC.inst[self]
   if not prev then
      ent.init = ent.init + 1
   else
      local same = prev.sig == snap.sig
      if kind == 'f' and same and prev.region and snap.region then
         local ok, eq = pcall(function() return prev.region:equals(snap.region) end)
         same = ok and eq == true
      end
      if same then ent.unchg = ent.unchg + 1 else ent.chg = ent.chg + 1 end
      if kind == 'q' then
         -- ghosts at points that were empty with the same model, rotation and view before and still are: rebuilt
         -- although nothing they show changed
         if prev.key == snap.key and snap.hud then
            local common = 0
            for k in pairs(snap.empty) do
               if prev.empty[k] then common = common + 1 end
            end
            ent.needless = ent.needless + math.max(0, math.min(common, nc + kept) - kept)
         end
      elseif same and snap.hud then
         ent.needless = ent.needless + nc
      end
   end
   RC.inst[self] = snap
end

local function _rec(kind, prev)
   return function(self, ...)
      local before = {}
      pcall(function() before = NODES[kind](self) end)
      local t0 = HC.now_us()
      local r = _pack(pcall(prev, self, ...))
      local us = HC.elapsed_us(t0)
      if RC then pcall(_book, kind, self, before, us) end
      if not r[1] then error(r[2], 0) end
      return unpack(r, 2, r.count)
   end
end

local CLIENT = {}

function CLIENT.arm()
   assert(RC == nil, 'client recorder already armed')
   HC.certify()
   RC = { ent = {}, base = {}, inst = setmetatable({}, { __mode = 'k' }), classes = {}, mode0 = stonehearth.renderer:get_ui_mode(),
          selected = false }
   local out = { 'armed=1', 'hc=' .. (HC.available() and 1 or 0), 'res_us=' .. HC.resolution_us(), 'mode0=' .. tostring(RC.mode0) }
   for _, k in ipairs(KINDS) do
      local cls = _req(k.path)
      local ok = type(cls) == 'table' and type(cls._update) == 'function'
      if ok then
         local entry = { cls = cls, prev = cls._update }
         entry.fn = _rec(k.key, entry.prev)
         cls._update = entry.fn
         if k.key == 'c' and type(cls._on_entity_in_selected_graphs_changed) == 'function' then
            local p_sel = cls._on_entity_in_selected_graphs_changed
            entry.sel_prev = p_sel
            entry.sel_fn = function(self, ...)
               pcall(function()
                  local id = _id(self._entity) or -1
                  local ent = RC and RC.ent[id]
                  if RC and not ent then
                     ent = _counters()
                     ent.kind = 'c'
                     RC.ent[id] = ent
                  end
                  if ent then ent.sel = ent.sel + 1 end
               end)
               return p_sel(self, ...)
            end
            cls._on_entity_in_selected_graphs_changed = entry.sel_fn
         end
         RC.classes[k.key] = entry
      end
      out[#out + 1] = k.key .. '=' .. (ok and 1 or 0)
   end
   local c = RC.classes.c
   if c then
      local ok, info = pcall(debug.getinfo, c.prev, 'S')
      out[#out + 1] = 'c_shape=' .. ((ok and info and info.linedefined == 154 and tostring(info.short_src):find('connection_renderer', 1, true)) and 1 or 0)
   end
   return out
end

function CLIENT.mode(arg)
   assert(RC, 'client recorder not armed')
   stonehearth.renderer:set_ui_mode(tostring(arg.mode))
   return { 'mode=' .. tostring(stonehearth.renderer:get_ui_mode()) }
end

function CLIENT.select(arg)
   assert(RC, 'client recorder not armed')
   local id = tonumber(arg.id) or 0
   local e = id > 0 and radiant.entities.get_entity(id) or nil
   stonehearth.selection:select_entity(e)
   RC.selected = e ~= nil
   return { 'selected=' .. (e and id or 0) }
end

function CLIENT.step(arg)
   assert(RC, 'client recorder not armed')
   local ours = {}
   for s in tostring(arg.ids or ''):gmatch('%d+') do ours[tonumber(s)] = true end
   local sums = {}
   for _, k in ipairs(KINDS) do
      sums[k.key] = _counters()
      sums['o' .. k.key] = _counters()
   end
   for id, ent in pairs(RC.ent) do
      local base = RC.base[id] or {}
      local targets = { sums[ent.kind] }
      if ours[id] then targets[2] = sums['o' .. ent.kind] end
      for _, t in ipairs(targets) do
         for _, f in ipairs(FIELDS) do t[f] = t[f] + (ent[f] - (base[f] or 0)) end
         if ent.smax > t.smax then t.smax = ent.smax end
      end
      local copy = {}
      for _, f in ipairs(FIELDS) do copy[f] = ent[f] end
      RC.base[id] = copy
      ent.smax = 0
   end
   local show = 0
   pcall(function()
      show = stonehearth_ace.gameplay_settings:get_gameplay_setting('stonehearth_ace', 'show_connector_regions') and 1 or 0
   end)
   local out = { 'step=' .. tostring(arg.label or ''), 'mode=' .. tostring(stonehearth.renderer:get_ui_mode()), 'show=' .. show }
   for _, prefix in ipairs({ 'q', 'c', 'f', 'oq', 'oc', 'of' }) do
      local t = sums[prefix]
      for _, f in ipairs(FIELDS) do out[#out + 1] = prefix .. '_' .. f .. '=' .. t[f] end
      out[#out + 1] = prefix .. '_usmax=' .. t.smax
   end
   return out
end

function CLIENT.stop()
   if not RC then return { 'stopped=1', 'restored=1' } end
   local restored = 1
   for _, entry in pairs(RC.classes) do
      if entry.cls._update == entry.fn then entry.cls._update = entry.prev else restored = 0 end
      if entry.sel_fn then
         if entry.cls._on_entity_in_selected_graphs_changed == entry.sel_fn then
            entry.cls._on_entity_in_selected_graphs_changed = entry.sel_prev
         else
            restored = 0
         end
      end
   end
   if RC.selected then pcall(function() stonehearth.selection:select_entity(nil) end) end
   pcall(function() stonehearth.renderer:set_ui_mode(RC.mode0 or 'normal') end)
   RC = nil
   return { 'stopped=1', 'restored=' .. restored }
end

-- One line of key=value pairs (debugtools returns it as text; the cell keeps [0-9A-Za-z_.= -] only).
function CELL.client(cmd, arg)
   if radiant.util.get_config('drive_rpc', false) ~= true then return 'GATE_OFF' end
   local f = CLIENT[tostring(cmd)]
   if not f then return 'UNKNOWN' end
   local out = f(type(arg) == 'table' and arg or {})
   return table.concat(out, ' ')
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file c9c7300f
