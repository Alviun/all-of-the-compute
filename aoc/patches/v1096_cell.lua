--[[
   0.95 CLIENT fix cells (route aoc:drive_v1096, CLIENT endpoint, via call_handlers/cell_dispatch_handler.lua; gated by
   mods.aoc.drive_rpc; harness only). Each command runs one fix's real class body on the live client service (fix leg:
   AOC's replica; control leg with its kill switch: the original) and reports what the body did. The fix module is
   marked cell-active for the call, so its bounded DELIVERED receipt stays unspent. Replies carry numbers and strings
   only, never the key `n`.
     hilight{w,h}  V-723  the live HilightService: a static on-screen entity the mouse is not over, one request
                          acquired and released, then two overlapping ones; the entity's count entry afterwards
]]

local M = {}
local log = require('lib.quiet_log').wrap(radiant.log.create_logger('v1096_cell'))

local function _req(name)
   local m
   pcall(function() m = require(name) end)
   return m
end

local function _cell(Mod, fn)
   if Mod then Mod._cell_active = true end
   local ok, a, b = pcall(fn)
   if Mod then Mod._cell_active = false end
   if not ok then error(a, 0) end
   return a, b
end

-- a static entity on screen (as the V-488 probe finds one), not the one under the mouse
local function _static(w, h, avoid)
   local root = radiant._root_entity_id
   local flag = _radiant.renderer.QueryFlags.UNSELECTABLE
   for y = math.floor(h * 0.25), math.floor(h * 0.75), 24 do
      for x = math.floor(w * 0.25), math.floor(w * 0.75), 24 do
         local results = _radiant.client.query_scene(x, y)
         for r in results:each_result() do
            local e = r.entity
            if e and e:is_valid() and e:get_id() ~= root and e:get_id() ~= avoid then
               local re = _radiant.client.get_render_entity(e)
               if re and not re:has_query_flag(flag) then
                  if not e:get_component('stonehearth:attributes') then return e end
                  break
               end
            end
         end
      end
   end
   return nil
end

local CMD = {}

function CMD.hilight(arg)
   local svc = stonehearth.hilight
   assert(svc and rawget(svc, '_hilight_count'), 'hilight service missing')
   local V = _req('patches.v723_hilightzero')
   local HS = radiant.mods.require('stonehearth.services.client.hilight.hilight_service')
   local out = { installed = (V and rawget(HS, 'hilight_entity') == V._replica) and 1 or 0,
                 admitted = (V and V.is_admitted and V.is_admitted(svc)) and 1 or 0 }
   local hov = svc:get_hilighted()
   local e = _static(tonumber(arg.w) or 0, tonumber(arg.h) or 0, (hov and hov:is_valid()) and hov:get_id() or 0)
   assert(e, 'no static entity on screen')
   local id = e:get_id()
   out.id = id
   out.had_entry = svc._hilight_count[id] ~= nil and 1 or 0
   local function entry() local v = svc._hilight_count[id]; return v == nil and 'nil' or tostring(v) end
   _cell(V, function()
      local d = svc:hilight_entity(e)
      out.acquired = d ~= nil and 1 or 0
      out.during = entry()
      if d then d:destroy() end
      out.after_one = entry()
      local a, b = svc:hilight_entity(e), svc:hilight_entity(e)
      out.during_two = entry()
      if a then a:destroy() end
      out.after_first_of_two = entry()
      if b then b:destroy() end
      out.after_two = entry()
   end)
   local zeros = 0
   for _, v in pairs(svc._hilight_count) do if v == 0 then zeros = zeros + 1 end end
   out.zero_entries = zeros
   out.retired = V and V.counters.cell_retired or 0
   return out
end

-- V-268: the live weather snapshot against the live getters, around the REAL clip and x-ray setters of the live
-- SubterraneanViewService (each toggled and put back); then the frame counters
function CMD.snow(arg)
   local CW = _req('patches.client_weather')
   assert(CW and CW._v268, 'client_weather module missing')
   local st = CW._v268
   local sv = stonehearth.subterranean_view
   assert(sv, 'subterranean view missing')
   local function live_snow() local svc = stonehearth.weather_render; local w = svc and svc._weather_service; return w and w:get_data().current_snow_amount end
   local out = { armed = st.armed and 1 or 0 }
   local same = 0
   local function cmp()
      if st.clip == (sv:get_clip_enabled() and true or false) and st.xray == (sv:get_xray_mode() and true or false) and st.snow == live_snow() then same = same + 1 end
   end
   local clip0 = sv:get_clip_enabled()
   cmp()
   sv:set_clip_enabled(not clip0); cmp()
   sv:set_clip_enabled(clip0); cmp()
   local x0 = sv:get_xray_mode()
   if x0 == nil then
      sv:toggle_xray_mode('full'); cmp()
      sv:toggle_xray_mode('full'); cmp()
   end
   out.same = same
   out.steps = (x0 == nil) and 5 or 3
   out.restored = (sv:get_clip_enabled() == clip0 and sv:get_xray_mode() == x0) and 1 or 0
   out.cached = CW.counters.cached_frames
   out.polled = CW.counters.polled_frames
   return out
