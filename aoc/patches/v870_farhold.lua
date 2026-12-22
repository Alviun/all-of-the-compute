--[[
   V-870 far-area hold (gate v870_fix, kill switch mods.aoc.v870_fix=false; SP only via lib.mp_gate; inside V-784's
   same-query memo, which must be on).

   Cost. ACE topology calls items on a far plateau reachable, the native A* gives up at its cost bound
   max(1024, 20 x estimate), and every searcher pays a full exhausted search per item. R-831 holds one restock item at a
   time, R-852/R-853 fail a restock errand after two same-cell exhaustions, and nothing covers other fetches. On Ottoman
   in normal play (0.94 source, 2026-10-29, astar census in cells_control_20261029_142008) half of all A* steps were
   exhausted searches; 79 % of the 20 costliest items' steps lay in three 16-block areas 333-382 blocks from the town
   (copper ore and bone on plateaus), each item tried by 7-9 searchers. A mine keeps making new items there, so per-item
   holds never catch up, and 2/3 of the exhausted steps came from crafters, shepherds, farmers and animals, not
   restock errands.

   Fix. Only fetches of loose items count and are held (a destination with stonehearth:item entity data: ore, stone,
   bone, food; not crops, plants, work spots, structures or wander targets). Book every exhausted single-destination
   search toward such an item (V-784's memo record, with its start and destination) whose start lies at least FAR
   blocks (horizontal, Chebyshev) from it into the item's area: CELL blocks on each axis, per searcher's player. Once
   MIN_WORKERS different searchers ran out toward one area within WINDOW_S real s, and no search toward an item there
   from FAR blocks solved within SOLVED_S real s, the area is held for BASE_S real s, doubling per further hold, at most
   CAP_S. While an area is held:
     - a FindPathToEntity or FindPathToReachableEntity start toward an item in it from at least FAR blocks gives stock's
       own exhausted answer without a search (V-784's hook: the attempt's exhausted count goes up, the action rejects,
       and the stock backoff applies); an entity with a live combat target is never held (as V-834);
     - restock evaluation puts an item in it that lies at least FAR blocks from the town's landing location in the
       caller's temp_failed table and returns nothing (R-831's hook, the stock branch for an item no storage accepts).
   A solved search toward an item in the area from at least FAR blocks releases it, resets its doubling and keeps it
   from being held for SOLVED_S. Searches that start within FAR blocks, the miner on the plateau among them, are never
   held and never count. Nothing is saved.
   First pair (2026-10-29, held every destination, no solve memory): Ottoman A* steps -47 %, exhausted -89 %, but idle
   +3 points and harvests -14/-16 % in both towns; in Alviun's town 2 192 far solves released held areas, so a far
   exhaustion there did not mean unreachable, and farmers were refused far crops.
   Receipt: one bounded `V870 DELIVERED #1` the first time, outside a cell, an area is held.
]]

local MPGate = require 'lib.mp_gate'
local Memo = require 'lib.path_memo'

local V870 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v870'))
local _installed, _active = false, false
local _c = { far_records = 0, areas = 0, holds = 0, reholds = 0, releases = 0, solved_blocks = 0, rejects = 0,
             fighter_skips = 0, restock_skips = 0, full = 0, faults = 0, mp = 0, delivered = 0 }
V870.counters = _c
V870._cell_active = false
V870.FAR = 128          -- blocks between a search's start and its destination before it counts or is held
V870.CELL = 16          -- area size on every axis
V870.MIN_WORKERS = 2    -- distinct searchers that ran out toward one area before it is held
V870.WINDOW_S = 120     -- real s within which those exhaustions count together
V870.BASE_S, V870.CAP_S = 60, 600   -- real s, as R-831
V870.SOLVED_S = 600     -- real s after a far solve toward the area during which it is never held
V870.MAX_AREAS = 4096

-- area key -> { who = { [entity id] = true }, k = distinct searchers, t = last far exhaustion, until_t, holds,
-- solved_t = last far solve }
local _areas = {}
-- V-1143: the latest time any hold lasts to (never lowered: a hold released early only makes the long way be taken)
local _hold_max = 0

-- census (gate v870_census, default off; measurement only): held starts per searcher job and per destination uri
local _census = false
local _by_job, _by_dst, _nkeys = {}, {}, 0
local CENSUS_KEYS = 128
local function _tally(map, k)
   if map[k] == nil then
      if _nkeys >= CENSUS_KEYS then return end
      _nkeys = _nkeys + 1
      map[k] = 0
   end
   map[k] = map[k] + 1
end
local function _job_of(e)
   local job = e:get_component('stonehearth:job')
   return job and job:get_job_uri() or e:get_uri()
