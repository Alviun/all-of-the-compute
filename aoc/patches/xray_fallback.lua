--[[
   V-410 A building without standing walls keeps its roof in x-ray (gate xray_fallback, default OFF, opt-in;
   mods.aoc.xray_fallback=true; client; stock and ACE, which leaves the service alone).

   Stock BuildingVisionService hides every roof entry in x-ray, at the mode switch (_on_vision_changed :574-576) and
   for a roof that registers later (_roof_renderer_changed :192-194). A building whose shell is its roof therefore
   vanishes in x-ray while its floor and roads stay (Alviun 2026-08-24): stepped roofs down to the ground, a pavilion,
   and ACE's low Northern Alliance houses (turf_stone_hut_t1_ace and its kin: one-block room walls, three-block stone
   wall blocks, triangular roof gables; Alviun 2026-12-21). x-ray is for looking inside; such a house has no wall to
   look past.

   The rule (C-446's binding redesign, CR-268; standing walls CR-1000): in x-ray a roof is shown when its building is
   known and that building has no standing wall along a quarter of its outline; every other roof is hidden as in
   stock. A wall piece stands when its mean height (voxels over footprint) is at least 3.5 blocks; it then counts its
   length. A piece whose shape cannot be read stands. The outline is the perimeter of the building's replicated bounds;
   a building without bounds yet (a plan) is walled by any standing wall. Walls and roofs are bound to their building:
   build widgets through stonehearth.building:get_building_for(bid) (the bid of a wall, roof or blocks widget), built
   structures through their owner or, if private, exact containment in the client's replicated building bounds.
   Count a wall against every possible house. A roof needs exactly one. Walls are the wall, perimeter wall and roof perimeter
   wall widgets, wall blocks (block kinds WALL_*) and structures with a wall normal; roofs are roof widgets, roof
   blocks and structures that vanish on their level. Fixtures, floors, roads and stairs are neither. Any lookup that
   fails (an unknown building) counts as unknown: an unknown roof stays hidden, and while any standing wall's building
   is unknown every roof is hidden (stock).

   The roofs are set after the stock body (with V-343's and V-438's wrappers, which this wraps from outside), and only
   where a change can move them (G-1471): a roof that registers sets its own entry, the one the service holds now; a
   wall that registers or goes sets its building's roofs only when that building moves between walled and not; every
   roof is set when the vision mode becomes x-ray (_on_vision_changed) and when the number of standing walls of an
   unknown building moves between 0 and 1 or more. A building's bounds can grow without a registration; the next
   switch to x-ray settles it. A hundred roofs on one house are a hundred writes, not 5 050, and a
   wall registered again in the same building writes nothing. Normal and RPG modes are never touched. Nothing is
   saved; the records are rebuilt as the renderers register. A wall placed by bounds that is still unknown in x-ray is
   asked again every 30 frames, at most 40 times, by one render-frame trace that leaving x-ray ends.

   Install: an atomic preflight before anything is published: renderer_changed must be the stock body (:198-308),
   _roof_renderer_changed and renderer_destroyed the stock bodies or V-343's wrapper (its marker _sperf_v343), and
   _on_vision_changed the stock body or V-438's (_sperf_v438 on the service, its own wrapper on the class). The
   service bound its own _on_vision_changed when it started (:89), so without V-438's adoption (no ACE, or
   v438_fix=false) a wrapper on the class is never called: the listener is then registered again to look the method
   up per delivery, new before old, as V-438 does.
]]

local XF = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('xrayfb'))

local _installed = false
local _c = { shown = 0, hidden = 0, reconciles = 0, walls = 0, low = 0, roofs = 0, unknown = 0, faults = 0, delivered = 0, adopted = 0, retries = 0, late = 0 }
XF.counters = _c
XF._cell_active = false

