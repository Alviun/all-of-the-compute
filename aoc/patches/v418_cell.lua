--[[
   V-418 narrow cells (gate v418_cell, default OFF; throwaway worlds; RPC
   aoc:drive_v418). G-772/G-774: the aggregated oracle polarity is not a
   verdict; the contract wants (1) a deterministic null/valid fixture whose
   per-generation point-connect / point-strict answers are correlated with the
   exact native outcome of the SAME item path finder, and (2) a disposable
   pre-start lifecycle probe proving that query/callback/progress/count/destroy
   before start() are legal and that a late start() behaves like stock.

   Oracle fixture: for each source kind x rep the cell probes
      point_conn   topology.are_connected(src, src, 0)
      point_strict topology.are_strictly_connected(src, src, 0)
      ctrl_entity  topology.are_connected(entity, src)   -- control only
   and then starts a real IPF search from that source through the stock
   PathFinderComponent:find_path_to_entity_type path (its own filter function
   per generation, so every generation owns its own IpfSearch). Sources:
      valid_ground  the citizen's own grid location (+rep on x)
      valid_far     a terrain point 8 blocks away (+rep on x)
      null_buried   3 blocks under the citizen (inside terrain)
      null_air      12 blocks above the citizen (no nav grid)
   The native outcome is the engine's own log row "could not find subspace
   for starting point <src>" (level 0, tagged with the finder's description)
   -- Lua cannot see it, so tools/v418_judge.ps1 joins GEN rows with those
   native rows by source string offline and tallies TP/FP/FN/TN per probe
   (prediction "null" == probe false). solved/exhausted come from the search
   callbacks and are logged in the OUTCOME rows.

   Pre-start probe: create_item_path_finder():set_source() WITHOUT start(),
   then get_start_location, add_query + solved/exhausted cbs, get_progress,
   get_search_count, search destroy, finder destroy; then a second finder
   with a query added before start() and a late start(), whose solved/
   exhausted outcome is recorded. Every step is pcall-guarded and logged as
   V418CELL PRESTART step=<name> ok=<bool>.
   Nothing here is reachable in normal play (drive_rpc off).
]]

local CELL = {}

local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v418cell'))
local _installed = false
local _gens = {}          -- gen -> record
local _live = {}          -- gen -> { destructor, cache }
local _next_gen = 0
CELL.gens = _gens

local function _P3(x, y, z) return _radiant.csg.Point3(x, y, z) end

local function _op(fn)
   local ok, r = pcall(fn)
   if not ok then return 'NA' end
   return tostring(r)
end

-- Pure: classify one generation for one probe. probe: 'true'|'false'|'NA';
-- native_null: boolean. Prediction "null" == probe false.
function CELL.classify(probe, native_null)
   if probe ~= 'true' and probe ~= 'false' then return 'NA' end
   local predicts_null = (probe == 'false')
   if predicts_null and native_null then return 'TP' end
   if predicts_null and not native_null then return 'FP' end
   if (not predicts_null) and native_null then return 'FN' end
   return 'TN'
end

-- Pure: tally a list of { pc = 'TP'|.., ps = 'TP'|.. } into counts per probe.
function CELL.tally(rows)
   local t = { pc = { TP = 0, FP = 0, FN = 0, TN = 0, NA = 0 }, ps = { TP = 0, FP = 0, FN = 0, TN = 0, NA = 0 } }
   for _, r in ipairs(rows or {}) do
      for _, k in ipairs({ 'pc', 'ps' }) do
         local c = r[k]
         if t[k][c] ~= nil then t[k][c] = t[k][c] + 1 else t[k].NA = t[k].NA + 1 end
      end
   end
   return t
end

local function _citizen(player_id)
   local Cube3 = _radiant.csg.Cube3
   local cube = Cube3(_P3(-256, -64, -256), _P3(256, 128, 256))
   for _, e in pairs(radiant.terrain.get_entities_in_cube(cube)) do
      if e and e:is_valid() and radiant.entities.get_player_id(e) == player_id and e:get_component('stonehearth:job') then
         return e
      end
   end
   return nil
