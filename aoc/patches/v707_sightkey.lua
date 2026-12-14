--[[
   V-707 (CPU/world candidate; default OFF, mods.aoc.v707_fix=true enables; SP only via lib.mp_gate). Census mode
   mods.aoc.v707_census=true (default OFF, ignored while the fix is on): the same signature classified read-only in
   front of the unchanged slot owner.

   Stock TerrainService:_calculate_visible_region_for_players (terrain_service.lua:337-349) unions one entity region
   per non-NPC citizen on every 2m terrain tick (:15, :172-174, :233-241) and on explicit _update_regions calls
   (set_fow_enabled :131-145, get_visibility_regions :429-436). An entity region (:390-419) is the per-radius template
   translated by pt:project_onto_quantized_xz_plane(VISIBILITY_STEP_SIZE) (:415) of the citizen's world grid location
   (:391); a citizen without a location adds an empty region (:418). R289 (aoc/patches/v237_terrain.lua:75-150) reuses
   the union only when every raw x/y/z, the citizen key set and the radius are equal, so a citizen moving inside its
   projected cell still costs N entity regions and N union adds although the union input is identical.

   Signature: ONE enumeration (stonehearth.population:get_non_npc_populations(), pop:get_citizens():each(), the calls
   stock makes) records per player and entity id either false (no location) or the raw grid point and its projection
   through the SAME public native method with the SAME step: the host key mods.stonehearth.visibility_step_size
   (default 8), which is what terrain_service.lua:16 read through its mod-scoped get_config at load. Equality covers
   count, radius, step, key set, presence and projected x/y; the union is a function of exactly these inputs. A
   projection is reused only from an entry whose raw grid point is equal (determinism of the native method; nothing
   is assumed about floor, round or y).

   Hit: the cached union is reused read-only; the terrain region is fetched and intersected fresh on every call.
   Miss: the union is built from the SAME captured list through the live stock _calculate_entity_visible_region (as
   R289 does) and cached with its signature. Between capture and build only pinned stock code and native csg calls
   run, so the captured input is the input the stock body consumes. Locations are read through the pinned
   radiant.entities.get_world_grid_location captured at install, the function the stock body bound at load (:389), so
   a later swap of that global reaches neither. Every call first certifies the resolved
   _calculate_entity_visible_region against its pin; an override at any level, a capture fault, reentry, MP or an
   object other than the terrain service delegates to the captured slot owner (R289/V243 or stock). The bound
   (signature, union) pair survives a delegation: the union is a function of its signature under the pinned producer
   and the per-radius stock template, so it is valid whenever the certified path runs again. A build fault rethrows
   the original error and keeps the previous pair.

   Step certificate: the sandbox has no debug.getupvalue, so the module-local step cannot be read. Until CERT_CHECKS
   located entity regions over at least CERT_DISTINCT distinct cells have matched, every miss build checks that
   region:get_bounds() equals the stock template bounds (formula :384-388/:401-410 at the pinned step and the captured
   radius) translated by the captured projection, within half a cell. Only a build whose located regions all matched
   is cached; a mismatch or an unreadable bound disables V707 for the session (the slot owner runs from then on).
   This is evidence, not proof: a different step whose projections and template coincide on every checked position
   passes it. The pin itself is the host key above; nothing in stock, ACE or AOC writes that key at runtime.

   State is transient (weak-keyed by the service object), never saved; a load starts cold.
   Receipt: one bounded `V707 DELIVERED #1` the first time, outside a cell, a hit reuses a union that R289 would have
   rebuilt (a raw grid point changed). Objects admitted through V707.cell_admit book cell_* counters only.
]]

local MPGate = require 'lib.mp_gate'
local V237 = require 'patches.v237_terrain'

local V707 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v707'))
local _installed = false