local SRC = 'stonehearth/services/client/building_vision/building_vision_service.lua'
local SPANS = { renderer_changed = { 198, 308 }, _roof_renderer_changed = { 188, 195 }, renderer_destroyed = { 93, 145 }, _on_vision_changed = { 567, 584 } }
local WALL_URIS = {
   ['stonehearth:build2:entities:wall_widget'] = true,
   ['stonehearth:build2:entities:perimeter_wall_widget'] = true,
   ['stonehearth:build2:entities:temp_perimeter_wall_widget'] = true,
   ['stonehearth:build2:entities:roof_perimeter_wall_widget'] = true,
}

local STAND_H, WALLED_SHARE, UNREAD = 3.5, 0.25, 1e6

-- per renderer id: its kind ('wall' | 'roof'), building id (false when unknown), blueprint id (to ask again) and, for
-- a wall, its standing length (0 when low)
local _kind, _bld, _bidof, _len = {}, {}, {}, {}
local _spatial = {}        -- ids only; never retain an entity across renderer changes
local _walls = {}          -- building id -> number of standing walls
local _slen = {}           -- building id -> their total length
local _unknown_walls = 0   -- standing walls whose building is unknown
XF._kind, XF._bld, XF._walls, XF._slen, XF._len = _kind, _bld, _walls, _slen, _len
XF._deps = {
   -- Client BuildingService:get_building_for also checks perimeter widgets without a blueprint.
   building_for = function(bid)
      local svc = stonehearth.building
      if svc and type(svc.get_building_for) == 'function' then return svc:get_building_for(bid) end
      return nil
   end,
   wall_from = function(kind) return kind >= stonehearth.constants.building.block_kinds.WALL_N end,
   roof_kind = function() return stonehearth.constants.building.block_kinds.ROOF end,
   frame_trace = function(fn) return _radiant.client.trace_render_frame():on_frame_start('aoc xray_fallback retry', fn) end,
}

local function _stock(fn, name)
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source):gsub('\\', '/')
   return src:find(SRC, 1, true) ~= nil and d.linedefined == SPANS[name][1] and d.lastlinedefined == SPANS[name][2]
end

-- As in renderers/building2/building_renderer.lua:13,34: ClientBuilding has no server get_bounds().
-- The origin is the minimum corner of the desired region. Do not inflate, flatten,
-- round or substitute the parent's position. A missing component can be a trace race.
local function _boxes()
   local rows = {}
   for id, house in stonehearth.building._buildings:each() do
      if not house or not house:is_valid() then return false end
      local component = house:get('stonehearth:build2:building')
      local data = component and component.__saved_variables:get_data()
      local box = data and data.bounds
      if not box then return false end
      -- A plan without built parts has an empty box; its widgets use their bids.
      if box:get_area() > 0 then rows[id] = box end
   end
   return rows
end

local function _match(id, kind, boxes)
   if not boxes then return false end
   local e = radiant.entities.get_entity(id)
   if not e or not e:is_valid() then return false end
   local p = radiant.entities.get_world_grid_location(e)
   if not p then return false end
   local first, many
   for house, box in pairs(boxes) do
      local lo, hi = box.min, box.max
      if lo.x <= p.x and p.x < hi.x and lo.y <= p.y and p.y < hi.y and lo.z <= p.z and p.z < hi.z then
         if first then
            if kind ~= 'wall' then return false end
            many = many or { [first] = true }
            many[house] = true
         else
            first = house
         end
      end
   end
   return many or first or false
end

-- A wall piece's standing length: its longer side when its mean height is at least STAND_H, else 0. A triangular
-- gable averages half its peak. Unreadable stands (UNREAD), so the building hides its roofs as the game does.
function XF._standing(region)
   if region:empty() then return 0 end
   local b = region:get_bounds()
   local dx, dz = b.max.x - b.min.x, b.max.z - b.min.z
   if dx <= 0 or dz <= 0 then return 0 end
   return region:get_area() / (dx * dz) >= STAND_H and math.max(dx, dz) or 0
end
local function _measure(get)
   local ok, n = pcall(function() return XF._standing(get()) end)
   return ok and type(n) == 'number' and n or UNREAD
