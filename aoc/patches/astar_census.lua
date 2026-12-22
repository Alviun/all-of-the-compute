--[[
   A* source census (gate mods.aoc.astar_census, default off; server; observation only).

   Every managed A* the stock pathfinder component starts goes through AStarSearch (stonehearth
   components/pathfinder/astar_search.lua): _start_pathfinder (:86-114) creates the native job on the first
   destination, _on_solved (:116-136) / _on_exhausted (:138-149) receive its terminals and _stop_pathfinder (:154-163)
   destroys it. The census wraps those four slots on the live class (same arguments, results and errors) and books each
   native job, when it is stopped, to its source: the first frame outside the pathfinder files at creation
   (file:line of the action that asked). Per source: jobs, solved / exhausted / stopped before a terminal, and the
   native step count read from the job's own get_progress() just before its destroy (steps are the work the A* did,
   the closest Lua-visible proxy of its native cost). Rows: `ASTARCENSUS SUMMARY` and the top `ASTARCENSUS SRC` rows
   every 60 s. Nothing is moved, delayed or suppressed. MP latched -> nothing wrapped.
]]

local MPGate = require 'lib.mp_gate'

local AC = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('astar_census'))
local _installed = false
local _src = {}            -- source -> stats
local _c = { jobs = 0, stopped = 0, steps = 0, parse_miss = 0, probe_faults = 0, pairs_capped = 0, echoes = 0,
             t_solved = 0, t_solved_steps = 0, t_ex = 0, t_ex_steps = 0, t_early = 0, t_early_steps = 0,
             same_n = 0, same_steps = 0, gap10 = 0, gap60 = 0, gap_more = 0,
             rd_d0 = 0, rd_d1 = 0, rd_d2 = 0, rd_d4 = 0, rd_d8 = 0, rd_dmore = 0, rd_dst_moved = 0,
             rds_d0 = 0, rds_d1 = 0, rds_d2 = 0, rds_d4 = 0, rds_d8 = 0, rds_dmore = 0,
             rg_g1 = 0, rg_g5 = 0, rg_g15 = 0, rg_g60 = 0, rg_gmore = 0 }
-- exhausted terminals per (source entity, destination entity) and per destination uri
local _pairs, _npairs, PAIR_CAP = {}, 0, 200000
-- solved terminals per pair: when it last solved and from where (see _book_pair)
local _sp, _nsp = {}, 0
local _sr = { n = 0, steps = 0, first_n = 0, first_steps = 0, g1 = 0, g5 = 0, g15 = 0, g60 = 0,
              d0 = 0, d4 = 0, d16 = 0, dmore = 0, sd0 = 0, sd4 = 0, sd16 = 0, sdmore = 0 }
local _srb, _srs, _srd, _srkeys = {}, {}, {}, 0
-- V-1614: solved jobs with exactly one destination whose solved path ends at that destination (the census labels a job
-- by its first destination, and with several the engine may solve another); repeats of those, and of storage targets
local _sr1 = { all_n = 0, all_steps = 0, first_n = 0, first_steps = 0, n = 0, steps = 0, g5 = 0, g5_steps = 0,
               sto_all_n = 0, sto_all_steps = 0, sto_n = 0, sto_steps = 0, sto_g5 = 0, sto_g5_steps = 0, multi = 0, other_dst = 0 }
local _srex = {}           -- the first examples of such repeats (who, doing what, toward what, from where)
AC.SREP_EXAMPLES = 16
-- V-1614 shadow (Codex G-1518): for a single-destination job solved again by the same searcher toward the same
-- destination within BEND_S, would one bend of its previous solved path give a path now? Up to three interior pruned
-- points are tried: a direct path from the new start to the point, then a direct path from the point to the
-- destination entity. Only counted (and timed): the A* runs and its path is used as always.
AC.BEND_S, AC.BEND_TRIES = 5, 3
local BEND_CAP = 5000
local _bend, _nbend = {}, 0
local _bh = { tried = 0, ok = 0, ok_steps = 0, longer = 0, sok = 0, sok_steps = 0, fail = 0, fail_steps = 0,
              sfail = 0, sfail_steps = 0, err = 0, us = 0, sto_tried = 0, sto_ok = 0, sto_ok_steps = 0 }
local function _direct(ent, from, to_loc, to_ent)
   local f = _radiant.sim.create_direct_path_finder(ent):set_start_location(from)
   if to_ent then f = f:set_destination_entity(to_ent) else f = f:set_end_location(to_loc) end
   f = f:set_allow_incomplete_path(false):set_reversible_path(false)
   return f:get_path()
end
local function _npoints(path)
   local ok, pts = pcall(function() return path:get_points() end)
   return (ok and type(pts) == 'table') and #pts or nil