local TS_FILE = 'services/server/terrain/terrain_service.lua'
local V237_FILE = 'patches/v237_terrain.lua'
-- { file suffix, linedefined, lastlinedefined, body hash } of the functions the game loads (stock release-949; ACE
-- 0.9.6.22 mixes only get_sky_visibility/is_sheltered into TerrainService; AOC V237 as installed).
local PINS = {
   entity_region = { TS_FILE, 390, 419, '3a31efff:1059' },
   calc_stock = { TS_FILE, 337, 349, '8b6c34c0:906' },
   update_stock = { TS_FILE, 238, 290, 'e4eb9dbb:2527' },
   calc_v237 = { V237_FILE, 185, 289, '945047f5:5546' },   -- 2026-11-30: V-1253's branch moves its cells' regions from the first (V-1477)
   update_v237 = { V237_FILE, 291, 347, '77ce7ce5:2653' },   -- 2026-11-01: V243's equivalence check tolerates a tag mismatch (moved 2026-11-30)
   getloc = { 'radiant/modules/entities.lua', 373, 376, '48e4a228:220' },
}
V707.PINS = PINS
local CERT_CHECKS, CERT_DISTINCT = 16, 4
local CENSUS_ROW_EVERY = 30   -- census row cadence in calls; v707_census_every overrides it at install

local _c = { calls = 0, hits = 0, raw_hits = 0, extra_hits = 0, misses = 0,
             miss_cold = 0, miss_count = 0, miss_radius = 0, miss_member = 0, miss_presence = 0, miss_cell = 0,
             changed_1 = 0, changed_2_3 = 0, changed_4_7 = 0, changed_8p = 0,
             citizens = 0, extra_raw_changed = 0, avoided_regions = 0, avoided_adds = 0,
             proj_calls = 0, proj_memo = 0, builds = 0, built_regions = 0, uncached = 0,
             cert_ok = 0, cert_skip = 0, cert_fail = 0, cert_done = 0, raw_unknown = 0, unclassified_hits = 0,
             capture_fault = 0, build_fault = 0, delegated_mp = 0, delegated_other = 0, delegated_foreign = 0,
             delegated_disabled = 0, reentrant = 0, disabled = 0,
             cell_calls = 0, cell_hits = 0, cell_extra_hits = 0, cell_misses = 0,
             census_v289_seen = 0, census_v289_hits = 0, census_inconsistent = 0, census_rows = 0,
             delivered = 0, receipt_err = 0, book_err = 0,
             -- census wall clocks (us): the shadow capture the fix would add per call, and the slot owner's wall split by
             -- the census classification of that call (extra = R289 rebuilt a union the fix would have reused)
             cap_us = 0, orig_us = 0, orig_raw_hit_us = 0, orig_raw_hit_n = 0, orig_extra_us = 0, orig_extra_n = 0,
             orig_miss_us = 0, orig_miss_n = 0 }
V707.counters = _c

local _clock = function() return 0 end
local function _bind_clock()
   local h = rawget(_G, '_host')
   if h and type(h.get_realtime_us) == 'function' then
      _clock = function() return require('lib.clock_us').now_us() end   -- V-1197
   end
end

local function _game_now()
   local ok, v = pcall(radiant.gamestate.now)
   return (ok and tonumber(v)) or -1
end
V707.orig = nil
V707.shape = nil
V707.step = nil
V707.mode = nil
V707._dep = {
   get_non_npc_populations = function() return stonehearth.population:get_non_npc_populations() end,
}

local _P = {}                                          -- pinned live functions, bound at install
local _state = setmetatable({}, { __mode = 'k' })      -- target -> { vec, union, raw }
local _cells = setmetatable({}, { __mode = 'k' })
local _busy = false
local _disabled = nil
local _cert = { ok = 0, done = false, distinct = {}, ndistinct = 0 }
local _faults_logged = 0

function V707.body_hash(fn)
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

local function _ends_with_path(src, suffix)
   if src == suffix then return true end
   local n = #suffix
   return #src > n and src:sub(-n) == suffix and src:sub(-n - 1, -n - 1) == '/'
end