end

-- kind, building (or set for an overlapping wall), bid, needs bounds refresh, standing length (walls)
function XF._classify(entity)
   local uri = entity:get_uri()
   local function widget_bld(bid)
      if type(bid) ~= 'number' then return false end
      local ok, b = pcall(XF._deps.building_for, bid)
      return (ok and b) or false
   end
   if WALL_URIS[uri] then
      local pw = entity:get(radiant.entities.get_entity_data(entity, 'stonehearth:build2:widget').component):get_data()
      local bid = pw:get_bid()
      return 'wall', widget_bld(bid), bid, nil, _measure(function() return pw:get_real_region() end)
   elseif uri == 'stonehearth:build2:entities:roof_widget' then
      local bid = entity:get('stonehearth:build2:roof_widget'):get_data():get_bid()
      return 'roof', widget_bld(bid), bid
   elseif uri == 'stonehearth:build2:entities:blocks_widget' then
      local data = entity:get('stonehearth:build2:blocks_widget'):get_data()
      local kind = data:get_kind()
      local bid = data:get_bid()
      if kind == XF._deps.roof_kind() then return 'roof', widget_bld(bid), bid end
      if kind and XF._deps.wall_from(kind) then
         return 'wall', widget_bld(bid), bid, nil, _measure(function() return data:get_real_region() end)
      end
      return nil
   elseif uri == 'stonehearth:build2:entities:structure' then
      local s = entity:get('stonehearth:build2:structure')
      local vis = s and s:get_vis_options()
      if not vis then return nil end
      -- its owner when the client has it, else the building that holds its blueprint id
      local ok, b = pcall(function() local o = s:get_owning_building(); return o and o:is_valid() and o:get_id() end)
      local okb, bid = pcall(function() return s:get_bid() end)
      bid = okb and type(bid) == 'number' and bid > 0 and bid or nil
      local bld = (ok and b) or widget_bld(bid)
      local geo = not bld and not bid
      -- the built shape so far; the structure renderer registers again on every change of it
      if vis.normal then
         return 'wall', bld, bid, geo, _measure(function() return entity:get('region_collision_shape'):get_region():get() end)
      end
      if vis.vanish_on_level then return 'roof', bld, bid, geo end
   end
   return nil
end

-- only standing walls count; a low one is recorded and moves nothing
local function _bump(b, d, len)
   if not len or len <= 0 then return end
   if not b then
      _unknown_walls = math.max(0, _unknown_walls + d)
      if d == 1 then _c.unknown = _c.unknown + 1 end
   elseif type(b) == 'table' then
      for house in pairs(b) do _bump(house, d, len) end
   else
      local count = (_walls[b] or 0) + d
      _walls[b] = count > 0 and count or nil
      _slen[b] = count > 0 and (_slen[b] or 0) + d * len or nil
   end
end

local function _forget(id)
   if _kind[id] == 'wall' then _bump(_bld[id], -1, _len[id]) end
   _kind[id], _bld[id], _bidof[id], _spatial[id], _len[id] = nil, nil, nil, nil, nil
end

local function _record(id, k, b, bid, geo, len)
   _forget(id)
   if not k then return end
   _kind[id], _bld[id], _bidof[id], _spatial[id] = k, b, bid, geo or nil
   if k == 'wall' then
      len = len or UNREAD
      _len[id] = len
      _bump(b, 1, len)
   end
end

local function _perimeter(b)
   local map = stonehearth.building._buildings
   local house = map:contains(b) and map:get(b)
   local data = house and house:is_valid() and house:get('stonehearth:build2:building').__saved_variables:get_data()
   local box = data and data.bounds
   if not box or box:get_area() <= 0 then return nil end
   return 2 * ((box.max.x - box.min.x) + (box.max.z - box.min.z))
end

-- walled: standing walls along at least WALLED_SHARE of the outline; without readable bounds, any standing wall
function XF.walled(b)
   if not b or type(b) == 'table' or not _walls[b] then return false end
   local ok, per = pcall(_perimeter, b)
   if not ok or not per then return true end
   return (_slen[b] or 0) >= WALLED_SHARE * per
