--[[
   Build/mine census (harness gate mods.aoc.buildmine_census, default off; server; observation only). Investigation
   instrument for V-146 and V-575 in a natural village that builds and mines at the same time.

   V-146 (ground sleep on unfinished Build2): every ground sleep runs SleepOnGroundAdjacentAction (stock
   sleep_on_ground_adjacent_action.lua: run 8-13, stop 15-22), for exhausted sleep and ACE's pass-out alike. At run
   the sleeper's cell and the cell under it are classified by the entities there (any uri with ':build2:'); at stop or
   return the game time slept is booked per class.

   V-575 (ACE's dead unsupported exclusion): get_reserved_region_for_block (ace_mining_service.lua:171-195) reserves the
   whole column below the chosen block because `if not unsupported_region` never runs. Inside get_block_to_mine
   (:97-166) every candidate's reservation is compared with the zone's current reservations twice: as returned, and as
   intended (the zone's unsupported region removed, the block kept). A candidate the returned column blocks but the
   intended one would not is "freed"; a call that then returns nil is "lost" (the miner got no block although the
   intended rule had one). Read-only region copies; every original runs once with the same arguments and results.
   One `BUILDMINE SUM` row per 60 s.
]]

local BM = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('buildmine'))
local Point3 = _radiant.csg.Point3
local _installed = false
BM.SLEEP = { file = 'ai/actions/sleeping/sleep_on_ground_adjacent_action.lua', run = { 8, 13 }, stop = { 15, 22 } }
BM.MINE = { file = 'monkey_patches/ace_mining_service.lua', select = { 97, 166 }, reserve = { 171, 195 } }
BM.LOG_CAP = 40
local _c = { sleeps = 0, on_build = 0, on_build_ms = 0, max_on_build_ms = 0, other_ms = 0,
             calls = 0, nil_calls = 0, cands = 0, full_hit = 0, freed = 0, lost = 0, farther = 0, faults = 0 }
BM.counters = _c
local _kinds = {}          -- build2 kind -> sleeps
local _open = {}           -- sleeper id -> { gt, kind }
local _sel = nil           -- the get_block_to_mine call in progress
local _rows = 0

local function _gt()
   local ok, t = pcall(function() return radiant.gamestate.now() end)
   return ok and t or 0
end

local function _row(fmt, ...)
   if _rows < BM.LOG_CAP then _rows = _rows + 1; log:always(fmt, ...) end
end

-- The Build2 kind under or at a world cell, or nil.
function BM.build_kind(pos)
   local kind = nil
   for _, p in ipairs({ pos - Point3(0, 1, 0), pos }) do
      for _, e in pairs(radiant.terrain.get_entities_at_point(p) or {}) do
         local ok, uri = pcall(function() return e:get_uri() end)
         if ok and type(uri) == 'string' and uri:find(':build2:', 1, true) then
            kind = uri:match('([^:]+)$') or uri
            return kind
         end
      end
   end
   return kind
end

local function _close(entity, why)
   local ok, id = pcall(function() return entity:get_id() end)
   if not ok then return end
   local o = _open[id]
   if not o then return end
   _open[id] = nil
   local ms = _gt() - o.gt
   if o.kind then
      _c.on_build_ms = _c.on_build_ms + ms
      if ms > _c.max_on_build_ms then _c.max_on_build_ms = ms end
      _row('BUILDSLEEP close sleeper=%s kind=%s slept_ms=%d end=%s', tostring(entity), o.kind, ms, why)
   else
      _c.other_ms = _c.other_ms + ms
   end
end

function BM.wrap_sleep(S)
   local o_run, o_stop = S.run, S.stop
   S.run = function(self, ai, entity, args, ...)
      if not pcall(function()
         local pos = radiant.entities.get_world_grid_location(entity)
         local kind = pos and BM.build_kind(pos) or nil
         _c.sleeps = _c.sleeps + 1
         if kind then
            _c.on_build = _c.on_build + 1
            _kinds[kind] = (_kinds[kind] or 0) + 1
            _row('BUILDSLEEP open sleeper=%s kind=%s at=%s', tostring(entity), kind, tostring(pos))
         end
         _open[entity:get_id()] = { gt = _gt(), kind = kind }
      end) then _c.faults = _c.faults + 1 end
      local r = { o_run(self, ai, entity, args, ...) }
      if not pcall(_close, entity, 'returned') then _c.faults = _c.faults + 1 end
      return unpack(r)
   end
   S.stop = function(self, ai, entity, args, ...)
      if not pcall(_close, entity, 'stopped') then _c.faults = _c.faults + 1 end
      return o_stop(self, ai, entity, args, ...)
   end
end

-- One candidate reservation, as returned, against the zone's current reservations; and as intended.
function BM.judge(reserved_world, block, zone)
   local location = radiant.entities.get_world_grid_location(zone)
   local mzc = zone:get_component('stonehearth:mining_zone')
   local now = zone:get_component('destination'):get_reserved():get()
   local as_is = reserved_world:translated(-location)
   if not as_is:intersects_region(now) then return 'clear' end
   local unsupported = mzc and mzc:get_unsupported() or nil
   if unsupported == nil or unsupported:empty() then return 'blocked' end
   local intended = as_is - unsupported
   intended:add_point(block - location)
   return intended:intersects_region(now) and 'blocked' or 'freed'
end

local function _pack(...) return { n = select('#', ...), ... } end

-- The original runs unprotected so its own errors keep their traceback; after a throw `_sel` stays set until the next
-- selection replaces it (only this census's counts can be off then).
function BM.wrap_mining(MS)
   local o_select, o_reserve = MS.get_block_to_mine, MS.get_reserved_region_for_block
   MS.get_block_to_mine = function(self, from, mining_zone, ...)
      local sel = { freed = 0 }
      _sel = sel
      local r = _pack(o_select(self, from, mining_zone, ...))
      _sel = nil
      if not pcall(function()
         _c.calls = _c.calls + 1
         if r[1] == nil then _c.nil_calls = _c.nil_calls + 1 end
         if sel.freed > 0 then
            if r[1] == nil then
               _c.lost = _c.lost + 1
               _row('MINERES lost from=%s zone=%s freed=%d', tostring(from), tostring(mining_zone), sel.freed)
            else
               _c.farther = _c.farther + 1
            end
         end
      end) then _c.faults = _c.faults + 1 end
      return unpack(r, 1, r.n)
   end
   MS.get_reserved_region_for_block = function(self, block, from, mining_zone, ...)
      local res = o_reserve(self, block, from, mining_zone, ...)
      local sel = _sel
      if sel then
         local ok, v = pcall(BM.judge, res, block, mining_zone)
         if not ok then _c.faults = _c.faults + 1
         else
            _c.cands = _c.cands + 1
            if v ~= 'clear' then _c.full_hit = _c.full_hit + 1 end
            if v == 'freed' then _c.freed = _c.freed + 1; sel.freed = sel.freed + 1 end
         end
      end
      return res
   end
end

local function _span(fn, spec, span)
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d and d.source or ''):gsub('\\', '/')
   return src:find(spec, 1, true) ~= nil and d.linedefined == span[1] and d.lastlinedefined == span[2], src .. '@' .. tostring(d and d.linedefined)
end
BM._span = _span

function BM.report()
   local kinds = {}
   for k, n in pairs(_kinds) do kinds[#kinds + 1] = k .. '=' .. n end
   table.sort(kinds)
   log:always('BUILDMINE SUM sleeps=%d on_build=%d kinds=[%s] on_build_ms=%d max_on_build_ms=%d other_ms=%d | mine calls=%d nil=%d cands=%d full_hit=%d freed=%d lost=%d farther=%d faults=%d',
      _c.sleeps, _c.on_build, table.concat(kinds, ','), _c.on_build_ms, _c.max_on_build_ms, _c.other_ms,
      _c.calls, _c.nil_calls, _c.cands, _c.full_hit, _c.freed, _c.lost, _c.farther, _c.faults)
end

function BM.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('buildmine_census', false) ~= true then return end
   local parts = {}
   local okS, errS = pcall(function()
      local S = radiant.mods.require('stonehearth.ai.actions.sleeping.sleep_on_ground_adjacent_action')
      assert(type(S) == 'table' and rawget(S, '_aoc_buildmine') == nil, 'sleep action missing or observed')
      local a, wa = _span(S.run, BM.SLEEP.file, BM.SLEEP.run); assert(a, 'run ' .. wa)
      local b, wb = _span(S.stop, BM.SLEEP.file, BM.SLEEP.stop); assert(b, 'stop ' .. wb)
      rawset(S, '_aoc_buildmine', true)
      BM.wrap_sleep(S)
   end)
   parts[#parts + 1] = 'sleep=' .. (okS and 'on' or ('off(' .. tostring(errS) .. ')'))
   local okM, errM = pcall(function()
      local MS = radiant.mods.require('stonehearth.services.server.mining.mining_service')
      assert(type(MS) == 'table' and rawget(MS, '_aoc_buildmine') == nil, 'mining service missing or observed')
      local a, wa = _span(MS.get_block_to_mine, BM.MINE.file, BM.MINE.select); assert(a, 'select ' .. wa)
      local b, wb = _span(MS.get_reserved_region_for_block, BM.MINE.file, BM.MINE.reserve); assert(b, 'reserve ' .. wb)
      rawset(MS, '_aoc_buildmine', true)
      BM.wrap_mining(MS)
   end)
   parts[#parts + 1] = 'mining=' .. (okM and 'on' or ('off(' .. tostring(errM) .. ')'))
   if okS or okM then radiant.set_realtime_interval('buildmine census', 60000, function() pcall(BM.report) end) end
   log:always('PATCH buildmine_census %s (observation only; %s)', (okS or okM) and 'INSTALLED' or 'SKIPPED', table.concat(parts, ' '))
end

return BM
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 80a94525
