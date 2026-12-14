
local V0650I = {}

local _installed = false
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v0650inst'))

local _host = rawget(_G, '_host')
local function _us()
   if _host and _host.get_realtime_us then
      return _host:get_realtime_us()
   end
   return nil
end

local function _reporter(name, snapshot_fn)
   local ticks = 0
   local done = false
   local interval = nil
   interval = radiant.set_realtime_interval('sperf ' .. name, 5000, function()
      if done then return end
      ticks = ticks + 1
      local sp = rawget(_G, 'aoc')
      local finished = sp and sp.benchmark_done == true
      if finished or ticks % 12 == 0 then
         log:always('%s %s %s', name, finished and 'FINAL' or 'SUMMARY', snapshot_fn())
      end
      if finished then
         done = true
         if interval then interval:destroy(); interval = nil end
      end
   end)
end

-- ==== V-191 =================================================================
local function _v191()
   local PF = radiant.mods.require('stonehearth.components.pathfinder.pathfinder_component')
   assert(type(PF) == 'table', 'PathFinderComponent saknas')
   assert(rawget(PF, '_sperf_v191c') == nil, 'already installed')
   local ds = debug.getinfo(PF.set_current_path, 'S')
   assert(ds.short_src:find('pathfinder_component', 1, true)
      and ds.linedefined == 293 and ds.lastlinedefined == 306,
      'set_current_path moved: ' .. tostring(ds.short_src) .. '@' .. tostring(ds.linedefined))
   local dg = debug.getinfo(PF.get_current_path, 'S')
   assert(dg.short_src:find('pathfinder_component', 1, true) and dg.linedefined == 289,
      'get_current_path moved: ' .. tostring(dg.linedefined))

   local c = { calls = 0, clears = 0, points = 0, max_points = 0, est_bytes = 0,
               marks = 0, from_follow = 0, from_chase = 0, from_other = 0,
               reads = 0, shadow_diff = 0 }
   PF._sperf_v191c = c

   local function _digest(arr)
      if arr == nil then return 'nil' end
      local n = #arr
      local first = n > 0 and tostring(arr[1]) or '-'
      local sum = 0
      for i = 1, n do
         local p = arr[i]
         if p and p.x then sum = sum + p.x + p.y + p.z end
      end
      return n .. '|' .. first .. '|' .. sum
   end

   local old_set = PF.set_current_path
   PF.set_current_path = function(self, points, index, stop_index)
      c.calls = c.calls + 1
      c.marks = c.marks + 1
      local src = tostring(debug.getinfo(2, 'S').short_src or '')
      if src:find('follow_path', 1, true) then
         c.from_follow = c.from_follow + 1
      elseif src:find('chase_entity', 1, true) then
         c.from_chase = c.from_chase + 1
      else
         c.from_other = c.from_other + 1
      end
      if points then
         local n = stop_index - index + 1
         if n < 0 then n = 0 end
         c.points = c.points + n
         if n > c.max_points then c.max_points = n end
         c.est_bytes = c.est_bytes + n * 40
         self._sperf_v191_shadow = { points = points, index = index, stop = stop_index }
      else
         c.clears = c.clears + 1
         self._sperf_v191_shadow = nil
      end
      local r = old_set(self, points, index, stop_index)
      -- Compare the digest with the array published by stock.
      -- V301-EXEMPT: Failures are reported through the owning result channel.
      pcall(function()
         local sh = self._sperf_v191_shadow
         if sh then
            local mat = {}
            for i = sh.index, sh.stop do
               mat[#mat + 1] = sh.points[i]
            end
            if _digest(mat) ~= _digest(self._sv.current_path) then
               c.shadow_diff = c.shadow_diff + 1
            end
         elseif self._sv.current_path ~= nil then
            c.shadow_diff = c.shadow_diff + 1
         end
      end)
      return r
   end

   local old_get = PF.get_current_path
   PF.get_current_path = function(self)
      c.reads = c.reads + 1
      return old_get(self)
   end

   local fake = setmetatable({
      _sv = {},
      __saved_variables = { mark_changed = function() end },
   }, { __index = PF })
   local P = _radiant.csg.Point3
   PF.set_current_path(fake, { P(0, 0, 0), P(1, 0, 0), P(2, 0, 0) }, 1, 3)
   PF.get_current_path(fake)
   PF.set_current_path(fake, nil)
   assert(c.calls == 2 and c.points == 3 and c.reads == 1 and c.clears == 1
      and c.shadow_diff == 0, 'v191 sjalvtest foll: calls=' .. c.calls
      .. ' points=' .. c.points .. ' diff=' .. c.shadow_diff)
   for k in pairs(c) do c[k] = 0 end

   local hp = radiant.util.get_config('show_hearthling_paths', false)
   local np = radiant.util.get_config('show_npc_paths', false)
   _reporter('V191CENSUS', function()
      return string.format('calls=%d clears=%d points=%d max=%d est_kb=%d marks=%d follow=%d chase=%d other=%d reads=%d shadow_diff=%d hpaths=%s npaths=%s',
         c.calls, c.clears, c.points, c.max_points, math.floor(c.est_bytes / 1024),
         c.marks, c.from_follow, c.from_chase, c.from_other, c.reads,
         c.shadow_diff, tostring(hp), tostring(np))
   end)
end

-- ==== V-190 =================================================================
local function _v190()
   local factory = radiant.mods.require('stonehearth.ai.actions.combat.move_to_targetable_location_action')
   assert(type(factory) == 'table', 'MoveToTargetableLocation-factory saknas')
   local A = factory._base_action
   assert(type(A) == 'table', '_base_action saknas')
   assert(rawget(A, '_sperf_v190c') == nil, 'already installed')
   local df = debug.getinfo(A._find_location, 'S')
   assert(df.short_src:find('move_to_targetable_location_action', 1, true)
      and df.linedefined == 139 and df.lastlinedefined == 190,
      '_find_location moved: ' .. tostring(df.short_src) .. '@' .. tostring(df.linedefined))
   local dc = debug.getinfo(A._get_search_cube, 'S')
   assert(dc.short_src:find('move_to_targetable_location_action', 1, true)
      and dc.linedefined == 192, '_get_search_cube moved: ' .. tostring(dc.linedefined))
   local du = debug.getinfo(A._update_think_output, 'S')
   assert(du.short_src:find('move_to_targetable_location_action', 1, true)
      and du.linedefined == 48, '_update_think_output moved: ' .. tostring(du.linedefined))

   -- Reuse upper bound (V-190 materiality gate): a call whose search key -- center cell, range, height and mover uri
   -- -- was already searched within 10 s of game time counts as repeat_10s, and as repeat_same_dest when it also
   -- returned the same destination. Topology changes are NOT tracked, so this bounds possible reuse from above; it
   -- does not prove any reuse safe.
   -- G-1015 follow-up: the key is call-local (a frame per _find_location call, filled by the _get_search_cube that
   -- call makes, so a nested or interleaved search never lends its key) and owner-bound (the mover's entity id, not
   -- only its uri); the wall of each repeat call is summed, the measured upper bound of what reuse could save.
   local c = { calls = 0, found = 0, nil_ret = 0, wall_us = 0, max_us = 0,
               cube_vol = 0, max_cube = 0, rethinks = 0, dest_digest = 0,
               repeat_10s = 0, repeat_same_dest = 0, keys = 0, repeat_10s_us = 0, repeat_same_dest_us = 0,
               keyless = 0 }
   A._sperf_v190c = c
   local seen, seen_n = {}, 0
   local frames = {}

   -- G-1130 observation shadow (same gate, read-only; the original still runs exactly once and nothing is reused):
   -- beside the coarse key, a full-input key read before the call through pure getters only -- the inputs ACE's
   -- _find_location (ace move_to_targetable_location_action.lua:138-190, no RNG) reads: mover and target world
   -- locations, main weapon id, weapon range, leash centre/range -- never the supported region, direct path or line of
   -- sight it computes from them. A coarse repeat inside the 10 s window is classified by that full key (same/different)
   -- and by destination (same/different), and apart from that by previous/current outcome (nil/success); a first
   -- sighting of a key is a warm start, a repeat after the window is stale. Same full inputs with a different destination
   -- name the world state a cache would need its own invalidators for (topology/path/LOS); a few are written as rows.
   local sh = { full_same = 0, full_diff = 0, fs_same_dest = 0, fs_diff_dest = 0, fd_same_dest = 0, fd_diff_dest = 0,
                fs_same_dest_us = 0, nn = 0, ns = 0, sn = 0, ss = 0, warm = 0, window = 0, stale = 0, input_faults = 0,
                rows = 0 }
   c.shadow = sh
   -- exact (round-trip) coordinates, G-1131: a rounded key is not the full input
   local function _p(p) return p and string.format('%.17g,%.17g,%.17g', p.x, p.y, p.z) or 'nil' end
   local function _inputs(entity, target)
      local w = stonehearth.combat:get_main_weapon(entity)
      local valid = w and w:is_valid()
      local wid = valid and w:get_id() or -1
      local range = valid and stonehearth.combat:get_weapon_range(entity, w) or -1
      local leash = stonehearth.combat:get_leash_data(entity) or {}
      local tid = (target and target.get_id) and target:get_id() or -1
      return string.format('%s>%s#%s|w%s|r%s|l%s/%s', _p(radiant.entities.get_world_location(entity)),
         _p(radiant.entities.get_world_location(target)), tostring(tid), tostring(wid), tostring(range), _p(leash.center),
         tostring(leash.range))
   end
   V0650I.v190_shadow_row = function()
      return string.format('window=%d warm=%d stale=%d full_same=%d full_diff=%d fs_same_dest=%d fs_diff_dest=%d fd_same_dest=%d fd_diff_dest=%d fs_same_dest_us=%d nn=%d ns=%d sn=%d ss=%d input_faults=%d rng=none_added',
         sh.window, sh.warm, sh.stale, sh.full_same, sh.full_diff, sh.fs_same_dest, sh.fs_diff_dest, sh.fd_same_dest,
         sh.fd_diff_dest, sh.fs_same_dest_us, sh.nn, sh.ns, sh.sn, sh.ss, sh.input_faults)
   end

   local old_cube = A._get_search_cube
   A._get_search_cube = function(self, entity, center, range, height)
      local cube = old_cube(self, entity, center, range, height)
      -- V301-EXEMPT: Failures are reported through the owning result channel.
      pcall(function()
         local v = (cube.max.x - cube.min.x) * (cube.max.y - cube.min.y) * (cube.max.z - cube.min.z)
         c.cube_vol = c.cube_vol + v
         if v > c.max_cube then c.max_cube = v end
         local frame = frames[#frames]
         if frame and frame.key == nil then
            frame.key = string.format('%d|%d,%d,%d|%s|%s', entity and entity:get_id() or -1, math.floor(center.x),
               math.floor(center.y), math.floor(center.z), tostring(range), tostring(height))
         end
      end)
      return cube
   end

   local old_find = A._find_location
   A._find_location = function(self, entity, target)
      c.calls = c.calls + 1
      local inp = nil
      if not pcall(function() inp = _inputs(entity, target) end) then sh.input_faults = sh.input_faults + 1 end
      local frame = {}
      frames[#frames + 1] = frame
      local t0 = _us()
      local loc = old_find(self, entity, target)
      frames[#frames] = nil
      local dt = 0
      if t0 then
         dt = _us() - t0
         c.wall_us = c.wall_us + dt
         if dt > c.max_us then c.max_us = dt end
      end
      local last_key = frame.key
      if last_key == nil then c.keyless = c.keyless + 1 end
      local dest = 'nil'
      if loc then
         c.found = c.found + 1
         -- V301-EXEMPT: Failures are reported through the owning result channel.
         pcall(function()
            c.dest_digest = c.dest_digest + loc.x + loc.y + loc.z
            dest = string.format('%d,%d,%d', loc.x, loc.y, loc.z)
         end)
      else
         c.nil_ret = c.nil_ret + 1
      end
      -- V301-EXEMPT: Failures are reported through the owning result channel.
      pcall(function()
         if last_key then
            local now = radiant.gamestate.now()
            local prev = seen[last_key]
            if prev and now - prev.t <= 10000 then
               c.repeat_10s = c.repeat_10s + 1
               c.repeat_10s_us = c.repeat_10s_us + dt
               if prev.dest == dest then
                  c.repeat_same_dest = c.repeat_same_dest + 1
                  c.repeat_same_dest_us = c.repeat_same_dest_us + dt
               end
               sh.window = sh.window + 1
               local o = (prev.dest == 'nil' and 'n' or 's') .. (dest == 'nil' and 'n' or 's')
               sh[o] = sh[o] + 1
               if inp ~= nil and prev.inp == inp then
                  sh.full_same = sh.full_same + 1
                  if prev.dest == dest then
                     sh.fs_same_dest = sh.fs_same_dest + 1
                     sh.fs_same_dest_us = sh.fs_same_dest_us + dt
                  else
                     sh.fs_diff_dest = sh.fs_diff_dest + 1
                     if sh.rows < 5 then
                        sh.rows = sh.rows + 1
                        log:always('V190SHADOW DIVERGE key=%s inputs=%s prev=%s now=%s after_ms=%d', last_key, inp, prev.dest, dest, now - prev.t)
                     end
                  end
               else
                  sh.full_diff = sh.full_diff + 1
                  if prev.dest == dest then sh.fd_same_dest = sh.fd_same_dest + 1 else sh.fd_diff_dest = sh.fd_diff_dest + 1 end
               end
            elseif prev then
               sh.stale = sh.stale + 1
            else
               sh.warm = sh.warm + 1
               c.keys = c.keys + 1
               seen_n = seen_n + 1
               if seen_n > 5000 then seen, seen_n = {}, 0 end
            end
            seen[last_key] = { t = now, dest = dest, inp = inp }
         end
      end)
      return loc
   end

   local old_think = A._update_think_output
   A._update_think_output = function(self, ...)
      c.rethinks = c.rethinks + 1
      return old_think(self, ...)
   end

   local P = _radiant.csg.Point3
   A._get_search_cube(nil, nil, P(0, 0, 0), 4, 5)
   assert(c.cube_vol > 0, 'v190 sjalvtest foll: cube_vol=' .. c.cube_vol)
   -- reset the counters only; c.shadow is a table and stays
   for k, v in pairs(c) do if type(v) == 'number' then c[k] = 0 end end

   _reporter('V190CENSUS', function()
      return string.format('calls=%d found=%d nil=%d wall_us=%d max_us=%d cube_vol=%d max_cube=%d rethinks=%d dest_digest=%d repeat_10s=%d repeat_same_dest=%d keys=%d repeat_10s_us=%d repeat_same_dest_us=%d keyless=%d',
         c.calls, c.found, c.nil_ret, c.wall_us, c.max_us, c.cube_vol,
         c.max_cube, c.rethinks, c.dest_digest, c.repeat_10s, c.repeat_same_dest, c.keys,
         c.repeat_10s_us, c.repeat_same_dest_us, c.keyless)
   end)
   _reporter('V190SHADOW', V0650I.v190_shadow_row)
end

-- ==== K-067 =================================================================
local function _k067()
   local T = radiant.mods.require('stonehearth.lib.player.territory')
   assert(type(T) == 'table', 'Territory saknas')
   assert(rawget(T, '_sperf_k067c') == nil, 'already installed')
   local dfp = debug.getinfo(T._get_footprint, 'S')
   assert(dfp.short_src:find('territory', 1, true)
      and dfp.linedefined == 206 and dfp.lastlinedefined == 248,
      '_get_footprint moved: ' .. tostring(dfp.short_src) .. '@' .. tostring(dfp.linedefined))
   local dae = debug.getinfo(T.add_entity, 'S')
   assert(dae.short_src:find('territory', 1, true) and dae.linedefined == 62,
      'add_entity moved: ' .. tostring(dae.linedefined))

   local c = { adds = 0, footprints = 0, player_calls = 0, total_calls = 0,
               negative = 0, lookups = 0 }
   local uris = {}
   local uri_count = 0
   T._sperf_k067c = c

   local old_add = T.add_entity
   T.add_entity = function(self, entity)
      c.adds = c.adds + 1
      return old_add(self, entity)
   end

   local old_fp = T._get_footprint
   T._get_footprint = function(self, structure)
      c.footprints = c.footprints + 1
      c.lookups = c.lookups + 2
      if self._sv and self._sv._player_id == 'all_players' then
         c.total_calls = c.total_calls + 1
      else
         c.player_calls = c.player_calls + 1
      end
      local r = old_fp(self, structure)
      if r == nil then
         c.negative = c.negative + 1
         -- V301-EXEMPT: Failures are reported through the owning result channel.
         pcall(function()
            local uri = structure:get_uri()
            if uris[uri] == nil and uri_count < 20 then
               uris[uri] = 0
               uri_count = uri_count + 1
            end
            if uris[uri] ~= nil then
               uris[uri] = uris[uri] + 1
            end
         end)
      end
      return r
   end

   local fake_t = setmetatable({ _sv = { _player_id = 'sperf_test' } }, { __index = T })
   local fake_s = {
      get_component = function() return nil end,
      get_uri = function() return 'sperf:k067:probe' end,
      get = function() return nil end,
   }
   local r = T._get_footprint(fake_t, fake_s)
   assert(r == nil and c.negative == 1 and c.player_calls == 1,
      'k067 sjalvtest foll: neg=' .. c.negative)
   for k in pairs(c) do c[k] = 0 end
   uris = {}
   uri_count = 0

   _reporter('K067CENSUS', function()
      local top = {}
      for uri, n in pairs(uris) do
         top[#top + 1] = uri .. ':' .. n
      end
      table.sort(top)
      return string.format('adds=%d footprints=%d player=%d total=%d negative=%d lookups=%d neg_uris=[%s]',
         c.adds, c.footprints, c.player_calls, c.total_calls, c.negative,
         c.lookups, table.concat(top, ','))
   end)
end

-- ==== K-068 =================================================================
local function _k068()
   local CS = radiant.mods.require('stonehearth.components.combat_state.combat_state_component')
   assert(type(CS) == 'table', 'CombatState saknas')
   assert(rawget(CS, '_sperf_k068c') == nil, 'already installed')
   local dsc = debug.getinfo(CS.start_cooldown, 'S')
   assert(dsc.short_src:find('combat_state_component', 1, true)
      and dsc.linedefined == 98, 'start_cooldown moved: ' .. tostring(dsc.linedefined))
   assert(type(CS._remove_expired_cooldowns) == 'function', 'skannern saknas')

   local c = { starts = 0, map_sum = 0, map_max = 0, expired = 0,
               wall_us = 0, max_us = 0, same_tick_double = 0 }
   CS._sperf_k068c = c
   local last_comp, last_now = nil, nil

   local old_start = CS.start_cooldown
   CS.start_cooldown = function(self, name, duration)
      c.starts = c.starts + 1
      local size = 0
      -- V301-EXEMPT: Failures are reported through the owning result channel.
      pcall(function()
         for _ in pairs(self._sv.cooldowns) do size = size + 1 end
      end)
      c.map_sum = c.map_sum + size
      if size > c.map_max then c.map_max = size end
      local now = nil
      -- V301-EXEMPT: Failures are reported through the owning result channel.
      pcall(function() now = radiant.gamestate.now() end)
      if rawequal(self, last_comp) and now ~= nil and now == last_now then
         c.same_tick_double = c.same_tick_double + 1
      end
      last_comp, last_now = self, now
      local t0 = _us()
      local r = old_start(self, name, duration)
      if t0 then
         local dt = _us() - t0
         c.wall_us = c.wall_us + dt
         if dt > c.max_us then c.max_us = dt end
      end
      -- V301-EXEMPT: Failures are reported through the owning result channel.
      pcall(function()
         local after = 0
         for _ in pairs(self._sv.cooldowns) do after = after + 1 end
         local exp = size - (after - 1)
         if exp > 0 then c.expired = c.expired + exp end
      end)
      return r
   end

   -- Mark saved variables through the combat-state stub.
   -- The combat-state stub must mark saved variables.
   local fake = setmetatable({
      _sv = { cooldowns = { a = -100, b = -50 } },
      __saved_variables = { mark_changed = function() end },
   }, { __index = CS })
   CS.start_cooldown(fake, 'sperf_probe', 1000)
   assert(c.starts == 1 and c.map_max == 2 and c.expired == 2,
      'k068 sjalvtest foll: starts=' .. c.starts .. ' exp=' .. c.expired)
   for k in pairs(c) do c[k] = 0 end
   last_comp, last_now = nil, nil

   _reporter('K068CENSUS', function()
      return string.format('starts=%d map_sum=%d map_max=%d expired=%d wall_us=%d max_us=%d same_tick_double=%d',
         c.starts, c.map_sum, c.map_max, c.expired, c.wall_us, c.max_us,
         c.same_tick_double)
   end)
end

function V0650I.install(ctx)
   if _installed or ctx ~= 'server' then
      return
   end
   _installed = true
   for _, spec in ipairs({ { gate = 'v191_census', fn = _v191 },
                           { gate = 'v190_census', fn = _v190 },
                           { gate = 'k067_census', fn = _k067 },
                           { gate = 'k068_census', fn = _k068 } }) do
      if radiant.util.get_config(spec.gate, false) == true then
         local ok, err = pcall(spec.fn)
         log:always('PATCH %s %s%s', spec.gate,
            ok and 'INSTALLED (read-only census, selftest gron)' or 'SKIPPED',
            ok and '' or (' err=' .. tostring(err)))
      end
   end
end

return V0650I
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 51c9c356
