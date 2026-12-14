--[[
   Benchmark v3 client pack (client VM only; on the server it registers nothing). Renderer-independent client Lua work
   on fixed inputs. Nothing here needs a server fixture, free AI or a render entity. op = the unit named per scenario.

     cl_events             radiant.events (the C++ event manager by default) on a private sender: listen with the
                           instance+method form, synchronous triggers, destroy, unpublish. op = one listener dispatch.
     cl_csg_region         Region3 add/subtract/optimize/bounds/translate/intersect plus csg_lib.get_region_footprint
                           on fixed cubes. op = one region.
     cl_xz_select          the live XZRegionSelector class (stonehearth.selection:select_xz_region; go() is never
                           called, so no input capture, cursor, render node or presence update exists) resolving
                           fixed endpoint pairs with _resolve_endpoints on a fixed plane. The validity cache is cleared
                           before every pair, so each op scans its whole rectangle. op = one endpoint pair.
     cl_xz_select_terrain  the same with require_supported/require_unblocked on the real terrain surface: two physics
                           queries per brick. op = one endpoint pair.
     cl_terrain_query      terrain surface and physics queries at fixed columns. op = one query.
     cl_json_load          native JSON -> Lua conversion of fixed resources the client has already loaded, through
                           _radiant.res.load_json without evicting the engine's JSON cache (no file read, no mixin
                           pass inside a rep). Setup proves that two loads return distinct tables. op = one load.
     cl_entity_trace       client authoring entities ('stonehearth:object:transient') under the authoring root at the
                           V-696 cell's far harness area, never given a render entity: create, place, a grid-location
                           FilteredTrace (marked _aoc_v535_cell) and a raw transform trace, push_object_state, move,
                           push, read, destroy. At most one entity is live at a time. op = one entity lifecycle.

   Every scenario owns and removes what it creates; fingerprints carry results, never entity ids.
]]

local Point3 = _radiant.csg.Point3
local Cube3 = _radiant.csg.Cube3
local Region3 = _radiant.csg.Region3
local csg_lib = require 'stonehearth.lib.csg.csg_lib'

local REASON = 'aoc bench3'
local EVENT = 'aoc:bench3:client_event'

local N_LISTEN, N_TRIG = 32, 64
local N_REG = 32
local N_PAIRS = 24
local N_COL, Q_PER_COL = 64, 6
local JSON_URIS = {
   'stonehearth:data:constants',
   'stonehearth:terrain_blocks',
   'stonehearth:resources:wood:oak_log',
   'stonehearth:furniture:comfy_bed',
   'stonehearth:carpenter:workbench',
   'stonehearth:trees:oak:large',
   'stonehearth:food:berries:berry_basket',
   'stonehearth_ace/scripts/catalog_scripts.json',
}
local JSON_ROUNDS = 4
local N_ENT = 48
local ENTITY_URI = 'stonehearth:object:transient'
local BASE_X, BASE_Y, BASE_Z = 20000, 50, 20000

-- Structural digest of a loaded JSON table (untimed): key count, number sum and string bytes, bounded depth.
local function _digest(v, depth, acc)
   local t = type(v)
   if t == 'table' then
      if depth > 12 then acc.deep = acc.deep + 1 return end
      for k, x in pairs(v) do
         acc.keys = acc.keys + 1
         if type(k) == 'string' then acc.bytes = acc.bytes + #k end
         _digest(x, depth + 1, acc)
      end
   elseif t == 'number' then
      acc.num = acc.num + v
   elseif t == 'string' then
      acc.bytes = acc.bytes + #v
   elseif t == 'boolean' then
      acc.bools = acc.bools + (v and 2 or 1)
   end
end

local function _listener_on_event(self, payload)
   self.n = self.n + payload.v
end

