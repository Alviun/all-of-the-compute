--[[
   V-410 A building without walls keeps its roof in x-ray (gate xray_fallback, default OFF since CR-927, parked;
   mods.aoc.xray_fallback=true opts in; client; stock and ACE, which leaves the service alone).

   Stock BuildingVisionService hides every roof entry in x-ray, at the mode switch (_on_vision_changed :574-576) and
   for a roof that registers later (_roof_renderer_changed :192-194). A building whose shell is all roof-classified
   geometry (stepped roofs down to the ground, a pavilion) therefore vanishes completely in x-ray while its floor and
   roads stay (Alviun 2026-08-24). x-ray is for looking inside; a building with no walls has no inside to show.

   The rule (C-446's binding redesign, CR-268): in x-ray a roof is shown when its building is known and that building
   has no wall at all; every other roof is hidden as in stock. Walls and roofs are bound to their building:
   build widgets through stonehearth.building:get_building_for(bid) (the bid of a wall, roof or blocks widget), built
   structures through their structure's get_owning_building(). Walls are the wall, perimeter wall and roof perimeter
   wall widgets, wall blocks (block kinds WALL_*) and structures with a wall normal; roofs are roof widgets, roof
   blocks and structures that vanish on their level. Fixtures, floors, roads and stairs are neither. Any lookup that
   fails (an unknown building) counts as unknown: an unknown roof stays hidden, and while any wall's building is
   unknown every roof is hidden (stock).

   The roofs are set after the stock body (with V-343's and V-438's wrappers, which this wraps from outside), and only
   where a change can move them (G-1471): a roof that registers sets its own entry, the one the service holds now; a
   wall that registers or goes sets its building's roofs only when that building's wall count moves between 0 and 1 or
   more; every roof is set when the vision mode becomes x-ray (_on_vision_changed) and when the number of walls of an
   unknown building moves between 0 and 1 or more. A hundred roofs on one house are a hundred writes, not 5 050, and a
   wall registered again in the same building writes nothing. Normal and RPG modes are never touched. Nothing is
   saved; the records are rebuilt as the renderers register.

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
local _c = { shown = 0, hidden = 0, reconciles = 0, walls = 0, roofs = 0, unknown = 0, faults = 0, delivered = 0, adopted = 0 }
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

-- per renderer id: its kind ('wall' | 'roof'), building id (false when unknown) and blueprint id (to ask again)
local _kind, _bld, _bidof = {}, {}, {}
local _walls = {}          -- building id -> number of walls
local _unknown_walls = 0   -- walls whose building is unknown
XF._kind, XF._bld, XF._walls = _kind, _bld, _walls
XF._deps = {
   -- The client's building service keeps the buildings the server shares and asks each whether it holds the blueprint
   -- (_get_first_building, building_client_service.lua:455-472). get_building_for is the server's service only: until the
   -- G-1471 game leg every lookup here failed, every wall's building was unknown and every roof stayed hidden.
   building_for = function(bid)
      local svc = stonehearth.building
      if svc and type(svc._get_first_building) == 'function' then return svc:_get_first_building({ [bid] = true }) end
      return nil
   end,
   wall_from = function(kind) return kind >= stonehearth.constants.building.block_kinds.WALL_N end,
   roof_kind = function() return stonehearth.constants.building.block_kinds.ROOF end,
}

local function _stock(fn, name)
   local d = debug.getinfo(fn, 'S')
   local src = tostring(d.source):gsub('\\', '/')
   return src:find(SRC, 1, true) ~= nil and d.linedefined == SPANS[name][1] and d.lastlinedefined == SPANS[name][2]
end

-- kind, building and blueprint id of a registered entity; kind nil = neither wall nor roof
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
      return 'wall', widget_bld(bid), bid
   elseif uri == 'stonehearth:build2:entities:roof_widget' then
      local bid = entity:get('stonehearth:build2:roof_widget'):get_data():get_bid()
      return 'roof', widget_bld(bid), bid
   elseif uri == 'stonehearth:build2:entities:blocks_widget' then
      local data = entity:get('stonehearth:build2:blocks_widget'):get_data()
      local kind = data:get_kind()
      local bid = data:get_bid()
      if kind == XF._deps.roof_kind() then return 'roof', widget_bld(bid), bid end
      if kind and XF._deps.wall_from(kind) then return 'wall', widget_bld(bid), bid end
      return nil
   elseif uri == 'stonehearth:build2:entities:structure' then
      local s = entity:get('stonehearth:build2:structure')
      local vis = s and s:get_vis_options()
      if not vis then return nil end
      -- its owner when the client has it, else the building that holds its blueprint id
      local ok, b = pcall(function() local o = s:get_owning_building(); return o and o:is_valid() and o:get_id() end)
      local okb, bid = pcall(function() return s:get_bid() end)
      bid = okb and bid or nil
      local bld = (ok and b) or widget_bld(bid)
      if vis.normal then return 'wall', bld, bid end
      if vis.vanish_on_level then return 'roof', bld, bid end
   end
   return nil
end

local function _forget(id)
   local k, b = _kind[id], _bld[id]
   if k == 'wall' then
      if b then
         _walls[b] = (_walls[b] or 1) - 1
         if _walls[b] <= 0 then _walls[b] = nil end
      else
         _unknown_walls = math.max(0, _unknown_walls - 1)
      end
   end
   _kind[id], _bld[id], _bidof[id] = nil, nil, nil
   return b
end

local function _record(id, k, b, bid)
   _forget(id)
   if not k then return end
   _kind[id], _bld[id], _bidof[id] = k, b, bid
   if k == 'wall' then
      if b then _walls[b] = (_walls[b] or 0) + 1 else _unknown_walls = _unknown_walls + 1; _c.unknown = _c.unknown + 1 end
   end
end

-- one roof: its entry as the service holds it now, in x-ray only
function XF.apply(svc, id)
   if svc._mode ~= 'xray' then return end
   local entry = svc.roofs and svc.roofs[id]
   if not entry then return end
   local rb = _bld[id]
   local show = (_kind[id] == 'roof' and rb and _unknown_walls == 0 and not _walls[rb]) and true or false
   local ok = pcall(entry.set_visible, entry, show)
   if not ok then _c.faults = _c.faults + 1
   elseif show then
      _c.shown = _c.shown + 1
      if not XF._cell_active and _c.delivered == 0 then
         _c.delivered = 1
         log:always('XRAYFB DELIVERED #1 a building without walls kept its roof in x-ray')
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

local function _has_walls(b) return b and (_walls[b] or 0) > 0 or false end

-- A widget can register before its building lists the blueprint (the client's building data arrives by its own trace):
-- entries whose building was unknown are asked again when the view becomes x-ray, before every roof is set.
function XF.resolve_unknown()
   local found = {}
   for id, b in pairs(_bld) do
      local bid = _bidof[id]
      if b == false and type(bid) == 'number' then
         local ok, nb = pcall(XF._deps.building_for, bid)
         if ok and nb then found[#found + 1] = { id, nb, bid } end
      end
   end
   -- recorded after the walk: _record clears and sets the entry, which pairs() must not see mid-walk
   for _, f in ipairs(found) do _record(f[1], _kind[f[1]], f[2], f[3]) end
   _c.resolved = (_c.resolved or 0) + #found
   return #found
end
function XF.unknown_now() return _unknown_walls end

-- the roofs a change of entity `id` (in building was_b before it) can move: u0, wb0, ww0 are whether walls of an
-- unknown building, of its new building and of its old one existed before the change
local function _settle(svc, id, was_b, u0, wb0, ww0)
   if u0 ~= (_unknown_walls > 0) then return XF.reconcile(svc, nil) end
   local b = _bld[id]
   if b and wb0 ~= _has_walls(b) then XF.reconcile(svc, b) end
   if was_b and was_b ~= b and ww0 ~= _has_walls(was_b) then XF.reconcile(svc, was_b) end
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
         local k, b, bid = XF._classify(entity)
         local was_b = _bld[id]
         local u0, wb0, ww0 = _unknown_walls > 0, _has_walls(b), _has_walls(was_b)
         _record(id, k, b, bid)
         if k == 'wall' then _c.walls = _c.walls + 1 elseif k == 'roof' then _c.roofs = _c.roofs + 1 end
         _settle(self, id, was_b, u0, wb0, ww0)
      end)
      if not ok then _c.faults = _c.faults + 1; pcall(XF.reconcile, self, nil) end
      return unpack(res, 1, table.maxn(res))
   end
   BVS.renderer_destroyed = function(self, bid, widget_id, ...)
      local was_k, was_b = _kind[widget_id], _bld[widget_id]
      local u0, ww0 = _unknown_walls > 0, _has_walls(was_b)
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
         local ok = pcall(function() XF.resolve_unknown(); XF.reconcile(self, nil) end)
         if not ok then _c.faults = _c.faults + 1 end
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
   -- default off since the RC1 game legs (CR-927): in the harness village most walls' building stays unknown on the
   -- client (1 017 of 1 187 registrations), so every roof stays hidden as stock hides it; parked until that is solved
   if radiant.util.get_config('xray_fallback', false) ~= true then
      log:always('PATCH xray_fallback SKIPPED (default off, parked: the client cannot yet tell the building of most walls; mods.aoc.xray_fallback=true opts in)')
      return
   end
   local ok, err = pcall(function()
      local BVS = radiant.mods.require('stonehearth.services.client.building_vision.building_vision_service')
      local svc = stonehearth.building_vision
      XF._wrap(BVS, svc ~= nil and rawget(svc, '_sperf_v438') == true)
      if not pcall(XF._adopt, svc) then _c.faults = _c.faults + 1 end
   end)
   if ok then pcall(function() require('lib.perf_counters').register('xrayfb', _c) end) end
   log:always('PATCH xray_fallback %s', ok and ('INSTALLED (in x-ray a building without walls keeps its roof; a building with walls, or an unknown one, hides it as the game does; vision listener ' .. (_c.adopted > 0 and 'adopted' or 'as found') .. ')')
      or ('SKIPPED (' .. tostring(err) .. ')'))
end

return XF
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 5d215f5c