end
local _walled = XF.walled

-- one roof: its entry as the service holds it now, in x-ray only
function XF.apply(svc, id)
   if svc._mode ~= 'xray' then return end
   local entry = svc.roofs and svc.roofs[id]
   if not entry then return end
   local rb = _bld[id]
   local show = (_kind[id] == 'roof' and rb and _unknown_walls == 0 and not _walled(rb)) and true or false
   local ok = pcall(entry.set_visible, entry, show)
   if not ok then _c.faults = _c.faults + 1
   elseif show then
      _c.shown = _c.shown + 1
      if not XF._cell_active and _c.delivered == 0 then
         _c.delivered = 1
         log:always('XRAYFB DELIVERED #1 a building without standing walls kept its roof in x-ray')
      end
   else
      _c.hidden = _c.hidden + 1
   end
end

-- every roof of building b (all roofs when b is nil), in x-ray only
function XF.reconcile(svc, b)
   if svc._mode ~= 'xray' then return end
   _c.reconciles = _c.reconciles + 1
   for id in pairs(svc.roofs or {}) do
      if b == nil or _bld[id] == b then XF.apply(svc, id) end
   end
end


-- Capture true AND false flags for every member, only for a multi-house wall.
local function _overlap(old, new)
   if type(old) ~= 'table' and type(new) ~= 'table' then return end
   local flags = {}
   local function capture(b)
      if type(b) == 'table' then
         for h in pairs(b) do flags[h] = _walled(h) end
      elseif b then flags[b] = _walled(b) end
   end
   capture(old)
   capture(new)
   return flags
end

local function _snapshot()
   local ok, boxes = pcall(_boxes)
   return ok and boxes or false
end

local function _located(id, kind, boxes)
   local ok, b = pcall(_match, id, kind, boxes)
   return ok and b or false
end

