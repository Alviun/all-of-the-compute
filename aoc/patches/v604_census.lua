--[[
   V-604 read-only census (gate v604_census, default OFF; no product change, no receipt).

   BumpAllies:run (stonehearth/ai/actions/bump_allies_action.lua:13-27) collects the entities in a cube around the
   actor and, for every friendly humanoid, computes AiHelpers.calculate_bump_vector (ai_helpers.lua:26-48) and ALWAYS
   calls AiHelpers.bump_entity (:5-24), also when the vector is Point3.zero because the pair is already separated
   (:35-37). bump_entity asks radiant.terrain.get_direct_path_end_point (:11) and moves the bumpee through
   radiant.entities.move_to_grid_aligned (:23 -> radiant/modules/entities.lua:506-513 -> native Mob), handing it the
   WORLD location the Mob's parent-relative move receives. BumpAgainstEntity (bump_against_entity_action.lua:25)
   already skips a zero vector, and the coincident case draws its RNG inside calculate_bump_vector before bump_entity.

   Recorded through pass-through wrappers (originals run unprotected; bookkeeping inside pcall):
     - BumpAllies:run: calls and wall time; bump_entity calls inside it are attributed to it (tick-stamped context);
     - AiHelpers.bump_entity: origin (bump_allies / other / cell), zero or nonzero vector, wall time, and the bumpee's
       Mob before and after the call -- local location (exact floats), world location, parent id (root or not),
       subvoxel start, free motion. Classes: zero_same (nothing read changed), zero_moved (a zero bump changed the
       position or parent: counter-evidence to an equality no-op), nonzero_same, nonzero_moved;
     - a bounded ring with the exact coordinates of every row (zero_moved and non-root rows are never the first to go
       when the ring is full: they are kept in their own ring).
   Reads: entity:get_component('mob') and its getters get_location, get_world_location, get_parent,
   get_in_free_motion. Nothing is written to any entity.
]]

local V604 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v604'))
local _installed = false

local PINS = {
   run = { 'ai/actions/bump_allies_action.lua', 13, 27, '4a3643fb:1127' },
   bump_entity = { 'ai/actions/ai_helpers.lua', 5, 24, '779ff060:717' },
}
V604.PINS = PINS
local RING = 2000
local RARE_RING = 500

local _c = { allies_runs = 0, allies_returned = 0, allies_us = 0, bumps = 0, bumps_returned = 0, bumps_allies = 0,
             bumps_other = 0, bumps_cell = 0, zero = 0, zero_same = 0, zero_moved = 0, zero_parent_changed = 0,
             zero_subvoxel = 0, zero_subvoxel_moved = 0, zero_nonroot = 0, zero_nonroot_moved = 0, zero_free_motion = 0,
             zero_outside_allies = 0, nonzero = 0, nonzero_same = 0, nonzero_moved = 0, us_zero_sum = 0,
             us_nonzero_sum = 0, us_max = 0, no_mob = 0, read_err = 0, ctx_stale = 0, ring_dropped = 0,
             rare_dropped = 0, err = 0 }
V604.counters = _c
local _rows, _rare = {}, {}
V604._rows, V604._rare = _rows, _rare
V604._in_cell = false
V604._class, V604._helpers = nil, nil