-- Fixed endpoint pairs: q0 on a plane (y from y_of(x, z)), q1 offset by 6..14 bricks in each axis.
local function _pairs(ctx, y_of)
   local q0, q1 = {}, {}
   for i = 1, N_PAIRS do
      local x, z = ctx.rng.int(-24, 24), ctx.rng.int(-24, 24)
      local sx = (ctx.rng.int(0, 1) == 0) and -1 or 1
      local sz = (ctx.rng.int(0, 1) == 0) and -1 or 1
      local y = y_of(x, z)
      q0[i] = Point3(x, y, z)
      q1[i] = Point3(x + sx * ctx.rng.int(6, 14), y, z + sz * ctx.rng.int(6, 14))
   end
   return q0, q1
end

local function _selector(terrain)
   local sel = stonehearth.selection:select_xz_region(REASON)
   assert(type(sel) == 'table' and type(sel._resolve_endpoints) == 'function' and type(sel._are_valid_dimensions) == 'function',
      'XZRegionSelector shape differs (no _resolve_endpoints/_are_valid_dimensions)')
   assert(sel._valid_region_cache ~= nil, 'XZRegionSelector has no _valid_region_cache')
   if terrain then
      sel:require_supported(true)
      sel:require_unblocked(true)
   end
   return sel
end

local function _resolve_all(st)
   local sel = st.sel
   local cache = sel._valid_region_cache
   local acc, area, misses, valid = 0, 0, 0, 0
   for i = 1, N_PAIRS do
      cache:clear()
      sel._valid_region_origin = nil
      local a, b = sel:_resolve_endpoints(st.q0[i], st.q1[i], st.normal)
      if b then
         acc = acc + b.x * 3 + b.y + b.z * 7
         if sel:_are_valid_dimensions(a, b) then valid = valid + 1 end
      else
         misses = misses + 1
      end
      area = area + cache:get_area()
   end
   st.acc, st.area, st.misses, st.valid = acc, area, misses, valid
end

local function _selector_check(st)
   return { acc = st.acc, area = st.area, misses = st.misses, valid = st.valid }
end

local function _surface(x, z)
   local p = radiant.terrain.get_point_on_terrain(Point3(x, 0, z))
   assert(p ~= nil, string.format('no terrain surface at %d,%d', x, z))
   return p
end

-- Destroys the entity and traces a faulted rep left behind (at most one of each).
local function _drop_current(st)
   if st.cur_ft then st.cur_ft:destroy(); st.cur_ft = nil end
   if st.cur_tt then st.cur_tt:destroy(); st.cur_tt = nil end
   if st.cur_e then
      local e = st.cur_e
      st.cur_e = nil
      radiant.entities.destroy_entity(e)
   end
end