-- Client data may arrive late. Refresh even previously matched structures once per x-ray entry;
-- entries whose building was unknown are asked again when the view becomes x-ray, before every roof is set.
-- only_unknown: the later retry, which asks again only for structures placed by bounds that are still unknown.
function XF.resolve_unknown(only_unknown)
   local found = {}
   local boxes = next(_spatial) and _snapshot()
   for id, b in pairs(_bld) do
      local bid = _bidof[id]
      if _spatial[id] then
         if not only_unknown or b == false then
            local nb = _located(id, _kind[id], boxes)
            if nb ~= b then found[#found + 1] = { id, nb, nil, true, _len[id] } end
         end
      elseif not only_unknown and b == false and type(bid) == 'number' then
         local ok, nb = pcall(XF._deps.building_for, bid)
         if ok and nb then found[#found + 1] = { id, nb, bid, nil, _len[id] } end
      end
   end
   -- recorded after the walk: _record clears and sets the entry, which pairs() must not see mid-walk
   local resolved = 0
   for _, f in ipairs(found) do
      if not _bld[f[1]] and f[2] then resolved = resolved + 1 end
      _record(f[1], _kind[f[1]], f[2], f[3], f[4], f[5])
   end
   _c.resolved = (_c.resolved or 0) + resolved
   return resolved
end
function XF.unknown_now() return _unknown_walls end

-- A structure's position and its house's bounds reach the client by separate updates, and the client can run seconds
-- behind the server (V-410 village leg: one wall registered before the bounds that hold it arrived, the game then
-- paused, so no later event asked again and every roof stayed hidden). While such an entry is unknown in x-ray, ask
-- again every RETRY_EVERY frames, at most RETRY_MAX times; leaving x-ray or nothing left to ask ends it.
local RETRY_EVERY, RETRY_MAX = 30, 40
local _retry = { trace = nil }
XF._retry = _retry

-- Only an unknown standing wall arms it: that hides every roof. An unknown roof hides only itself, and one standing
-- in two houses never resolves.
local function _pending()
   for id in pairs(_spatial) do
      if _bld[id] == false and _kind[id] == 'wall' and (_len[id] or 0) > 0 then return true end
   end
   return false
end

function XF.stop_retry()
   local t = _retry.trace
   _retry.trace = nil
   if t then
      if not pcall(function() t:destroy() end) then _c.faults = _c.faults + 1 end
   end
end

function XF.retry_tick(svc, state)
   state.frames = state.frames + 1
   if state.frames < RETRY_EVERY then return end
   state.frames, state.tries = 0, state.tries + 1
   if svc._mode ~= 'xray' then return XF.stop_retry() end
   _c.retries = _c.retries + 1
   local n = XF.resolve_unknown(true)
   if n > 0 then
      _c.late = _c.late + n
      XF.reconcile(svc, nil)
   end
   if not _pending() or state.tries >= RETRY_MAX then XF.stop_retry() end
end

function XF.arm_retry(svc)
   if _retry.trace or svc._mode ~= 'xray' or not _pending() then return end
   local state = { frames = 0, tries = 0 }
   local t
   t = XF._deps.frame_trace(function()
      if _retry.trace ~= t then return end
      if not pcall(XF.retry_tick, svc, state) then
         _c.faults = _c.faults + 1
         XF.stop_retry()
      end
   end)
   _retry.trace = t
end

-- the roofs a change of entity `id` (in building was_b before it) can move: u0, wb0, ww0 are whether walls of an
-- unknown building, of its new building and of its old one existed before the change
local function _settle(svc, id, was_b, u0, wb0, ww0)
   if u0 ~= (_unknown_walls > 0) then return XF.reconcile(svc, nil) end
   local b = _bld[id]
   if type(ww0) == 'table' then
      for house, had in pairs(ww0) do
         if had ~= _walled(house) then XF.reconcile(svc, house) end
      end
   else
      if b and wb0 ~= _walled(b) then XF.reconcile(svc, b) end
      if was_b and was_b ~= b and ww0 ~= _walled(was_b) then XF.reconcile(svc, was_b) end
   end
   if _kind[id] == 'roof' then XF.apply(svc, id) end
end

function XF._wrap(BVS, svc_marker_ok)
   assert(type(BVS) == 'table', 'BuildingVisionService missing')
   assert(rawget(BVS, '_sperf_xf') == nil, 'already patched')
   local rc, rr, rd, vc = BVS.renderer_changed, BVS._roof_renderer_changed, BVS.renderer_destroyed, BVS._on_vision_changed
   for name, fn in pairs({ renderer_changed = rc, _roof_renderer_changed = rr, renderer_destroyed = rd, _on_vision_changed = vc }) do
      assert(type(fn) == 'function', name .. ' missing')
   end
   -- the atomic preflight: nothing is published unless every body is known
   assert(_stock(rc, 'renderer_changed'), 'renderer_changed is not the stock body')
   assert(_stock(rr, '_roof_renderer_changed') or rawget(BVS, '_sperf_v343') == true, '_roof_renderer_changed is neither stock nor V-343\'s')
   assert(_stock(rd, 'renderer_destroyed') or rawget(BVS, '_sperf_v343') == true, 'renderer_destroyed is neither stock nor V-343\'s')
   assert(_stock(vc, '_on_vision_changed') or svc_marker_ok, '_on_vision_changed is neither stock nor V-438\'s')
   BVS._sperf_xf = true
   BVS.renderer_changed = function(self, render_entity, entity, render_node, structure_renderer, ...)
      local res = { rc(self, render_entity, entity, render_node, structure_renderer, ...) }
      local ok = pcall(function()
         local id = entity:get_id()
         local classified, k, b, bid, geo, len = pcall(XF._classify, entity)
         if not classified then
            _c.faults = _c.faults + 1
            k, b, len = 'wall', false, UNREAD
         elseif geo and self._mode == 'xray' then
            b = _located(id, k, _snapshot())
         end
         local was_b = _bld[id]
         local u0, wb0, ww0 = _unknown_walls > 0, _walled(b), _overlap(was_b, b) or _walled(was_b)
         _record(id, k, b, bid, geo, len)
         if k == 'wall' then
            _c.walls = _c.walls + 1
            if _len[id] == 0 then _c.low = _c.low + 1 end
         elseif k == 'roof' then _c.roofs = _c.roofs + 1 end
         _settle(self, id, was_b, u0, wb0, ww0)
         if geo and b == false then XF.arm_retry(self) end
      end)
      if not ok then _c.faults = _c.faults + 1; pcall(XF.reconcile, self, nil) end
      return unpack(res, 1, table.maxn(res))
   end
   BVS.renderer_destroyed = function(self, bid, widget_id, ...)
      local was_k, was_b = _kind[widget_id], _bld[widget_id]
      local u0, ww0 = _unknown_walls > 0, _overlap(was_b, nil) or _walled(was_b)
      local res = { rd(self, bid, widget_id, ...) }
      local ok = pcall(function()
         _forget(widget_id)
         if was_k == 'wall' then _settle(self, widget_id, was_b, u0, false, ww0) end
      end)
      if not ok then _c.faults = _c.faults + 1; pcall(XF.reconcile, self, nil) end
      return unpack(res, 1, table.maxn(res))
   end
   BVS._on_vision_changed = function(self, new_mode, ...)
      local res = { vc(self, new_mode, ...) }
      if new_mode == 'xray' then
         local ok = pcall(function() XF.resolve_unknown(); XF.reconcile(self, nil); XF.arm_retry(self) end)
         if not ok then _c.faults = _c.faults + 1 end
      else
         XF.stop_retry()
      end
      return unpack(res, 1, table.maxn(res))
   end
end

-- the service's vision listener bound the stock method at initialize (:89); unless V-438 has adopted it, register one
-- that looks _on_vision_changed up per delivery (so the wrapper above runs), new before old as V-438 does
function XF._adopt(svc)
   if not svc or rawget(svc, '_sperf_v438') == true or rawget(svc, '_sperf_xf_adopted') == true then return false end
   local old = rawget(svc, '_vision_mode_listener')
   if not old then return false end
   local new = radiant.events.listen(radiant, 'stonehearth:building_vision_mode_changed', function(new_mode)
      return svc:_on_vision_changed(new_mode)
   end)
   assert(new ~= nil, 'the vision listener could not be registered')
   svc._vision_mode_listener = new
   svc._sperf_xf_adopted = true
   _c.adopted = _c.adopted + 1
   if not pcall(function() old:destroy() end) then
      -- the old listener still runs the stock method too: the roofs are hidden twice, then set by this one
      _c.faults = _c.faults + 1
   end
   return true
end

function XF.install(ctx)
   if _installed or ctx ~= 'client' then return end
   _installed = true
   -- default off (CR-927): it changes what x-ray draws, so the player opts in
   if radiant.util.get_config('xray_fallback', false) ~= true then
      log:always('PATCH xray_fallback SKIPPED (default off; mods.aoc.xray_fallback=true opts in)')
      return
   end
   local ok, err = pcall(function()
      local BVS = radiant.mods.require('stonehearth.services.client.building_vision.building_vision_service')
      local svc = stonehearth.building_vision
      XF._wrap(BVS, svc ~= nil and rawget(svc, '_sperf_v438') == true)
      if not pcall(XF._adopt, svc) then _c.faults = _c.faults + 1 end
   end)
   if ok then pcall(function() require('lib.perf_counters').register('xrayfb', _c) end) end
   log:always('PATCH xray_fallback %s', ok and ('INSTALLED (in x-ray a building without standing walls keeps its roof; a walled or unknown one hides it as the game does; vision listener ' .. (_c.adopted > 0 and 'adopted' or 'as found') .. ')')
      or ('SKIPPED (' .. tostring(err) .. ')'))
end

return XF
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 5d215f5c