local function _matches(fn, p)
   if type(fn) ~= 'function' then return false, 'missing' end
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source or d.short_src or ''):gsub('^[@=]', ''):gsub('\\', '/'):lower()
   if not (_ends_with_path(src, p[1]) and d.linedefined == p[2] and d.lastlinedefined == p[3]) then
      return false, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined)
   end
   local h, why = V707.body_hash(fn)
   if h ~= p[4] then return false, 'body ' .. tostring(h or why) .. ' pinned ' .. p[4] end
   return true
end
V707._matches = _matches

local function _pin(fn, p, what)
   local ok, why = _matches(fn, p)
   assert(ok, what .. ' is not the pinned body: ' .. tostring(why))
end

local function _service()
   local sh = rawget(_G, 'stonehearth')
   return sh and sh.terrain
end

-- Resolved lookup, so a class, instance or proxy override at any level fails the check. The terrain getter is
-- called through self exactly as the slot owner calls it, and the location getter is the pinned function the stock
-- body captured at load (terrain_service.lua:389), so a later swap of radiant.entities.get_world_grid_location
-- reaches neither stock nor V707.
local function _slots_ok(self)
   return rawequal(self._calculate_entity_visible_region, _P.entity_region)
end

local function _fault(kind, err)
   _c[kind .. '_fault'] = _c[kind .. '_fault'] + 1
   if _faults_logged < 3 then
      _faults_logged = _faults_logged + 1
      pcall(function() log:always('V707 %s fault, the slot owner runs #%d: %s', kind, _faults_logged, tostring(err)) end)
   end
end

local function _disable(why)
   if _disabled ~= nil then return end
   _disabled = why
   _c.disabled = 1
   _state = setmetatable({}, { __mode = 'k' })
   pcall(function() log:always('V707 DISABLED for this session (%s); the slot owner runs from now on', tostring(why)) end)
end

-- One enumeration. vec.p[player_id][entity_id] = false | { x, y, z, qx, qy } (entries are never mutated).
local function _capture(self, prev)
   local step, getloc = V707.step, _P.getloc
   local vec = { n = 0, r = self._sight_radius, s = step, p = {} }
   local list, entries = {}, {}
   local pp = prev and prev.p
   local proj, memo = 0, 0
   for player_id, pop in pairs(V707._dep.get_non_npc_populations()) do
      local t = nil
      local old = pp and pp[player_id]
      for _, entity in pop:get_citizens():each() do
         if t == nil then
            t = {}
            vec.p[player_id] = t
         end
         local id = entity:get_id()
         if id == nil or t[id] ~= nil then error('citizen id missing or repeated: ' .. tostring(id)) end
         local e = false
         local loc = getloc(entity)
         if loc then
            local x, y, z = loc.x, loc.y, loc.z
            if type(x) ~= 'number' or type(y) ~= 'number' or type(z) ~= 'number' then
               error('grid location is not numeric')
            end
            local o = old and old[id]
            if o and o[1] == x and o[2] == y and o[3] == z then
               e = o
               memo = memo + 1
            else
               local q = loc:project_onto_quantized_xz_plane(step)
               local qx, qy = q.x, q.y
               if type(qx) ~= 'number' or type(qy) ~= 'number' then error('projection is not numeric') end
               e = { x, y, z, qx, qy }
               proj = proj + 1
            end
         end
         t[id] = e
         local n = vec.n + 1
         vec.n = n
         list[n] = entity
         entries[n] = e
      end
   end
   _c.proj_calls = _c.proj_calls + proj
   _c.proj_memo = _c.proj_memo + memo
   return vec, list, entries
end

-- Projected equality: the union's whole input.
local function _same_cells(a, b)
   if a.n ~= b.n or a.r ~= b.r or a.s ~= b.s then return false end
   local bp = b.p
   for pid, t in pairs(a.p) do
      local u = bp[pid]
      if u == nil then return false end
      for id, e in pairs(t) do
         local f = u[id]
         if f == nil then return false end
         if e == false or f == false then
            if e ~= f then return false end
         elseif e[4] ~= f[4] or e[5] ~= f[5] then
            return false
         end
      end
   end
   return true
end