end

local function _probe(entity, src)
   local topo = _radiant.sim.topology
   local pc = _op(function() return topo.are_connected(src, src, 0) end)
   local ps = _op(function() return topo.are_strictly_connected(src, src, 0) end)
   local ce = _op(function() return topo.are_connected(entity, src) end)
   return pc, ps, ce
end

local function _sources(entity, reps)
   local loc = radiant.entities.get_world_grid_location(entity)
   local far = radiant.terrain.get_point_on_terrain(_P3(loc.x + 8, loc.y, loc.z + 8))
   local out = {}
   for rep = 0, reps - 1 do
      out[#out + 1] = { kind = 'valid_ground', src = _P3(loc.x + rep, loc.y, loc.z) }
      out[#out + 1] = { kind = 'valid_far', src = _P3(far.x + rep, far.y, far.z) }
      out[#out + 1] = { kind = 'null_buried', src = _P3(loc.x + rep, loc.y - 3, loc.z) }
      out[#out + 1] = { kind = 'null_air', src = _P3(loc.x + rep, loc.y + 12, loc.z) }
   end
   return out
end

-- spec: { reps = 2 }
function CELL.oracle(spec)
   spec = spec or {}
   local reps = tonumber(spec.reps) or 2
   local entity = _citizen('player_1')
   assert(entity, 'no citizen')
   local pfc = entity:add_component('stonehearth:pathfinder')
   assert(pfc and pfc.find_path_to_entity_type, 'pathfinder component missing')
   local started = 0
   for _, s in ipairs(_sources(entity, reps)) do
      _next_gen = _next_gen + 1
      local gen = _next_gen
      local pc, ps, ce = _probe(entity, s.src)
      local rec = { gen = gen, kind = s.kind, source = tostring(s.src), pc = pc, ps = ps, ctrl = ce, solved = false, exhausted = false, t0 = radiant.gamestate.now(), solved_ms = nil, exhausted_ms = nil }
      _gens[gen] = rec
      -- own filter function per generation: every generation gets its own IpfSearch
      local filter_fn = function(item)
         return item and item:is_valid() and item:get_component('stonehearth:item') ~= nil
      end
      local ok, err = pcall(function()
         local d = pfc:find_path_to_entity_type(s.src, filter_fn, 'aoc v418 gen ' .. gen,
            function(path) rec.solved = true; rec.solved_ms = radiant.gamestate.now() - rec.t0; return true end,
            false, 'player_1',
            function() rec.exhausted = true; rec.exhausted_ms = radiant.gamestate.now() - rec.t0 end)
         _live[gen] = { destructor = d }
      end)
      rec.start_err = ok and '' or tostring(err)
      started = started + (ok and 1 or 0)
      log:always('V418CELL GEN gen=%d kind=%s source=%s pc=%s ps=%s ctrl=%s start_ok=%s', gen, s.kind, rec.source, pc, ps, ce, tostring(ok))
   end
   return { ok = true, entity = entity:get_id(), gens = _next_gen, started = started }
end

-- Logs the outcome of every generation and releases its search.
function CELL.read()
   local rows = {}
   for gen, rec in pairs(_gens) do
      local l = _live[gen]
      local progress = 'n/a'
      pcall(function() if l and l.destructor then progress = tostring(l.destructor:get_progress()) end end)
      log:always('V418CELL OUTCOME gen=%d kind=%s source=%s solved=%s exhausted=%s solved_ms=%s exhausted_ms=%s progress=%s',
         gen, rec.kind, rec.source, tostring(rec.solved), tostring(rec.exhausted), tostring(rec.solved_ms), tostring(rec.exhausted_ms), progress)
      rows[#rows + 1] = { gen = gen, kind = rec.kind, source = rec.source, pc = rec.pc, ps = rec.ps, ctrl = rec.ctrl, solved = rec.solved, exhausted = rec.exhausted }
      if l and l.destructor then pcall(function() l.destructor:destroy() end) end
      _live[gen] = nil
   end
   table.sort(rows, function(a, b) return a.gen < b.gen end)
   return { ok = true, rows = rows }
end

-- Pre-start lifecycle probe on a disposable native item path finder.
function CELL.prestart()
   local entity = _citizen('player_1')
   assert(entity, 'no citizen')
   local loc = radiant.entities.get_world_grid_location(entity)
   local steps = {}
   local function step(name, fn)
      local ok, detail = pcall(fn)
      steps[#steps + 1] = { step = name, ok = ok, detail = tostring(detail) }
      log:always('V418CELL PRESTART step=%s ok=%s detail=%s', name, tostring(ok), tostring(detail))
      return ok
   end
   local filter_fn = function(item) return item and item:is_valid() and item:get_component('stonehearth:item') ~= nil end
   local filter_key = tostring(filter_fn)
   local cache = stonehearth.ai:create_spatial_cache(filter_fn, filter_key, 'aoc v418 prestart')
   local pf, search
   step('create_no_start', function() pf = _radiant.sim.create_item_path_finder(entity, 'aoc v418 prestart'):set_source(loc); return tostring(pf) end)
   step('get_start_location', function() local s = pf:get_start_location(); assert(s == loc, 'start ' .. tostring(s)); return tostring(s) end)
   step('add_query_before_start', function()
      search = pf:add_query('aoc v418 prestart q', filter_key):set_solved_cb(function() return true end):set_search_exhausted_cb(function() end)
      return tostring(search:get_id())
   end)
   step('progress_before_start', function() return tostring(pf:get_progress()) end)
   step('search_count_before_start', function() local n = pf:get_search_count(); assert(n == 1, 'count ' .. tostring(n)); return tostring(n) end)
   step('search_destroy_before_start', function() search:destroy(); local n = pf:get_search_count(); assert(n == 0, 'count ' .. tostring(n)); return tostring(n) end)
   step('finder_destroy_before_start', function() pf:destroy(); return 'destroyed' end)
   -- Second finder: query added before start, then a late start; the outcome
   -- is read by prestart_read after a few seconds.
   local rec = { solved = false, exhausted = false, t0 = radiant.gamestate.now() }
   CELL._prestart = { rec = rec, cache = cache }
   step('late_start_query_then_start', function()
      local pf2 = _radiant.sim.create_item_path_finder(entity, 'aoc v418 prestart late'):set_source(loc)
      pf2:add_query('aoc v418 prestart late q', filter_key)
         :set_solved_cb(function(path) rec.solved = true; rec.solved_ms = radiant.gamestate.now() - rec.t0; return true end)
         :set_search_exhausted_cb(function() rec.exhausted = true; rec.exhausted_ms = radiant.gamestate.now() - rec.t0 end)
      pf2:start()
      CELL._prestart.pf = pf2
      return tostring(pf2:get_search_count())
   end)
   return { ok = true, steps = steps }
end

function CELL.prestart_read()
   local p = CELL._prestart
   assert(p, 'prestart not started')
   local rec = p.rec
   local progress = 'n/a'
   pcall(function() progress = tostring(p.pf:get_progress()) end)
   log:always('V418CELL PRESTART OUTCOME solved=%s exhausted=%s solved_ms=%s exhausted_ms=%s progress=%s',
      tostring(rec.solved), tostring(rec.exhausted), tostring(rec.solved_ms), tostring(rec.exhausted_ms), progress)
   pcall(function() p.pf:destroy() end)
   pcall(function() p.cache:destroy() end)
   CELL._prestart = nil
   return { ok = true, solved = rec.solved, exhausted = rec.exhausted, solved_ms = rec.solved_ms, exhausted_ms = rec.exhausted_ms, progress = progress }
end

function CELL.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   if radiant.util.get_config('v418_cell', false) ~= true then
      return
   end
   log:always('V418CELL INSTALLED (null/valid oracle fixture + pre-start lifecycle probe; RPC aoc:drive_v418)')
end

return CELL
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file c8487d20
