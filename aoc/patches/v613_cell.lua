--[[
   V-613 harness fixture (route aoc:drive_v613 via call_handlers/cell_dispatch_handler.lua, gated by mods.aoc.drive_rpc;
   harness only). One synchronous RPC: a REAL 10x10 pasture through stonehearth.shepherd:create_new_pasture (ACE's),
   two REAL grass entities of the pasture's own spawn uri placed inside it (0.25*sqrt(100) - 2 < 1: capped), then the
   live _spawn_grass(1); one grass is removed (under the cap) and _spawn_grass(1) runs again. Terrain block queries
   are counted at radiant.terrain.get_block_kind_at for the RPC; the grass inside the pasture is counted through its
   own _find_all_grass. Everything the cell created (pasture and grass) is destroyed in the same RPC.
]]

local CELL = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v613_cell'))
local Point3 = _radiant.csg.Point3

local function V()
   local m = require 'patches.v613_grasscap'   -- not a tail call: env.lua resolves the requiring module from this frame
   return m
end

function CELL.run()
   local out = { ok_n = 0 }
   local Vm = V()
   local C = radiant.mods.require('stonehearth.components.shepherd_pasture.shepherd_pasture_component')
   out.fix_live_n = rawget(C, '_aoc_v613') == true and 1 or 0
   local T = radiant.terrain
   local real_kind = T.get_block_kind_at
   local queries = 0
   T.get_block_kind_at = function(...) queries = queries + 1; return real_kind(...) end
   local pasture, made = nil, {}
   local c0 = Vm.counters.cell_skipped
   Vm._cell_active = true
   local ok, err = pcall(function()
      local t = stonehearth.town:get_town('player_1')
      local o = t and t:get_landing_location()
      assert(o, 'no landing location')
      local loc = radiant.terrain.get_point_on_terrain(Point3(o.x + 30, o.y, o.z + 30))
      pasture = stonehearth.shepherd:create_new_pasture({ player_id = 'player_1' }, loc, { x = 10, z = 10 })
      local pc = pasture:get_component('stonehearth:shepherd_pasture')
      local uri = pc:_get_spawn_grass_uri()
      for i = 1, 2 do
         local g = radiant.entities.create_entity(uri, { owner = pasture })
         radiant.terrain.place_entity(g, radiant.terrain.get_point_on_terrain(Point3(loc.x + 2 * i, loc.y, loc.z + 2 * i)), { force_iconic = false })
         made[#made + 1] = g
      end
      out.grass_before = radiant.size(pc:_find_all_grass())
      -- capped
      local q0 = queries
      pc:_spawn_grass(1)
      out.capped_queries = queries - q0
      out.grass_after_capped = radiant.size(pc:_find_all_grass())
      -- under the cap
      radiant.entities.destroy_entity(table.remove(made))
      out.grass_under = radiant.size(pc:_find_all_grass())
      q0 = queries
      pc:_spawn_grass(1)
      out.under_queries = queries - q0
      out.grass_after_under = radiant.size(pc:_find_all_grass())
   end)
   Vm._cell_active = false
   T.get_block_kind_at = real_kind
   out.kind_restored_n = T.get_block_kind_at == real_kind and 1 or 0
   out.cell_skipped = Vm.counters.cell_skipped - c0
   out.skipped = Vm.counters.skipped
   out.delivered = Vm.counters.delivered
   out.destroyed = 0
   pcall(function()
      if pasture and pasture:is_valid() then
         local pc = pasture:get_component('stonehearth:shepherd_pasture')
         for _, g in pairs(pc:_find_all_grass()) do radiant.entities.destroy_entity(g) end
         radiant.entities.destroy_entity(pasture)
         out.destroyed = pasture:is_valid() and 0 or 1
      end
   end)
   for _, g in ipairs(made) do pcall(function() if g:is_valid() then radiant.entities.destroy_entity(g) end end) end
   if ok then out.ok_n = 1 else out.err = tostring(err) end
   log:always('V613CELL run ok=%d capped_queries=%s under_queries=%s err=%s', out.ok_n, tostring(out.capped_queries), tostring(out.under_queries), tostring(out.err))
   return out
end

-- Net measurement (fix leg; G-1012/C-931): the stock _spawn_grass (V613.orig) against the live wrapper (MP gate,
-- bound check, its own _find_all_grass, then stock when not capped), interleaved per call with alternating order, on
-- a REAL pasture per side (10, 50). capped: grass at the area bound, no side effect in either body. under: one grass
-- below the bound; both bodies may spawn grass and arm a persistent timer, so before every call the pasture's timer is
-- destroyed and after it the new grass and the new timer are removed, all outside the timed span (stock's
-- _setup_grass_spawn_timer overwrites without destroying). An untimed pass per scenario records, for each body from
-- the same state, block queries, R250 find_all queries, RNG draws (when the default-rng getter can be proxied), grass
-- spawned and whether a timer was armed. Records only.
local function bench_site(o, side)
   for _, off in ipairs({ { 30, 30 }, { -30 - side, 30 }, { 30, -30 - side }, { -30 - side, -30 - side }, { 60, 0 }, { 0, 60 } }) do
      local x, z = o.x + off[1], o.z + off[2]
      local p = radiant.terrain.get_point_on_terrain(Point3(x, o.y, z))
      local flat = p ~= nil
      for _, c in ipairs({ { side - 1, 0 }, { 0, side - 1 }, { side - 1, side - 1 }, { math.floor(side / 2), math.floor(side / 2) } }) do
         local q = flat and radiant.terrain.get_point_on_terrain(Point3(x + c[1], o.y, z + c[2]))
         if not q or q.y ~= p.y then flat = false end
      end
      if flat then return p end
   end
   return nil
end

function CELL.bench(rounds)
   rounds = math.max(1, math.min(tonumber(rounds) or 40, 200))
   local out = { ok_n = 0, rounds = rounds }
   local Vm = V()
   local C = radiant.mods.require('stonehearth.components.shepherd_pasture.shepherd_pasture_component')
   local T = radiant.terrain
   local real_kind = T.get_block_kind_at
   local M = _radiant.math
   local real_rng = M.get_default_rng
   local h = _host
   local live_pastures, made = {}, {}
   local okR, R250 = pcall(function()
      local m = require 'patches.v250_pasture'   -- not a tail call: env.lua resolves the requiring module from this frame
      return m
   end)
   local function r250() return (okR and type(R250) == 'table' and R250.counters and R250.counters.queries) or -1 end
   Vm._cell_active = true
   local ok, err = pcall(function()
      assert(rawget(C, '_aoc_v613') == true and type(Vm.orig) == 'function', 'fix not live')
      assert(h and type(h.get_realtime_us) == 'function', 'no realtime clock')
      local live = rawget(C, '_spawn_grass')
      local t = stonehearth.town:get_town('player_1')
      local o = t and t:get_landing_location()
      assert(o, 'no landing location')
      -- Both bodies must see the same draws: for the whole bench the default-rng getter returns a deterministic proxy
      -- whose sequence restarts before every call (get_int: a + n mod span; get_real: a). Any other rng method goes
      -- to the real generator and is counted.
      local rngc = { draws = 0, other = 0 }
      local det = {
         get_int = function(_, a, b)
            local n = rngc.draws
            rngc.draws = n + 1
            if b < a then return a end
            return a + (n % (b - a + 1))
         end,
         get_real = function(_, a) rngc.draws = rngc.draws + 1; return a end,
      }
      local proxy = setmetatable({}, { __index = function(_, k)
         if det[k] then return det[k] end
         local r = real_rng()
         local m = r[k]
         if type(m) ~= 'function' then return m end
         return function(_, ...) rngc.other = rngc.other + 1; return m(r, ...) end
      end })
      M.get_default_rng = function() return proxy end
      assert(M.get_default_rng ~= real_rng, 'default rng getter not replaceable')
      local function timed(fn, pc)
         rngc.draws = 0
         local t0 = h:get_realtime_us()
         fn(pc, 1)
         return h:get_realtime_us() - t0
      end
      local function stats(a)
         table.sort(a)
         local sum = 0
         for _, v in ipairs(a) do sum = sum + v end
         return sum, a[math.floor((#a + 1) / 2)] or 0, a[math.max(1, math.ceil(#a * 0.9))] or 0
      end
      for _, side in ipairs({ 10, 50 }) do
         local key = 's' .. side
         local loc = bench_site(o, side)
         if not loc then
            out[key .. '_site'] = 'none'
         else
            local pasture = stonehearth.shepherd:create_new_pasture({ player_id = 'player_1' }, loc, { x = side, z = side })
            live_pastures[#live_pastures + 1] = pasture
            local pc = pasture:get_component('stonehearth:shepherd_pasture')
            local uri = pc:_get_spawn_grass_uri()
            local bound = 0.25 * side
            local capped_n = math.floor(bound)
            -- grass already inside the footprint (the pasture's own spawn) belongs to the fixture state and counts toward
            -- the cap; only grass that appears during a probed call counts as spawned
            local own, mine = {}, {}
            local pre = 0
            for id in pairs(pc:_find_all_grass()) do own[id] = true; pre = pre + 1 end
            for i = 1, math.max(0, capped_n - pre) do
               local g = radiant.entities.create_entity(uri, { owner = pasture })
               radiant.terrain.place_entity(g, T.get_point_on_terrain(Point3(loc.x + 1 + ((i - 1) % 5) * 2, loc.y, loc.z + 1 + math.floor((i - 1) / 5) * 2)), { force_iconic = false })
               made[#made + 1] = g
               mine[#mine + 1] = g
               own[g:get_id()] = true
            end
            out[key .. '_site'] = string.format('%d,%d,%d', loc.x, loc.y, loc.z)
            out[key .. '_grass_pre'] = pre
            out[key .. '_grass_capped'] = radiant.size(pc:_find_all_grass())
            local function clear_new()
               for id, g in pairs(pc:_find_all_grass()) do
                  if not own[id] then radiant.entities.destroy_entity(g) end
               end
               pc:_destroy_grass_spawn_timer()
            end
            local function probe(fn)
               pc:_destroy_grass_spawn_timer()
               local q, f = 0, r250()
               T.get_block_kind_at = function(...) q = q + 1; return real_kind(...) end
               rngc.draws, rngc.other = 0, 0
               local okc, e = pcall(fn, pc, 1)
               T.get_block_kind_at = real_kind
               local fa = r250() - f
               local pos = {}
               for id, g in pairs(pc:_find_all_grass()) do
                  if not own[id] then
                     local p = radiant.entities.get_world_grid_location(g)
                     local fc = radiant.entities.get_facing(g)
                     pos[#pos + 1] = p and string.format('%d:%d:%d@%d', p.x, p.y, p.z, fc or -1) or 'nil'
                  end
               end
               table.sort(pos)
               local res = string.format('q=%d fa=%d rng=%d other=%d spawned=%d timer=%d at=%s', q, fa, rngc.draws, rngc.other, #pos,
                  pc._sv._grass_spawn_timer and 1 or 0, #pos > 0 and table.concat(pos, '/') or '-')
               clear_new()
               assert(okc, e)
               return res
            end
            for _, scen in ipairs({ 'capped', 'under' }) do
               local sk = key .. '_' .. scen
               if scen == 'under' then
                  -- one grass below the cap: drop one of this pasture's own grass (a placed one first)
                  local g = table.remove(mine)
                  if not g then
                     for id, e in pairs(pc:_find_all_grass()) do if own[id] then g = e; break end end
                  end
                  if g then
                     own[g:get_id()] = nil
                     radiant.entities.destroy_entity(g)
                  end
                  out[key .. '_grass_under'] = radiant.size(pc:_find_all_grass())
               end
               out[sk .. '_stock_probe'] = probe(Vm.orig)
               out[sk .. '_fix_probe'] = probe(live)
               local A, B = {}, {}
               for r = 1, rounds do
                  if r % 2 == 0 then
                     pc:_destroy_grass_spawn_timer(); A[#A + 1] = timed(Vm.orig, pc); clear_new()
                     B[#B + 1] = timed(live, pc); clear_new()
                  else
                     pc:_destroy_grass_spawn_timer(); B[#B + 1] = timed(live, pc); clear_new()
                     A[#A + 1] = timed(Vm.orig, pc); clear_new()
                  end
               end
               local sa, ma, pa = stats(A)
               local sb, mb, pb = stats(B)
               out[sk .. '_n'] = #A
               out[sk .. '_stock_us_sum'], out[sk .. '_stock_us_med'], out[sk .. '_stock_us_p90'] = sa, ma, pa
               out[sk .. '_fix_us_sum'], out[sk .. '_fix_us_med'], out[sk .. '_fix_us_p90'] = sb, mb, pb
            end
         end
      end
   end)
   Vm._cell_active = false
   T.get_block_kind_at = real_kind
   pcall(function() M.get_default_rng = real_rng end)
   out.kind_restored_n = T.get_block_kind_at == real_kind and 1 or 0
   out.rng_restored_n = M.get_default_rng == real_rng and 1 or 0
   out.destroyed = 0
   for _, pasture in ipairs(live_pastures) do
      pcall(function()
         if pasture:is_valid() then
            local pc = pasture:get_component('stonehearth:shepherd_pasture')
            for _, g in pairs(pc:_find_all_grass()) do radiant.entities.destroy_entity(g) end
            radiant.entities.destroy_entity(pasture)
            out.destroyed = out.destroyed + (pasture:is_valid() and 0 or 1)
         end
      end)
   end
   out.pastures = #live_pastures
   for _, g in ipairs(made) do pcall(function() if g:is_valid() then radiant.entities.destroy_entity(g) end end) end
   if ok then out.ok_n = 1 else out.err = tostring(err) end
   log:always('V613CELL bench ok=%d rounds=%d s10 capped %s/%s under %s/%s us; s50 capped %s/%s under %s/%s us err=%s', out.ok_n, rounds,
      tostring(out.s10_capped_stock_us_sum), tostring(out.s10_capped_fix_us_sum), tostring(out.s10_under_stock_us_sum), tostring(out.s10_under_fix_us_sum),
      tostring(out.s50_capped_stock_us_sum), tostring(out.s50_capped_fix_us_sum), tostring(out.s50_under_stock_us_sum), tostring(out.s50_under_fix_us_sum),
      tostring(out.err))
   return out
end

function CELL.drive(cmd, arg)
   local f = CELL[tostring(cmd)]
   assert(type(f) == 'function' and cmd ~= 'drive', 'v613_cell: unknown command ' .. tostring(cmd))
   return f(arg)
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file e689ccd9