-- Raw equality: what R289 compares (aoc/patches/v237_terrain.lua:90-113).
local function _same_raw(a, b)
   if a.n ~= b.n or a.r ~= b.r then return false end
   local bp = b.p
   for pid, t in pairs(a.p) do
      local u = bp[pid]
      if u == nil then return false end
      for id, e in pairs(t) do
         local f = u[id]
         if f == nil then return false end
         if e == false or f == false then
            if e ~= f then return false end
         elseif e[1] ~= f[1] or e[2] ~= f[2] or e[3] ~= f[3] then
            return false
         end
      end
   end
   return true
end
V707._same_cells, V707._same_raw = _same_cells, _same_raw

local function _raw_changed(vec, raw)
   if raw == nil then return vec.n end
   local n = 0
   for pid, t in pairs(vec.p) do
      local u = raw.p[pid]
      for id, e in pairs(t) do
         local f = u and u[id]
         if e ~= false and f and (e[1] ~= f[1] or e[2] ~= f[2] or e[3] ~= f[3]) then n = n + 1 end
      end
   end
   return n
end

local function _book_miss(vec, prev)
   local reason, changed = 'cold', 0
   if prev ~= nil then
      if vec.n ~= prev.n then
         reason = 'count'
      elseif vec.r ~= prev.r or vec.s ~= prev.s then
         reason = 'radius'
      else
         local member, presence = false, false
         for pid, t in pairs(vec.p) do
            local u = prev.p[pid]
            for id, e in pairs(t) do
               local f = u and u[id]
               if f == nil then
                  member = true
               elseif e == false or f == false then
                  if e ~= f then presence = true end
               elseif e[4] ~= f[4] or e[5] ~= f[5] then
                  changed = changed + 1
               end
            end
         end
         reason = (member and 'member') or (presence and 'presence') or 'cell'
      end
   end
   _c['miss_' .. reason] = _c['miss_' .. reason] + 1
   if reason == 'cell' then
      local k = (changed <= 1 and 'changed_1') or (changed <= 3 and 'changed_2_3') or (changed <= 7 and 'changed_4_7')
         or 'changed_8p'
      _c[k] = _c[k] + 1
   end
end

local function _deliver(vec, changed)
   if _c.delivered ~= 0 then return end
   _c.delivered = 1
   if not pcall(function()
      log:always('V707 DELIVERED #1 a FOW tick reused the sight union of %d citizens although %d raw grid positions changed (projected cells, radius and membership unchanged; R289/stock rebuild %d entity regions and %d union adds)',
         vec.n, changed, vec.n, vec.n)
   end) then _c.receipt_err = _c.receipt_err + 1 end
end

-- Hit/miss against the bound signature. R289's raw cache is simulated (it is replaced only on its own miss); after a
-- delegation the real R289 ran instead, so the first classification afterwards books the hit as unclassified.
local function _classify(st, vec, cell)
   local prev = st.vec
   local hit = prev ~= nil and _same_cells(vec, prev)
   local unknown = st.raw_unknown == true
   local raw_hit = (not unknown) and st.raw ~= nil and _same_raw(vec, st.raw)
   local changed = 0
   if hit and not raw_hit and not unknown then changed = _raw_changed(vec, st.raw) end
   if not raw_hit then st.raw = vec end
   st.raw_unknown = nil
   local rh = raw_hit
   if unknown then
      rh = nil
      _c.raw_unknown = _c.raw_unknown + 1
      if hit and not cell then
         _c.calls = _c.calls + 1
         _c.citizens = _c.citizens + vec.n
         _c.hits = _c.hits + 1
         _c.unclassified_hits = _c.unclassified_hits + 1
         return hit, rh, 0
      end
   end
   if cell then
      _c.cell_calls = _c.cell_calls + 1
      if hit then
         _c.cell_hits = _c.cell_hits + 1
         if rh == false then _c.cell_extra_hits = _c.cell_extra_hits + 1 end
      else
         _c.cell_misses = _c.cell_misses + 1
      end
      return hit, rh
   end
   _c.calls = _c.calls + 1
   _c.citizens = _c.citizens + vec.n
   if hit then
      _c.hits = _c.hits + 1
      if raw_hit then
         _c.raw_hits = _c.raw_hits + 1
      else
         _c.extra_hits = _c.extra_hits + 1
         _c.extra_raw_changed = _c.extra_raw_changed + changed
         _c.avoided_regions = _c.avoided_regions + vec.n
         _c.avoided_adds = _c.avoided_adds + vec.n
      end
   else
      _c.misses = _c.misses + 1
      _book_miss(vec, prev)
   end
   return hit, rh, changed
