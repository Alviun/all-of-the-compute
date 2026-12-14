--[[
   V-568 harness fixture (route aoc:drive_v568 via call_handlers/cell_dispatch_handler.lua, gated by mods.aoc.drive_rpc;
   harness only). Three REAL comfy beds on a flat strip and three disposable citizens (setup); in one RPC (run) each
   citizen is mounted on its bed through the real MountComponent:mount and its real sleepiness observer runs
   _check_for_shared_room(bed) after the per-episode reset start_sleeping does (:186) -- called directly, so the strip
   needs no shelter. A second episode re-runs the first sleeper. Rays are counted at the shared RaycastLib for the
   duration of the RPC; every flag is read after every check. cleanup dismounts and destroys everything.
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v568_cell'))
local Point3 = _radiant.csg.Point3
local S = { beds = {}, citizens = {} }
local OBS = 'stonehearth:observers:sleepiness'

local function V()
   local m = require 'patches.v568_roommateskip'   -- not a tail call: env.lua resolves the requiring module from this frame
   return m
end

local function terrain_y(x, z)
   local ok, p = pcall(function() return radiant.terrain.get_point_on_terrain(Point3(x, 0, z)) end)
   return (ok and p) and p.y or nil
end

function CELL.setup()
   assert(#S.beds == 0, 'already set up')
   local t = stonehearth.town:get_town('player_1')
   local o = t and t:get_landing_location()
   assert(o, 'no landing location')
   local x0, z0, y0
   -- away from the village's own beds first: an occupied foreign bed in the search cube would add pairs
   for _, off in ipairs({ { 0, -40 }, { 40, 0 }, { -40, 0 }, { 0, 40 }, { 30, -30 }, { -30, 30 }, { 0, -24 }, { 24, 0 } }) do
      local x, z = o.x + off[1], o.z + off[2]
      local y = terrain_y(x, z)
      local flat = y ~= nil
      for dx = -1, 8 do
         for dz = -1, 2 do
            if flat and terrain_y(x + dx, z + dz) ~= y then flat = false end
         end
      end
      if flat then x0, z0, y0 = x, z, y; break end
   end
   assert(x0, 'no flat strip near the landing location')
   for i = 1, 3 do
      local bed = radiant.entities.create_entity('stonehearth:furniture:comfy_bed', { owner = 'player_1' })
      radiant.terrain.place_entity_at_exact_location(bed, Point3(x0 + 3 * (i - 1), y0, z0), { force_iconic = false })
      S.beds[i] = bed
      local c = stonehearth.population:get_population('player_1'):create_new_citizen()
      radiant.terrain.place_entity(c, Point3(x0 + 3 * (i - 1), y0, z0 + 2))
      S.citizens[i] = c
   end
   return { strip = string.format('%d,%d,%d', x0, y0, z0), beds_n = #S.beds, citizens_n = #S.citizens }
end

function CELL.run()
   local out = { ok_n = 0 }
   local Vm = V()
   local C = radiant.mods.require('stonehearth.ai.observers.sleepiness_observer')
   out.fix_live_n = rawget(C, '_aoc_v568') == true and 1 or 0
   local RL = radiant.mods.require('stonehearth.ai.lib.raycast_lib')
   local real_ray = RL.shoot_ray_filtered
   local rays = 0
   RL.shoot_ray_filtered = function(...) rays = rays + 1; return real_ray(...) end
   local s0 = Vm.counters.cell_skipped
   Vm._cell_active = true
   local ok, err = pcall(function()
      local obs = {}
      for i = 1, 3 do
         obs[i] = radiant.entities.get_observer(S.citizens[i], OBS)
         assert(obs[i], 'citizen ' .. i .. ' has no sleepiness observer')
         obs[i]._has_roommate = false
      end
      local function flags() return (obs[1]._has_roommate == true and '1' or '0') .. (obs[2]._has_roommate == true and '1' or '0') .. (obs[3]._has_roommate == true and '1' or '0') end
      local snaps = {}
      local mine = {}
      for i = 1, 3 do mine[S.beds[i]:get_id()] = true end
      out.foreign_users = 0
      for i = 1, 3 do
         out['mounted' .. i] = S.beds[i]:add_component('stonehearth:mount'):mount(S.citizens[i]) and 1 or 0
         obs[i]._has_roommate = false   -- start_sleeping :186
         for id, b in pairs(obs[i]:_get_beds_nearby()) do
            if not mine[id] and b:add_component('stonehearth:mount'):get_user() then out.foreign_users = out.foreign_users + 1 end
         end
         obs[i]:_check_for_shared_room(S.beds[i])
         snaps[#snaps + 1] = flags()
      end
      out.rays_episode1 = rays
      -- second episode for the first sleeper
      obs[1]._has_roommate = false
      obs[1]:_check_for_shared_room(S.beds[1])
      snaps[#snaps + 1] = flags()
      out.rays_total = rays
      out.flags = table.concat(snaps, '/')
   end)
   Vm._cell_active = false
   RL.shoot_ray_filtered = real_ray
   out.ray_restored_n = RL.shoot_ray_filtered == real_ray and 1 or 0
   out.cell_skipped = Vm.counters.cell_skipped - s0
   out.skipped = Vm.counters.skipped
   out.delivered = Vm.counters.delivered
   if ok then out.ok_n = 1 else out.err = tostring(err) end
   log:always('V568CELL run ok=%d rays=%s flags=%s err=%s', out.ok_n, tostring(out.rays_total), tostring(out.flags), tostring(out.err))
   return out
end

-- Net measurement (fix leg, after run): the stock body (V568.orig) against the live wrapper (MP gate, booking, _skip
-- with its observer lookup/pcall, replica), interleaved per call with alternating order, every call timed alone with
-- the flags restored outside the timed span. Scenarios: dense (all three flags true: every pair skippable), episode
-- (the sleeper's own flag reset as start_sleeping does: no skip), mixed (own flag true, roommates false: lookup/pcall
-- paid, every ray still shot). Rays are counted in a separate untimed pass so the counter never sits in a timed span.
-- Records only; the verdict belongs to the reviewer.
local SCEN = {
   dense = function() return { true, true, true } end,
   episode = function(i) local f = { true, true, true }; f[i] = false; return f end,
   mixed = function(i) local f = { false, false, false }; f[i] = true; return f end,
}
local SCEN_ORDER = { 'dense', 'episode', 'mixed' }

function CELL.bench(rounds)
   rounds = math.max(1, math.min(tonumber(rounds) or 200, 1000))
   local out = { ok_n = 0, rounds = rounds }
   local Vm = V()
   local C = radiant.mods.require('stonehearth.ai.observers.sleepiness_observer')
   local RL = radiant.mods.require('stonehearth.ai.lib.raycast_lib')
   local h = _host
   local ok, err = pcall(function()
      assert(rawget(C, '_aoc_v568') == true and type(Vm.orig) == 'function', 'fix not live')
      assert(h and type(h.get_realtime_us) == 'function', 'no realtime clock')
      local live = rawget(C, '_check_for_shared_room')
      local obs = {}
      out.remounted = 0
      for i = 1, 3 do
         obs[i] = radiant.entities.get_observer(S.citizens[i], OBS)
         -- the citizens' own AI gets up between RPCs (they are not tired); mount again as run does
         local mount = S.beds[i]:add_component('stonehearth:mount')
         if mount:get_user() ~= S.citizens[i] then
            mount:mount(S.citizens[i])
            out.remounted = out.remounted + 1
         end
         assert(obs[i] and mount:get_user() == S.citizens[i], 'sleeper ' .. i .. ' not mounted')
      end
      local function set(f) for k = 1, 3 do obs[k]._has_roommate = f[k] end end
      local function flags() return (obs[1]._has_roommate == true and '1' or '0') .. (obs[2]._has_roommate == true and '1' or '0') .. (obs[3]._has_roommate == true and '1' or '0') end
      local function timed(fn, i)
         local t0 = h:get_realtime_us()
         fn(obs[i], S.beds[i])
         return h:get_realtime_us() - t0
      end
      local function stats(a)
         table.sort(a)
         local sum = 0
         for _, v in ipairs(a) do sum = sum + v end
         return sum, a[math.floor((#a + 1) / 2)] or 0, a[math.max(1, math.ceil(#a * 0.9))] or 0
      end
      Vm._cell_active = true
      for _, name in ipairs(SCEN_ORDER) do
         local mk = SCEN[name]
         -- untimed pass: rays and resulting flags for each body from the same start state
         local real_ray = RL.shoot_ray_filtered
         local rays = 0
         RL.shoot_ray_filtered = function(...) rays = rays + 1; return real_ray(...) end
         local ra, rb, fa, fb = 0, 0, {}, {}
         for i = 1, 3 do
            set(mk(i)); rays = 0; Vm.orig(obs[i], S.beds[i]); ra = ra + rays; fa[i] = flags()
            set(mk(i)); rays = 0; live(obs[i], S.beds[i]); rb = rb + rays; fb[i] = flags()
         end
         RL.shoot_ray_filtered = real_ray
         assert(RL.shoot_ray_filtered == real_ray, 'ray counter not restored')
         local A, B = {}, {}
         for r = 1, rounds do
            for i = 1, 3 do
               if (r + i) % 2 == 0 then
                  set(mk(i)); A[#A + 1] = timed(Vm.orig, i)
                  set(mk(i)); B[#B + 1] = timed(live, i)
               else
                  set(mk(i)); B[#B + 1] = timed(live, i)
                  set(mk(i)); A[#A + 1] = timed(Vm.orig, i)
               end
            end
         end
         local sa, ma, pa = stats(A)
         local sb, mb, pb = stats(B)
         out[name .. '_n'] = #A
         out[name .. '_rays_stock'] = ra
         out[name .. '_rays_fix'] = rb
         out[name .. '_flags_stock'] = table.concat(fa, ',')
         out[name .. '_flags_fix'] = table.concat(fb, ',')
         out[name .. '_flags_equal_n'] = table.concat(fa, ',') == table.concat(fb, ',') and 1 or 0
         out[name .. '_stock_us_sum'] = sa
         out[name .. '_fix_us_sum'] = sb
         out[name .. '_stock_us_med'] = ma
         out[name .. '_fix_us_med'] = mb
         out[name .. '_stock_us_p90'] = pa
         out[name .. '_fix_us_p90'] = pb
      end
      set({ true, true, true })
   end)
   Vm._cell_active = false
   if ok then out.ok_n = 1 else out.err = tostring(err) end
   log:always('V568CELL bench ok=%d rounds=%d dense=%s/%s us episode=%s/%s us mixed=%s/%s us err=%s', out.ok_n, rounds,
      tostring(out.dense_stock_us_sum), tostring(out.dense_fix_us_sum), tostring(out.episode_stock_us_sum), tostring(out.episode_fix_us_sum),
      tostring(out.mixed_stock_us_sum), tostring(out.mixed_fix_us_sum), tostring(out.err))
   return out
end

function CELL.cleanup()
   local out = { destroyed = 0 }
   for i = 1, #S.beds do
      pcall(function() S.beds[i]:add_component('stonehearth:mount'):dismount() end)
   end
   for _, e in ipairs(S.citizens) do
      pcall(function() radiant.entities.destroy_entity(e); if not e:is_valid() then out.destroyed = out.destroyed + 1 end end)
   end
   for _, e in ipairs(S.beds) do
      pcall(function() radiant.entities.destroy_entity(e); if not e:is_valid() then out.destroyed = out.destroyed + 1 end end)
   end
   S.beds, S.citizens = {}, {}
   return out
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v568_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 19b9bb8f
