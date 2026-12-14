--[[
   V-604 census cell (route aoc:drive_v604 via call_handlers/cell_dispatch_handler.lua, gated by mods.aoc.drive_rpc;
   harness only). Legs: census on (v604_census=true) and census off (positive control: the same native cases run).
     begin         natural window start: census snapshot and both clocks
     window        natural deltas: BumpAllies runs, bump_entity calls by origin, zero/nonzero, zero_same/zero_moved,
                   subvoxel / non-root / free-motion zero bumps, wall time; the latest rare rows (zero_moved, non-root)
     native{dx,dz} the native Mob semantics of the stock helper on disposable transient entities on the ground near the
                   town origin, all inside this one RPC, every row a cell row:
                     grid      a whole-voxel location, AiHelpers.bump_entity(e, Point3.zero)
                     subvoxel  the same after a mob:move_to to a fractional location
                     humanoid  subvoxel with the HUMANOID collision type (the BumpAllies bumpee type)
                     child     an entity parented to another disposable entity at local (1,0,1)
                     control   a direct mob:move_to of half a voxel (positive control for the readers and the trace)
                   per case: local/world location and parent before and after, the clear-path answer
                   (get_direct_path_end_point(start, start, e, true) == start:to_closest_int()) and the count of a
                   SYNC transform trace installed before the bump; an ASYNC trace is left for native_state
     native_state  the ASYNC trace counts after the game loop ran, and the locations re-read (disturbance check)
     cleanup       destroys the traces and every fixture entity
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v604_cell'))
local Point3 = _radiant.csg.Point3

local function C()
   local m = require 'patches.v604_census'   -- not a tail call: env.lua resolves the requiring module from this frame
   return m
end
local function H()
   local m = radiant.mods.require('stonehearth.ai.actions.ai_helpers')
   return m
end

local st = nil
local fx = { entities = {}, traces = {}, cases = {} }

local function _rt()
   local h = rawget(_G, '_host')
   return (h and h.get_realtime_us) and h:get_realtime_us() or 0
end

local function _now()
   local ok, v = pcall(function() return radiant.gamestate.now() end)
   return (ok and tonumber(v)) or -1
end

local function _live()
   local cls = C()._class
   return (cls and rawget(cls, '_aoc_v604c') == true) and 1 or 0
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

local function _f(v) return v == nil and 'nil' or string.format('%.4f', v) end
local function _xyz(p) return p and (_f(p.x) .. ',' .. _f(p.y) .. ',' .. _f(p.z)) or 'nil' end

local function _state(e)
   local mob = e:get_component('mob')
   local parent = mob:get_parent()
   return { loc = _xyz(mob:get_location()), world = _xyz(mob:get_world_location()), pid = parent and parent:get_id() or -1 }
end

local function _new(at)
   local e = radiant.entities.create_entity('stonehearth:object:transient')
   fx.entities[#fx.entities + 1] = e
   radiant.entities.add_child(radiant._root_entity, e, at)
   return e
end

local function _traces(e)
   local mob = e:get_component('mob')
   local cnt = { sync = 0, async = 0 }
   local ts = mob:trace_transform('aoc v604 cell sync', _radiant.dm.TraceCategories.SYNC_TRACE):on_changed(function() cnt.sync = cnt.sync + 1 end)
   local ta = mob:trace_transform('aoc v604 cell async', _radiant.dm.TraceCategories.ASYNC_TRACE):on_changed(function() cnt.async = cnt.async + 1 end)
   fx.traces[#fx.traces + 1] = ts
   fx.traces[#fx.traces + 1] = ta
   return cnt
end

local function _case(out, name, e, action)
   local mob = e:get_component('mob')
   local start = mob:get_world_location()
   local clear = 'nil'
   pcall(function()
      local resolved = radiant.terrain.get_direct_path_end_point(start, start, e, true)
      clear = (resolved == start:to_closest_int()) and '1' or '0'
   end)
   local before = _state(e)
   local cnt = _traces(e)
   local okA, errA = pcall(action, e)
   local after = _state(e)
   fx.cases[name] = { e = e, cnt = cnt, after = after }
   out[name .. '_ok_n'] = okA and 1 or 0
   if not okA then out[name .. '_err'] = tostring(errA) end
   out[name .. '_loc0'], out[name .. '_loc1'] = before.loc, after.loc
   out[name .. '_world0'], out[name .. '_world1'] = before.world, after.world
   out[name .. '_pid_same_n'] = (before.pid == after.pid) and 1 or 0
   out[name .. '_loc_same_n'] = (before.loc == after.loc) and 1 or 0
   out[name .. '_world_same_n'] = (before.world == after.world) and 1 or 0
   out[name .. '_sync_traces'] = cnt.sync
   out[name .. '_clear_path'] = clear
end

function CELL.begin(arg)
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      out.census_live_n = _live()
      out.nonce = tostring(radiant.util.get_config('v604_nonce', 'none'))
      st = { c0 = C().snapshot(), tick0 = _now(), rt0 = _rt(), rare0 = #C()._rare + C().counters.rare_dropped }
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   log:always('V604CELL begin ok=%d live=%s nonce=%s err=%s', out.ok_n, tostring(out.census_live_n), tostring(out.nonce), out.err)
   return out
end

function CELL.window(arg)
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      assert(st ~= nil, 'no begin state')
      local c = C().snapshot()
      for k, v in pairs(c) do out['d_' .. k] = v - (st.c0[k] or 0) end
      out.zero_permille = out.d_bumps_returned > 0 and math.floor(1000 * out.d_zero / out.d_bumps_returned) or -1
      out.us_zero_mean = out.d_zero > 0 and math.floor(100 * out.d_us_zero_sum / out.d_zero + 0.5) / 100 or -1
      out.us_nonzero_mean = out.d_nonzero > 0 and math.floor(100 * out.d_us_nonzero_sum / out.d_nonzero + 0.5) / 100 or -1
      out.us_allies_mean = out.d_allies_returned > 0 and math.floor(100 * out.d_allies_us / out.d_allies_returned + 0.5) / 100 or -1
      out.game_elapsed = _now() - st.tick0
      out.real_elapsed_ms = math.floor((_rt() - st.rt0) / 1000)
      local rare = C()._rare
      local parts = {}
      for i = math.max(1, #rare - 5), #rare do
         local r = rare[i]
         if r and r.origin ~= 'cell' then
            parts[#parts + 1] = string.format('%s/%s e%d root=%d (%s,%s,%s)->(%s,%s,%s) p%d->p%d', r.origin, r.cls, r.entity, r.root,
               _f(r.x0), _f(r.y0), _f(r.z0), _f(r.x1), _f(r.y1), _f(r.z1), r.pid0, r.pid1)
         end
      end
      out.rare = table.concat(parts, ' ; ')
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   log:always('V604CELL window ok=%d runs=%s bumps=%s allies=%s other=%s zero=%s same=%s moved=%s nonzero=%s err=%s', out.ok_n, tostring(out.d_allies_runs),
      tostring(out.d_bumps), tostring(out.d_bumps_allies), tostring(out.d_bumps_other), tostring(out.d_zero), tostring(out.d_zero_same),
      tostring(out.d_zero_moved), tostring(out.d_nonzero), out.err)
   return out
end

function CELL.native(arg)
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      assert(#fx.entities == 0, 'fixture exists; cleanup first')
      out.census_live_n = _live()
      local Cm = C()
      local c0 = Cm.snapshot()
      local o = _origin()
      local dx, dz = tonumber(arg and arg.dx) or -9, tonumber(arg and arg.dz) or 8
      local g = radiant.terrain.get_point_on_terrain(Point3(o.x + dx, 0, o.z + dz))
      assert(g, 'no terrain point')
      local AiHelpers = H()
      local zero = Point3(0, 0, 0)
      Cm._in_cell = true
      local okN, errN = pcall(function()
         local grid = _new(Point3(g.x, g.y, g.z))
         _case(out, 'grid', grid, function(e) AiHelpers.bump_entity(e, zero) end)

         local sub = _new(Point3(g.x + 2, g.y, g.z))
         do
            local mob = sub:get_component('mob')
            local p = mob:get_location()
            p.x = p.x + 0.25
            p.z = p.z + 0.375
            mob:move_to(p)
         end
         _case(out, 'subvoxel', sub, function(e) AiHelpers.bump_entity(e, zero) end)

         local hum = _new(Point3(g.x + 4, g.y, g.z))
         do
            local mob = hum:get_component('mob')
            mob:set_mob_collision_type(_radiant.om.Mob.HUMANOID)
            local p = mob:get_location()
            p.x = p.x + 0.25
            p.z = p.z + 0.375
            mob:move_to(p)
         end
         _case(out, 'humanoid', hum, function(e) AiHelpers.bump_entity(e, zero) end)

         local parent = _new(Point3(g.x + 6, g.y, g.z))
         local child = radiant.entities.create_entity('stonehearth:object:transient')
         fx.entities[#fx.entities + 1] = child
         radiant.entities.add_child(parent, child, Point3(1, 0, 1))
         local cp = child:get_component('mob'):get_parent()
         out.child_parent_n = (cp ~= nil and cp:get_id() == parent:get_id()) and 1 or 0
         _case(out, 'child', child, function(e) AiHelpers.bump_entity(e, zero) end)

         local ctl = _new(Point3(g.x + 9, g.y, g.z))
         _case(out, 'control', ctl, function(e)
            local mob = e:get_component('mob')
            local p = mob:get_location()
            p.x = p.x + 0.5
            mob:move_to(p)
         end)
      end)
      Cm._in_cell = false
      assert(okN, tostring(errN))
      local c1 = Cm.snapshot()
      for _, k in ipairs({ 'bumps', 'bumps_cell', 'zero', 'zero_same', 'zero_moved', 'zero_subvoxel', 'zero_subvoxel_moved', 'zero_nonroot',
                           'zero_nonroot_moved', 'zero_parent_changed', 'err', 'read_err' }) do
         out['c_' .. k] = (c1[k] or 0) - (c0[k] or 0)
      end
      out.root_id = tostring(rawget(radiant, '_root_entity_id'))
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   log:always('V604CELL native ok=%d live=%s grid=%s/%s sub=%s/%s hum=%s/%s child=%s/%s ctl=%s/%s err=%s', out.ok_n, tostring(out.census_live_n),
      tostring(out.grid_loc_same_n), tostring(out.grid_sync_traces), tostring(out.subvoxel_loc_same_n), tostring(out.subvoxel_sync_traces),
      tostring(out.humanoid_loc_same_n), tostring(out.humanoid_sync_traces), tostring(out.child_loc_same_n), tostring(out.child_sync_traces),
      tostring(out.control_loc_same_n), tostring(out.control_sync_traces), out.err)
   return out
end

function CELL.native_state(arg)
   local out = { ok_n = 0, err = '' }
   local ok, err = pcall(function()
      for _, name in ipairs({ 'grid', 'subvoxel', 'humanoid', 'child', 'control' }) do
         local cs = fx.cases[name]
         if cs then
            out[name .. '_async_traces'] = cs.cnt.async
            out[name .. '_sync_traces_now'] = cs.cnt.sync
            local now = _state(cs.e)
            out[name .. '_undisturbed_n'] = (now.loc == cs.after.loc and now.pid == cs.after.pid) and 1 or 0
         end
      end
      out.ok_n = 1
   end)
   if not ok then out.err = tostring(err) end
   log:always('V604CELL native_state ok=%d async grid=%s sub=%s hum=%s child=%s ctl=%s err=%s', out.ok_n, tostring(out.grid_async_traces),
      tostring(out.subvoxel_async_traces), tostring(out.humanoid_async_traces), tostring(out.child_async_traces), tostring(out.control_async_traces), out.err)
   return out
end

function CELL.cleanup(arg)
   local out = { ok_n = 0, cleanup_err = '', destroyed = 0, left = 0 }
   local ok, err = pcall(function()
      pcall(function() C()._in_cell = false end)
      for _, t in ipairs(fx.traces) do pcall(function() t:destroy() end) end
      for i = #fx.entities, 1, -1 do
         local e = fx.entities[i]
         if e and e:is_valid() then
            pcall(radiant.entities.destroy_entity, e)
            if e:is_valid() then out.left = out.left + 1 else out.destroyed = out.destroyed + 1 end
         end
      end
      fx = { entities = {}, traces = {}, cases = {} }
      st = nil
   end)
   out.ok_n = ok and 1 or 0
   if not ok then out.cleanup_err = tostring(err) end
   log:always('V604CELL cleanup ok=%d destroyed=%d left=%d err=%s', out.ok_n, out.destroyed, out.left, out.cleanup_err)
   return out
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v604_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 6fd24cc7