end

-- Stock template bounds (terrain_service.lua:384-388, :401-410) for the certificate only.
local function _template_bounds(r, step)
   local half = step * 0.5
   local function quantize(v)
      local temp = v + half
      return temp - temp % step
   end
   local minor = r - quantize(r * 0.4)
   local ax0, ay0, ax1, ay1 = quantize(-r), quantize(-minor), quantize(r + 1), quantize(minor + 1)
   return { math.min(ax0, ay0), math.min(ay0, ax0), math.max(ax1, ay1), math.max(ay1, ax1) }
end

-- The native Point2 corners are integers built from float quantize results; a wrong step or projection moves a
-- corner by at least one whole cell, so a half-cell tolerance absorbs only the float-to-int conversion.
local function _near(a, b) return type(a) == 'number' and math.abs(a - b) < 0.5 end
local function _cert_one(region, e, vec, tb)
   if region:empty() then return 'skip', tb end
   tb = tb or _template_bounds(vec.r, vec.s)
   local b = region:get_bounds()
   local mn, mx = b.min, b.max
   if _near(mn.x, tb[1] + e[4]) and _near(mn.y, tb[2] + e[5]) and _near(mx.x, tb[3] + e[4]) and _near(mx.y, tb[4] + e[5]) then
      return 'ok', tb
   end
   return 'fail', tb
end

local function _cert_progress(e)
   _cert.ok = _cert.ok + 1
   _c.cert_ok = _c.cert_ok + 1
   if _cert.ndistinct < CERT_DISTINCT then
      local key = e[4] .. ',' .. e[5]
      if not _cert.distinct[key] then
         _cert.distinct[key] = true
         _cert.ndistinct = _cert.ndistinct + 1
      end
   end
   if _cert.ok >= CERT_CHECKS and _cert.ndistinct >= CERT_DISTINCT then
      _cert.done = true
      _cert.distinct = nil
      _c.cert_done = 1
   end
end

-- Union from the captured list, in its order. Returns the union and whether it may be cached.
local function _build(self, list, entries, vec)
   local Region2 = _radiant.csg.Region2
   local union = Region2()
   local clean = true
   local tb = nil
   for i = 1, #list do
      local region = self:_calculate_entity_visible_region(list[i])
      local e = entries[i]
      if e ~= false and not _cert.done and _disabled == nil then
         local okc, res, tb2 = pcall(_cert_one, region, e, vec, tb)
         if not okc then
            clean = false
            _c.cert_fail = _c.cert_fail + 1
            _disable('certificate unreadable: ' .. tostring(res))
         elseif res == 'ok' then
            tb = tb2
            _cert_progress(e)
         elseif res == 'skip' then
            clean = false
            _c.cert_skip = _c.cert_skip + 1
         else
            clean = false
            _c.cert_fail = _c.cert_fail + 1
            _disable(string.format('step certificate failed at projected cell %s,%s radius %s step %s',
               tostring(e[4]), tostring(e[5]), tostring(vec.r), tostring(vec.s)))
         end
      end
      union:add_region(region)
   end
   _c.builds = _c.builds + 1
   _c.built_regions = _c.built_regions + #list
   return union, clean and _disabled == nil
end

-- The real R289 is about to run (or ran) for this target; the simulation no longer mirrors it.
local function _raw_unknown(self)
   local st = _state[self]
   if st ~= nil then st.raw_unknown = true end
end

