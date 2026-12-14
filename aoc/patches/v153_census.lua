--[[
   V-153 read-only census (gate v153_census, default OFF; server and client VM; no product change, no receipt).

   mutation_utils.displace_fixture (stonehearth/lib/building/mutation_utils.lua:1133-1146) runs _mutate_deformation
   (:696-735) with _displace_fixture (:1108-1131). The fixture moves first (:1116); when from_bid == to_bid the owner
   ALWAYS gets from_data:add_fixture(bid, to_sub_bid) (:1118-1119), also when the fixture already sits exactly there.
   RoomData/RoofData:add_fixture (room_data.lua:227-251, roof_data.lua:354-378) build a new owner through _new
   (room_data.lua:427-482), and a wall-owned fixture clones the whole WallMap (wall_map.lua:117-136); the other owners
   copy their fixtures map (building_data.lua:221-225, copied into each class by radiant.class's mixin). from_data is
   fetched before the move (:1112): borrowed blueprint data, or a Builder clone made in this call by
   _make_ready_to_move (:557-617). Every mutated/added datum then gets deferred_build (:728-734). Callers: the client
   preview on every drag step and the commit (selection_component.lua:293-307), the server command
   (building_service.lua:986-993).

   Recorded per displace_fixture call (a call-local, single-use context; originals run unprotected):
     - the move: fixture bid, owner/sub-owner before, target owner/sub-owner, same owner, same sub-owner; the owner's
       datum at entry (O0) and its mutation-map entry at entry;
     - every add_fixture/remove_fixture for this fixture on the wrapped owner classes: class, same owner, normalized
       membership before the call (wall branch: no direct entry and exactly the target wall holds a true flag;
       direct branch: a true direct entry and no wall holds it; plain owners: a true entry), private clone (not O0,
       the owner's datum read at entry, and the owner's entry in the mutated or added map -- O0 already is that
       entry when one existed at entry, so a private clone was made inside this call), reset flags clean (flushed
       and removed false) and the original's wall time. ELIGIBLE = same owner and sub-owner + normalized + private +
       clean flags: the narrow fast-path carrier of the Verified entry;
     - WallMap add_fixture/remove_fixture clones for this fixture;
     - after the call: the mutation maps by URI; each mutated/added datum is rebuilt once by deferred_build
       (:728-734), so these are this call's rebuild counts; the call's wall time.
   Renderer work (widget update_data) is V-139's census, not this one. The client VM prints a bounded summary row
   when its counters changed (its preview drags have no RPC route). The displace_fixture slot may be owned by the
   mass census counter (aoc/patches/mass_seam_census.lua); any other owner is refused.
]]

local V153 = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v153'))
local _installed = {}

local LIB = 'lib/building/'
local PINS = {
   displace_fixture = { LIB .. 'mutation_utils.lua', 1133, 1146, '7abff1c6:437' },
   room_add = { LIB .. 'room_data.lua', 227, 251, '717f04ad:732' },
   room_remove = { LIB .. 'room_data.lua', 253, 262, '860e8c05:449' },
   roof_add = { LIB .. 'roof_data.lua', 354, 378, '2884456d:732' },
   roof_remove = { LIB .. 'roof_data.lua', 380, 389, '93be6b54:449' },
   base_add = { LIB .. 'building_data.lua', 221, 225, '4d83fa06:275' },
   base_remove = { LIB .. 'building_data.lua', 227, 231, '24de90b2:274' },
   wallmap_add = { LIB .. 'wall_map.lua', 117, 136, '570649e3:1021' },
   wallmap_remove = { LIB .. 'wall_map.lua', 93, 108, 'cb88b7ec:883' },
}
V153.PINS = PINS
local MASS_SRC = 'aoc/patches/mass_seam_census.lua'
-- owner classes: tag, module, add/remove pins (plain owners carry the BuildingData copy)
local OWNERS = {
   { 'room', 'stonehearth.lib.building.room_data', 'room_add', 'room_remove' },
   { 'roof', 'stonehearth.lib.building.roof_data', 'roof_add', 'roof_remove' },
   { 'wall', 'stonehearth.lib.building.wall_data', 'base_add', 'base_remove' },
   { 'blocks', 'stonehearth.lib.building.blocks_data', 'base_add', 'base_remove' },
   { 'stairs', 'stonehearth.lib.building.stairs_data', 'base_add', 'base_remove' },
   { 'road', 'stonehearth.lib.building.road_data', 'base_add', 'base_remove' },
}
V153.OWNERS = OWNERS
local RING = 500
local CTX_STALE_US = 5000000

local _c = { calls = 0, returned = 0, ctx_leaked = 0, open_err = 0, same_owner = 0, same_sub = 0, cross_owner = 0,
             adds = 0, adds_same_owner = 0, normalized = 0, private = 0, private_added = 0, flags_clean = 0,
             eligible = 0, eligible_us = 0, adds_us = 0, add_returned_self = 0, removes = 0, wallmap_adds = 0,
             wallmap_removes = 0, dirty_mutated = 0, dirty_added = 0, dirty_removed = 0, rebuild_room = 0,
             rebuild_roof = 0, rebuild_wall = 0, rebuild_fixture = 0, rebuild_other = 0, us_sum = 0, us_max = 0,
             cell_calls = 0, ring_dropped = 0, err = 0 }
V153.counters = _c
local _adds_by = {}
for _, o in ipairs(OWNERS) do _adds_by[o[1]] = 0 end
V153.adds_by_class = _adds_by
local _rows = {}
V153._rows = _rows
V153._in_cell = false
V153._ctx = nil
V153._wrapped = {}
V153._ctx_name = nil

function V153.body_hash(fn)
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

-- 'stock' for the pinned body, 'mass' for the mass census counter when allowed, nil plus the reason otherwise.
local function _owner(fn, p, allow_mass)
   if type(fn) ~= 'function' then return nil, 'missing' end
   local src, d = _src(fn)
   if allow_mass and src:sub(-#MASS_SRC) == MASS_SRC then return 'mass' end
   local n = #p[1]
   if src:sub(-n) == p[1] and d.linedefined == p[2] and d.lastlinedefined == p[3] and V153.body_hash(fn) == p[4] then
      return 'stock'
   end
   return nil, src .. ':' .. tostring(d.linedefined) .. '-' .. tostring(d.lastlinedefined) .. ' ' .. tostring(V153.body_hash(fn))
end
V153._owner = _owner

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

local function _push(rec)
   if #_rows >= RING then
      table.remove(_rows, 1)
      _c.ring_dropped = _c.ring_dropped + 1
   end
   _rows[#_rows + 1] = rec
end

-- The context of the running displace_fixture for this fixture, or nil.
local function _active(fixture_bid)
   local ctx = V153._ctx
   if ctx == nil or ctx.failed or ctx.fixture ~= fixture_bid then return nil end
   if _clock() - ctx.t0 > CTX_STALE_US then return nil end
   return ctx
end

local function _open(fixture, to_bid, to_sub_bid)
   local ctx = { t0 = _clock(), fixture = fixture:get_bid(), from = fixture:get_owner_bid(), from_sub = fixture:get_owner_sub_bid(),
                 to = to_bid, to_sub = to_sub_bid, adds = 0, add_us = 0, removes = 0, wm_adds = 0, wm_removes = 0,
                 eligible = 0, normalized = -1, private = -1, class = '-' }
   ctx.same_owner = ctx.from == to_bid
   ctx.same_sub = ctx.from_sub == to_sub_bid
   if ctx.from ~= -1 then
      ctx.O0 = stonehearth.building:get_data(ctx.from)
   end
   return ctx
end

-- Membership of fixture f on datum self before add_fixture, exactly as the shipped bodies read it.
local function _normalized(tag, self, f, sub)
   local direct = self.fixtures and self.fixtures[f]
   if tag ~= 'room' and tag ~= 'roof' then
      return rawequal(direct, true)
   end
   local holders, target_true = 0, false
   for _, walls in self.wall_map:each() do
      for _, wall in ipairs(walls) do
         local v = wall.fixtures and wall.fixtures[f]
         if v ~= nil then
            holders = holders + 1
            if wall.wall_id == sub and rawequal(v, true) then target_true = true end
         end
      end
   end
   if sub and sub ~= self:get_bid() then
      return direct == nil and holders == 1 and target_true
   end
   return rawequal(direct, true) and holders == 0
end
V153._normalized = _normalized

local function _pre_add(ctx, tag, self, f, sub)
   local bid = self:get_bid()
   local mutated, added = stonehearth.building:get_all_mutation_data()
   local rec = { tag = tag, same_owner = (bid == ctx.from and ctx.same_owner) }
   rec.normalized = _normalized(tag, self, f, sub)
   rec.private_added = added ~= nil and rawequal(self, added[bid])
   rec.private = (not rawequal(self, ctx.O0)) and ((mutated ~= nil and rawequal(self, mutated[bid])) or rec.private_added)
   rec.flags_clean = self.flushed == false and self.removed == false
   return rec
end

local function _book_add(ctx, rec, self, us, ret)
   us = tonumber(us) or 0
   if us < 0 then us = 0 end
   ctx.adds = ctx.adds + 1
   ctx.add_us = ctx.add_us + us
   _c.adds = _c.adds + 1
   _c.adds_us = _c.adds_us + us
   _adds_by[rec.tag] = (_adds_by[rec.tag] or 0) + 1
   if rawequal(ret, self) then _c.add_returned_self = _c.add_returned_self + 1 end
   if not rec.same_owner then return end
   _c.adds_same_owner = _c.adds_same_owner + 1
   if rec.normalized then _c.normalized = _c.normalized + 1 end
   if rec.private then _c.private = _c.private + 1 end
   if rec.private and rec.private_added then _c.private_added = _c.private_added + 1 end
   if rec.flags_clean then _c.flags_clean = _c.flags_clean + 1 end
   ctx.class = rec.tag
   ctx.normalized = rec.normalized and 1 or 0
   ctx.private = rec.private and 1 or 0
   if ctx.same_sub and rec.normalized and rec.private and rec.flags_clean then
      ctx.eligible = ctx.eligible + 1
      _c.eligible = _c.eligible + 1
      _c.eligible_us = _c.eligible_us + us
   end
end

local function _after_add(ctx, rec, self, t0, ...)
   local us = _clock() - t0
   if rec then
      if not pcall(_book_add, ctx, rec, self, us, (...)) then _c.err = _c.err + 1 end
   end
   return ...
end

local function _uri_tag(d, uris)
   local u = d:get_uri()
   return uris[u] or 'other'
end

local function _close(ctx, t0, ...)
   _c.returned = _c.returned + 1
   local us = _clock() - t0
   if V153._ctx == ctx then V153._ctx = nil end
   if ctx and not ctx.failed then
      if not pcall(function()
            if us < 0 then us = 0 end
            _c.us_sum = _c.us_sum + us
            if us > _c.us_max then _c.us_max = us end
            if ctx.same_owner then _c.same_owner = _c.same_owner + 1 else _c.cross_owner = _c.cross_owner + 1 end
            if ctx.same_sub then _c.same_sub = _c.same_sub + 1 end
            if V153._in_cell then _c.cell_calls = _c.cell_calls + 1 end
            local mutated, added, removed = stonehearth.building:get_all_mutation_data()
            local cnt = { mutated = 0, added = 0, removed = 0, room = 0, roof = 0, wall = 0, fixture = 0, other = 0 }
            for _, d in pairs(mutated or {}) do
               cnt.mutated = cnt.mutated + 1
               local tg = _uri_tag(d, V153._uris)
               cnt[tg] = cnt[tg] + 1
            end
            for _, d in pairs(added or {}) do
               cnt.added = cnt.added + 1
               local tg = _uri_tag(d, V153._uris)
               cnt[tg] = cnt[tg] + 1
            end
            for _ in pairs(removed or {}) do cnt.removed = cnt.removed + 1 end
            _c.dirty_mutated = _c.dirty_mutated + cnt.mutated
            _c.dirty_added = _c.dirty_added + cnt.added
            _c.dirty_removed = _c.dirty_removed + cnt.removed
            _c.rebuild_room = _c.rebuild_room + cnt.room
            _c.rebuild_roof = _c.rebuild_roof + cnt.roof
            _c.rebuild_wall = _c.rebuild_wall + cnt.wall
            _c.rebuild_fixture = _c.rebuild_fixture + cnt.fixture
            _c.rebuild_other = _c.rebuild_other + cnt.other
            _push({ vm = V153._ctx_name, tick = _now(), fixture = ctx.fixture, from = ctx.from, to = ctx.to, from_sub = tostring(ctx.from_sub),
                    to_sub = tostring(ctx.to_sub), same_owner = ctx.same_owner and 1 or 0, same_sub = ctx.same_sub and 1 or 0,
                    adds = ctx.adds, class = ctx.class, normalized = ctx.normalized, private = ctx.private,
                    eligible = ctx.eligible, add_us = ctx.add_us, us = us, removes = ctx.removes, wm_adds = ctx.wm_adds,
                    wm_removes = ctx.wm_removes, mutated = cnt.mutated, added = cnt.added, removed = cnt.removed, rooms = cnt.room,
                    roofs = cnt.roof, walls = cnt.wall, cell = V153._in_cell and 1 or 0 })
         end) then _c.err = _c.err + 1 end
   end
   return ...
end

-- Read-only views for the cell.
function V153.snapshot()
   local c = {}
   for k, v in pairs(_c) do c[k] = v end
   for k, v in pairs(_adds_by) do c['add_' .. k] = v end
   return c
end

function V153.summary_row(ctx_name)
   local parts = {}
   for _, k in ipairs({ 'calls', 'returned', 'same_owner', 'same_sub', 'adds_same_owner', 'normalized', 'private', 'private_added', 'eligible',
                        'eligible_us', 'adds_us', 'wallmap_adds', 'removes', 'rebuild_room', 'rebuild_roof', 'rebuild_wall', 'us_sum', 'err' }) do
      parts[#parts + 1] = k .. '=' .. tostring(math.floor(_c[k] or 0))
   end
   return 'V153CENSUS ' .. tostring(ctx_name) .. ' ' .. table.concat(parts, ' ')
end

-- Pins first: nothing is wrapped until every slot of the class is the shipped body.
local function _check_owner(tag, cls, add_pin, remove_pin)
   assert(type(cls) == 'table', tag .. ' class missing')
   local oa, wa = _owner(rawget(cls, 'add_fixture'), PINS[add_pin], false)
   assert(oa, tag .. ' add_fixture drifted: ' .. tostring(wa))
   local orm, wr = _owner(rawget(cls, 'remove_fixture'), PINS[remove_pin], false)
   assert(orm, tag .. ' remove_fixture drifted: ' .. tostring(wr))
   assert(rawget(cls, '_aoc_v153c') == nil, tag .. ' already wrapped')
end

local function _wrap_owner(tag, cls)
   local add, rem = rawget(cls, 'add_fixture'), rawget(cls, 'remove_fixture')
   rawset(cls, '_aoc_v153c', true)
   cls.add_fixture = function(self, fixture_bid, ...)
      local ctx = _active(fixture_bid)
      if not ctx then return add(self, fixture_bid, ...) end
      local okP, rec = pcall(_pre_add, ctx, tag, self, fixture_bid, (...))
      if not okP then _c.err = _c.err + 1; rec = nil end
      local t0 = _clock()
      return _after_add(ctx, rec, self, t0, add(self, fixture_bid, ...))
   end
   cls.remove_fixture = function(self, fixture_bid, ...)
      local ctx = _active(fixture_bid)
      if ctx then
         ctx.removes = ctx.removes + 1
         _c.removes = _c.removes + 1
      end
      return rem(self, fixture_bid, ...)
   end
end

local function _check_wallmap(WM)
   assert(type(WM) == 'table', 'WallMap missing')
   local oa, wa = _owner(rawget(WM, 'add_fixture'), PINS.wallmap_add, false)
   assert(oa, 'WallMap add_fixture drifted: ' .. tostring(wa))
   local orm, wr = _owner(rawget(WM, 'remove_fixture'), PINS.wallmap_remove, false)
   assert(orm, 'WallMap remove_fixture drifted: ' .. tostring(wr))
   assert(rawget(WM, '_aoc_v153c') == nil, 'WallMap already wrapped')
end

local function _wrap_wallmap(WM)
   local add, rem = rawget(WM, 'add_fixture'), rawget(WM, 'remove_fixture')
   rawset(WM, '_aoc_v153c', true)
   WM.add_fixture = function(self, fixture_id, ...)
      local ctx = _active(fixture_id)
      if ctx then
         ctx.wm_adds = ctx.wm_adds + 1
         _c.wallmap_adds = _c.wallmap_adds + 1
      end
      return add(self, fixture_id, ...)
   end
   WM.remove_fixture = function(self, fixture_id, ...)
      local ctx = _active(fixture_id)
      if ctx then
         ctx.wm_removes = ctx.wm_removes + 1
         _c.wallmap_removes = _c.wallmap_removes + 1
      end
      return rem(self, fixture_id, ...)
   end
end

-- classes: { mutation_utils = M, WallMap = WM, owners = { tag -> class }, uris = { uri -> tag } }. Returns the
-- displace_fixture owner and the list of skipped owner classes.
function V153.arm(classes, ctx_name)
   local M = classes.mutation_utils
   assert(type(M) == 'table', 'mutation_utils missing')
   assert(rawget(M, '_aoc_v153c') == nil, 'already installed')
   local disp = rawget(M, 'displace_fixture')
   local od, wd = _owner(disp, PINS.displace_fixture, true)
   assert(od, 'displace_fixture foreign: ' .. tostring(wd))
   assert(_bind_clock(), '_host:get_realtime_us missing')
   _check_wallmap(classes.WallMap)
   local skipped, accepted = {}, {}
   for _, o in ipairs(OWNERS) do
      local cls = classes.owners and classes.owners[o[1]]
      local ok, err = pcall(_check_owner, o[1], cls, o[3], o[4])
      if ok then accepted[#accepted + 1] = { o[1], cls } else skipped[#skipped + 1] = tostring(err) end
   end
   assert(accepted[1] and accepted[1][1] == 'room', 'room owner refused: ' .. table.concat(skipped, '; '))
   _wrap_wallmap(classes.WallMap)
   for _, a in ipairs(accepted) do
      _wrap_owner(a[1], a[2])
      V153._wrapped[a[1]] = true
   end
   V153._uris = classes.uris or {}
   V153._ctx_name = ctx_name
   rawset(M, '_aoc_v153c', true)
   M.displace_fixture = function(fixture, to_bid, pos_w, direction, to_sub_bid, ...)
      _c.calls = _c.calls + 1
      if V153._ctx ~= nil then
         -- stock never nests this call: a context still open was left by a throw
         _c.ctx_leaked = _c.ctx_leaked + 1
         V153._ctx = nil
      end
      local okO, ctx = pcall(_open, fixture, to_bid, to_sub_bid)
      if not okO then
         _c.open_err = _c.open_err + 1
         ctx = { failed = true, t0 = _clock() }
      end
      V153._ctx = ctx
      local t0 = _clock()
      return _close(ctx, t0, disp(fixture, to_bid, pos_w, direction, to_sub_bid, ...))
   end
   return od, skipped
end

local function _classes()
   local function req(p)
      local m = radiant.mods.require(p)
      return m
   end
   local owners, uris = {}, {}
   for _, o in ipairs(OWNERS) do
      local cls = req(o[2])
      owners[o[1]] = cls
      if type(cls) == 'table' and type(cls.URI) == 'string' then uris[cls.URI] = o[1] end
   end
   local FD = req('stonehearth.lib.building.fixture_data')
   if type(FD) == 'table' and type(FD.URI) == 'string' then uris[FD.URI] = 'fixture' end
   return { mutation_utils = req('stonehearth.lib.building.mutation_utils'), WallMap = req('stonehearth.lib.building.wall_map'),
            owners = owners, uris = uris }
end

function V153.install(ctx)
   if (ctx ~= 'server' and ctx ~= 'client') or _installed[ctx] then return end
   _installed[ctx] = true
   if radiant.util.get_config('v153_census', false) ~= true then
      log:always('PATCH v153_census SKIPPED (default off; census only) ctx=%s', ctx)
      return
   end
   local owner, skipped = nil, {}
   local ok, err = pcall(function() owner, skipped = V153.arm(_classes(), ctx) end)
   log:always('PATCH v153_census %s ctx=%s', ok and string.format('INSTALLED (read-only: fixture displacement, same-owner membership, private-clone carrier, rebuild counts; displace owner=%s; skipped owners=%d%s)',
      tostring(owner), #skipped, #skipped > 0 and (' ' .. table.concat(skipped, '; ')) or '') or ('SKIPPED err=' .. tostring(err)), ctx)
   if not ok then return end
   pcall(function() require('lib.perf_counters').register('v153_' .. ctx, _c) end)
   -- The client VM has no RPC route here: a bounded summary row whenever its counters moved.
   if ctx == 'client' and type(radiant.set_realtime_interval) == 'function' then
      local last, rows_left = -1, 200
      pcall(radiant.set_realtime_interval, 'aoc v153 census client summary', 30000, function()
         if rows_left > 0 and _c.returned ~= last then
            last = _c.returned
            rows_left = rows_left - 1
            log:always('%s', V153.summary_row('client'))
         end
      end)
   end
end

return V153
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 1dcd176b
