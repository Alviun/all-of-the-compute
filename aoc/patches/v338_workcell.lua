--[[
   V338WORKCELL (gate v338_workcell, default OFF) -- the benchmark-owned
   DETERMINISTIC workload cell required by V-338: free world-AI runs can
   never carry a promoted time verdict, so a time verdict needs a locked
   operation set with preregistered inputs and exact completion counters.

   Every input below is a preregistered constant. The cell performs no
   RNG, no AI interaction (entities are created unplaced and destroyed
   in the same phase), and no writes outside its own entities. Phase
   walls are measured with the qualified raw clock; completions must be
   EXACTLY equal between the two legs of a pair for the pair's phase
   walls to be comparable. Runs SYNCHRONOUSLY at
   aoc:benchmark:world_ready (schema 2) so both legs read the identical
   freshly created world with zero sim ticks in between.
]]

local V338 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v338'))
local _installed = false

-- Preregistered workload spec (schema 2: runs at the SYNCHRONOUS
-- aoc:benchmark:world_ready hook instead of bench-complete -- R86
-- proved that 4 minutes of live sim drifts seen_total between legs,
-- while the world-ready point sees the identical fresh world). Never
-- change these without bumping the schema number; pairs are only
-- comparable within a schema.
local N_ITEMS = 150
local ITEM_URI = 'stonehearth:resources:wood:oak_log'
local M_QUERIES = 400
local CUBE_SIZE = 8
local CUBE_STEP = 4
local K_SWEEPS = 20
local SWEEP_URIS = {
   'stonehearth:resources:wood:oak_log',
   'stonehearth:resources:stone:hunk_of_stone',
   'stonehearth:resources:fiber:silkweed_bundle',
   'stonehearth:food:berries:berry_basket',
   'stonehearth:furniture:comfy_bed',
   'stonehearth:furniture:dining_table',
   'stonehearth:decoration:firepit',
   'stonehearth:containers:small_crate',
   'stonehearth:resources:clay:clay_brick',
   'stonehearth:weapons:wooden_sword',
}

local function _run_cell()
   local SP = require 'lib.sub_profiler'
   local clock, clock_name = SP.pick_clock()
   assert(clock, 'no raw clock')
   local Point3 = _radiant.csg.Point3
   local Cube3 = _radiant.csg.Cube3

   local c = { created = 0, create_fail = 0, uri_reads = 0,
               destroyed = 0, queries = 0, seen_total = 0,
               sweeps = 0, uri_hits = 0 }

   local function phase(fn)
      collectgarbage('collect')
      local t0 = clock()
      fn()
      return (clock() - t0) * 1000000
   end

   -- P1: create + uri-read N unplaced entities (locked count/uri).
   local ents = {}
   local p1_us = phase(function()
      for i = 1, N_ITEMS do
         local ok, e = pcall(radiant.entities.create_entity, ITEM_URI)
         if ok and e then
            ents[#ents + 1] = e
            c.created = c.created + 1
            if e:get_uri() == ITEM_URI then
               c.uri_reads = c.uri_reads + 1
            end
         else
            c.create_fail = c.create_fail + 1
         end
      end
   end)

   -- P2: destroy every created entity (exact teardown, own ownership).
   local p2_us = phase(function()
      for i = 1, #ents do
         radiant.entities.destroy_entity(ents[i])
         c.destroyed = c.destroyed + 1
      end
      ents = {}
   end)

   -- P3: M spatial queries over a preregistered grid around the world
   -- origin's terrain point. seen_total depends on the world content
   -- and is reported as coverage, not as a completion requirement.
   local base = radiant.terrain.get_point_on_terrain(Point3(0, 0, 0))
   local p3_us = phase(function()
      local side = 20   -- 20x20 grid = 400 cubes exactly
      local idx = 0
      for gx = 0, side - 1 do
         for gz = 0, side - 1 do
            idx = idx + 1
            if idx > M_QUERIES then break end
            local origin = Point3(base.x + (gx - side / 2) * CUBE_STEP,
                                  base.y - CUBE_SIZE / 2,
                                  base.z + (gz - side / 2) * CUBE_STEP)
            local cube = Cube3(origin,
               Point3(origin.x + CUBE_SIZE, origin.y + CUBE_SIZE, origin.z + CUBE_SIZE))
            local found = radiant.terrain.get_entities_in_cube(cube)
            c.queries = c.queries + 1
            for _ in pairs(found) do
               c.seen_total = c.seen_total + 1
            end
         end
      end
   end)

   -- P4: locked catalog sweeps over the preregistered uri list.
   local p4_us = phase(function()
      local cs = stonehearth.catalog
      local cat = cs and cs._catalog
      assert(type(cat) == 'table', 'catalog saknas')
      for _ = 1, K_SWEEPS do
         c.sweeps = c.sweeps + 1
         for i = 1, #SWEEP_URIS do
            local ent = rawget(cat, SWEEP_URIS[i])
            if ent ~= nil and rawget(ent, 'materials') ~= nil then
               c.uri_hits = c.uri_hits + 1
            end
         end
      end
   end)

   -- Exact completion contract: every locked counter must equal its
   -- preregistered input; seen_total/uri_hits are world/catalog
   -- coverage and are reported but not gated here (pairs compare them).
   local complete = (c.created == N_ITEMS and c.create_fail == 0
      and c.destroyed == N_ITEMS and c.uri_reads == N_ITEMS
      and c.queries == M_QUERIES and c.sweeps == K_SWEEPS)

   log:always('V338WORK %s schema=2 clock=%s n_items=%d uri=%s m_queries=%d cube=%d step=%d k_sweeps=%d created=%d create_fail=%d uri_reads=%d destroyed=%d queries=%d seen_total=%d sweeps=%d uri_hits=%d p1_us=%d p2_us=%d p3_us=%d p4_us=%d',
      complete and 'COMPLETE' or 'INCOMPLETE', tostring(clock_name),
      N_ITEMS, ITEM_URI, M_QUERIES, CUBE_SIZE, CUBE_STEP, K_SWEEPS,
      c.created, c.create_fail, c.uri_reads, c.destroyed,
      c.queries, c.seen_total, c.sweeps, c.uri_hits,
      math.floor(p1_us + 0.5), math.floor(p2_us + 0.5),
      math.floor(p3_us + 0.5), math.floor(p4_us + 0.5))
end

function V338.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v338_workcell', false) ~= true then
      return
   end
   if radiant.util.get_config('benchmark', false) ~= true then
      log:always('V338WORK SKIPPED err=kraver benchmark=true (world_ready-rutten)')
      return
   end
   log:always('V338WORK ARMED (kor synkront vid aoc:benchmark:world_ready)')
   radiant.events.listen_once(radiant, 'aoc:benchmark:world_ready', function()
      local ok, err = pcall(_run_cell)
      if not ok then
         log:always('V338WORK FAIL korfel=' .. tostring(err))
      end
   end)
end

return V338
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 10fcba58