-- A delegation keeps the bound (signature, union) pair: the union is a function of its signature under the pinned
-- producer and the per-radius stock template, so it stays valid whenever the certified path runs again.
local function _fixed(self, ...)
   if MPGate.latched() then
      _c.delegated_mp = _c.delegated_mp + 1
      return V707.orig(self, ...)
   end
   local cell = _cells[self] == true
   if not cell and not rawequal(self, _service()) then
      _c.delegated_other = _c.delegated_other + 1
      return V707.orig(self, ...)
   end
   if _disabled ~= nil then
      _c.delegated_disabled = _c.delegated_disabled + 1
      return V707.orig(self, ...)
   end
   if _busy then
      _c.reentrant = _c.reentrant + 1
      _raw_unknown(self)
      return V707.orig(self, ...)
   end
   if not _slots_ok(self) then
      _c.delegated_foreign = _c.delegated_foreign + 1
      _raw_unknown(self)
      return V707.orig(self, ...)
   end
   _busy = true
   local st = _state[self]
   local ok, vec, list, entries = pcall(_capture, self, st and st.vec)
   if not ok then
      _busy = false
      _fault('capture', vec)
      _raw_unknown(self)
      return V707.orig(self, ...)
   end
   if st == nil then
      st = {}
      _state[self] = st
   end
   local hit, raw_hit, changed = _classify(st, vec, cell)
   if hit then
      st.vec = vec
      _busy = false
      if not cell and raw_hit == false then _deliver(vec, changed) end
      local terrain_region = self:_get_terrain_region()
      return st.union:intersect_region(terrain_region), terrain_region
   end
   local okb, union, clean = pcall(_build, self, list, entries, vec)
   _busy = false
   if not okb then
      st.raw_unknown = true
      _fault('build', union)
      error(union, 0)
   end
   if clean then
      st.vec, st.union = vec, union
   else
      _c.uncached = _c.uncached + 1
   end
   local terrain_region = self:_get_terrain_region()
   return union:intersect_region(terrain_region), terrain_region
end
V707.fixed = _fixed

local function _v289_hits()
   local c = type(V237) == 'table' and V237.counters
   local h = c and c.v289_hits
   if type(h) == 'number' then return h end
   return nil
end

local function _census_row(tag)
   _c.census_rows = _c.census_rows + 1
   log:always('V707CENSUS %s calls=%d would_hit=%d raw_hits=%d extra_hits=%d misses=%d miss_cold=%d miss_count=%d miss_radius=%d miss_member=%d miss_presence=%d miss_cell=%d changed_1=%d changed_2_3=%d changed_4_7=%d changed_8p=%d citizens=%d avoided_regions=%d proj_calls=%d proj_memo=%d v289_seen=%d v289_hits=%d inconsistent=%d faults=%d t_us=%.0f game_ms=%.0f cap_us=%.0f orig_us=%.0f orig_raw_hit_us=%.0f orig_raw_hit_n=%d orig_extra_us=%.0f orig_extra_n=%d orig_miss_us=%.0f orig_miss_n=%d book_err=%d',
      tag, _c.calls, _c.hits, _c.raw_hits, _c.extra_hits, _c.misses, _c.miss_cold, _c.miss_count, _c.miss_radius,
      _c.miss_member, _c.miss_presence, _c.miss_cell, _c.changed_1, _c.changed_2_3, _c.changed_4_7, _c.changed_8p,
      _c.citizens, _c.avoided_regions, _c.proj_calls, _c.proj_memo, _c.census_v289_seen, _c.census_v289_hits,
      _c.census_inconsistent, _c.capture_fault, _clock(), _game_now(), _c.cap_us, _c.orig_us, _c.orig_raw_hit_us,
      _c.orig_raw_hit_n, _c.orig_extra_us, _c.orig_extra_n, _c.orig_miss_us, _c.orig_miss_n, _c.book_err)
end