end
local function _top(map, n)
   local t = {}
   for k, v in pairs(map) do t[#t + 1] = { k = k, v = v } end
   table.sort(t, function(a, b) return a.v > b.v end)
   local out = {}
   for i = 1, math.min(n, #t) do out[#out + 1] = string.format('%s=%d', tostring(t[i].k), t[i].v) end
   return table.concat(out, ' ')
end

V870._deps = {
   now = function() return radiant.get_realtime() end,
   entity = function(id) return radiant.entities.get_entity(id) end,
   player = function(e) return radiant.entities.get_player_id(e) end,
   location = function(e) return radiant.entities.get_world_grid_location(e) end,
   is_item = function(e) return radiant.entities.get_entity_data(e, 'stonehearth:item') ~= nil end,
   fighting = function(e)
      local cs = e:get_component('stonehearth:combat_state')
      local t = cs and cs:get_primary_target()
      return t ~= nil and t:is_valid()
   end,
   landing = function(player_id)
      local town = stonehearth.town:get_town(player_id)
      return town and town:get_landing_location()
   end,
}

local function _far(a, b)
   return math.max(math.abs(a.x - b.x), math.abs(a.z - b.z)) >= V870.FAR
end
V870._far = _far

function V870.area_key(player_id, p)
   local s = V870.CELL
   return string.format('%s|%d,%d,%d', tostring(player_id), math.floor(p.x / s), math.floor(p.y / s), math.floor(p.z / s))
end

local function _receipt(h, key)
   if V870._cell_active or _c.delivered ~= 0 then return end
   _c.delivered = 1
   pcall(function()
      log:always('V870 DELIVERED #1 an area that far searches kept failing toward was held for %d real s (%s)', math.floor(h), key)
   end)
end

-- path memo record observer: entity_id's single-destination search from `from` toward `to` ran out
function V870._on_record(entity_id, dst_id, key, n, from, to)
   if not _active then return end
   if MPGate.latched() then _c.mp = _c.mp + 1; return end
   if not (from and to) or not _far(from, to) then return end
   local deps = V870._deps
   local e, dst = deps.entity(entity_id), deps.entity(dst_id)
   if not (e and e:is_valid() and dst and dst:is_valid() and deps.is_item(dst)) then return end
   local k = V870.area_key(deps.player(e), to)
   local a = _areas[k]
   local now = deps.now()
   if not a then
      if _c.areas >= V870.MAX_AREAS then _c.full = _c.full + 1; return end
      a = { who = {}, k = 0, t = now, until_t = 0, holds = 0 }
      _areas[k] = a
      _c.areas = _c.areas + 1
   end
   if now - a.t > V870.WINDOW_S then a.who, a.k = {}, 0 end
   a.t = now
   _c.far_records = _c.far_records + 1
   if not a.who[entity_id] then
      a.who[entity_id] = true
      a.k = a.k + 1
   end
   if a.k >= V870.MIN_WORKERS and now >= a.until_t and a.solved_t and now - a.solved_t <= V870.SOLVED_S then
      -- reached from afar a short while ago: an exhaustion here does not mean unreachable
      _c.solved_blocks = _c.solved_blocks + 1
      a.who, a.k = {}, 0
   elseif a.k >= V870.MIN_WORKERS and now >= a.until_t then
      local h = math.min(V870.CAP_S, V870.BASE_S * 2 ^ a.holds)
      a.holds = a.holds + 1
      a.until_t = now + h
      if a.until_t > _hold_max then _hold_max = a.until_t end
      a.who, a.k = {}, 0      -- a further hold needs fresh exhaustions after this one runs out
      _c.holds = _c.holds + 1
      if a.holds > 1 then _c.reholds = _c.reholds + 1 end
      _receipt(h, k)
   end
end

-- path memo solve observer: a solved search toward an item in the area from FAR blocks shows it is reachable from
-- afar: release the area, reset its doubling and remember the solve
function V870._on_solved(entity_id, dst_id, from, to)
   if not _active or MPGate.latched() then return end
   if not (from and to) or not _far(from, to) then return end
   local deps = V870._deps
   local e, dst = deps.entity(entity_id), deps.entity(dst_id)
   if not (e and e:is_valid() and dst and dst:is_valid() and deps.is_item(dst)) then return end
   local k = V870.area_key(deps.player(e), to)
   local a = _areas[k]
   local now = deps.now()
   if not a then
      if _c.areas >= V870.MAX_AREAS then _c.full = _c.full + 1; return end
      a = { who = {}, k = 0, t = now, until_t = 0, holds = 0 }
      _areas[k] = a
      _c.areas = _c.areas + 1
   elseif now < a.until_t then
      _c.releases = _c.releases + 1
   end
   a.until_t, a.holds, a.who, a.k = 0, 0, {}, 0
   a.solved_t = now
end

local function _held(key, now)
   local a = _areas[key]
   return a ~= nil and now < a.until_t
end

-- the hooks' bodies at file level, called through pcall with their arguments: no closure is made per call (the
-- hooks run for every far search and every evaluated restock item; Codex G-1515)
local function _far_held_body(entity, from, dst)
   local deps = V870._deps
   if not (from and dst and dst:is_valid() and deps.is_item(dst)) then return false end
   local to = deps.location(dst)
   if not (to and _far(from, to)) then return false end
   if not _held(V870.area_key(deps.player(entity), to), deps.now()) then return false end
   if deps.fighting(entity) then
      _c.fighter_skips = _c.fighter_skips + 1
      return false
   end
   return true
end

local function _area_hold_body(player_id, loc)
   local deps = V870._deps
   if not _held(V870.area_key(player_id, loc), deps.now()) then return false end
   local c = deps.landing(player_id)
   return c ~= nil and _far(c, loc)
end

-- V-784's hook: true when entity's search from `from` toward dst would start toward a held area from FAR blocks
function V870.far_held(entity, from, dst)
   if not _active or next(_areas) == nil or MPGate.latched() then return false end
   -- no hold can be running (V-1143's check, as the restock hook's): nothing about the destination is read (D2)
   if not V870.any_held() then return false end
   local ok, held = pcall(_far_held_body, entity, from, dst)
   if not ok then _c.faults = _c.faults + 1; return false end
   if held then
      _c.rejects = _c.rejects + 1
      if _census then
         pcall(function()
            _tally(_by_job, _job_of(entity))
            _tally(_by_dst, dst:get_uri())
         end)
      end
   end
   return held
end

-- R-831's hook: true when a restock item of player_id at grid location loc lies in a held area FAR from the town
function V870.area_hold(player_id, loc)
   if not _active or next(_areas) == nil or MPGate.latched() then return false end
   local ok, held = pcall(_area_hold_body, player_id, loc)
   if not ok then _c.faults = _c.faults + 1; return false end
   if held then _c.restock_skips = _c.restock_skips + 1 end
   return held
end

function V870.sweep(now)
   for k, a in pairs(_areas) do
      if now >= a.until_t and now - a.t > 2 * V870.CAP_S and not (a.solved_t and now - a.solved_t <= V870.SOLVED_S) then
         _areas[k] = nil
         _c.areas = _c.areas - 1
      end
   end
end

function V870._reset() _areas = {}; _c.areas = 0; _hold_max = 0 end
-- V-1143: false when no area can be held right now (no hold was ever set, or the last one has run out)
function V870.any_held()
   return _active and V870._deps.now() < _hold_max
end
function V870.area(key) return _areas[key] end
V870._set_active = function(on) _active = on == true end

local function _install()
   assert(type(Memo.observe) == 'function' and type(Memo.observe_solved) == 'function', 'path memo has no record/solve observers')
   local V784 = require 'patches.v784_reachbackoff'
   assert(type(V784) == 'table' and rawget(V784, 'far_hold') == nil, 'V-784 hook missing or taken')
   local V831 = require 'patches.v831_restockhold'
   assert(type(V831) == 'table' and rawget(V831, 'area_hold') == nil, 'R-831 hook taken')
   -- the two effects have their own switches (v870_reject, v870_restock; default on) so a split test can isolate one
   if radiant.util.get_config('v870_reject', true) ~= false then V784.far_hold = V870.far_held end
   if radiant.util.get_config('v870_restock', true) ~= false then
      V831.area_hold = V870.area_hold
      V831.area_any = V870.any_held
      V831.area_pair = V870.area_hold   -- V-1143: the two hooks are this module's pair
   end
   V870.parts = string.format('reject=%s restock=%s', tostring(V784.far_hold ~= nil), tostring(V831.area_hold ~= nil))
   Memo.observe(V870._on_record)
   Memo.observe_solved(V870._on_solved)
   V870._sweeper = radiant.set_realtime_interval('v870 far area sweep', 60000, function()
      pcall(function() V870.sweep(V870._deps.now()) end)
   end)
end

function V870.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v870_fix', true) == false then
      log:always('PATCH v870_fix SKIPPED (kill switch mods.aoc.v870_fix=false)')
      return
   end
   if radiant.util.get_config('v784_fix', true) == false or radiant.util.get_config('v784_memo', true) == false then
      log:always('PATCH v870_fix SKIPPED (needs V-784 path memo records: v784_fix / v784_memo off)')
      return
   end
   local ok, err = pcall(_install)
   if not ok then
      log:always('PATCH v870_fix SKIPPED (fault: %s)', tostring(err))
      return
   end
   _active = true
   pcall(function() require('lib.perf_counters').register('v870', _c) end)
   if radiant.util.get_config('v870_census', false) == true then
      _census = true
      V870._census_timer = radiant.set_realtime_interval('v870 census', 60000, function()
         pcall(function()
            log:always('V870CENSUS rejects=%d holds=%d areas=%d jobs[%s] dst[%s]', _c.rejects, _c.holds, _c.areas, _top(_by_job, 12), _top(_by_dst, 12))
         end)
      end)
      log:always('PATCH v870_census INSTALLED (held starts per searcher job and destination uri, a row every 60 s)')
   end
   log:always('PATCH v870_fix INSTALLED (an area %d blocks wide that item fetches from at least %d blocks away failed toward from %d searchers, with no far solve there for %d s, is held %d s doubling to %d s; far item fetches toward it give the exhausted answer without A*, restock skips its far items; %s; MP keeps stock)',
      V870.CELL, V870.FAR, V870.MIN_WORKERS, V870.SOLVED_S, V870.BASE_S, V870.CAP_S, V870.parts)
end

return V870
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 44ca1f6b