end
function AC._bend(search, t, path)
   local key = tostring(t.src) .. ':' .. tostring(t.dst)
   local now = radiant.get_realtime()
   local prev = _bend[key]
   if prev and now - prev.rt < AC.BEND_S then
      local clock = require('lib.host_clock')
      local t0 = clock.now_us() or 0
      local ok, res = pcall(function()
         local ent, start, dest, pts = search._entity, search._start_location, t.dst_ent, prev.pts
         if #pts <= 2 then
            return _direct(ent, start, nil, dest) and 'sok' or 'sfail'
         end
         for i = 2, math.min(#pts - 1, AC.BEND_TRIES + 1) do
            local b = pts[i]
            local p1 = _direct(ent, start, b, nil)
            if p1 then
               local p2 = _direct(ent, b, nil, dest)
               if p2 then
                  local a, n1, n2 = _npoints(path), _npoints(p1), _npoints(p2)
                  if a and n1 and n2 and (n1 + n2) > a * 1.2 + 2 then t.hint_longer = true end
                  return 'ok'
               end
            end
         end
         return 'fail'
      end)
      t.hint = ok and res or 'err'
      t.hint_us = (clock.now_us() or t0) - t0
   end
   local okp, pts = pcall(function() return path:get_pruned_points() end)
   if okp and type(pts) == 'table' then
      if not _bend[key] then
         if _nbend >= BEND_CAP then _bend, _nbend = {}, 0 end
         _nbend = _nbend + 1
      end
      _bend[key] = { rt = now, pts = pts }
   end
end
local function _book_hint(t, st)
   local h = t.hint
   if not h then return end
   _bh.tried = _bh.tried + 1
   _bh.us = _bh.us + (t.hint_us or 0)
   if h == 'ok' then
      _bh.ok = _bh.ok + 1; _bh.ok_steps = _bh.ok_steps + st
      if t.hint_longer then _bh.longer = _bh.longer + 1 end
   elseif h == 'sok' then _bh.sok = _bh.sok + 1; _bh.sok_steps = _bh.sok_steps + st
   elseif h == 'fail' then _bh.fail = _bh.fail + 1; _bh.fail_steps = _bh.fail_steps + st
   elseif h == 'sfail' then _bh.sfail = _bh.sfail + 1; _bh.sfail_steps = _bh.sfail_steps + st
   else _bh.err = _bh.err + 1 end
   if t.real_storage then
      _bh.sto_tried = _bh.sto_tried + 1
      if h == 'ok' or h == 'sok' then _bh.sto_ok = _bh.sto_ok + 1; _bh.sto_ok_steps = _bh.sto_ok_steps + st end
   end
end
local _uris = {}
local _jobs = {}
-- exhausted terminals by the destination's reachability class (topology, support, in world, restock errand item)
local _cls = {}
local _examples, _ex_seen = {}, {}
AC.MAX_EXAMPLES = 8
-- per exhausted destination: count, steps, distinct workers, and its place read once (buried cell, standable
-- neighbours for the first worker, distance and height difference to that worker)
local _items, _nitems, ITEM_CAP = {}, 0, 5000
-- restock errand life per main item (read-only pass-through wrappers on the live RestockDirector): takes, give-ups,
-- failures, finishes and distinct takers, to tell an in-errand retry loop from an errand that keeps cycling
local _errl, _nerrl, ERRL_CAP = {}, 0, 5000
-- chain trace (Codex G-1179): for the first TRACE_ITEMS items that exhaust TRACE_AFTER times, an ordered bounded list
-- of take / A* start / A* terminal / give-up / failed / requeue / finish events, each with real ms and game s
local _trace, _ntrace = {}, 0
AC.TRACE_ITEMS, AC.TRACE_AFTER, AC.TRACE_EVENTS = 6, 3, 60
local _ex_count = {}
local function _trace_ev(id, text)
   local tr = id and _trace[id]
   if not tr or #tr >= AC.TRACE_EVENTS then return end
   local real_ms = -1
   pcall(function() local us = require('lib.host_clock').now_us(); if us then real_ms = math.floor(us / 1000) end end)
   local game_s = -1
   pcall(function() game_s = stonehearth.calendar:get_elapsed_time() end)
   tr[#tr + 1] = string.format('%d/%.0f %s', real_ms, game_s, text)
end
-- traced items: restock-errand main items exhausted by a worker (an entity with a job), so animals and monsters
-- (which exhaust first) do not fill the trace slots
local function _trace_maybe_start(t)
   local id = t.dst
   if not id or _trace[id] or _ntrace >= AC.TRACE_ITEMS then return end
   if not (t.job and t.job:find(':jobs:', 1, true)) then return end
   local ok, main = pcall(function()
      local inv = stonehearth.inventory:get_inventory('player_1')
      for _, d in pairs(rawget(inv, '_restock_directors') or {}) do
         for _, e in pairs(rawget(d, '_errands') or {}) do
            if e.main_item and e.main_item.get_id and e.main_item:get_id() == id then return true end
         end
      end
      return false
   end)
   if not (ok and main) then return end
   _ex_count[id] = (_ex_count[id] or 0) + 1
   if _ex_count[id] >= AC.TRACE_AFTER then _trace[id] = {}; _ntrace = _ntrace + 1 end
end
local function _errl_of(id)
   local e = _errl[id]
   if not e and _nerrl < ERRL_CAP then
      e = { takes = 0, gives = 0, fails = 0, finishes = 0, takers = {}, ntakers = 0, last_take = nil, take_gap_sum = 0, take_gap_n = 0 }
      _errl[id] = e
      _nerrl = _nerrl + 1
   end
   return e
end

local function _place(dst, wrk)
   local out = {}
   pcall(function()
      local loc = radiant.entities.get_world_grid_location(dst)
      out.loc = loc
      if not loc then return end
      out.buried = radiant.terrain.is_blocked(loc) and 1 or 0
      local n = 0
      for dy = -1, 1 do
         for dx = -1, 1 do
            for dz = -1, 1 do
               if not (dx == 0 and dz == 0) then
                  local p = _radiant.csg.Point3(loc.x + dx, loc.y + dy, loc.z + dz)
                  if radiant.terrain.is_standable(wrk, p) then n = n + 1 end
               end
            end
         end
      end
      out.stand = n
      out.self_stand = radiant.terrain.is_standable(wrk, loc) and 1 or 0
      local wl = radiant.entities.get_world_grid_location(wrk)
      if wl then
         out.dist = math.floor(math.sqrt(wl:distance_to_squared(loc)) + 0.5)
         out.dy = loc.y - wl.y
      end
   end)
   return out
end

local function _restock_main_items()
   local ids = {}
   pcall(function()
      local inv = stonehearth.inventory:get_inventory('player_1')
      for _, d in pairs(rawget(inv, '_restock_directors') or {}) do
         for _, e in pairs(rawget(d, '_errands') or {}) do
            if e.main_item and e.main_item.get_id then ids[e.main_item:get_id()] = true end
         end
      end
   end)
   return ids
end
local _errand_ids, _errand_at = {}, -1

local function _classify(t, st)
   local ok = pcall(function()
      local dst, wrk = t.dst_ent, t.wrk
      if not (dst and dst:is_valid() and wrk and wrk:is_valid()) then
         local c = _cls['invalid'] or { n = 0, steps = 0 }; _cls['invalid'] = c; c.n = c.n + 1; c.steps = c.steps + st
         return
      end
      local now = t.t0 or 0
      if now ~= _errand_at then _errand_ids = _restock_main_items(); _errand_at = now end
      local loc = radiant.entities.get_world_location(dst)
      local conn = _radiant.sim.topology.are_connected(dst, wrk) and 1 or 0
      local sup = (loc and radiant.terrain.is_supported(loc)) and 1 or 0
      local key = string.format('connected=%d supported=%d in_world=%d restock_errand=%d', conn, sup, loc and 1 or 0, _errand_ids[t.dst] and 1 or 0)
      local c = _cls[key]
      if not c then c = { n = 0, steps = 0 }; _cls[key] = c end
      c.n = c.n + 1
      c.steps = c.steps + st
      local it = _items[t.dst]
      if not it and _nitems < ITEM_CAP then
         it = { n = 0, steps = 0, workers = {}, nworkers = 0, uri = t.uri, cls = key, place = _place(dst, wrk) }
         _items[t.dst] = it
         _nitems = _nitems + 1
      end
      if it then
         it.n = it.n + 1
         it.steps = it.steps + st
         if not it.workers[t.src] then it.workers[t.src] = true; it.nworkers = it.nworkers + 1 end
      end
      if #_examples < AC.MAX_EXAMPLES and not _ex_seen[t.dst] then
         _ex_seen[t.dst] = true
         local wl = radiant.entities.get_world_location(wrk)
         _examples[#_examples + 1] = string.format('%s id=%s at=%s worker=%s(%s) at=%s from=%s %s', tostring(t.uri), tostring(t.dst), tostring(loc),
            tostring(t.job), tostring(t.src), tostring(wl), tostring(t.from), key)
      end
   end)
   if not ok then _c.probe_faults = _c.probe_faults + 1 end
end
AC.counters = _c
AC.TOP = 15
-- pathfinder plumbing and AOC's own AStarSearch / FindPathToEntity wrappers (v187 replaces add_destination), so
-- fix and control legs attribute to the same stock caller
local SKIP = { 'astar_search.lua', 'pathfinder_component.lua', 'astar_census.lua', 'v187_astar.lua', 'v130_wins.lua',
               'v784_fpecount.lua', 'v784_admit.lua', 'v784_reachbackoff.lua' }

local function _stats(k)
   local s = _src[k]
   if not s then
      s = { jobs = 0, solved = 0, exhausted = 0, early = 0, steps = 0, max_steps = 0, ex_steps = 0 }
      _src[k] = s
   end
   return s
end

-- the first frame outside the plumbing and the frame that called it: "origin < caller"
local function _origin()
   local found
   for level = 3, 18 do
      local d = debug.getinfo(level, 'Sl')
      if not d then break end
      local src = tostring(d.short_src)
      local skip = d.what == 'C' or d.what == 'tail'
      for i = 1, #SKIP do if src:find(SKIP[i], 1, true) then skip = true; break end end
      if not skip then
         local here = (src:gsub('^.*[/\\]', '')) .. ':' .. tostring(d.currentline)
         if found then return found .. ' < ' .. here end
         found = here
      end
   end
   return found or '?'
end

-- steps, open and closed node counts and the raw progress text of a native job
local function _progress(pf)
   local ok, s = pcall(function() return tostring(pf:get_progress()) end)
   if not ok then return nil end
   return tonumber(s:match('steps:%s*(%d+)')), tonumber(s:match('open:%s*(%d+)')), tonumber(s:match('closed:%s*(%d+)')), s
end
local function _steps(pf) return (_progress(pf)) end
-- exhausted jobs by whether the open set was empty (no path) or not (stopped with work left)
local _exo = { empty = 0, empty_steps = 0, left = 0, left_steps = 0, unknown = 0, samples = {},
               live_sampled = 0, live_open_left = 0, live_open_empty = 0, live_never = 0, live_samples = {} }
-- live jobs sampled every game loop while they run (the progress is reset once a job has finished)
local _live = setmetatable({}, { __mode = 'k' })   -- AStarSearch -> true
local _nlive = 0
AC.LIVE_CAP = 64

-- V-1295: what one call of AStarSearch._start_pathfinder costs on the live clock, by the kind of destination, with
-- the size of the destination's regions as the engine holds them (the engine walks them when a destination is added)
local _sc = {}
local _sc_tot = { n = 0, ms = 0, fresh = 0 }
function AC._startcost(dest, ms, fresh)
   local uri = tostring(dest:get_uri())
   local s = _sc[uri]
   if not s then
      s = { n = 0, ms = 0, max = 0, fresh = 0, rects = -1, adj_rects = -1, adj_area = -1, reg_area = -1 }
      _sc[uri] = s
   end
   s.n, s.ms = s.n + 1, s.ms + ms
   if ms > s.max then
      s.max = ms
      -- the regions of the costliest start of this kind
      pcall(function()
         local d = dest:get_component('destination')
         if not d then return end
         local reg = d:get_region()
         if reg then s.rects, s.reg_area = reg:get():get_num_rects(), reg:get():get_area() end
         local adj = d:get_adjacent()
         if adj then s.adj_rects, s.adj_area = adj:get():get_num_rects(), adj:get():get_area() end
      end)
   end
   if fresh then s.fresh = s.fresh + 1; _sc_tot.fresh = _sc_tot.fresh + 1 end
   _sc_tot.n, _sc_tot.ms = _sc_tot.n + 1, _sc_tot.ms + ms
end

-- the same count's second question: of the searches toward a delivery point, how many are the SAME search again (same
-- searcher, same start place, same destination), how the previous one ended and how long before
local _rd = { starts = 0, keys = 0, again = 0, prev_running = 0, prev_stopped = 0, prev_solved = 0, g0 = 0, g1 = 0, g2 = 0, g3 = 0, g4 = 0,
              future = 0, here = 0 }
local _rd_last = {}
function AC._delivery_start(search, dest)
   local uri = tostring(dest:get_uri())
   if not uri:find('resource_delivery', 1, true) then return end
   local now = _host:get_realtime()
   local key = tostring(search._entity:get_id()) .. '|' .. tostring(dest:get_id()) .. '|' .. tostring(search._start_location)
   _rd.starts = _rd.starts + 1
   local cur = radiant.entities.get_world_grid_location(search._entity)
   local f = search._start_location
   if cur and f and math.floor(f.x + 0.5) == cur.x and math.floor(f.y + 0.5) == cur.y and math.floor(f.z + 0.5) == cur.z then
      _rd.here = _rd.here + 1
   else
      _rd.future = _rd.future + 1
   end
   local prev = _rd_last[key]
   if prev then
      _rd.again = _rd.again + 1
      if prev.state == 'running' then _rd.prev_running = _rd.prev_running + 1
      elseif prev.state == 'solved' then _rd.prev_solved = _rd.prev_solved + 1
      else _rd.prev_stopped = _rd.prev_stopped + 1 end
      local gap = now - (prev.t_end or prev.t)
      if gap < 0.06 then _rd.g0 = _rd.g0 + 1 elseif gap < 0.5 then _rd.g1 = _rd.g1 + 1 elseif gap < 2 then _rd.g2 = _rd.g2 + 1
      elseif gap < 10 then _rd.g3 = _rd.g3 + 1 else _rd.g4 = _rd.g4 + 1 end
   else
      _rd.keys = _rd.keys + 1
   end
   local rec = { t = now, state = 'running' }
   _rd_last[key] = rec
   rawset(search, '_aoc_rd', rec)
end
function AC._delivery_end(search, how)
   local rec = rawget(search, '_aoc_rd')
   if rec and rec.state == 'running' then
      rec.state, rec.t_end = how, _host:get_realtime()
   end
end

function AC.startcost_rows()
   log:always('ASTARCENSUS DELIVERY starts=%d from_where_it_stands=%d from_a_later_place=%d distinct_searches=%d the_same_search_again=%d previous[still_running=%d stopped_unanswered=%d solved=%d] gap_since_previous_ended_s[<0.06=%d <0.5=%d <2=%d <10=%d more=%d]',
      _rd.starts, _rd.here, _rd.future, _rd.keys, _rd.again, _rd.prev_running, _rd.prev_stopped, _rd.prev_solved, _rd.g0, _rd.g1, _rd.g2, _rd.g3, _rd.g4)
   local keys = {}
   for k in pairs(_sc) do keys[#keys + 1] = k end
   table.sort(keys, function(a, b) return _sc[a].ms > _sc[b].ms end)
   log:always('ASTARCENSUS STARTCOST calls=%d fresh=%d total_ms=%d kinds=%d', _sc_tot.n, _sc_tot.fresh, math.floor(_sc_tot.ms), #keys)
   for i = 1, math.min(#keys, 14) do
      local s = _sc[keys[i]]
      log:always('ASTARCENSUS STARTKIND %s calls=%d fresh=%d ms=%d share=%.1f%% mean_us=%d max_ms=%.1f region[rects=%d area=%d] adjacent[rects=%d area=%d]',
         keys[i], s.n, s.fresh, math.floor(s.ms), _sc_tot.ms > 0 and 100 * s.ms / _sc_tot.ms or 0, math.floor(1000 * s.ms / s.n), s.max,
         s.rects, s.reg_area, s.adj_rects, s.adj_area)
   end
end

function AC.summary()
   pcall(AC.startcost_rows)
   local keys = {}
   for k in pairs(_src) do keys[#keys + 1] = k end
   table.sort(keys, function(a, b) return _src[a].steps > _src[b].steps end)
   log:always('ASTARCENSUS SUMMARY jobs=%d stopped=%d steps=%d sources=%d parse_miss=%d probe_faults=%d',
      _c.jobs, _c.stopped, _c.steps, #keys, _c.parse_miss, _c.probe_faults)
   log:always('ASTARCENSUS TERMINALS solved=%d solved_steps=%d exhausted=%d exhausted_steps=%d stopped_early=%d stopped_early_steps=%d removal_echoes=%d',
      _c.t_solved, _c.t_solved_steps, _c.t_ex, _c.t_ex_steps, _c.t_early, _c.t_early_steps, _c.echoes)
   if AC.raise then
      log:always('ASTARCENSUS RAISE method=%s value=%s applied=%s failed=%s', AC.raise.method, tostring(AC.raise.value),
         tostring(AC.raise.applied), tostring(AC.raise.failed))
   end
   for i = 1, math.min(#keys, AC.TOP) do
      local s = _src[keys[i]]
      log:always('ASTARCENSUS SRC %s jobs=%d solved=%d exhausted=%d early=%d steps=%d ex_steps=%d early_steps=%d max_steps=%d share=%.1f%%',
         keys[i], s.jobs, s.solved, s.exhausted, s.early, s.steps, s.ex_steps, s.early_steps or 0, s.max_steps, _c.steps > 0 and 100 * s.steps / _c.steps or 0)
   end
   -- repeats: an exhausted pair's later exhaustions (all but its first) and their steps, by repeat depth
   local b = { { lo = 2, n = 0, pairs = 0, steps = 0 }, { lo = 5, n = 0, pairs = 0, steps = 0 }, { lo = 20, n = 0, pairs = 0, steps = 0 } }
   local rep_n, rep_steps, first_steps, after_solve = 0, 0, 0, 0
   for _, p in pairs(_pairs) do
      first_steps = first_steps + p.first
      rep_n = rep_n + (p.n - 1)
      rep_steps = rep_steps + (p.steps - p.first)
      after_solve = after_solve + p.after_solve
      for _, x in ipairs(b) do
         if p.n >= x.lo then x.pairs = x.pairs + 1; x.n = x.n + p.n - 1; x.steps = x.steps + p.steps - p.first end
      end
   end
   log:always('ASTARCENSUS REPEATS pairs=%d capped=%d first_steps=%d repeat_n=%d repeat_steps=%d after_solve=%d ge2[pairs=%d n=%d steps=%d] ge5[pairs=%d n=%d steps=%d] ge20[pairs=%d n=%d steps=%d] same_place[n=%d steps=%d] game_gap_s[<10=%d <60=%d more=%d]',
      _npairs, _c.pairs_capped, first_steps, rep_n, rep_steps, after_solve, b[1].pairs, b[1].n, b[1].steps, b[2].pairs, b[2].n, b[2].steps, b[3].pairs, b[3].n, b[3].steps,
      _c.same_n, _c.same_steps, _c.gap10, _c.gap60, _c.gap_more)
   log:always('ASTARCENSUS REPEATDIST start_moved[d0=%d/%d d1=%d/%d d2=%d/%d d4=%d/%d d8=%d/%d more=%d/%d] dst_moved=%d real_gap_s[<1=%d <5=%d <15=%d <60=%d more=%d]',
      _c.rd_d0, _c.rds_d0, _c.rd_d1, _c.rds_d1, _c.rd_d2, _c.rds_d2, _c.rd_d4, _c.rds_d4, _c.rd_d8, _c.rds_d8, _c.rd_dmore, _c.rds_dmore,
      _c.rd_dst_moved, _c.rg_g1, _c.rg_g5, _c.rg_g15, _c.rg_g60, _c.rg_gmore)
   log:always('ASTARCENSUS SOLVEDREPEATS first_n=%d first_steps=%d repeat_n=%d repeat_steps=%d real_gap_s[<1=%d <5=%d <15=%d <60=%d] start_moved[d0=%d/%d d4=%d/%d d16=%d/%d more=%d/%d]',
      _sr.first_n, _sr.first_steps, _sr.n, _sr.steps, _sr.g1, _sr.g5, _sr.g15, _sr.g60,
      _sr.d0, _sr.sd0, _sr.d4, _sr.sd4, _sr.d16, _sr.sd16, _sr.dmore, _sr.sdmore)
   log:always('ASTARCENSUS SOLVEDSINGLE all=%d/%d first=%d/%d repeat=%d/%d repeat_lt5s=%d/%d storage[all=%d/%d repeat=%d/%d repeat_lt5s=%d/%d] multi_dest=%d other_dest=%d',
      _sr1.all_n, _sr1.all_steps, _sr1.first_n, _sr1.first_steps, _sr1.n, _sr1.steps, _sr1.g5, _sr1.g5_steps,
      _sr1.sto_all_n, _sr1.sto_all_steps, _sr1.sto_n, _sr1.sto_steps, _sr1.sto_g5, _sr1.sto_g5_steps, _sr1.multi, _sr1.other_dst)
   for i = 1, #_srex do log:always('ASTARCENSUS SREPEX %s', _srex[i]) end
   log:always('ASTARCENSUS BENDHINT tried=%d ok=%d/%d longer=%d straight_ok=%d/%d fail=%d/%d straight_fail=%d/%d err=%d us_total=%d us_per_try=%.1f storage[tried=%d ok=%d/%d]',
      _bh.tried, _bh.ok, _bh.ok_steps, _bh.longer, _bh.sok, _bh.sok_steps, _bh.fail, _bh.fail_steps, _bh.sfail, _bh.sfail_steps, _bh.err,
      _bh.us, _bh.tried > 0 and _bh.us / _bh.tried or 0, _bh.sto_tried, _bh.sto_ok, _bh.sto_ok_steps)
   for _, part in ipairs({ { 'SREPBY', _srb, 14 }, { 'SREPSRC', _srs, 8 }, { 'SREPDST', _srd, 10 } }) do
      local ks = {}
      for k in pairs(part[2]) do ks[#ks + 1] = k end
      table.sort(ks, function(x, y) return part[2][x].steps > part[2][y].steps end)
      for i = 1, math.min(#ks, part[3]) do
         log:always('ASTARCENSUS %s %s n=%d steps=%d share=%.1f%%', part[1], ks[i], part[2][ks[i]].n, part[2][ks[i]].steps,
            _c.steps > 0 and 100 * part[2][ks[i]].steps / _c.steps or 0)
      end
   end
   local ukeys = {}
   for k in pairs(_uris) do ukeys[#ukeys + 1] = k end
   table.sort(ukeys, function(x, y) return _uris[x].steps > _uris[y].steps end)
   for i = 1, math.min(#ukeys, 12) do
      local u = _uris[ukeys[i]]
      log:always('ASTARCENSUS DEST %s exhausted=%d steps=%d solved=%d', ukeys[i], u.n, u.steps, u.solved)
   end
   local jkeys = {}
   for k in pairs(_jobs) do jkeys[#jkeys + 1] = k end
   table.sort(jkeys, function(x, y) return _jobs[x].steps > _jobs[y].steps end)
   for i = 1, math.min(#jkeys, 10) do
      local j = _jobs[jkeys[i]]
      log:always('ASTARCENSUS JOB %s exhausted=%d steps=%d solved=%d', jkeys[i], j.n, j.steps, j.solved)
   end
   local ckeys = {}
   for k in pairs(_cls) do ckeys[#ckeys + 1] = k end
   table.sort(ckeys, function(x, y) return _cls[x].steps > _cls[y].steps end)
   for i = 1, #ckeys do
      log:always('ASTARCENSUS CLASS %s exhausted=%d steps=%d', ckeys[i], _cls[ckeys[i]].n, _cls[ckeys[i]].steps)
   end
   for i = 1, #_examples do log:always('ASTARCENSUS EXAMPLE %d %s', i, _examples[i]) end
   -- the destinations that cost the most exhausted steps, with their place
   local ikeys = {}
   for k in pairs(_items) do ikeys[#ikeys + 1] = k end
   table.sort(ikeys, function(x, y) return _items[x].steps > _items[y].steps end)
   local buried, nostand, total = 0, 0, 0
   for _, k in ipairs(ikeys) do
      local it = _items[k]
      total = total + it.steps
      if it.place.buried == 1 then buried = buried + it.steps end
      if it.place.stand == 0 then nostand = nostand + it.steps end
   end
   log:always('ASTARCENSUS ITEMS items=%d steps=%d buried_steps=%d no_standable_neighbour_steps=%d', #ikeys, total, buried, nostand)
   for id, tr in pairs(_trace) do
      for k = 1, #tr, 6 do
         log:always('ASTARCENSUS TRACE id=%s %d-%d %s', tostring(id), k, math.min(#tr, k + 5), table.concat(tr, ' ; ', k, math.min(#tr, k + 5)))
      end
   end
   log:always('ASTARCENSUS OPENSET exhausted_open_empty=%d steps=%d exhausted_open_left=%d steps=%d unknown=%d',
      _exo.empty, _exo.empty_steps, _exo.left, _exo.left_steps, _exo.unknown)
   log:always('ASTARCENSUS LIVE exhausted_sampled=%d last_open_left=%d last_open_empty=%d never_sampled=%d',
      _exo.live_sampled, _exo.live_open_left, _exo.live_open_empty, _exo.live_never)
   for i = 1, #_exo.live_samples do log:always('ASTARCENSUS LIVESAMPLE %d %s', i, _exo.live_samples[i]) end
   for i = 1, #_exo.samples do log:always('ASTARCENSUS PROGRESS %d %s', i, _exo.samples[i]) end
   for i = 1, math.min(#ikeys, 20) do
      local it, pl = _items[ikeys[i]], _items[ikeys[i]].place
      log:always('ASTARCENSUS ITEM %s id=%s at=%s exhausted=%d steps=%d workers=%d buried=%s standable_neighbours=%s self_standable=%s dist=%s dy=%s %s',
         tostring(it.uri), tostring(ikeys[i]), tostring(pl.loc), it.n, it.steps, it.nworkers, tostring(pl.buried), tostring(pl.stand),
         tostring(pl.self_stand), tostring(pl.dist), tostring(pl.dy), tostring(it.cls))
      local e = _errl[ikeys[i]]
      if e then
         log:always('ASTARCENSUS ERRANDLIFE id=%s exhausted=%d takes=%d takers=%d gives=%d fails=%d finishes=%d exhausted_per_take=%.1f mean_take_gap_game_s=%s',
            tostring(ikeys[i]), it.n, e.takes, e.ntakers, e.gives, e.fails, e.finishes, e.takes > 0 and it.n / e.takes or -1,
            e.take_gap_n > 0 and string.format('%.1f', e.take_gap_sum / e.take_gap_n) or 'n/a')
      end
   end
end

local function _book_pair(t, st, exhausted)
   local key = tostring(t.src) .. ':' .. tostring(t.dst)
   local p = _pairs[key]
   if exhausted then
      if not p then
         if _npairs >= PAIR_CAP then _c.pairs_capped = _c.pairs_capped + 1; return end
         p = { n = 0, steps = 0, first = st, after_solve = 0 }
         _pairs[key] = p
         _npairs = _npairs + 1
      end
      p.n = p.n + 1
      p.steps = p.steps + st
      if p.solved_since then p.after_solve = p.after_solve + 1; p.solved_since = nil end
      -- same start point and same destination position as this pair's previous exhaustion
      local where = tostring(t.from) .. '>' .. tostring(t.to)
      if p.n > 1 and p.where == where then _c.same_n = _c.same_n + 1; _c.same_steps = _c.same_steps + st end
      if p.n > 1 and p.last_t and t.t0 then
         local gap = t.t0 - p.last_t
         if gap < 10 then _c.gap10 = _c.gap10 + 1 elseif gap < 60 then _c.gap60 = _c.gap60 + 1 else _c.gap_more = _c.gap_more + 1 end
      end
      p.where, p.last_t = where, t.t0
      -- how far the start moved since this pair's previous exhaustion toward the same destination cell, and the real
      -- time between them (V-784's memo only waits out an exact start cell)
      pcall(function()
         local f, now = t.from, radiant.get_realtime()
         local tokey = tostring(t.to)
         if p.n > 1 and p.fx and f and t.to then
            if p.tokey ~= tokey then
               _c.rd_dst_moved = _c.rd_dst_moved + 1
            else
               local d = math.max(math.abs(f.x - p.fx), math.abs(f.y - p.fy), math.abs(f.z - p.fz))
               local k = (d == 0 and 'd0') or (d <= 1 and 'd1') or (d <= 2 and 'd2') or (d <= 4 and 'd4') or (d <= 8 and 'd8') or 'dmore'
               _c['rd_' .. k] = _c['rd_' .. k] + 1
               _c['rds_' .. k] = _c['rds_' .. k] + st
               local g = now - p.last_rt
               local gk = (g < 1 and 'g1') or (g < 5 and 'g5') or (g < 15 and 'g15') or (g < 60 and 'g60') or 'gmore'
               _c['rg_' .. gk] = _c['rg_' .. gk] + 1
            end
         end
         if f then p.fx, p.fy, p.fz = f.x, f.y, f.z end
         p.tokey, p.last_rt = tokey, now
      end)
   elseif p then
      p.solved_since = true
   end
   -- solved again: the same searcher solved toward the same destination cell less than a minute (real time) ago with
   -- no exhaustion in between, i.e. a path that was found and is asked for again (by how far the start moved)
   pcall(function()
      local s = _sp[key]
      if exhausted then
         if s then s.rt = nil end
         return
      end
      if not s then
         if _nsp >= PAIR_CAP then return end
         s = {}
         _sp[key] = s
         _nsp = _nsp + 1
      end
      local now, f, tokey = radiant.get_realtime(), t.from, tostring(t.to)
      if s.rt and now - s.rt < 60 and s.tokey == tokey then
         local g = now - s.rt
         _sr.n = _sr.n + 1
         _sr.steps = _sr.steps + st
         if t.ndest == 1 and t.real ~= nil and t.real == t.dst then
            _sr1.n = _sr1.n + 1
            _sr1.steps = _sr1.steps + st
            if g < 5 then _sr1.g5 = _sr1.g5 + 1; _sr1.g5_steps = _sr1.g5_steps + st end
            if #_srex < AC.SREP_EXAMPLES and st >= 200 then
               pcall(function()
                  local w = t.wrk
                  _srex[#_srex + 1] = string.format('who=%s:%s job=%s doing=%s dst=%s:%s from=%s gap_s=%.1f steps=%d src=%s',
                     tostring(t.src), tostring(w and w:get_uri()), tostring(t.job), tostring(t.status), tostring(t.dst), tostring(t.uri),
                     tostring(f), g, st, tostring(t.k))
               end)
            end
            if t.real_storage then
               _sr1.sto_n = _sr1.sto_n + 1
               _sr1.sto_steps = _sr1.sto_steps + st
               if g < 5 then _sr1.sto_g5 = _sr1.sto_g5 + 1; _sr1.sto_g5_steps = _sr1.sto_g5_steps + st end
            end
         end
         local gk = (g < 1 and 'g1') or (g < 5 and 'g5') or (g < 15 and 'g15') or 'g60'
         _sr[gk] = _sr[gk] + 1
         if f and s.fx then
            local d = math.max(math.abs(f.x - s.fx), math.abs(f.y - s.fy), math.abs(f.z - s.fz))
            local dk = (d == 0 and 'd0') or (d <= 4 and 'd4') or (d <= 16 and 'd16') or 'dmore'
            _sr[dk] = _sr[dk] + 1
            _sr['s' .. dk] = _sr['s' .. dk] + st
         end
         -- who asks again: by what the searcher is doing, by the asking code and by the kind of destination
         local function tally(map, k)
            local b = map[k]
            if not b then
               if _srkeys >= 600 then return end
               _srkeys = _srkeys + 1
               b = { n = 0, steps = 0 }
               map[k] = b
            end
            b.n = b.n + 1
            b.steps = b.steps + st
         end
         tally(_srb, string.format('doing=%s asks=%s moving=%s', tostring(t.status), t.here and 'from_where_it_stands' or 'from_a_place_ahead', tostring(t.walk)))
         tally(_srs, tostring(t.k))
         tally(_srd, tostring(t.uri))
      else
         _sr.first_n = _sr.first_n + 1
         _sr.first_steps = _sr.first_steps + st
         if t.ndest == 1 and t.real ~= nil and t.real == t.dst then
            _sr1.first_n = _sr1.first_n + 1
            _sr1.first_steps = _sr1.first_steps + st
         end
      end
      s.rt, s.tokey = now, tokey
      if f then s.fx, s.fy, s.fz = f.x, f.y, f.z end
   end)
   local u = _uris[t.uri or '?']
   if not u then u = { n = 0, steps = 0, solved = 0 }; _uris[t.uri or '?'] = u end
   if exhausted then u.n = u.n + 1; u.steps = u.steps + st else u.solved = u.solved + 1 end
   local j = _jobs[t.job or '?']
   if not j then j = { n = 0, steps = 0, solved = 0 }; _jobs[t.job or '?'] = j end
   if exhausted then j.n = j.n + 1; j.steps = j.steps + st else j.solved = j.solved + 1 end
   if exhausted then _classify(t, st) end
end

function AC.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('astar_census', false) ~= true then
      log:always('PATCH astar_census SKIPPED (default off)')
      return
   end
   local ok, err = pcall(function()
      assert(not MPGate.latched(), 'multiplayer latched')
      local AS = radiant.mods.require('stonehearth.components.pathfinder.astar_search')
      assert(type(AS) == 'table', 'AStarSearch missing')
      local o_start, o_solved, o_ex, o_stop = rawget(AS, '_start_pathfinder'), rawget(AS, '_on_solved'), rawget(AS, '_on_exhausted'), rawget(AS, '_stop_pathfinder')
      assert(type(o_start) == 'function' and type(o_solved) == 'function' and type(o_ex) == 'function' and type(o_stop) == 'function', 'AStarSearch shape')
      rawset(AS, '_start_pathfinder', function(self, dest)
         local fresh = rawget(self, '_pathfinder') == nil
         local c0 = _host:get_realtime()
         local r = o_start(self, dest)
         pcall(AC._startcost, dest, (_host:get_realtime() - c0) * 1000, fresh)
         if fresh then pcall(AC._delivery_start, self, dest) end
         if fresh and rawget(self, '_pathfinder') ~= nil then
            local okb = pcall(function()
               local k = _origin()
               self._aoc_ac = { k = k, state = 'running' }
               _c.jobs = _c.jobs + 1
               _stats(k).jobs = _stats(k).jobs + 1
            end)
            local t = rawget(self, '_aoc_ac')
            if not okb then _c.probe_faults = _c.probe_faults + 1 end
            if t and _nlive < AC.LIVE_CAP then
               _live[self] = true
               _nlive = _nlive + 1
            end
            if t then
               -- optional detail, each read on its own so one unreadable field never drops the job
               local function opt(f) local ok, v = pcall(f); return ok and v or nil end
               t.src = opt(function() return self._entity:get_id() end)
               t.dst = opt(function() return dest:get_id() end)
               t.wrk, t.dst_ent = self._entity, dest
               t.uri = opt(function() return dest:get_uri() end)
               t.from = self._start_location
               t.to = opt(function() return radiant.entities.get_world_grid_location(dest) end)
               t.t0 = opt(function() return stonehearth.calendar:get_elapsed_time() end)
               t.job = opt(function()
                  local jc = self._entity:get_component('stonehearth:job')
                  return tostring((jc and jc:get_job_uri()) or self._entity:get_uri())
               end) or '?'
               t.jid = opt(function() return rawget(self, '_pathfinder'):get_id() end)
               -- V-1137: what the searcher is doing while it asks (its status text), whether it asks from the cell it
               -- stands on or from a place it will be at, and whether it is on its way somewhere
               t.status = opt(function()
                  local aic = self._entity:get_component('stonehearth:ai')
                  local k = aic and aic:get_status_text_key() or ''
                  return (tostring(k):gsub('^.*[%.:]', ''))
               end) or '?'
               if t.status == '' then t.status = 'none' end
               t.here = opt(function()
                  local cur, f = radiant.entities.get_world_grid_location(self._entity), self._start_location
                  return (cur and f and math.floor(f.x + 0.5) == cur.x and math.floor(f.y + 0.5) == cur.y and math.floor(f.z + 0.5) == cur.z) and 1 or 0
               end) == 1
               t.walk = opt(function()
                  local pc = self._entity:get_component('stonehearth:pathfinder')
                  if not pc then return 'still' end
                  local pts = pc:get_current_path()
                  if type(pts) == 'table' and #pts >= 2 and t.to then
                     local last = pts[#pts]
                     if math.max(math.abs(last.x - t.to.x), math.abs(last.y - t.to.y), math.abs(last.z - t.to.z)) <= 3 then return 'walking_to_it' end
                     return 'walking_elsewhere'
                  end
                  return pc:get_mover() ~= nil and 'walking' or 'still'
               end) or 'still'
               if t.dst and _trace[t.dst] then
                  _trace_ev(t.dst, string.format('astar_start w=%s job=%s from=%s', tostring(t.src), tostring(t.jid), tostring(t.from)))
               end
            end
         end
         return r
      end)
      rawset(AS, '_on_solved', function(self, path)
         pcall(AC._delivery_end, self, 'solved')
         local t = rawget(self, '_aoc_ac')
         if t and t.state == 'running' then
            pcall(function()
               local n = 0
               for _ in pairs(self._destinations) do n = n + 1 end
               t.ndest = n
               local d = path:get_destination()
               t.real = d and d:get_id()
               t.real_storage = d ~= nil and d:get_component('stonehearth:storage') ~= nil
            end)
            if t.ndest == 1 and t.real ~= nil and t.real == t.dst then pcall(AC._bend, self, t, path) end
         end
         if t and t.state == 'running' then t.state = 'solved' end
         return o_solved(self, path)
      end)
      rawset(AS, '_on_exhausted', function(self, ...)
         local t = rawget(self, '_aoc_ac')
         -- The engine also calls this from inside the removal of a search's last destination (stock
         -- remove_destination :78, after the caller's callbacks were taken out at :72-75): every solved or stopped
         -- search ends with such a call. Until 2026-11-14 the census took that for an exhaustion, so a search that was
         -- stopped before it finished counted as one that found no way. An exhaustion is a call somebody listens for.
         local heard = false
         pcall(function()
            for _, info in pairs(self._destinations) do
               if type(info.exhausted_cbs) == 'table' and next(info.exhausted_cbs) ~= nil then heard = true; break end
            end
         end)
         if not heard then _c.echoes = _c.echoes + 1 end
         if heard and t and t.state == 'running' then t.state = 'exhausted' end
         return o_ex(self, ...)
      end)
      rawset(AS, '_stop_pathfinder', function(self, ...)
         pcall(AC._delivery_end, self, 'stopped')
         local t = rawget(self, '_aoc_ac')
         local pf = rawget(self, '_pathfinder')
         if t and pf then
            local okp = pcall(function()
               local st, open, closed, raw = _progress(pf)
               if _live[self] then _live[self] = nil; _nlive = _nlive - 1 end
               if t.state == 'exhausted' and t.lp then
                  _exo.live_sampled = _exo.live_sampled + 1
                  if (t.lp.open or 0) > 0 then _exo.live_open_left = _exo.live_open_left + 1 else _exo.live_open_empty = _exo.live_open_empty + 1 end
                  if #_exo.live_samples < 8 and (t.lp.steps or 0) > 1000 then
                     _exo.live_samples[#_exo.live_samples + 1] = string.format('%s final_steps=%s last_sample[%s]', tostring(t.uri), tostring(st), tostring(t.lp.raw))
                  end
               elseif t.state == 'exhausted' then
                  _exo.live_never = _exo.live_never + 1
               end
               if t.state == 'exhausted' then
                  if open == nil then _exo.unknown = _exo.unknown + 1
                  elseif open == 0 then _exo.empty = _exo.empty + 1; _exo.empty_steps = _exo.empty_steps + (st or 0)
                  else _exo.left = _exo.left + 1; _exo.left_steps = _exo.left_steps + (st or 0) end
                  if #_exo.samples < 6 and (st or 0) > 2000 then _exo.samples[#_exo.samples + 1] = tostring(t.uri) .. ' :: ' .. tostring(raw) end
               end
               local s = _stats(t.k)
               _c.stopped = _c.stopped + 1
               if st == nil then _c.parse_miss = _c.parse_miss + 1; st = 0 end
               _c.steps = _c.steps + st
               s.steps = s.steps + st
               if st > s.max_steps then s.max_steps = st end
               if t.state == 'exhausted' then _trace_maybe_start(t) end
               if t.dst and _trace[t.dst] then
                  _trace_ev(t.dst, string.format('astar_%s w=%s job=%s steps=%s', tostring(t.state), tostring(t.src), tostring(t.jid), tostring(st)))
               end
               if t.state == 'solved' then
                  s.solved = s.solved + 1; _c.t_solved = _c.t_solved + 1; _c.t_solved_steps = _c.t_solved_steps + st
                  pcall(_book_hint, t, st)
                  if t.ndest == 1 and t.real ~= nil and t.real == t.dst then
                     _sr1.all_n = _sr1.all_n + 1; _sr1.all_steps = _sr1.all_steps + st
                     if t.real_storage then _sr1.sto_all_n = _sr1.sto_all_n + 1; _sr1.sto_all_steps = _sr1.sto_all_steps + st end
                  elseif t.ndest ~= nil and t.ndest > 1 then _sr1.multi = _sr1.multi + 1
                  elseif t.real ~= nil then _sr1.other_dst = _sr1.other_dst + 1 end
                  _book_pair(t, st, false)
               elseif t.state == 'exhausted' then
                  s.exhausted = s.exhausted + 1; s.ex_steps = s.ex_steps + st
                  _c.t_ex = _c.t_ex + 1; _c.t_ex_steps = _c.t_ex_steps + st
                  _book_pair(t, st, true)
               else
                  -- stopped before a terminal: the asker stopped thinking, moved on or restarted from a new place
                  s.early = s.early + 1; s.early_steps = (s.early_steps or 0) + st
                  _c.t_early = _c.t_early + 1; _c.t_early_steps = _c.t_early_steps + st
               end
            end)
            if not okp then _c.probe_faults = _c.probe_faults + 1 end
            self._aoc_ac = nil
         end
         return o_stop(self, ...)
      end)
      AC._reporter = radiant.set_realtime_interval('astar census', 60000, AC.summary)
      -- one more dump when a benchmark window ends, so two legs are read at the same point of their runs
      pcall(function()
         if radiant.util.get_config('benchmark', false) == true then
            radiant.events.listen_once(radiant, 'aoc:benchmark:complete', function() pcall(AC.summary) end)
         end
      end)
      pcall(function() require('lib.host_clock').certify() end)   -- real ms in the chain trace
      -- restock errand life (ACE only): pass-through wrappers that read the errand's main item; results unchanged
      pcall(function()
         if rawget(_G, 'stonehearth_ace') == nil then return end
         local RD = radiant.mods.require('stonehearth.services.server.inventory.restock_director')
         if type(RD) ~= 'table' or rawget(RD, '_aoc_astar_census') then return end
         RD._aoc_astar_census = true
         local function main_id(self, errand_id)
            local e = self._errands and self._errands[errand_id]
            return e and e.main_item and e.main_item:is_valid() and e.main_item:get_id() or nil
         end
         local o_take, o_give, o_fail, o_finish = RD.take_errand_to_consider, RD.give_up_on_errand, RD._on_errand_failed, RD.finish_errand
         RD.take_errand_to_consider = function(self, entity, ...)
            local errand_id, errand, score = o_take(self, entity, ...)
            if errand_id then
               pcall(function()
                  local id = errand.main_item:get_id()
                  local l = _errl_of(id)
                  if not l then return end
                  l.takes = l.takes + 1
                  local wid = entity:get_id()
                  if not l.takers[wid] then l.takers[wid] = true; l.ntakers = l.ntakers + 1 end
                  local now = stonehearth.calendar:get_elapsed_time()
                  if l.last_take then l.take_gap_sum = l.take_gap_sum + (now - l.last_take); l.take_gap_n = l.take_gap_n + 1 end
                  l.last_take = now
                  _trace_ev(id, string.format('take w=%s errand=%s', tostring(wid), tostring(errand_id)))
               end)
            end
            return errand_id, errand, score
         end
         RD.give_up_on_errand = function(self, entity, errand_id, ...)
            pcall(function()
               local id = main_id(self, errand_id); local l = id and _errl_of(id); if l then l.gives = l.gives + 1 end
               _trace_ev(id, string.format('give_up w=%s errand=%s', tostring(entity and entity:get_id()), tostring(errand_id)))
            end)
            return o_give(self, entity, errand_id, ...)
         end
         RD._on_errand_failed = function(self, errand_id, ...)
            pcall(function()
               local id = main_id(self, errand_id); local l = id and _errl_of(id); if l then l.fails = l.fails + 1 end
               local e = self._errands and self._errands[errand_id]
               _trace_ev(id, string.format('errand_failed errand=%s executor=%s', tostring(errand_id), tostring(e and e.executor and e.executor:get_id())))
            end)
            return o_fail(self, errand_id, ...)
         end
         RD.finish_errand = function(self, entity, errand_id, ...)
            pcall(function()
               local id = main_id(self, errand_id); local l = id and _errl_of(id); if l then l.finishes = l.finishes + 1 end
               _trace_ev(id, string.format('finish w=%s errand=%s', tostring(entity and entity:get_id()), tostring(errand_id)))
            end)
            return o_finish(self, entity, errand_id, ...)
         end
         -- requeue steps for traced items: failed -> reconsider, reconsider -> restockable
         local o_f2r, o_r2q = RD._transfer_failed_items_into_reconsider_queues, RD._transfer_reconsider_items_into_restockable_queue
         if type(o_f2r) == 'function' then
            RD._transfer_failed_items_into_reconsider_queues = function(self, ...)
               local moved = {}
               pcall(function() for id in pairs(_trace) do if self._failed_items and self._failed_items[id] then moved[#moved + 1] = id end end end)
               local r = o_f2r(self, ...)
               for _, id in ipairs(moved) do pcall(_trace_ev, id, 'requeue failed->reconsider') end
               return r
            end
         end
         if type(o_r2q) == 'function' then
            RD._transfer_reconsider_items_into_restockable_queue = function(self, reconsider, restockable, ...)
               local before = {}
               pcall(function() for id in pairs(_trace) do if self._reconsidering_items and self._reconsidering_items[id] then before[id] = true end end end)
               local r = o_r2q(self, reconsider, restockable, ...)
               pcall(function()
                  for id in pairs(before) do
                     if not (self._reconsidering_items and self._reconsidering_items[id]) then _trace_ev(id, 'requeue reconsider->restockable') end
                  end
               end)
               return r
            end
         end
      end)
      -- experiment knob (harness only, default off): raise one native A* limit on every new job to find which limit
      -- ends the long searches. astar_census_raise = 'steps' (set_max_steps) or 'distance' (set_max_distance)
      local raise = radiant.util.get_config('astar_census_raise', '')
      if raise == 'steps' or raise == 'distance' then
         local value = tonumber(radiant.util.get_config('astar_census_raise_value', 100000)) or 100000
         local orig_create = _radiant.sim.create_astar_path_finder
         local method = raise == 'steps' and 'set_max_steps' or 'set_max_distance'
         local applied, failed = 0, 0
         AC.raise = { method = method, value = value }
         rawset(_radiant.sim, 'create_astar_path_finder', function(...)
            local pf = orig_create(...)
            local okr = pcall(function() pf[method](pf, value) end)
            if okr then applied = applied + 1 else failed = failed + 1 end
            AC.raise.applied, AC.raise.failed = applied, failed
            return pf
         end)
         log:always('ASTARCENSUS RAISE armed method=%s value=%s', method, tostring(value))
      end
      -- live progress of running jobs (bounded set): the last non-reset sample before a terminal
      AC._sampler = radiant.on_game_loop('astar census live sample', function()
         local n = 0
         for _ in pairs(_live) do n = n + 1 end
         _nlive = n   -- a collected search drops out of the weak table without a stop
         for search in pairs(_live) do
            local t, pf = rawget(search, '_aoc_ac'), rawget(search, '_pathfinder')
            if t and pf then
               local st, open, closed, raw = _progress(pf)
               if st and (st > 0 or open and open > 0) then t.lp = { steps = st, open = open, closed = closed, raw = raw } end
            end
         end
      end)
   end)
   log:always('PATCH astar_census %s', ok and 'INSTALLED (read-only: managed A* jobs booked to their source with native steps; default off)'
      or ('SKIPPED err=' .. tostring(err)))
end

return AC
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 88736642