local function _census_book(st, vec, h0, dt_cap, dt_orig)
   local unclassified0 = _c.unclassified_hits
   local hit, raw_hit = _classify(st, vec, false)
   st.vec = vec
   _c.cap_us = _c.cap_us + dt_cap
   _c.orig_us = _c.orig_us + dt_orig
   if _c.unclassified_hits == unclassified0 then
      if not hit then
         _c.orig_miss_us, _c.orig_miss_n = _c.orig_miss_us + dt_orig, _c.orig_miss_n + 1
      elseif raw_hit then
         _c.orig_raw_hit_us, _c.orig_raw_hit_n = _c.orig_raw_hit_us + dt_orig, _c.orig_raw_hit_n + 1
      else
         _c.orig_extra_us, _c.orig_extra_n = _c.orig_extra_us + dt_orig, _c.orig_extra_n + 1
      end
   end
   local h1 = _v289_hits()
   if h0 ~= nil and h1 ~= nil then
      _c.census_v289_seen = _c.census_v289_seen + 1
      local actual = h1 > h0
      if actual then _c.census_v289_hits = _c.census_v289_hits + 1 end
      if raw_hit ~= nil and actual ~= raw_hit then _c.census_inconsistent = _c.census_inconsistent + 1 end
   end
   if _c.calls % CENSUS_ROW_EVERY == 0 then _census_row('SUMMARY') end
end

local function _after_census(st, vec, h0, dt_cap, t1, ...)
   local dt_orig = _clock() - t1
   if not pcall(_census_book, st, vec, h0, dt_cap, dt_orig) then _c.book_err = _c.book_err + 1 end
   return ...
end

local function _census(self, ...)
   if MPGate.latched() then
      _c.delegated_mp = _c.delegated_mp + 1
      return V707.orig(self, ...)
   end
   if not rawequal(self, _service()) then
      _c.delegated_other = _c.delegated_other + 1
      return V707.orig(self, ...)
   end
   if _busy then
      _c.reentrant = _c.reentrant + 1
      _raw_unknown(self)
      return V707.orig(self, ...)
   end
   if not _slots_ok(self) then
      _c.delegated_foreign = _c.delegated_foreign + 1
      _raw_unknown(self)
      return V707.orig(self, ...)
   end
   _busy = true
   local st = _state[self]
   local t0 = _clock()
   local ok, vec = pcall(_capture, self, st and st.vec)
   local dt_cap = _clock() - t0
   _busy = false
   if not ok then
      _fault('capture', vec)
      _raw_unknown(self)
      return V707.orig(self, ...)
   end
   if st == nil then
      st = {}
      _state[self] = st
   end
   local h0 = _v289_hits()
   local t1 = _clock()
   return _after_census(st, vec, h0, dt_cap, t1, V707.orig(self, ...))
end
V707.census = _census

-- Cell surface: admitted objects run the fix path and book cell_* counters only (no receipt).
function V707.cell_admit(obj) _cells[obj] = true end
function V707.cell_release(obj)
   _cells[obj] = nil
   _state[obj] = nil
end

function V707.snapshot()
   local s = {}
   for k, v in pairs(_c) do s[k] = v end
   s.mode, s.shape, s.step, s.disabled_reason = V707.mode, V707.shape, V707.step, _disabled
   s.cert_checks, s.cert_distinct = _cert.ok, _cert.ndistinct
   return s
end

-- Read-only view of a target's bound signature (offline suites and cells).
function V707._peek(obj)
   local st = _state[obj]
   return st and st.vec, st and st.union
end

function V707.report()
   if V707.mode == 'census' then
      _census_row('REPORT')
      return
   end
   log:always('V707 REPORT mode=%s calls=%d hits=%d raw_hits=%d extra_hits=%d misses=%d miss_cell=%d changed_1=%d citizens=%d avoided_regions=%d avoided_adds=%d proj_calls=%d proj_memo=%d builds=%d uncached=%d cert_ok=%d cert_done=%d faults=%d/%d delegated=%d/%d/%d/%d/%d disabled=%s',
      tostring(V707.mode), _c.calls, _c.hits, _c.raw_hits, _c.extra_hits, _c.misses, _c.miss_cell, _c.changed_1,
      _c.citizens, _c.avoided_regions, _c.avoided_adds, _c.proj_calls, _c.proj_memo, _c.builds, _c.uncached,
      _c.cert_ok, _c.cert_done, _c.capture_fault, _c.build_fault, _c.delegated_mp, _c.delegated_other,
      _c.delegated_foreign, _c.delegated_disabled, _c.reentrant, tostring(_disabled))