function V604.body_hash(fn)
   if type(fn) ~= 'function' or type(string.dump) ~= 'function' then return nil, 'no dump' end
   local ok, d = pcall(require('lib.body_dump').dump, fn)
   if not ok or type(d) ~= 'string' or #d < 21 then return nil, 'dump failed' end
   local sizet = d:byte(9)
   if sizet ~= 4 and sizet ~= 8 then return nil, 'unexpected size_t ' .. tostring(sizet) end
   local len = 0
   for k = sizet, 1, -1 do len = len * 256 + d:byte(12 + k) end
   local body = d:sub(12 + sizet + len + 1)
   if #body == 0 then return nil, 'empty body' end
   local h = 5381
   for k = 1, #body do
      h = (h * 33 + body:byte(k)) % 4294967296
   end
   return string.format('%08x:%d', h, #body)
end

local function _src(fn)
   local d = debug.getinfo(fn, 'S')
   return tostring(d.source or d.short_src or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower(), d
end

local function _owner(fn, p)
   if type(fn) ~= 'function' then return nil, 'missing' end
   local src, d = _src(fn)
   local n = #p[1]
   if src:sub(-n) == p[1] and d.linedefined == p[2] and d.lastlinedefined == p[3] and V604.body_hash(fn) == p[4] then
      return 'stock'
   end
   return nil, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(V604.body_hash(fn))
end
V604._owner = _owner

local _clock = function() return 0 end
local function _bind_clock()
   local h = rawget(_G, '_host')
   if h and type(h.get_realtime_us) == 'function' then
      _clock = function() return h:get_realtime_us() end
      return true
   end
   return false
end

local function _game_now() return radiant.gamestate.now() end
local function _now()
   local ok, v = pcall(_game_now)
   return (ok and tonumber(v)) or -1
end

local _ctx = nil   -- { tick } while BumpAllies:run is on the stack

-- Mob state of the bumpee; nil when the entity has no mob.
local function _read(entity)
   local mob = entity:get_component('mob')
   if not mob then return nil end
   local loc = mob:get_location()
   local w = mob:get_world_location()
   local parent = mob:get_parent()
   local pid = -1
   if parent then pid = parent:get_id() end
   local st = { x = loc.x, y = loc.y, z = loc.z, pid = pid, free = mob:get_in_free_motion() and true or false }
   if w then st.wx, st.wy, st.wz = w.x, w.y, w.z end
   return st
end
V604._read = _read

local function _push(ring, cap, rec, drop_key)
   if #ring >= cap then
      table.remove(ring, 1)
      _c[drop_key] = _c[drop_key] + 1
   end
   ring[#ring + 1] = rec
end

local function _get_id(e) return e:get_id() end

local function _is_root(pid)
   local root = rawget(radiant, '_root_entity_id')
   return root ~= nil and pid == root
end

local function _book(entity, vector, pre, origin, us)
   if not pre then
      _c.no_mob = _c.no_mob + 1
      return
   end
   local post = _read(entity) or {}
   local zero = vector.x == 0 and vector.y == 0 and vector.z == 0
   local moved = pre.x ~= post.x or pre.y ~= post.y or pre.z ~= post.z or pre.pid ~= post.pid
   local subvoxel = math.floor(pre.x) ~= pre.x or math.floor(pre.z) ~= pre.z
   local root = _is_root(pre.pid)
   us = tonumber(us) or 0
   if us < 0 then us = 0 end
   if us > _c.us_max then _c.us_max = us end
   local cls
   if zero then
      _c.zero = _c.zero + 1
      _c.us_zero_sum = _c.us_zero_sum + us
      if origin == 'other' then _c.zero_outside_allies = _c.zero_outside_allies + 1 end
      if pre.free then _c.zero_free_motion = _c.zero_free_motion + 1 end
      if subvoxel then _c.zero_subvoxel = _c.zero_subvoxel + 1 end
      if not root then _c.zero_nonroot = _c.zero_nonroot + 1 end
      if moved then
         cls = 'zero_moved'
         _c.zero_moved = _c.zero_moved + 1
         if pre.pid ~= post.pid then _c.zero_parent_changed = _c.zero_parent_changed + 1 end
         if subvoxel then _c.zero_subvoxel_moved = _c.zero_subvoxel_moved + 1 end
         if not root then _c.zero_nonroot_moved = _c.zero_nonroot_moved + 1 end
      else
         cls = 'zero_same'
         _c.zero_same = _c.zero_same + 1
      end
   else
      _c.nonzero = _c.nonzero + 1
      _c.us_nonzero_sum = _c.us_nonzero_sum + us
      if moved then cls = 'nonzero_moved'; _c.nonzero_moved = _c.nonzero_moved + 1
      else cls = 'nonzero_same'; _c.nonzero_same = _c.nonzero_same + 1 end
   end
   local okI, eid = pcall(_get_id, entity)
   if not okI then eid = -1 end
   local rec = { tick = _now(), entity = eid, origin = origin, cls = cls, us = us, root = root and 1 or 0,
                 x0 = pre.x, y0 = pre.y, z0 = pre.z, x1 = post.x, y1 = post.y, z1 = post.z, pid0 = pre.pid, pid1 = post.pid,
                 free = pre.free and 1 or 0, vx = vector.x, vy = vector.y, vz = vector.z }
   _push(_rows, RING, rec, 'ring_dropped')
   if cls == 'zero_moved' or not root then _push(_rare, RARE_RING, rec, 'rare_dropped') end
end

local function _after_bump(entity, vector, pre, origin, t0, ...)
   local us = _clock() - t0
   _c.bumps_returned = _c.bumps_returned + 1
   if not pcall(_book, entity, vector, pre, origin, us) then _c.err = _c.err + 1 end
   return ...
end

local function _after_run(prev, t0, ...)
   _c.allies_returned = _c.allies_returned + 1
   local us = _clock() - t0
   if us > 0 then _c.allies_us = _c.allies_us + us end
   _ctx = prev
   return ...
end

local function _origin()
   if V604._in_cell then return 'cell' end
   if _ctx ~= nil then
      if _ctx.tick == _now() then return 'bump_allies' end
      _c.ctx_stale = _c.ctx_stale + 1
      _ctx = nil
   end
   return 'other'
end

-- Read-only views for the cell.
function V604.snapshot()
   local c = {}
   for k, v in pairs(_c) do c[k] = v end
   return c
end

function V604.arm(BumpAllies, AiHelpers)
   assert(type(BumpAllies) == 'table', 'BumpAllies missing')
   assert(type(AiHelpers) == 'table', 'AiHelpers missing')
   assert(rawget(BumpAllies, '_aoc_v604c') == nil and rawget(AiHelpers, '_aoc_v604c') == nil, 'already installed')
   local run, bump = rawget(BumpAllies, 'run'), rawget(AiHelpers, 'bump_entity')
   local o1, w1 = _owner(run, PINS.run)
   assert(o1, 'BumpAllies.run drifted: ' .. tostring(w1))
   local o2, w2 = _owner(bump, PINS.bump_entity)
   assert(o2, 'AiHelpers.bump_entity drifted: ' .. tostring(w2))
   assert(_bind_clock(), '_host:get_realtime_us missing')
   rawset(BumpAllies, '_aoc_v604c', true)
   rawset(AiHelpers, '_aoc_v604c', true)
   V604._class, V604._helpers = BumpAllies, AiHelpers
   BumpAllies.run = function(self, ...)
      _c.allies_runs = _c.allies_runs + 1
      local prev = _ctx
      _ctx = { tick = _now() }
      local t0 = _clock()
      return _after_run(prev, t0, run(self, ...))
   end
   AiHelpers.bump_entity = function(entity, vector, ...)
      _c.bumps = _c.bumps + 1
      local origin = _origin()
      if origin == 'bump_allies' then _c.bumps_allies = _c.bumps_allies + 1
      elseif origin == 'cell' then _c.bumps_cell = _c.bumps_cell + 1
      else _c.bumps_other = _c.bumps_other + 1 end
      local okR, pre = pcall(_read, entity)
      if not okR then
         _c.read_err = _c.read_err + 1
         pre = nil
      end
      local t0 = _clock()
      return _after_bump(entity, vector, pre, origin, t0, bump(entity, vector, ...))
   end
   return o1, o2
end

function V604.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('v604_census', false) ~= true then
      log:always('PATCH v604_census SKIPPED (default off; census only)')
      return
   end
   local ok, err = pcall(function()
      V604.arm(radiant.mods.require('stonehearth.ai.actions.bump_allies_action'), radiant.mods.require('stonehearth.ai.actions.ai_helpers'))
   end)
   log:always('PATCH v604_census %s', ok and 'INSTALLED (read-only: BumpAllies runs, bump_entity zero/nonzero with Mob location/parent before and after)'
      or ('SKIPPED err=' .. tostring(err)))
   if ok then
      pcall(function() require('lib.perf_counters').register('v604', _c) end)
   end
end

return V604
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 508ed362