return function(Core, vm)
   if vm ~= 'client' then
      return
   end

   Core.register({
      name = 'cl_events', group = 'client_events', ops = N_LISTEN * N_TRIG,
      setup = function(ctx)
         local probe, hits = {}, 0
         local h = radiant.events.listen(probe, EVENT, function() hits = hits + 1 end)
         radiant.events.trigger(probe, EVENT, { v = 1 })
         h:destroy()
         radiant.events.unpublish(probe)
         assert(hits == 1, 'a synchronous trigger did not reach its own listener exactly once (hits=' .. hits .. ')')
         local st = { inst = {}, handles = {}, payload = {} }
         for k = 1, N_LISTEN do st.inst[k] = { n = 0, w = k } end
         for t = 1, N_TRIG do st.payload[t] = { v = ctx.rng.int(1, 9) } end
         return st
      end,
      rep = function(st)
         local events = radiant.events
         local sender = {}
         st.sender = sender
         local inst, hs = st.inst, st.handles
         for k = 1, N_LISTEN do
            inst[k].n = 0
            hs[k] = events.listen(sender, EVENT, inst[k], _listener_on_event)
         end
         local payload = st.payload
         for t = 1, N_TRIG do
            events.trigger(sender, EVENT, payload[t])
         end
         for k = 1, N_LISTEN do
            hs[k]:destroy()
            hs[k] = nil
         end
         events.unpublish(sender)
         st.sender = nil
      end,
      check = function(st)
         local sum, weighted = 0, 0
         for k = 1, N_LISTEN do
            sum = sum + st.inst[k].n
            weighted = weighted + st.inst[k].n * st.inst[k].w
         end
         return Core.fingerprint({ sum = sum, weighted = weighted })
      end,
      teardown = function(st)
         for k = 1, N_LISTEN do
            if st.handles[k] then st.handles[k]:destroy(); st.handles[k] = nil end
         end
         if st.sender then radiant.events.unpublish(st.sender); st.sender = nil end
      end,
   })

   Core.register({
      name = 'cl_csg_region', group = 'client_csg', ops = N_REG,
      setup = function(ctx)
         local function cube(max_w, max_h)
            local x, y, z = ctx.rng.int(-20, 20), ctx.rng.int(0, 6), ctx.rng.int(-20, 20)
            return Cube3(Point3(x, y, z), Point3(x + ctx.rng.int(1, max_w), y + ctx.rng.int(1, max_h), z + ctx.rng.int(1, max_w)))
         end
         local st = { specs = {}, offset = Point3(3, 0, -2) }
         for i = 1, N_REG do
            local spec = { add = {}, sub = {} }
            for k = 1, 6 do spec.add[k] = cube(8, 4) end
            for k = 1, 2 do spec.sub[k] = cube(5, 3) end
            st.specs[i] = spec
         end
         return st
      end,
      rep = function(st)
         local acc = 0
         local offset = st.offset
         for i = 1, N_REG do
            local spec = st.specs[i]
            local r = Region3()
            for k = 1, #spec.add do r:add_cube(spec.add[k]) end
            for k = 1, #spec.sub do r:subtract_cube(spec.sub[k]) end
            r:optimize(REASON)
            local b = r:get_bounds()
            local inter = r:translated(offset):intersect_region(r)
            local foot = csg_lib.get_region_footprint(r)
            acc = acc + r:get_area() + inter:get_area() * 3 + foot:get_area() * 7 + b.min.x + b.max.z * 5
         end
         st.acc = acc
      end,
      check = function(st) return Core.fingerprint(st.acc) end,
   })

   Core.register({
      name = 'cl_xz_select', group = 'client_selection', ops = N_PAIRS,
      setup = function(ctx)
         local st = { sel = _selector(false), normal = Point3(0, 1, 0) }
         st.q0, st.q1 = _pairs(ctx, function() return 10 end)
         return st
      end,
      rep = _resolve_all,
      check = function(st) return Core.fingerprint(_selector_check(st)) end,
   })

   Core.register({
      name = 'cl_xz_select_terrain', group = 'client_selection', ops = N_PAIRS,
      setup = function(ctx)
         local st = { sel = _selector(true), normal = Point3(0, 1, 0) }
         -- get_point_on_terrain already returns the air brick on the surface (the brick the selector picks on a
         -- terrain hit); one higher is unsupported (live boot cells_fix_20261005_161107)
         st.q0, st.q1 = _pairs(ctx, function(x, z) return _surface(x, z).y end)
         assert(st.sel:_is_valid_location(st.q0[1]), 'the first fixed start brick is not a valid selection location')
         return st
      end,
      rep = _resolve_all,
      check = function(st) return Core.fingerprint(_selector_check(st)) end,
   })

   Core.register({
      name = 'cl_terrain_query', group = 'client_terrain', ops = N_COL * Q_PER_COL,
      setup = function(ctx)
         local st = { col = {}, top = {}, above = {}, probe = {} }
         for i = 1, N_COL do
            local x, z = ctx.rng.int(-32, 32), ctx.rng.int(-32, 32)
            local s = _surface(x, z)   -- the air brick on the surface
            st.col[i] = Point3(x, 0, z)
            st.top[i] = Point3(x, s.y - 1, z)
            st.above[i] = Point3(x, s.y, z)
            st.probe[i] = Point3(x, s.y + 8, z)
         end
         return st
      end,
      rep = function(st)
         local T = radiant.terrain
         local ysum, n_st, n_sup, n_blk, n_ter = 0, 0, 0, 0, 0
         for i = 1, N_COL do
            local s = T.get_point_on_terrain(st.col[i])
            if T.is_standable(st.above[i]) then n_st = n_st + 1 end
            if T.is_supported(st.above[i]) then n_sup = n_sup + 1 end
            if T.is_blocked(st.top[i]) then n_blk = n_blk + 1 end
            if T.is_terrain(st.top[i]) then n_ter = n_ter + 1 end
            local sp = T.get_standable_point(st.probe[i])
            ysum = ysum + s.y + (sp and sp.y or -1000)
         end
         st.res = { ysum = ysum, standable = n_st, supported = n_sup, blocked = n_blk, terrain = n_ter }
      end,
      check = function(st) return Core.fingerprint(st.res) end,
   })

   Core.register({
      name = 'cl_json_load', group = 'client_resources', ops = #JSON_URIS * JSON_ROUNDS,
      setup = function()
         local load = _radiant.res and _radiant.res.load_json
         assert(type(load) == 'function', '_radiant.res.load_json missing')
         for _, uri in ipairs(JSON_URIS) do
            local a = load(uri, false)
            local b = load(uri, false)
            assert(type(a) == 'table', 'no JSON for ' .. uri)
            assert(not rawequal(a, b), 'load_json returned one cached Lua table for ' .. uri .. ': no conversion to measure')
         end
         return { load = load, last = {} }
      end,
      rep = function(st)
         local load, last = st.load, st.last
         for _ = 1, JSON_ROUNDS do
            for i = 1, #JSON_URIS do
               last[i] = load(JSON_URIS[i], false)
            end
         end
      end,
      check = function(st)
         local acc = { keys = 0, num = 0, bytes = 0, bools = 0, deep = 0 }
         for i = 1, #JSON_URIS do _digest(st.last[i], 0, acc) end
         return Core.fingerprint(acc)
      end,
      teardown = function(st) st.last = {} end,
   })

   Core.register({
      name = 'cl_entity_trace', group = 'client_entity', ops = N_ENT,
      setup = function(ctx)
         local root = rawget(radiant, '_authoring_root_entity')
         assert(root ~= nil, 'radiant._authoring_root_entity missing')
         assert(type(radiant.entities.trace_grid_location) == 'function' and type(radiant.entities.trace_location) == 'function',
            'client trace factories missing')
         local st = { root = root, a = {}, b = {} }
         for i = 1, N_ENT do
            local a = Point3(BASE_X + 4 * i, BASE_Y, BASE_Z + ctx.rng.int(0, 31))
            st.a[i] = a
            st.b[i] = Point3(a.x + ctx.rng.int(1, 3), a.y, a.z - ctx.rng.int(1, 3))
         end
         st.on_ft = function(p)
            st.ft_n = st.ft_n + 1
            if p then st.ft_sum = st.ft_sum + p.x + p.y + p.z end
         end
         st.on_raw = function() st.raw_n = st.raw_n + 1 end
         return st
      end,
      rep = function(st)
         local E = radiant.entities
         st.ft_n, st.ft_sum, st.raw_n, st.loc_sum, st.nil_n = 0, 0, 0, 0, 0
         for i = 1, N_ENT do
            local e = E.create_entity(ENTITY_URI)
            st.cur_e = e
            E.add_child(st.root, e, st.a[i])
            local ft = E.trace_grid_location(e, REASON)
            st.cur_ft = ft
            rawset(ft, '_aoc_v535_cell', true)   -- V-535: a cell-owned object never consumes its receipt
            ft:on_changed(st.on_ft)
            ft:push_object_state()
            local tt = E.trace_location(e, REASON)
            st.cur_tt = tt
            tt:on_changed(st.on_raw)
            tt:push_object_state()
            E.move_to(e, st.b[i])
            ft:push_object_state()
            local loc = E.get_world_grid_location(e)
            if loc then st.loc_sum = st.loc_sum + loc.x + loc.y + loc.z else st.nil_n = st.nil_n + 1 end
            _drop_current(st)
         end
      end,
      check = function(st)
         return Core.fingerprint({ ft_n = st.ft_n, ft_sum = st.ft_sum, raw_n = st.raw_n, loc_sum = st.loc_sum, nil_n = st.nil_n })
      end,
      teardown = _drop_current,
   })
end
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file e8f6d108