end

local function _resolve()
   local TS = radiant.mods.require('stonehearth.services.server.terrain.terrain_service')
   assert(type(TS) == 'table', 'TerrainService missing')
   assert(rawget(TS, '_aoc_v707') == nil, 'already patched')
   _pin(rawget(TS, '_calculate_entity_visible_region'), PINS.entity_region, '_calculate_entity_visible_region')
   _pin(radiant.entities.get_world_grid_location, PINS.getloc, 'radiant.entities.get_world_grid_location')
   local live, upd = rawget(TS, '_calculate_visible_region_for_players'), rawget(TS, '_update_regions')
   local shape
   if _matches(live, PINS.calc_v237) then
      assert(type(V237) == 'table', 'V237 module missing')
      _pin(V237._stock_calc_players, PINS.calc_stock, 'V243 wrapped body')
      _pin(upd, PINS.update_v237, '_update_regions (V243 replica)')
      shape = 'v237'
   else
      _pin(live, PINS.calc_stock, '_calculate_visible_region_for_players')
      _pin(upd, PINS.update_stock, '_update_regions')
      shape = 'stock'
   end
   local step = radiant.util.get_global_config('mods.stonehearth.visibility_step_size', 8)
   assert(type(step) == 'number' and step > 0 and step < math.huge, 'visibility step is not a positive number: ' .. tostring(step))
   assert(type(_radiant.csg.Region2) ~= 'nil', 'Region2 missing')
   return TS, live, shape, step
end

-- mode = 'fix' | 'census'
function V707.arm(mode)
   assert(mode == 'fix' or mode == 'census', 'unknown mode ' .. tostring(mode))
   local TS, live, shape, step = _resolve()
   _P.entity_region = rawget(TS, '_calculate_entity_visible_region')
   _P.getloc = radiant.entities.get_world_grid_location
   V707.orig, V707.shape, V707.step, V707.mode = live, shape, step, mode
   rawset(TS, '_calculate_visible_region_for_players', mode == 'fix' and _fixed or _census)
   rawset(TS, '_aoc_v707', mode)
   return shape
end

function V707.install(ctx)
   if _installed or ctx ~= 'server' then return end
   _installed = true
   if radiant.util.get_config('patches_enabled', true) == false then
      log:always('PATCH v707_fix SKIPPED (patches disabled -- baseline mode)')
      return
   end
   local fix = radiant.util.get_config('v707_fix', false) == true
   local census = radiant.util.get_config('v707_census', false) == true
   if not fix and not census then
      log:always('PATCH v707_fix SKIPPED (default off; candidate)')
      return
   end
   local mode = fix and 'fix' or 'census'
   _bind_clock()
   local every = tonumber(radiant.util.get_config('v707_census_every', CENSUS_ROW_EVERY))
   if every and every >= 1 and every == math.floor(every) then CENSUS_ROW_EVERY = every end
   local ok, err = pcall(V707.arm, mode)
   if mode == 'fix' then
      log:always('PATCH v707_fix %s', ok and ('INSTALLED (sight union reused when every citizen projection, radius and membership are unchanged; step '
         .. tostring(V707.step) .. ', over ' .. tostring(V707.shape) .. '; MP delegates)' .. (census and '; v707_census ignored' or ''))
         or ('SKIPPED err=' .. tostring(err)))
   else
      log:always('PATCH v707_census %s', ok and ('INSTALLED (read-only shadow signature over ' .. tostring(V707.shape)
         .. ', step ' .. tostring(V707.step) .. ')') or ('SKIPPED err=' .. tostring(err)))
   end
   if ok then
      pcall(function() require('lib.perf_counters').register('v707', _c) end)
   end
end

return V707
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 13250de5
