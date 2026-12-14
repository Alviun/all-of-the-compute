--[[
   V-1155 (switch mods.aoc.v1155_watch, default on; server; read only; single player and multiplayer).

   A host's client in a two-player town stopped at the engine's assertion «_current.position == _current.position»
   (render_mob.cpp:108): a figure's position was not a number. The assertion stops the client before anything can be
   reported, and the entity was never caught. Alviun 2026-12-01: «logga den i diagnostiken så andra kan hitta den åt oss,
   samt ha den med i våran logging så den skriker högt när det sker».

   The server walks the world from the root (entity containers, at most 12 deep) and reads each mob's raw transform, a
   slice of at most STEP_N figures a second (a whole walk in one go took 48 ms in a 8 595-figure town,
   cells_fix_20261201_141421), and starts the next walk SCAN_S seconds after the last one ended. It does not call get_facing: that call stops the engine (mob.cpp:92) on a rotation
   that is not about the vertical axis. A position or rotation that is not a finite number, or a rotation tilted off the
   vertical axis, is reported once per entity, for at most REPORT_MAX entities a session:
     - a log row «V1155 NAN» with the entity, its kind, the bad transform, its parent and the last position this watch
       saw it at, then a row with what it was doing;
     - one script error through radiant.verify with a fixed text, so the log shows an error block and the voluntary
       diagnostics group it like any other server error (the entity id is a number and does not split the group).
   The server keeps running after a client stops at the assertion, so the rows reach the log even then. A report is
   delivered only while the client still runs or at a later start (the diagnostics' own queue).
   Last positions are kept as three numbers per entity id (no table per entity).

   Addendum 2026-12-10 (final-review lead L8, Alviun «gör 1», under v1155_watch): STEP_N 300 -> 60. The walk reads
   every entity of the world, not only figures, and at 300 a second it ran almost all the time in a large town: 2.11 % of
   the server's work in calm play on Ottoman (capture of 2026-12-09), with two false alarms (projectiles, excluded since
   2026-12-03) and no real finding in 30 days of the players' diagnostics. Every entity is still checked; a whole walk
   takes five times as long.
]]

local V = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1155'))
V.SCAN_S = 30
V.STEP_N = 60
V.REPORT_MAX = 4
V.MAX_DEPTH = 12
local _c = { scans = 0, entities = 0, found = 0, reported = 0, scan_us = 0, worst_us = 0, step_worst_us = 0, faults = 0 }
V.counters = _c
V._cell_active = false
local _installed = false
local _seen = {}
local LX, LY, LZ = {}, {}, {}

local function finite(v) return type(v) == 'number' and v == v and v ~= math.huge and v ~= -math.huge end
local function text(fn)
   local ok, v = pcall(fn)
   if not ok then return 'ERR' end
   return tostring(v)
end