end

function CMD.snowcount(arg)
   local CW = _req('patches.client_weather')
   return { cached = CW and CW.counters.cached_frames or -1, polled = CW and CW.counters.polled_frames or -1 }
end

-- V-896: a REAL ACE ModelsRenderer on the real render entity of a static on-screen entity, fed six gear-box arms
-- (ACE's own axle model, length 8) by a cell-owned datastore; one arm goes to 7; every native matrix create is counted
-- (the native function itself runs); the renderer is destroyed afterwards
function CMD.models(arg)
   local V = _req('patches.v896_modelskeep')
   local MR = radiant.mods.require('stonehearth_ace.renderers.models.models_renderer')
   local out = { installed = (V and rawget(MR, '_update') == V._replica) and 1 or 0 }
   local e = _static(tonumber(arg.w) or 0, tonumber(arg.h) or 0, 0)
   assert(e, 'no static entity on screen')
   local re = _radiant.client.get_render_entity(e)
   assert(re, 'no render entity')
   local P3 = _radiant.csg.Point3
   local data = { models = {} }
   for i = 1, 6 do
      data.models['arm' .. i] = { visible = true, model = '/stonehearth_ace/entities/gizmos/axle_gear_box/axle_horizontal.qb', matrix = 'Matrix',
         origin = P3(0, 0, 0), direction = P3(1, 0, 0), dimension = 'x', length = 8, rotation = i * 60, offset = { x = 5, y = 0, z = 5 } }
   end
   local ds = { get_data = function() return data end }
   function ds:trace() local t = {}; function t:on_changed(f) self.f = f; return self end; function t:push_object_state() if self.f then self.f() end; return self end; function t:destroy() end; return t end
   local real = _radiant.client.create_qubicle_matrix_node
   local creates = 0
   _radiant.client.create_qubicle_matrix_node = function(...) creates = creates + 1; return real(...) end
   local ok, err = pcall(function()
      local r = setmetatable({}, { __index = MR })
      r:initialize(re, ds)
      out.first = creates
      local keep2 = r._model_nodes.arm2
      creates = 0
      data.models.arm1 = { visible = true, model = '/stonehearth_ace/entities/gizmos/axle_gear_box/axle_horizontal.qb', matrix = 'Matrix',
         origin = P3(0, 0, 0), direction = P3(1, 0, 0), dimension = 'x', length = 7, rotation = 60, offset = { x = 5, y = 0, z = 5 } }
      _cell(V, function() r:_update() end)
      out.after_change = creates
      out.arm2_kept = (keep2 ~= nil and r._model_nodes.arm2 == keep2) and 1 or 0
      r:destroy()
      out.destroyed = 1
   end)
   _radiant.client.create_qubicle_matrix_node = real
   out.restored = (_radiant.client.create_qubicle_matrix_node == real) and 1 or 0
   if not ok then out.err = tostring(err) end
   return out
end

-- V-438: the live BuildingVision singleton. vision_a: the camera position field gets a staged far value, then the real
-- camera update event is triggered (normal mode); vision_b: after the real mode change to x-ray (set_building_vision_mode,
-- asynchronous) the field and the counters are read; vision_c puts the previous mode back
local _v438 = {}
function CMD.vision_a(arg)
   local svc = stonehearth.building_vision
   assert(svc and stonehearth.renderer, 'building vision or renderer missing')
   local V = _req('patches.v438_camera')
   _v438.mode0 = stonehearth.renderer:get_building_vision_mode()
   _v438.c0 = V and { skips = V.counters.dirty_skips, catchups = V.counters.catchups } or { skips = 0, catchups = 0 }
   local P3 = _radiant.csg.Point3
   svc.camera_pos = P3(-100000, 0, -100000)
   radiant.events.trigger(stonehearth.camera, 'stonehearth:camera:update')
   local real = radiant.math.floor_point3(stonehearth.camera:get_position())
   _v438.real = real
   local out = { adopted = rawget(svc, '_sperf_v438') and 1 or 0, mode0 = tostring(_v438.mode0), mode = tostring(svc._mode),
      after_update_staged = (svc.camera_pos.x == -100000) and 1 or 0, after_update_real = (svc.camera_pos.x == real.x and svc.camera_pos.z == real.z) and 1 or 0,
      dirty = rawget(svc, '_sperf_v438_dirty') and 1 or 0, skips = V and (V.counters.dirty_skips - _v438.c0.skips) or 0 }
   stonehearth.renderer:set_building_vision_mode('xray')
   return out
end
function CMD.vision_b(arg)
   local svc = stonehearth.building_vision
   local V = _req('patches.v438_camera')
   local real = _v438.real
   return { mode = tostring(svc._mode), after_xray_real = (real and svc.camera_pos.x == real.x and svc.camera_pos.z == real.z) and 1 or 0,
      catchups = V and (V.counters.catchups - _v438.c0.catchups) or 0 }
end
function CMD.vision_c(arg)
   stonehearth.renderer:set_building_vision_mode(_v438.mode0 or 'normal')
   return { restored_to = tostring(_v438.mode0 or 'normal') }
end

-- V-901: the R-488 guard's state, then the call ACE makes for a Mountain Folk player on every player-service change
-- (`stonehearth_ace_client.lua:116`; its manifest only mixes into start_menu.json) through the live apply_manifest
local function _v901_state()
   local V = _req('patches.v488_selectedstage')
   local G = _req('patches.v488_guard_core')
   local pg, pok, pwhy = G.pipe_state()
   local may, why = G.may_disable()
   return { armed = V._armed and 1 or 0, stage_on = V._stage_on and 1 or 0, v901 = V._v901 and 1 or 0, gen = G.generation(),
      pipe_gen = pg, pipe_ok = pok and 1 or 0, pipe_why = tostring(pwhy), may = may and 1 or 0, why = tostring(why),
      published = V.counters.published, stale_verdicts = G.counters.stale_verdicts, disables = V.counters.disables }
end
function CMD.v901_state(arg) return _v901_state() end
function CMD.v901_bump(arg)
   local before = _v901_state()
   _radiant.res.apply_manifest('/stonehearth_ace/mountain_folk/manifest.json')
   local after = _v901_state()
   return { gen_before = before.gen, gen_after = after.gen, stage_on_after = after.stage_on, published_after = after.published }
end

-- V-729 client half (2026-11-03): the live party editor's renderer for the party the server half made is selected the
-- way the selection listener does (party_editor_service.lua:78-91); party_state then reports, after the server half
-- disbanded it, what that renderer still holds and the members' entries in the live HilightService. party_release is
-- the teardown for a renderer the editor no longer owns (the cell made the selection, so the cell releases it).
local _v729 = {}
local function _v729_held(r)
   local n = 0
   for _ in pairs(r and r._hilighted_members or {}) do n = n + 1 end
   return n
end
function CMD.party_select(arg)
   local ed = stonehearth.party_editor
   assert(ed and rawget(ed, '_party_renderers'), 'party editor missing')
   local id = tonumber(arg.id)
   local r = ed._party_renderers[id]
   local out = { renderer = r and 1 or 0 }
   -- the cell made this selection: V-729's bounded DELIVERED receipt stays unspent until party_release
   local V = _req('patches.v729_partyhilight')
   if V then V._cell_active = true end
   if r then
      ed:select_party(id)
      _v729.renderer, _v729.id = r, id
      out.selected = r._selected and 1 or 0
      out.held = _v729_held(r)
   end
   return out
end
function CMD.party_state(arg)
   local ed = stonehearth.party_editor
   local svc = stonehearth.hilight
   local r = _v729.renderer
   local counts = {}
   for s in tostring(arg.ids or ''):gmatch('[^,]+') do
      local v = svc._hilight_count[tonumber(s)]
      counts[#counts + 1] = v == nil and 'nil' or tostring(v)
   end
   return { renderer_live = (_v729.id and ed._party_renderers[_v729.id] ~= nil) and 1 or 0,
            editor_points_at_it = (r and ed._selected == r) and 1 or 0,
            held = _v729_held(r), trace_live = (r and r._trace ~= nil) and 1 or 0, counts = table.concat(counts, ',') }
end
-- control: the same party deselected first (the normal diff path releases every request)
function CMD.party_deselect(arg)
   stonehearth.party_editor:select_party(nil)
   return { held = _v729_held(_v729.renderer) }
end
function CMD.party_release(arg)
   local r = _v729.renderer
   local n = 0
   for id, req in pairs(r and r._hilighted_members or {}) do
      if pcall(function() req:destroy() end) then n = n + 1 end
      r._hilighted_members[id] = nil
   end
   local ed = stonehearth.party_editor
   if r and ed._selected == r then ed:select_party(nil) end
   local V = _req('patches.v729_partyhilight')
   if V then V._cell_active = false end
   _v729 = {}
   return { released = n, editor_cleared = ed._selected == nil and 1 or 0 }
end

-- V-377 (2026-11-03): full x-ray on the live SubterraneanViewService (stock toggle_xray_mode, ACE's _calculate_visible),
-- then every root child whose uri names a tree or plant is classified by the rule that decides it
-- (subterranean_view_service.lua:552-634): custom clip, no parent, a non-terrain ancestor, its tile in the interior
-- region, standing on a visible support, or hidden; plus whether the service holds a visibility handle for it. The
-- previous mode is restored. Read-only apart from the mode toggle.
local function _flora(uri)
   return uri:find('trees', 1, true) or uri:find('plants', 1, true) or uri:find('lily', 1, true) or uri:find('alga', 1, true)
      or uri:find('kelp', 1, true) or uri:find('reed', 1, true) or uri:find('bush', 1, true)
end
function CMD.flora_xray(arg)
   local svc = stonehearth.subterranean_view
   assert(svc and type(svc._calculate_visible) == 'function', 'subterranean view missing')
   local m0 = svc.xray_mode
   if m0 ~= 'full' then svc:toggle_xray_mode('full') end
   local out = { mode0 = tostring(m0), mode = tostring(svc.xray_mode), flora = 0, visible = 0, hidden = 0, custom = 0, no_parent = 0,
                 ancestor = 0, interior = 0, support = 0, stale = 0, no_handle = 0, examples = '' }
   local ex = {}
   local container = svc:_get_root_entity_container()
   svc:_each_contained_entity(container, function(e)
      if not (e and e:is_valid()) then return end
      local uri = e:get_uri() or ''
      if not _flora(uri) then return end
      out.flora = out.flora + 1
      local handle = svc._entity_visibility_handles[e:get_id()] ~= nil
      if not handle then out.no_handle = out.no_handle + 1 end
      local data = radiant.entities.get_entity_data(e, 'stonehearth:subterreanean_view', false)
      local key, why
      if data and data.clip_mode == 'custom' then
         key, why = 'custom', 'custom'
      elseif svc:_calculate_visible(e) then
         local mob = e:get_component('mob')
         local parent = mob and mob:get_parent()
         if not parent then
            key, why = 'no_parent', 'no_parent'
         elseif not parent:get_component('terrain') then
            key, why = 'ancestor', 'ancestor:' .. tostring(parent:get_uri())
         elseif svc:_is_in_visible_volume(mob:get_world_grid_location()) then
            key, why = 'interior', 'interior'
         else
            key, why = 'support', 'support'
         end
      elseif not handle then
         -- the rules hide it, but the service never took its handle, so nothing hid it
         key, why = 'stale', 'hidden_by_rule_without_handle'
      end
      if key then
         out.visible = out.visible + 1
         out[key] = (out[key] or 0) + 1
         if #ex < 12 then
            local loc = radiant.entities.get_world_grid_location(e)
            ex[#ex + 1] = string.format('%s@%s:%s', uri, loc and string.format('%d,%d,%d', loc.x, loc.y, loc.z) or '-', why)
         end
      else
         out.hidden = out.hidden + 1
      end
   end)
   out.examples = table.concat(ex, ' | ')
   if svc.xray_mode ~= m0 then svc:toggle_xray_mode(svc.xray_mode) end
   if m0 and svc.xray_mode ~= m0 then svc:toggle_xray_mode(m0) end
   out.restored = tostring(svc.xray_mode)
   log:always('V377FLORA mode0=%s flora=%d visible=%d hidden=%d custom=%d no_parent=%d ancestor=%d interior=%d support=%d stale=%d no_handle=%d examples=%s',
      out.mode0, out.flora, out.visible, out.hidden, out.custom, out.no_parent, out.ancestor, out.interior, out.support, out.stale,
      out.no_handle, out.examples)
   return out
end

-- V-377 stall goods (2026-11-03): full x-ray on (xray_on, mode kept until xray_restore) and, for a stall and its
-- children (ids from the server half), the render entity's own visibility and whether the x-ray service holds a
-- visibility handle for it: the service only visits the root's children, so a stall's goods get no handle of their own
-- and follow whatever the engine does with the hidden stall's node. The screenshot is the judge of what is drawn.
local _v377 = {}
function CMD.xray_on(arg)
   local svc = stonehearth.subterranean_view
   _v377.m0 = svc.xray_mode
   if svc.xray_mode ~= 'full' then svc:toggle_xray_mode('full') end
   return { mode0 = tostring(_v377.m0), mode = tostring(svc.xray_mode) }
end
function CMD.xray_restore(arg)
   local svc = stonehearth.subterranean_view
   if svc.xray_mode ~= _v377.m0 then svc:toggle_xray_mode(svc.xray_mode) end
   if _v377.m0 and svc.xray_mode ~= _v377.m0 then svc:toggle_xray_mode(_v377.m0) end
   return { mode = tostring(svc.xray_mode) }
end
function CMD.render_vis(arg)
   local svc = stonehearth.subterranean_view
   local out = {}
   for id in tostring(arg.ids or ''):gmatch('%d+') do
      local e = radiant.entities.get_entity(tonumber(id))
      local re = e and e:is_valid() and _radiant.client.get_render_entity(e)
      local vis = re and (function() local ok, v = pcall(function() return re:get_visible() end); return ok and tostring(v) or 'n/a' end)() or 'no_render'
      out[#out + 1] = string.format('%s=%s/handle=%d', id, vis, svc._entity_visibility_handles[tonumber(id)] and 1 or 0)
   end
   return { text = table.concat(out, ' '), mode = tostring(svc.xray_mode) }
end

-- V-939 client half (2026-11-03): a live item placer (ACE's go, ace_item_placer.lua:10-108) for the item whose ghost the
-- server half put down; placer_test moves the selector's cursor to a spot and runs the placer's own _location_filter
-- (:176-363) there, as a mouse move would, and reports what V-939's stacking test (patches/v939_stackedplace.lua,
-- default off) says for the same spot. placer_end destroys the selector (its always path removes ghost and test entity).
local _v939 = {}
function CMD.placer_go(arg)
   local IP = radiant.mods.require('stonehearth.services.client.build_editor.item_placer')
   assert(type(IP) == 'table', 'ItemPlacer missing')
   local p = IP()
   local resp = { resolve = function() end, reject = function() end, notify = function() end }
   p:go({ player_id = _radiant.client.get_player_id() }, resp, tostring(arg.uri))
   _v939.p = p
   return { go = 1, selector = p.location_selector and 1 or 0, test_entity = (p.placement_test_entity and p.placement_test_entity:is_valid()) and 1 or 0 }
end
function CMD.placer_test(arg)
   local p = _v939.p
   assert(p and p.location_selector, 'no placer')
   local Point3 = _radiant.csg.Point3
   local loc = Point3(tonumber(arg.x), tonumber(arg.y), tonumber(arg.z))
   local sel = p.location_selector
   local cursor = sel:get_cursor_entity()
   if cursor then radiant.entities.move_to(cursor, loc) end
   local root = radiant.entities.get_entity(radiant._root_entity_id)
   local ok, r = pcall(function() return p:_location_filter({ entity = root, brick = loc, normal = Point3(0, 1, 0) }, sel) end)
   local V = _req('patches.v939_stackedplace')
   local okS, stacked = pcall(function() return V and V.stacked(p, sel) end)
   return { ok = ok and 1 or 0, err = ok and '' or tostring(r), filter = tostring(r), region = p.region_shape and 1 or 0,
            cursor = cursor and 1 or 0, stacked = okS and tostring(stacked) or ('err ' .. tostring(stacked)) }
end
-- V-559 (2026-11-03): the selector tests a new point BEFORE it moves its cursor (stock xz_region_selector), and ACE's
-- envelope check (ace_item_placer.lua:297-306) builds its region from selector:get_cursor_entity(), i.e. the previous
-- point, while the AI check next to it uses the test entity at the new location. placer_stale runs the placer's own
-- _location_filter for a point twice: with the cursor still at the previous point (as the selector does) and after
-- moving the cursor there (the intended form), and counts the envelopes the check's region finds at each cursor
-- position. A differing answer means the stale transform reaches the placement decision. Harness only.
function CMD.placer_stale(arg)
   local p = _v939.p
   assert(p and p.location_selector, 'no placer')
   local Point3 = _radiant.csg.Point3
   local sel = p.location_selector
   local cursor = sel:get_cursor_entity()
   assert(cursor, 'no cursor entity')
   local root = radiant.entities.get_entity(radiant._root_entity_id)
   local function filter(loc)
      local ok, r = pcall(function() return p:_location_filter({ entity = root, brick = loc, normal = Point3(0, 1, 0) }, sel) end)
      return ok and tostring(r) or ('err ' .. tostring(r))
   end
   local function envelopes()
      if not p.region_shape then return -1 end
      local region_w = radiant.entities.local_to_world(p.region_shape, cursor)
      local n = 0
      for _ in pairs(radiant.terrain.get_entities_in_region(region_w, function(e) return e:get_uri() == 'stonehearth:build2:entities:envelope' end)) do n = n + 1 end
      return n
   end
   local A = Point3(tonumber(arg.ax), tonumber(arg.ay), tonumber(arg.az))
   local B = Point3(tonumber(arg.bx), tonumber(arg.by), tonumber(arg.bz))
   local out = { region = p.region_shape and 1 or 0 }
   radiant.entities.move_to(cursor, A)
   out.env_at_a = envelopes()
   out.b_stale = filter(B)                -- cursor still at A
   radiant.entities.move_to(cursor, B)
   out.env_at_b = envelopes()
   out.b_fresh = filter(B)
   out.a_stale = filter(A)                -- cursor still at B
   radiant.entities.move_to(cursor, A)
   out.a_fresh = filter(A)
   -- V-559 fix counters (absent when its module did not install)
   local okV, V = pcall(function() local m = require 'patches.v559_placerfresh'; return m end)
   local c = okV and type(V) == 'table' and V.counters
   out.v559_installed = (rawget(radiant.mods.require('stonehearth.services.client.build_editor.item_placer') or {}, '_aoc_v559') == true) and 1 or 0
   out.v559_calls, out.v559_fresh, out.v559_stale = c and c.calls or -1, c and c.fresh or -1, c and c.stale_spot or -1
   out.v559_faults, out.v559_delivered = c and c.faults or -1, c and c.delivered or -1
   return out
end
-- V-728 (2026-11-03): counters of the cosmetic child renderer module (mode 'none' when it did not load)
function CMD.v728_state(arg)
   local ok, V = pcall(function() local m = require 'patches.v728_cosmeticready'; return m end)
   local c = ok and type(V) == 'table' and V.counters or {}
   return { mode = ok and type(V) == 'table' and V.mode or 'none', inits = c.inits or -1, early = c.early or -1,
            callbacks = c.callbacks or -1, spawns = c.spawns or -1, dupes = c.dupes or -1, dead_skipped = c.dead_skipped or -1,
            destroyed_early = c.destroyed_early or -1, pending = ok and type(V) == 'table' and V.pending() or -1,
            delivered = c.delivered or -1 }
end
function CMD.placer_end(arg)
   local p = _v939.p
   local ok = p and p.location_selector and pcall(function() p.location_selector:destroy() end)
   _v939 = {}
   return { ended = ok and 1 or 0 }
end

-- V-1068 (2026-11-12): ACE's real find_fixture_placement (fixture_utils.lua 307-420) for one fixture uri at a grid of
-- screen points (positions a player could point at), set up as DecorationTool:_setup_entity does. Around each call
-- radiant.terrain.get_entities_in_region is counted: the first query of an accepted hit is the collision check (its
-- region is bounds_w), a later one the support check that runs only when the collision check accepted. Read-only apart
-- from the placement test entity, which is created and destroyed as the tool does.
function CMD.fixture_sweep(arg)
   local fixture_utils = radiant.mods.require('stonehearth.lib.building.fixture_utils')
   local entity_forms_lib = radiant.mods.require('stonehearth.lib.entity_forms.entity_forms_lib')
   assert(type(fixture_utils) == 'table' and type(fixture_utils.find_fixture_placement) == 'function', 'fixture_utils missing')
   local uri = tostring(arg.uri)
   local e = radiant.entities.create_entity(uri)
   local ef = entity_forms_lib.get_root_entity(e):get('stonehearth:entity_forms')
   local bounds = fixture_utils.bounds_from_entity(e)
   local origin = fixture_utils.bounds_origin_from_entity(e)
   local allow_ground, allow_wall = ef:is_placeable_on_ground(), ef:is_placeable_on_wall()
   local embedded = e:get('stonehearth:portal') ~= nil
   local fence = ef:is_fence()
   radiant.entities.destroy_entity(e)
   local w, h, step = tonumber(arg.w) or 0, tonumber(arg.h) or 0, tonumber(arg.step) or 32
   local out = { uri = uri, points = 0, hits = 0, rejected = 0, accepted = 0, support_q = 0, placed = 0, bounds_area = 0,
                 rejected_area = 0, errors = 0, ground = allow_ground and 1 or 0, wall = allow_wall and 1 or 0,
                 portal = embedded and 1 or 0, fence = fence and 1 or 0 }
   local T = radiant.terrain
   local real = T.get_entities_in_region
   local q = 0
   T.get_entities_in_region = function(region, filter)
      local r = real(region, filter)
      q = q + 1
      if q == 1 then
         local area = region:get_area()
         out.hits = out.hits + 1
         out.bounds_area = out.bounds_area + area
         if next(r) ~= nil then
            out.rejected = out.rejected + 1
            out.rejected_area = out.rejected_area + area
         else
            out.accepted = out.accepted + 1
         end
      else
         out.support_q = out.support_q + 1
      end
      return r
   end
   local ok, err = pcall(function()
      for y = math.floor(step / 2), h - 1, step do
         for x = math.floor(step / 2), w - 1, step do
            out.points = out.points + 1
            q = 0
            local okp, brick = pcall(fixture_utils.find_fixture_placement, { x = x, y = y }, nil, embedded, fence, bounds, origin, allow_ground, 0, allow_wall)
            if not okp then out.errors = out.errors + 1 elseif brick then out.placed = out.placed + 1 end
         end
      end
   end)
   T.get_entities_in_region = real
   out.restored = (T.get_entities_in_region == real) and 1 or 0
   if not ok then out.err = tostring(err) end
   log:always('V1068SWEEP uri=%s points=%d hits=%d rejected=%d accepted=%d support_q=%d placed=%d bounds_area=%.0f rejected_area=%.0f errors=%d ground=%d wall=%d portal=%d fence=%d',
      uri, out.points, out.hits, out.rejected, out.accepted, out.support_q, out.placed, out.bounds_area, out.rejected_area, out.errors,
      out.ground, out.wall, out.portal, out.fence)
   return out
end

-- V-1111 client half (2026-11-13): the server half's parent (p) stands one block above the ground on its own child
-- (e). Full x-ray is toggled as the button does (the live toggle_xray_mode, which asks about every entity), the
-- parent is asked directly, and the previous mode is put back. Control (v1111_fix=false): the toggle ends in "stack
-- overflow". Fix: it completes, the parent is hidden and the cycle counter moved. The fix module is cell-active for
-- the calls, so its DELIVERED receipt stays unspent.
function CMD.xraycycle(arg)
   local Point3 = _radiant.csg.Point3
   local svc = stonehearth.subterranean_view
   local P, E = radiant.entities.get_entity(tonumber(arg.p)), radiant.entities.get_entity(tonumber(arg.e))
   assert(P and P:is_valid() and E and E:is_valid(), 'fixture entities are not on the client')
   local V = _req('patches.v1111_xraycycle')
   local c = V and V.counters or {}
   local out = { armed = rawget(svc, '_calculate_visible') ~= nil and 1 or 0, mode0 = tostring(svc.xray_mode),
                 support = svc:_is_support_entity(E) and 1 or 0, toggle_ok = 0, toggle_err = '', ask_ok = 0, ask = '', ask_err = '',
                 back_ok = 0, cycles = 0 }
   local loc = P:get_component('mob'):get_world_grid_location()
   local below = radiant.terrain.get_entities_at_point(loc - Point3(0, 1, 0))
   out.below_has_child = below[E:get_id()] and 1 or 0
   out.below_terrain = radiant.terrain.is_terrain(loc - Point3(0, 1, 0)) and 1 or 0
   local ep = E:get_component('mob'):get_parent()
   out.child_parent_is_p = (ep and ep:get_id() == P:get_id()) and 1 or 0
   local c0 = c.cycles or 0
   if V then V._cell_active = true end
   local t0 = _host:get_realtime_us()
   local ok, err = pcall(function() if svc.xray_mode ~= 'full' then svc:toggle_xray_mode('full') end end)
   out.toggle_ms = math.floor((_host:get_realtime_us() - t0) / 1000)
   out.toggle_ok, out.toggle_err = ok and 1 or 0, ok and '' or tostring(err):sub(-120)
   out.mode = tostring(svc.xray_mode)
   out.in_volume = svc:_is_in_visible_volume(loc) and 1 or 0
   local ok2, vis = pcall(function() return svc:_calculate_visible(P) end)
   out.ask_ok, out.ask, out.ask_err = ok2 and 1 or 0, ok2 and tostring(vis) or '', ok2 and '' or tostring(vis):sub(-120)
   -- back to the mode before (a toggle of the current mode turns x-ray off; no entity is asked while it is off)
   local ok3 = pcall(function()
      if svc.xray_mode ~= nil and tostring(svc.xray_mode) ~= out.mode0 then svc:toggle_xray_mode(svc.xray_mode) end
      if out.mode0 ~= 'nil' and tostring(svc.xray_mode) ~= out.mode0 then svc:toggle_xray_mode(out.mode0) end
   end)
   if V then V._cell_active = false end
   out.back_ok, out.restored = ok3 and 1 or 0, tostring(svc.xray_mode)
   out.cycles = (c.cycles or 0) - c0
   out.delivered = c.delivered or 0
   return out
end

-- V-1001 (2026-11-13): the sky lights as the live SkyRenderer has them, and a staged second light. sky_force{on=name}
-- gives one celestial a constant, very dim light colour (its ambient keeps the game's own keyframes), so the game
-- switches that light on at a time of day when it is off: at night the sun, at noon the moon, each with an ambient of
-- zero. That is the state the game is in at 05:00 (sun on, ambient zero), held still. sky_force{restore=1} puts the
-- keyframes back. sky_state reports both lights and V-1001's counters.
local _v1001 = { saved = {} }
local function _sky() return stonehearth.sky_renderer end
function CMD.sky_state(arg)
   local sky = _sky()
   local out = { hour = string.format('%.2f', sky:get_hour_of_day()) }
   for _, o in pairs(sky._celestials or {}) do
      local c, a = o.node:get_color(), o.node:get_ambient_color()
      out[o.name .. '_importance'] = string.format('%.4f', tonumber(o.importance) or -9)
      out[o.name .. '_colour'] = string.format('%.4f', math.max(c.x, c.y, c.z))
      out[o.name .. '_ambient'] = string.format('%.4f', math.sqrt(a.x * a.x + a.y * a.y + a.z * a.z))
      out[o.name .. '_angles'] = tostring(o._aoc_v1001_ax) .. '/' .. tostring(o._aoc_v1001_ay)
   end
   local V = _req('patches.v1001_watermix')
   local c = V and V.counters or {}
   out.armed = rawget(getmetatable(sky) or {}, '_aoc_v1001') and 1 or 0
   out.mixed, out.both, out.stock, out.faults, out.delivered = c.mixed or 0, c.both or 0, c.stock or 0, c.faults or 0, c.delivered or 0
   return out
end
-- marks V-1001 cell-active (its DELIVERED receipt stays unspent) for a stretch with nothing staged, e.g. a real dawn
function CMD.sky_cell(arg)
   local V = _req('patches.v1001_watermix')
   if V then V._cell_active = (tonumber(arg.on) == 1) end
   return { cell_active = (V and V._cell_active) and 1 or 0 }
end
function CMD.sky_force(arg)
   local sky = _sky()
   local V = _req('patches.v1001_watermix')
   if arg.restore then
      local n = 0
      for name, colors in pairs(_v1001.saved) do
         local o = sky:get_celestial(name)
         if o then o.colors = colors; n = n + 1 end
      end
      _v1001.saved = {}
      if V then V._cell_active = false end
      return { restored = n }
   end
   local o = sky:get_celestial(tostring(arg.on))
   assert(o and type(o.colors) == 'table', 'no such celestial: ' .. tostring(arg.on))
   if V then V._cell_active = true end
   if not _v1001.saved[o.name] then _v1001.saved[o.name] = o.colors end
   local dim = { x = 0.004, y = 0.004, z = 0.004, w = 0 }
   o.colors = { { 0, dim }, { sky.timing.day_length, dim } }
   return { forced = o.name, keys = #_v1001.saved[o.name] }
end

function M.drive(cmd, arg)
   arg = type(arg) == 'table' and arg or {}
   local fn = CMD[cmd]
   assert(fn, 'unknown command ' .. tostring(cmd))
   return fn(arg)
end

return M
-- All Of The Compute (AOC) (c) Alviun. zlib license (LICENSE.txt); parts from Stonehearth ACE and Stonehearth keep their own terms (NOTICE.txt). This notice may not be removed or altered from any source distribution. aoc-file 71c9ac96