-- what the entity is and does, each part read under its own guard (the plain facts are written before this is asked)
local function _describe(entity)
   local parts = {}
   parts[#parts + 1] = 'player=' .. text(function() return radiant.entities.get_player_id(entity) end)
   parts[#parts + 1] = 'posture=' .. text(function() return radiant.entities.get_posture(entity) end)
   parts[#parts + 1] = 'carrying=' .. text(function()
      local c = radiant.entities.get_carrying(entity)
      return c and (c:get_id() .. ' ' .. tostring(c:get_uri())) or 'none'
   end)
   parts[#parts + 1] = 'activities=[' .. text(function()
      local ai = entity:get_component('stonehearth:ai')
      if not ai then return 'no ai' end
      local names = {}
      for name in pairs(ai:get_active_activities() or {}) do names[#names + 1] = tostring(name) end
      table.sort(names)
      return table.concat(names, ',')
   end) .. ']'
   parts[#parts + 1] = 'status=' .. text(function()
      local ai = entity:get_component('stonehearth:ai')
      return ai and ai:get_status_text_key() or 'none'
   end)
   return table.concat(parts, ' ')
end

-- one finding: the log rows, then the script error the diagnostics group (kind: 'position', 'rotation' or 'tilted')
function V.report(entity, parent, kind, p, o)
   local id = entity:get_id()
   if _seen[id] then return false end
   _seen[id] = true
   _c.found = _c.found + 1
   if _c.reported >= V.REPORT_MAX then return false end
   _c.reported = _c.reported + 1
   log:always('V1155 NAN #%d entity %d %s: %s not a number (pos %s,%s,%s rot %s,%s,%s,%s); parent %s; last seen at %s,%s,%s',
      _c.found, id, text(function() return entity:get_uri() end), kind == 'tilted' and 'rotation off the vertical axis, ' or kind,
      tostring(p and p.x), tostring(p and p.y), tostring(p and p.z),
      tostring(o and o.x), tostring(o and o.y), tostring(o and o.z), tostring(o and o.w),
      text(function() return parent and (parent:get_id() .. ' ' .. tostring(parent:get_uri())) or 'none' end),
      tostring(LX[id]), tostring(LY[id]), tostring(LZ[id]))
   log:always('V1155 NAN #%d entity %d %s', _c.found, id, _describe(entity))
   if not V._cell_active then
      local what = (kind == 'position' and 'a position that is not a finite number')
         or (kind == 'rotation' and 'a rotation that is not a finite number') or 'a rotation off the vertical axis'
      radiant.verify(false, 'AOC V-1155: entity %d (%s) has %s; this is what stops the engine at render_mob.cpp:108 or mob.cpp:92',
         id, text(function() return entity:get_uri() end), what)
   end
   return true
end

-- the walk in progress: three parallel arrays used as one stack (no table per entity)
local SE, SP, SD, top = {}, {}, {}, 0
local _walking, _walk_us, _next_t = false, 0, 0

local function _check(entity, parent)
   local mob = entity:get_component('mob')
   if not mob then return false end
   local okt, t = pcall(mob.get_transform, mob)
   local p = okt and t and t.position
   local o = okt and t and t.orientation
   if p then
      -- each native field is read once (Codex G-1405, addendum under rule 9: seven reads for a healthy figure, twelve
      -- before); the tests and the report are the same
      local px, py, pz = p.x, p.y, p.z
      local bad_pos = not (finite(px) and finite(py) and finite(pz))
      local bad_rot, tilted = false, false
      if o then
         local ox, oy, oz, ow = o.x, o.y, o.z, o.w
         bad_rot = not (finite(ox) and finite(oy) and finite(oz) and finite(ow))
         tilted = not bad_rot and (math.abs(ox) > 1e-4 or math.abs(oz) > 1e-4)
         -- a projectile flies tilted by design and nothing asks it for a facing (2026-12-03 diagnostics: ACE's
         -- nature_burst and fire_burst reported as tilted); its numbers are still checked
         if tilted and entity:get_component('stonehearth:projectile') then
            tilted = false
            _c.projectiles = (_c.projectiles or 0) + 1
         end
      end
      if bad_pos or bad_rot or tilted then
         V.report(entity, parent, bad_pos and 'position' or (bad_rot and 'rotation' or 'tilted'), p, o)
      else
         local id = entity:get_id()
         LX[id], LY[id], LZ[id] = px, py, pz
      end
   end
   return true
end

local function _push(e, p, d)
   top = top + 1
   SE[top], SP[top], SD[top] = e, p, d
end

local function _reset()
   _walking, top = false, 0
   SE, SP, SD = {}, {}, {}
end

-- one slice: at most max_n figures; true when the walk ended
function V.step(max_n)
   local clock = require('lib.clock_us')
   local t0 = clock.now_us()
   if not _walking then
      _walking, _walk_us, _c.entities, top = true, 0, 0, 0
      _push(radiant.entities.get_root_entity(), nil, 0)
   end
   local n = 0
   while top > 0 and n < max_n do
      local e, p, d = SE[top], SP[top], SD[top]
      SE[top], SP[top], SD[top] = nil, nil, nil
      top = top - 1
      if e and e:is_valid() then
         if _check(e, p) then
            n = n + 1
            _c.entities = _c.entities + 1
         end
         local ec = d < V.MAX_DEPTH and e:get_component('entity_container')
         if ec then
            for _, child in ec:each_child() do
               if child then _push(child, e, d + 1) end
            end
         end
      end
   end
   local us = clock.now_us() - t0
   _walk_us = _walk_us + us
   if us > _c.step_worst_us then _c.step_worst_us = us end
   if top > 0 then return false end
   _walking = false
   _c.scans = _c.scans + 1
   _c.scan_us = _walk_us
   if _walk_us > _c.worst_us then _c.worst_us = _walk_us end
   -- entities that left the world: their last positions go every 20 walks
   if _c.scans % 20 == 0 then LX, LY, LZ = {}, {}, {} end
   return true
end

-- a whole walk at once (the test and the cell)
function V.scan()
   local ok = pcall(function()
      repeat until V.step(math.huge)
   end)
   if not ok then
      _c.faults = _c.faults + 1
      _reset()
   end
end

-- the interval: a slice a second while walking, a new walk SCAN_S seconds after the last one ended
function V._tick()
   local now = radiant.get_realtime()
   if not _walking and now < _next_t then return end
   local ok, done = pcall(V.step, V.STEP_N)
   if not ok then
      _c.faults = _c.faults + 1
      _reset()
      done = true
   end
   if done then _next_t = now + V.SCAN_S end
end

function V.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v1155_watch', true) == false then
      log:always('PATCH v1155_watch SKIPPED (kill switch mods.aoc.v1155_watch=false)')
      return
   end
   radiant.set_realtime_interval('aoc v1155 transform watch', 1000, function() pcall(V._tick) end)
   pcall(function() require('lib.perf_counters').register('v1155', _c) end)
   log:always('PATCH v1155_watch INSTALLED (the server checks each figure\'s position and rotation, %d a second, a walk every %d s; a value that is not a number is logged and reported)', V.STEP_N, V.SCAN_S)
end

V._seen = _seen
return V
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 8e271757
